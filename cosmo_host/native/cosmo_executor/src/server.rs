// Origin: wanda

//! Answers one host for one work tree.

use std::collections::HashMap;
use std::fmt;
use std::fs::File;
use std::io::{self, Read, Write};
use std::os::fd::{AsFd, OwnedFd};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, Receiver, SyncSender, TrySendError};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::Duration;

use serde::de::IgnoredAny;
use serde::{Deserialize, Serialize};

use crate::cancel::{lock, Cancel, Cause};
use crate::frame::{envelope, read_frame, Envelope, FrameError, FrameWriter, MAX_REQUEST_FRAME};
use crate::fs::{decode, fail, Failure};
use crate::jobs::Jobs;
use crate::{sys, VERSION};

pub(crate) const MAX_ID: usize = 128;
/// How many requests run at once, and how many are held at all. The rest of those wait their turn,
/// such as the many reads that one reply of a model can ask for.
pub(crate) const MAX_RUNNING: usize = 32;
pub(crate) const MAX_HELD: usize = 256;
/// Every held request keeps its frame, so their bytes are bounded too. One frame always fits.
const MAX_HELD_BYTES: usize = 64 << 20;
/// How long a shutdown waits for the requests in hand once their commands are killed.
const DRAIN_WITHIN: Duration = Duration::from_secs(10);

/// Why a server stopped before its host closed.
#[derive(Debug)]
pub enum ServeError {
    /// It was told to stop.
    Stopped,
    /// A frame could not be written.
    HostGone,
    FrameTooLarge,
    /// The input ended inside a frame.
    CutShort,
    Io(io::Error),
    /// The host broke the protocol.
    Protocol(String),
}

impl fmt::Display for ServeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ServeError::Stopped => f.write_str("stopped"),
            ServeError::HostGone => f.write_str("the host is gone"),
            ServeError::FrameTooLarge => f.write_str("a frame is longer than the protocol allows"),
            ServeError::CutShort => f.write_str("the input ended inside a frame"),
            ServeError::Io(error) => error.fmt(f),
            ServeError::Protocol(message) => f.write_str(message),
        }
    }
}

impl std::error::Error for ServeError {}

enum Event {
    Frame(Vec<u8>),
    /// The input ended, cleanly or not.
    End(Option<ServeError>),
    /// Look at why to stop.
    Wake,
}

struct Stop {
    cause: Mutex<Option<ServeError>>,
    events: SyncSender<Event>,
}

/// Ends a server from another thread.
#[derive(Clone)]
pub struct Stopper(Arc<Stop>);

impl Stopper {
    pub fn stop(&self) {
        self.stop_because(ServeError::Stopped);
    }

    fn stop_because(&self, cause: ServeError) {
        lock(&self.0.cause).get_or_insert(cause);
        // A full channel needs no wake: whoever takes what is in it looks at the cause.
        let _ = self.0.events.try_send(Event::Wake);
    }

    fn is_stopping(&self) -> bool {
        lock(&self.0.cause).is_some()
    }
}

/// Counts the threads that a shutdown waits for.
#[derive(Default)]
pub(crate) struct Work(Arc<(Mutex<usize>, Condvar)>);

pub(crate) struct Working(Arc<(Mutex<usize>, Condvar)>);

impl Work {
    pub(crate) fn enter(&self) -> Working {
        *lock(&self.0 .0) += 1;
        Working(Arc::clone(&self.0))
    }

    fn wait(&self, patience: Duration) -> bool {
        let (count, done) = &*self.0;
        let (count, _) = done
            .wait_timeout_while(lock(count), patience, |count| *count > 0)
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *count == 0
    }
}

impl Drop for Working {
    fn drop(&mut self) {
        let (count, done) = &*self.0;
        let mut count = lock(count);
        *count -= 1;
        if *count == 0 {
            done.notify_all();
        }
    }
}

/// The places of the requests that run.
struct Slots {
    free: Arc<(Mutex<usize>, Condvar)>,
}

struct Slot<'a>(&'a Slots);

impl Slots {
    /// A place, or `None` when cancelled first.
    fn take(&self, cancel: &Cancel) -> Option<Slot<'_>> {
        let shared = Arc::clone(&self.free);
        let _wake = cancel.on_cancel(move || {
            let _free = lock(&shared.0);
            shared.1.notify_all();
        });
        let (free, given) = &*self.free;
        let mut free = given
            .wait_while(lock(free), |free| *free == 0 && !cancel.is_cancelled())
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if cancel.is_cancelled() {
            // The wake that this one got may have been for a place: it passes on.
            given.notify_one();
            return None;
        }
        *free -= 1;
        Some(Slot(self))
    }
}

impl Drop for Slot<'_> {
    fn drop(&mut self) {
        *lock(&self.0.free.0) += 1;
        self.0.free.1.notify_one();
    }
}

