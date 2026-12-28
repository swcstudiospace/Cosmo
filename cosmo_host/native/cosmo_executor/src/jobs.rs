// Origin: wanda

//! Jobs: commands that outlive the requests that start them. Their output is kept, the newest of
//! it, until the job is forgotten. A job ends when its time is up, when it is killed or when the
//! executor ends in an orderly way, and every process that it started ends with it. An executor
//! that is killed outright cannot end what it started; the machine that it runs in does that.

use std::collections::{BTreeMap, HashMap, VecDeque};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{mpsc, Arc, Condvar, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use serde::de::IgnoredAny;
use serde::{Deserialize, Serialize};

use crate::cancel::{lock, Cancel, Cause};
use crate::exec::{
    check_command, start, start_failed, ExecResult, OutputFrame, Sink, Stream, CHUNK_SIZE,
};
use crate::frame::FrameWriter;
use crate::fs::{decode, fail, stopped, Failure};
use crate::server::{Server, MAX_ID};
use crate::sys;

pub(crate) const MAX_RUNNING_JOBS: usize = 16;
/// How many jobs that have ended are remembered.
pub(crate) const MAX_ENDED_JOBS: usize = 32;
/// How much of each stream of a job is kept.
pub(crate) const JOB_BUFFER: usize = 1 << 20;
const DEFAULT_JOB_TIMEOUT_MS: i64 = 60 * 60 * 1000;
const MAX_JOB_TIMEOUT_MS: i64 = 24 * DEFAULT_JOB_TIMEOUT_MS;
const MAX_WAIT_MS: i64 = 10 * 60 * 1000;
/// How many `job_wait` requests wait at once, and how long one that was woken by output lets more
/// of it gather, so that a job that writes without pause costs its readers little.
pub(crate) const MAX_WAITING: usize = 32;
const GATHER: Duration = Duration::from_millis(50);
const DEFAULT_JOB_OUTPUT: i64 = 64 << 10;
pub(crate) const MAX_JOB_OUTPUT: i64 = 1 << 20;
/// How long a kill waits to see the job end.
const KILL_WITHIN: Duration = Duration::from_secs(5);

/// The last `JOB_BUFFER` bytes of a stream. `base` is where they start in the stream.
#[derive(Default)]
pub(crate) struct Ring {
    data: VecDeque<u8>,
    base: u64,
}

impl Ring {
    pub(crate) fn write(&mut self, data: &[u8]) {
        let kept = &data[data.len().saturating_sub(JOB_BUFFER)..];
        // Of what is held already, and of what is new, how much goes.
        let old = (self.data.len() + kept.len())
            .saturating_sub(JOB_BUFFER)
            .min(self.data.len());
        self.data.drain(..old);
        self.base += (old + data.len() - kept.len()) as u64;
        self.data.extend(kept);
    }

    pub(crate) fn end(&self) -> u64 {
        self.base + self.data.len() as u64
    }

    /// Up to `most` bytes from the offset `from`, the offset that they start at, and how many bytes
    /// before them are gone.
    pub(crate) fn after(&self, from: u64, most: usize) -> (Vec<u8>, u64, u64) {
        let lost = self.base.saturating_sub(from);
        let from = from.max(self.base).min(self.end());
        let start = (from - self.base) as usize;
        let end = self.data.len().min(start + most);
        (self.data.range(start..end).copied().collect(), from, lost)
    }
}

#[derive(Default)]
struct JobState {
    stdout: Ring,
    stderr: Ring,
    /// Counts what happened, so that a waiter misses nothing between its look and its wait.
    version: u64,
    result: Option<ExecResult>,
}

#[derive(Default)]
pub(crate) struct Job {
    /// Whose job it is, as the host named them. Only they are told of it.
    owner: String,
    state: Mutex<JobState>,
    changed: Condvar,
    cancel: Arc<Cancel>,
}

impl Job {
    fn update(&self, change: impl FnOnce(&mut JobState)) {
        let mut state = lock(&self.state);
        change(&mut state);
        state.version += 1;
        self.changed.notify_all();
    }

    fn is_ended(&self) -> bool {
        lock(&self.state).result.is_some()
    }

    fn wake(job: &Arc<Job>) -> impl Fn() + Send + 'static {
        let job = Arc::clone(job);
        move || {
            // Under the lock, so that a waiter either sees the cancellation or gets the wake.
            let _state = lock(&job.state);
            job.changed.notify_all();
        }
    }
}