#[derive(Default)]
struct Requests {
    by_id: HashMap<String, Arc<Cancel>>,
    bytes: usize,
}

/// Answers one host for one work tree.
pub struct Server {
    pub(crate) root: OwnedFd,
    pub(crate) dir: PathBuf,
    token: String,
    held: Mutex<Requests>,
    slots: Slots,
    pub(crate) work: Work,
    /// The jobs, which outlive the requests that start them and end with the server.
    pub(crate) jobs: Jobs,
    pub(crate) writes: Mutex<()>,
    events: Mutex<Option<Receiver<Event>>>,
    stopper: Stopper,
    /// How long a shutdown waits; this and the two below are fields so that tests can change them.
    pub(crate) patience: Duration,
    pub(crate) max_search_entries: usize,
    pub(crate) sync_dir: fn(&File) -> io::Result<()>,
}

/// Fails where /proc is not there. A directory is listed through it, and what a command started is
/// found in it.
pub(crate) fn check_proc(proc: &Path) -> io::Result<()> {
    for name in ["self/fd", "self/stat"] {
        std::fs::metadata(proc.join(name)).map_err(|error| {
            io::Error::new(error.kind(), format!("the executor needs /proc: {error}"))
        })?;
    }
    Ok(())
}

#[derive(Serialize)]
struct Final<'a, T: Serialize> {
    id: &'a str,
    #[serde(rename = "type")]
    kind: &'static str,
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    result: Option<T>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<Failure>,
}

#[derive(Serialize)]
struct Greeting {
    #[serde(rename = "type")]
    kind: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    v: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    reason: Option<&'static str>,
}

/// The result of any op, serialized as itself.
#[derive(Serialize)]
#[serde(untagged)]
enum Answer {
    Exec(crate::exec::ExecResult),
    Kill { killed: bool },
    Read(crate::fs::ReadResult),
    Write(crate::fs::WriteResult),
    Stat(crate::fs::Entry),
    List(crate::fs::ListResult),
    Search(crate::search::SearchResult),
    JobStart(crate::jobs::JobStarted),
    JobWait(crate::jobs::WaitResult),
    JobKill(crate::jobs::KillResult),
}

/// Writes a request's final frame. It calls `first` just before the write.
fn answer(out: &FrameWriter, id: &str, done: Result<Answer, Failure>, first: impl FnOnce()) {
    let (result, error) = match done {
        Ok(result) => (Some(result), None),
        Err(failure) => (None, Some(failure)),
    };
    let message = Final {
        id,
        kind: "final",
        ok: error.is_none(),
        result,
        error,
    };
    if let Err(error) = out.send_after(&message, first) {
        eprintln!("cosmo-executor: request {id:?}: the answer was not sent: {error}");
    }
}

/// Compares in a time that does not tell how much of the token was right.
fn same(given: &[u8], token: &[u8]) -> bool {
    given.len() == token.len()
        && std::hint::black_box(
            given
                .iter()
                .zip(token)
                .fold(0, |differs, (a, b)| differs | (a ^ b)),
        ) == 0
}

/// A reply that is written by the thread for those, so that reading frames is not held up.
type Reply = (String, Result<Answer, Failure>);

impl Server {
    /// Opens the work tree at `dir`. The token is what the host's first frame must carry.
    pub fn new(dir: impl AsRef<Path>, token: impl Into<String>) -> io::Result<Server> {
        let token = token.into();
        if token.is_empty() {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "no token"));
        }
        check_proc(Path::new("/proc"))?;
        let dir = std::path::absolute(dir.as_ref())?;
        let root = OwnedFd::from(File::open(&dir)?);
        // Fails here, not at the first request, where the kernel cannot confine a path.
        sys::open_beneath(root.as_fd(), b".", libc::O_PATH | libc::O_DIRECTORY)?;
        let (events, received) = mpsc::sync_channel(1);
        let server = Server {
            root,
            dir,
            token,
            held: Mutex::default(),
            slots: Slots {
                free: Arc::new((Mutex::new(MAX_RUNNING), Condvar::new())),
            },
            work: Work::default(),
            jobs: Jobs::default(),
            writes: Mutex::default(),
            events: Mutex::new(Some(received)),
            stopper: Stopper(Arc::new(Stop {
                cause: Mutex::default(),
                events,
            })),
            patience: DRAIN_WITHIN,
            max_search_entries: crate::search::MAX_SEARCH_ENTRIES,
            sync_dir: File::sync_all,
        };
        // A staging file that a killed executor left would otherwise show as one of the tree's own.
        server.sweep();
        Ok(server)
    }

    pub fn stopper(&self) -> Stopper {
        self.stopper.clone()
    }

    /// Reads requests from `input` and writes what answers them to `output`, until the input ends or
    /// the server is stopped. Every request is answered by exactly one final frame. When it returns,
    /// the commands it started have been killed.
    ///
    /// It returns `Ok` when the host closed its end. Where it returns before the input has ended,
    /// its reader stays blocked until the input is closed or gives one more frame, which is dropped.
    pub fn serve(
        self,
        mut input: impl Read + Send + 'static,
        output: impl Write + Send + 'static,
    ) -> Result<(), ServeError> {
        let events = lock(&self.events).take().expect("a server is served once");
        let stopper = self.stopper.clone();
        let out = Arc::new(FrameWriter::new(Box::new(output), {
            let stopper = stopper.clone();
            move || stopper.stop_because(ServeError::HostGone)
        }));
        let sender = stopper.0.events.clone();
        thread::Builder::new()
            .spawn(move || loop {
                let event = match read_frame(&mut input, MAX_REQUEST_FRAME) {
                    Ok(Some(frame)) => Event::Frame(frame),
                    Ok(None) => Event::End(None),
                    Err(FrameError::TooLarge) => Event::End(Some(ServeError::FrameTooLarge)),
                    Err(FrameError::CutShort) => Event::End(Some(ServeError::CutShort)),
                    Err(FrameError::Io(error)) => Event::End(Some(ServeError::Io(error))),
                };
                let ended = matches!(event, Event::End(_));
                if sender.send(event).is_err() || ended {
                    return;
                }
            })
            .map_err(ServeError::Io)?;

        let server = Arc::new(self);
        let (replies, to_write) = mpsc::sync_channel::<Reply>(MAX_HELD);
        {
            let (out, work) = (Arc::clone(&out), server.work.enter());
            thread::Builder::new()
                .spawn(move || {
                    let _work = work;
                    for (id, done) in to_write {
                        answer(&out, &id, done, || ());
                    }
                })
                .map_err(ServeError::Io)?;
        }

        let done = server.listen(&events, &out, &replies);
        drop(replies);
        // The reader must not stay blocked on a full channel that nobody takes from.
        drop(events);
        server.drain();
        done
    }

    fn listen(
        self: &Arc<Self>,
        events: &Receiver<Event>,
        out: &Arc<FrameWriter>,
        replies: &SyncSender<Reply>,
    ) -> Result<(), ServeError> {
        let mut greeted = false;
        loop {
            let event = events.recv().map_err(|_| ServeError::Stopped)?;
            if let Some(cause) = lock(&self.stopper.0.cause).take() {
                return Err(cause);
            }
            match event {
                Event::Wake => {}
                Event::End(None) => return Ok(()),
                Event::End(Some(error)) => return Err(error),
                Event::Frame(frame) if !greeted => {
                    self.greet(out, &frame)?;
                    greeted = true;
                }
                Event::Frame(frame) => self.accept(out, replies, frame)?,
            }
        }
    }

    fn drain(&self) {
        for cancel in lock(&self.held).by_id.values() {
            cancel.cancel(Cause::Killed);
        }
        self.jobs.close();
        if !self.work.wait(self.patience) {
            eprintln!("cosmo-executor: requests were still running at shutdown");
        }
    }

    fn greet(&self, out: &FrameWriter, frame: &[u8]) -> Result<(), ServeError> {
        // A field that is not known is let be, so that a later host can say more about itself.
        #[derive(Deserialize)]
        struct Hello {
            #[serde(rename = "type")]
            kind: String,
            v: Option<i64>,
            token: Option<String>,
        }
        let hello = serde_json::from_slice::<Hello>(frame)
            .ok()
            .filter(|hello| hello.kind == "hello")
            .ok_or_else(|| ServeError::Protocol("the first frame is not a hello".into()))?;
        let reason = if hello.v != Some(VERSION) {
            "version"
        } else if !same(
            hello.token.unwrap_or_default().as_bytes(),
            self.token.as_bytes(),
        ) {
            "token"
        } else {
            return out
                .send(&Greeting {
                    kind: "hello",
                    v: Some(VERSION),
                    reason: None,
                })
                .map_err(|_| ServeError::HostGone);
        };
        let _ = out.send(&Greeting {
            kind: "error",
            v: None,
            reason: Some(reason),
        });
        Err(ServeError::Protocol(format!("refused the host: {reason}")))
    }

    /// Takes one request. A frame that names no request cannot be answered, and an id that is in use
    /// would be answered twice, so both end the connection. It never writes to the host itself: a
    /// host that does not read must not keep a kill or a shutdown from being seen.
    fn accept(
        self: &Arc<Self>,
        out: &Arc<FrameWriter>,
        replies: &SyncSender<Reply>,
        frame: Vec<u8>,
    ) -> Result<(), ServeError> {
        let Some(Envelope { id, op, exact }) =
            envelope(&frame).filter(|head| !head.id.is_empty() && head.id.len() <= MAX_ID)
        else {
            return Err(ServeError::Protocol("a frame without a request id".into()));
        };

        let size = frame.len();
        let cancel = Cancel::new();
        {
            let mut held = lock(&self.held);
            if held.by_id.contains_key(&id) {
                return Err(ServeError::Protocol(format!("the id {id:?} is in use")));
            }
            let full = held.by_id.len() >= MAX_HELD || held.bytes + size > MAX_HELD_BYTES;
            let refused = if !exact {
                Some(Err(fail(
                    "bad_request",
                    "a field name is not one of the protocol's",
                )))
            } else if op == "kill" {
                // A kill is answered at once, so that a full executor can still be told to stop
                // something.
                None
            } else if full {
                Some(Err(fail("busy", "too many requests at once")))
            } else {
                // Before the next frame is read, so that a kill that follows finds the request.
                held.by_id.insert(id.clone(), Arc::clone(&cancel));
                held.bytes += size;
                drop(held);
                return self.run(out, id, op, cancel, frame);
            };
            drop(held);
            let done = refused.unwrap_or_else(|| self.kill(&frame));
            let mut reply = (id, done);
            // Only when the host has left as many replies unread as requests are held does this
            // wait, until the server is stopped.
            while let Err(TrySendError::Full(back)) = replies.try_send(reply) {
                if self.stopper.is_stopping() {
                    break;
                }
                reply = back;
                thread::sleep(Duration::from_millis(1));
            }
        }
        Ok(())
    }

    fn run(
        self: &Arc<Self>,
        out: &Arc<FrameWriter>,
        id: String,
        op: String,
        cancel: Arc<Cancel>,
        frame: Vec<u8>,
    ) -> Result<(), ServeError> {
        let (server, out, work) = (Arc::clone(self), Arc::clone(out), self.work.enter());
        thread::Builder::new()
            .spawn(move || {
                let _work = work;
                let done = catch_unwind(AssertUnwindSafe(|| {
                    server.in_turn(&out, &cancel, &id, &op, &frame)
                }))
                .unwrap_or_else(|_| Err(fail("internal", "the executor failed")));
                let size = frame.len();
                drop(frame);
                // The id is held until its answer is the next to be written, and let go before the
                // host can see that answer, so that it is free before the next frame that names it
                // is looked at.
                answer(&out, &id, done, || {
                    let mut held = lock(&server.held);
                    held.by_id.remove(&id);
                    held.bytes -= size;
                });
            })
            .map(drop)
            .map_err(ServeError::Io)
    }

    /// Waits for one of the places of the requests that run, and then does the request.
    fn in_turn(
        self: &Arc<Self>,
        out: &Arc<FrameWriter>,
        cancel: &Cancel,
        id: &str,
        op: &str,
        frame: &[u8],
    ) -> Result<Answer, Failure> {
        // A wait for a job does nothing but wait, so it takes no place from the requests that work:
        // it has places of its own. Ending a job takes none either, so that a full executor can do
        // it.
        let _slot = if op == "job_wait" || op == "job_kill" {
            None
        } else {
            self.slots.take(cancel)
        };
        if cancel.is_cancelled() {
            return Err(fail("killed", "the request was killed before it ran"));
        }
        Ok(match op {
            "exec" => Answer::Exec(self.exec(out, cancel, id, frame)?),
            "read" => Answer::Read(self.read(cancel, frame)?),
            "write" => Answer::Write(self.write(cancel, frame)?),
            "stat" => Answer::Stat(self.stat(cancel, frame)?),
            "list" => Answer::List(self.list(cancel, frame)?),
            "search" => Answer::Search(self.search(cancel, frame)?),
            "job_start" => Answer::JobStart(self.job_start(cancel, frame)?),
            "job_wait" => Answer::JobWait(self.job_wait(out, cancel, id, frame)?),
            "job_kill" => Answer::JobKill(self.job_kill(cancel, frame)?),
            _ => return Err(fail("bad_request", "no such op")),
        })
    }

    fn kill(&self, frame: &[u8]) -> Result<Answer, Failure> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct KillRequest {
            #[serde(rename = "id")]
            _id: IgnoredAny,
            #[serde(rename = "op")]
            _op: IgnoredAny,
            target: Option<String>,
        }
        let invalid = "kill needs a target";
        let target = decode::<KillRequest>(frame, invalid)?
            .target
            .filter(|target| !target.is_empty())
            .ok_or_else(|| fail("bad_request", invalid))?;
        let found = lock(&self.held).by_id.get(&target).cloned();
        if let Some(cancel) = &found {
            cancel.cancel(Cause::Killed);
        }
        Ok(Answer::Kill {
            killed: found.is_some(),
        })
    }
}