struct JobSink(Arc<Job>);

impl Sink for JobSink {
    fn write(&mut self, stream: Stream, data: &[u8]) -> bool {
        self.0.update(|state| match stream {
            Stream::Stdout => state.stdout.write(data),
            Stream::Stderr => state.stderr.write(data),
        });
        true
    }
}

#[derive(Default)]
struct Held {
    by_id: HashMap<String, Arc<Job>>,
    /// The ids of the jobs that have ended, the first to end first.
    ended: VecDeque<String>,
    closed: bool,
}

#[derive(Default)]
pub(crate) struct Jobs {
    held: Mutex<Held>,
    waiting: AtomicUsize,
}

impl Jobs {
    /// Starts a job and remembers it, unless too many run already.
    pub(crate) fn add(
        &self,
        id: &str,
        job: Arc<Job>,
        start: impl FnOnce() -> Result<(), Failure>,
    ) -> Result<(), Failure> {
        let mut held = lock(&self.held);
        // The executor is ending: the command is not at fault.
        if held.closed {
            return Err(fail("killed", "the job was ended before it started"));
        }
        if held.by_id.len() - held.ended.len() >= MAX_RUNNING_JOBS {
            return Err(fail("busy", "too many jobs are running"));
        }
        start()?;
        held.by_id.insert(id.to_string(), job);
        Ok(())
    }

    /// Counts a job as ended. The one that ended longest ago is forgotten to make room.
    pub(crate) fn end(&self, id: &str) {
        let mut held = lock(&self.held);
        held.ended.push_back(id.to_string());
        if held.ended.len() > MAX_ENDED_JOBS {
            if let Some(forgotten) = held.ended.pop_front() {
                held.by_id.remove(&forgotten);
            }
        }
    }

    /// The job with the id, if it is the owner's. Another's is answered as none.
    pub(crate) fn find(&self, id: &str, owner: &str) -> Result<Arc<Job>, Failure> {
        match lock(&self.held).by_id.get(id) {
            Some(job) if job.owner == owner => Ok(Arc::clone(job)),
            _ => Err(fail(
                "not_found",
                "no such job: it ended and was forgotten, or its executor ended",
            )),
        }
    }

    /// Ends every job, and lets no other start.
    pub(crate) fn close(&self) {
        let mut held = lock(&self.held);
        held.closed = true;
        for job in held.by_id.values() {
            job.cancel.cancel(Cause::Killed);
        }
    }

    #[cfg(test)]
    pub(crate) fn counts(&self) -> (usize, usize) {
        let held = lock(&self.held);
        (held.ended.len(), held.by_id.len())
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct JobStartRequest {
    #[serde(rename = "id")]
    _id: IgnoredAny,
    #[serde(rename = "op")]
    _op: IgnoredAny,
    argv: Option<Vec<String>>,
    cwd: Option<String>,
    env: Option<BTreeMap<String, String>>,
    timeout_ms: Option<i64>,
    owner: Option<String>,
}

#[derive(Serialize)]
pub(crate) struct JobStarted {
    job: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct JobWaitRequest {
    #[serde(rename = "id")]
    _id: IgnoredAny,
    #[serde(rename = "op")]
    _op: IgnoredAny,
    job: Option<String>,
    owner: Option<String>,
    stdout_from: Option<i64>,
    stderr_from: Option<i64>,
    timeout_ms: Option<i64>,
    max_output_bytes: Option<i64>,
}

#[derive(Serialize)]
pub(crate) struct WaitResult {
    state: &'static str,
    /// Only of a job that has ended.
    #[serde(flatten)]
    ended: Option<ExecResult>,
    stdout_next: u64,
    stderr_next: u64,
    /// Bytes that were dropped before they could be given.
    stdout_lost: u64,
    stderr_lost: u64,
    /// There is output that this answer did not give.
    more: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct JobKillRequest {
    #[serde(rename = "id")]
    _id: IgnoredAny,
    #[serde(rename = "op")]
    _op: IgnoredAny,
    job: Option<String>,
    owner: Option<String>,
}

#[derive(Serialize)]
pub(crate) struct KillResult {
    ended_it: bool,
    #[serde(flatten)]
    result: ExecResult,
}

/// One place among the requests that wait, if there is one left.
struct Waiting<'a>(&'a AtomicUsize);

impl<'a> Waiting<'a> {
    fn take(waiting: &'a AtomicUsize) -> Option<Waiting<'a>> {
        let free = waiting.fetch_add(1, Ordering::Relaxed) < MAX_WAITING;
        let place = Waiting(waiting);
        // Where there was none left, the drop takes the count back.
        free.then_some(place)
    }
}

impl Drop for Waiting<'_> {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::Relaxed);
    }
}

impl Server {
    pub(crate) fn job_start(
        self: &Arc<Self>,
        cancel: &Cancel,
        frame: &[u8],
    ) -> Result<JobStarted, Failure> {
        let request: JobStartRequest = decode(frame, "not a job_start request")?;
        let argv = request.argv.unwrap_or_default();
        let env = request.env.unwrap_or_default();
        check_command(&argv, &env)?;
        let owner = request.owner.unwrap_or_default();
        if owner.len() > MAX_ID {
            return Err(fail("bad_request", "owner is too long"));
        }
        let timeout = request.timeout_ms.unwrap_or(0);
        if !(0..=MAX_JOB_TIMEOUT_MS).contains(&timeout) {
            return Err(fail("bad_request", "timeout_ms is out of range"));
        }
        let timeout = if timeout == 0 {
            DEFAULT_JOB_TIMEOUT_MS
        } else {
            timeout
        };
        // An id that no other job has had, so that one from before a restart names nothing.
        let random = sys::random::<8>().map_err(|_| fail("internal", "no random bytes"))?;
        let id = format!("job-{}", sys::hex(&random));

        let deadline = Instant::now() + Duration::from_millis(timeout as u64);
        let prepared = self.prepare(&argv, request.cwd.as_deref().unwrap_or_default(), &env)?;
        let job = Arc::new(Job {
            owner,
            ..Job::default()
        });

        self.jobs.add(&id, Arc::clone(&job), || {
            let (server, job, id) = (Arc::clone(self), Arc::clone(&job), id.clone());
            let (started, start_result) = mpsc::sync_channel(1);
            let work = self.work.enter();
            // The job's own thread starts it, so that no command runs that nobody waits for.
            thread::Builder::new()
                .spawn(move || {
                    let _work = work;
                    let running = match start(prepared, JobSink(Arc::clone(&job))) {
                        Ok(running) => running,
                        Err(error) => {
                            let _ = started.send(Err(start_failed(&error)));
                            return;
                        }
                    };
                    let _ = started.send(Ok(()));
                    let (result, _) = running.wait(&job.cancel, deadline);
                    // Counted as ended before anyone is told that it has.
                    server.jobs.end(&id);
                    job.update(|state| {
                        state.result = Some(result.unwrap_or_else(|_| ExecResult::lost()));
                    });
                })
                .map_err(|error| start_failed(&error))?;
            start_result
                .recv()
                .unwrap_or_else(|_| Err(fail("internal", "the executor failed")))
        })?;

        // A start that was killed leaves nothing running, since nobody learns the job's id.
        if cancel.is_cancelled() {
            job.cancel.cancel(Cause::Killed);
            return Err(stopped());
        }
        Ok(JobStarted { job: id })
    }

    /// Gives a job's output from the offsets that are asked for, as it comes, until the job has
    /// ended, the wait is over or a stream has given as much as one answer holds. Ending the wait, by
    /// its time or by a kill of the request, leaves the job as it is.
    pub(crate) fn job_wait(
        &self,
        out: &FrameWriter,
        cancel: &Cancel,
        id: &str,
        frame: &[u8],
    ) -> Result<WaitResult, Failure> {
        let invalid = "not a job_wait request";
        let request: JobWaitRequest = decode(frame, invalid)?;
        let name = request.job.unwrap_or_default();
        if name.is_empty() {
            return Err(fail("bad_request", invalid));
        }
        let from = [request.stdout_from, request.stderr_from].map(|from| from.unwrap_or(0));
        let timeout = request.timeout_ms.unwrap_or(0);
        let limit = request.max_output_bytes.unwrap_or(0);
        if from.iter().any(|from| *from < 0)
            || !(0..=MAX_WAIT_MS).contains(&timeout)
            || !(0..=MAX_JOB_OUTPUT).contains(&limit)
        {
            return Err(fail("bad_request", "a number is out of range"));
        }
        let limit = if limit == 0 {
            DEFAULT_JOB_OUTPUT
        } else {
            limit
        } as usize;
        let job = self
            .jobs
            .find(&name, request.owner.as_deref().unwrap_or_default())?;
        let deadline = Instant::now() + Duration::from_millis(timeout as u64);

        let mut next = from.map(|from| from as u64);
        let mut lost = [0u64; 2];
        let mut left = [limit; 2];
        let mut seq = 0u64;
        let (_place, mut over) = if timeout > 0 {
            let place = Waiting::take(&self.jobs.waiting);
            // Too many wait already: this one is answered with what there is.
            let none_left = place.is_none();
            (place, none_left)
        } else {
            (None, true)
        };
        let _wake = cancel.on_cancel(Job::wake(&job));
        loop {
            let (version, ended, pieces, more) = {
                let state = lock(&job.state);
                let mut pieces = Vec::new();
                let mut more = false;
                for (at, (stream, ring)) in [
                    (Stream::Stdout, &state.stdout),
                    (Stream::Stderr, &state.stderr),
                ]
                .into_iter()
                .enumerate()
                {
                    let (data, start, gone) = ring.after(next[at], left[at]);
                    lost[at] += gone;
                    next[at] = start + data.len() as u64;
                    left[at] -= data.len();
                    more |= next[at] < ring.end();
                    if !data.is_empty() {
                        pieces.push((stream, start, data));
                    }
                }
                (state.version, state.result.clone(), pieces, more)
            };

            // Sent without the lock, so that a slow host does not hold the job up.
            for (stream, mut offset, data) in pieces {
                for chunk in data.chunks(CHUNK_SIZE) {
                    seq += 1;
                    let output = OutputFrame {
                        id,
                        stream: stream.name(),
                        seq,
                        data: chunk,
                        offset,
                    };
                    out.send(&output)
                        .map_err(|_| fail("internal", "the output could not be sent"))?;
                    offset += chunk.len() as u64;
                }
            }
            // A job that has ended says so at once, whether or not all of its output is given yet. A
            // stream that has given all that one answer holds ends the wait too.
            if ended.is_some() || left.contains(&0) || over || cancel.is_cancelled() {
                return Ok(WaitResult {
                    state: if ended.is_some() { "exited" } else { "running" },
                    ended,
                    stdout_next: next[0],
                    stderr_next: next[1],
                    stdout_lost: lost[0],
                    stderr_lost: lost[1],
                    more,
                });
            }

            let remaining = deadline.saturating_duration_since(Instant::now());
            let (state, _) = job
                .changed
                .wait_timeout_while(lock(&job.state), remaining, |state| {
                    state.version == version && !cancel.is_cancelled()
                })
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if state.version != version {
                // Let more of it gather.
                let gather = GATHER.min(deadline.saturating_duration_since(Instant::now()));
                drop(
                    job.changed
                        .wait_timeout_while(state, gather, |state| {
                            state.result.is_none() && !cancel.is_cancelled()
                        })
                        .unwrap_or_else(std::sync::PoisonError::into_inner),
                );
            }
            over = Instant::now() >= deadline;
        }
    }

    /// Ends a job and everything that it started, and waits to see it end.
    pub(crate) fn job_kill(&self, cancel: &Cancel, frame: &[u8]) -> Result<KillResult, Failure> {
        let invalid = "not a job_kill request";
        let request: JobKillRequest = decode(frame, invalid)?;
        let name = request.job.unwrap_or_default();
        if name.is_empty() {
            return Err(fail("bad_request", invalid));
        }
        let job = self
            .jobs
            .find(&name, request.owner.as_deref().unwrap_or_default())?;
        let running = !job.is_ended();
        job.cancel.cancel(Cause::Killed);
        let _wake = cancel.on_cancel(Job::wake(&job));
        let (state, _) = job
            .changed
            .wait_timeout_while(lock(&job.state), KILL_WITHIN, |state| {
                state.result.is_none() && !cancel.is_cancelled()
            })
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        match &state.result {
            // Whether this request is what ended it.
            Some(result) => Ok(KillResult {
                ended_it: running && result.killed,
                result: result.clone(),
            }),
            None if cancel.is_cancelled() => Err(stopped()),
            None => Err(fail("internal", "the job has not ended yet")),
        }
    }
}
