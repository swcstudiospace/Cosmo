// Origin: wanda

//! Commands: each in a session of its own, with nothing that it started left behind.

use std::collections::BTreeMap;
use std::fs::File;
use std::io::{self, Read};
use std::os::fd::{AsFd, AsRawFd, OwnedFd, RawFd};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::process::{Child, Command, Stdio};
use std::sync::Arc;
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use serde::de::IgnoredAny;
use serde::{Deserialize, Serialize};

use crate::cancel::{Cancel, Cause};
use crate::frame::{base64_data, FrameWriter};
use crate::fs::{classify, clean_path, decode, fail, reason, Failure};
use crate::server::Server;
use crate::sys;

/// Where commands are found.
pub const DEFAULT_PATH: &str = "/usr/local/bin:/usr/bin:/bin";

const MAX_ARGS: usize = 256;
const MAX_ARGV_BYTES: usize = 128 << 10;
const MAX_ENV: usize = 64;
const MAX_ENV_BYTES: usize = 64 << 10;
const DEFAULT_TIMEOUT_MS: i64 = 2 * 60 * 1000;
const MAX_TIMEOUT_MS: i64 = 60 * 60 * 1000;
const DEFAULT_MAX_OUTPUT: i64 = 1 << 20;
const MAX_OUTPUT: i64 = 4 << 20;
pub(crate) const CHUNK_SIZE: usize = 32 << 10;
/// How long the output of a command that has exited is waited for, when something that it started
/// still holds the pipe.
pub(crate) const OUTPUT_GRACE: Duration = Duration::from_secs(2);
/// How often the processes of a session are looked for again while they are killed.
const KILL_ROUNDS: usize = 16;
/// How long a killed command is waited for before it is killed again, and then given up.
const KILL_GRACE: Duration = Duration::from_secs(5);

#[derive(Serialize, Clone, Debug)]
pub(crate) struct ExecResult {
    /// -1 after a signal.
    pub(crate) exit_code: i32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) signal: Option<String>,
    pub(crate) timed_out: bool,
    pub(crate) killed: bool,
    pub(crate) stdout_truncated: bool,
    pub(crate) stderr_truncated: bool,
}

impl ExecResult {
    /// The result of a command whose end is not known.
    pub(crate) fn lost() -> ExecResult {
        ExecResult {
            exit_code: -1,
            signal: None,
            timed_out: false,
            killed: false,
            stdout_truncated: false,
            stderr_truncated: false,
        }
    }

    /// Marks a command that ran out of time or was killed. One that exited by itself was neither: a
    /// kill leaves no exit code.
    fn cut(mut self, cancel: &Cancel) -> ExecResult {
        if self.exit_code < 0 {
            if let Some(cause) = cancel.cause() {
                self.timed_out = cause == Cause::TimedOut;
                self.killed = !self.timed_out;
            }
        }
        self
    }
}

#[derive(Clone, Copy)]
pub(crate) enum Stream {
    Stdout,
    Stderr,
}

impl Stream {
    pub(crate) fn name(self) -> &'static str {
        match self {
            Stream::Stdout => "stdout",
            Stream::Stderr => "stderr",
        }
    }
}

/// Where a command's output goes.
pub(crate) trait Sink: Send + 'static {
    /// False stops the copy: nothing more of the output can go anywhere.
    fn write(&mut self, stream: Stream, data: &[u8]) -> bool;
}

#[derive(Serialize)]
pub(crate) struct OutputFrame<'a> {
    pub(crate) id: &'a str,
    #[serde(rename = "type")]
    pub(crate) stream: &'static str,
    pub(crate) seq: u64,
    #[serde(rename = "data_b64", serialize_with = "base64_data")]
    pub(crate) data: &'a [u8],
    /// Where the data starts in its stream. Only the output of a job has it.
    #[serde(skip_serializing_if = "is_zero")]
    pub(crate) offset: u64,
}

fn is_zero(offset: &u64) -> bool {
    *offset == 0
}

/// Streams the output of one `exec` to the host, the frames of both streams numbered in the order
/// they are written. What is past a stream's limit is read and dropped, so that the command is not
/// held up.
pub(crate) struct Frames {
    out: Arc<FrameWriter>,
    id: String,
    seq: u64,
    remaining: [usize; 2],
    truncated: [bool; 2],
}

impl Frames {
    pub(crate) fn new(out: Arc<FrameWriter>, id: String, limit: usize) -> Frames {
        Frames {
            out,
            id,
            seq: 0,
            remaining: [limit; 2],
            truncated: [false; 2],
        }
    }
}

impl Sink for Frames {
    fn write(&mut self, stream: Stream, data: &[u8]) -> bool {
        let at = stream as usize;
        let kept = data.len().min(self.remaining[at]);
        self.truncated[at] |= kept < data.len();
        self.remaining[at] -= kept;
        for chunk in data[..kept].chunks(CHUNK_SIZE) {
            self.seq += 1;
            let frame = OutputFrame {
                id: &self.id,
                stream: stream.name(),
                seq: self.seq,
                data: chunk,
                offset: 0,
            };
            if self.out.send(&frame).is_err() {
                return false;
            }
        }
        true
    }
}

pub(crate) fn check_command(
    argv: &[String],
    env: &BTreeMap<String, String>,
) -> Result<(), Failure> {
    let bad = |message: &str| Err(fail("bad_request", message));
    if argv.iter().any(|argument| argument.contains('\0')) {
        return bad("an argument holds a null byte");
    }
    let size: usize = argv.iter().map(|argument| argument.len() + 1).sum();
    if argv.first().is_none_or(String::is_empty) || argv.len() > MAX_ARGS || size > MAX_ARGV_BYTES {
        return bad("argv is empty or too long");
    }
    let mut size = 0;
    for (name, value) in env {
        let letters = name.as_bytes();
        let named = letters
            .first()
            .is_some_and(|b| b.is_ascii_alphabetic() || *b == b'_')
            && letters
                .iter()
                .all(|b| b.is_ascii_alphanumeric() || *b == b'_');
        if !named || value.contains('\0') {
            return bad("env holds a name or a value that cannot be set");
        }
        size += name.len() + value.len() + 2;
    }
    if env.len() > MAX_ENV || size > MAX_ENV_BYTES {
        return bad("env is too large");
    }
    Ok(())
}

/// A command that is ready to be started.
pub(crate) struct Prepared {
    command: Command,
    /// An environment entry that the processes of this command inherit.
    mark: String,
    /// The directory that was checked, whatever its name leads to by now.
    _cwd: Arc<OwnedFd>,
}

/// The program that `argv[0]` names: a name without a slash is looked up in the fixed `PATH`.
fn find_program(name: &str) -> Option<std::path::PathBuf> {
    use std::os::unix::fs::PermissionsExt;
    if name.contains('/') {
        return Some(name.into());
    }
    DEFAULT_PATH.split(':').find_map(|directory| {
        let path = std::path::Path::new(directory).join(name);
        let found = path.metadata().ok()?;
        (found.is_file() && found.permissions().mode() & 0o111 != 0).then_some(path)
    })
}

/// Answers for a command that did not start. The whole error is only for the log.
pub(crate) fn start_failed(error: &io::Error) -> Failure {
    eprintln!("cosmo-executor: a command could not be started: {error}");
    fail(
        "exec_failed",
        format!("the command could not be started: {}", reason(error)),
    )
}

impl Server {
    /// Sets a command up to run in a session of its own, in a directory of the tree, with an
    /// environment built for it.
    pub(crate) fn prepare(
        &self,
        argv: &[String],
        cwd: &str,
        env: &BTreeMap<String, String>,
    ) -> Result<Prepared, Failure> {
        let path = clean_path(if cwd.is_empty() { "." } else { cwd })?;
        let flags = libc::O_PATH | libc::O_DIRECTORY;
        let directory = Arc::new(
            sys::open_beneath(self.root.as_fd(), path.as_bytes(), flags).map_err(classify)?,
        );
        let random = sys::random::<16>().map_err(|_| fail("internal", "no random bytes"))?;
        let mark = sys::hex(&random);
        let Some(program) = find_program(&argv[0]) else {
            eprintln!("cosmo-executor: a command could not be started: no such program");
            return Err(fail(
                "exec_failed",
                "the command could not be started: no such program",
            ));
        };

        let mut command = Command::new(program);
        // Nothing of the executor's own environment is passed on.
        command
            .arg0(&argv[0])
            .args(&argv[1..])
            .env_clear()
            .env("PATH", DEFAULT_PATH)
            .env(
                "HOME",
                std::ffi::OsStr::from_bytes(self.dir.as_os_str().as_bytes()),
            )
            .env("LANG", "C.UTF-8")
            .env("TMPDIR", "/tmp")
            .envs(env)
            .env("COSMO_REQUEST", &mark)
            .stdin(Stdio::null());
        let fd = Arc::clone(&directory);
        // SAFETY: setsid and fchdir are safe to call between fork and exec, and the closure
        // allocates nothing.
        unsafe {
            command.pre_exec(move || {
                if libc::setsid() < 0 || libc::fchdir(fd.as_raw_fd()) < 0 {
                    return Err(io::Error::last_os_error());
                }
                Ok(())
            });
        }
        Ok(Prepared {
            command,
            mark: format!("COSMO_REQUEST={mark}"),
            _cwd: directory,
        })
    }
}

/// The processes that have not ended and are in the leader's session or carry the mark.
fn processes_of(leader: u32, mark: &str) -> Vec<libc::pid_t> {
    let Ok(processes) = std::fs::read_dir("/proc") else {
        return Vec::new();
    };
    let own = std::process::id() as libc::pid_t;
    let session = leader.to_string();
    let mut found = Vec::new();
    let mut stat = Vec::new();
    let mut environment = Vec::new();
    for process in processes.flatten() {
        let Some(pid) = process
            .file_name()
            .to_str()
            .and_then(|name| name.parse::<libc::pid_t>().ok())
        else {
            continue;
        };
        if pid == own {
            continue;
        }
        let directory = process.path();
        let slurp = |name: &str, into: &mut Vec<u8>| {
            into.clear();
            File::open(directory.join(name))
                .and_then(|mut file| file.read_to_end(into))
                .is_ok()
        };
        if !slurp("stat", &mut stat) {
            continue;
        }
        // After the name, which can hold anything: state, parent, group, session.
        let after = stat.iter().rposition(|b| *b == b')').map_or(0, |at| at + 1);
        let mut fields = stat[after..]
            .split(u8::is_ascii_whitespace)
            .filter(|field| !field.is_empty());
        let state = fields.next();
        let Some(its_session) = fields.nth(2) else {
            continue;
        };
        if matches!(state, Some(b"Z" | b"X")) {
            continue;
        }
        // Another user's environment cannot be read, and none of this command's is another user's.
        if its_session == session.as_bytes()
            || (slurp("environ", &mut environment)
                && environment
                    .split(|b| *b == 0)
                    .any(|entry| entry == mark.as_bytes()))
        {
            found.push(pid);
        }
    }
    found
}

/// Ends every process of a command whose leader has not been reaped: the leader's group at once,
/// and then what moved to another group or session. It looks again until it finds none, for those
/// that were being made meanwhile.
fn kill_all(leader: u32, mark: &str) {
    let _ = sys::kill(-(leader as libc::pid_t), libc::SIGKILL);
    for _ in 0..KILL_ROUNDS {
        let members = processes_of(leader, mark);
        if members.is_empty() {
            return;
        }
        for member in members {
            let _ = sys::kill(member, libc::SIGKILL);
        }
        thread::sleep(Duration::from_millis(1));
    }
}

/// Waits for a killed command to end: a SIGKILL does not end a process at once, and not at all
/// while it is held in the kernel. After `patience` it is killed again, and after as long again it
/// is given up. False means that it was.
pub(crate) fn await_exit(exited: RawFd, mut kill: impl FnMut(), patience: Duration) -> bool {
    let ended = || {
        let deadline = Instant::now() + patience;
        matches!(
            sys::poll(&mut [sys::pollfd(exited)], Some(deadline)),
            Ok(true)
        )
    };
    ended() || {
        kill();
        ended()
    }
}

/// Reaps a command that did not end when killed, whenever it does, without holding anyone up.
fn abandon(mut child: Child) {
    let reaper = thread::Builder::new().spawn(move || child.wait());
    if let Err(error) = reaper {
        eprintln!("cosmo-executor: a process will not be reaped: {error}");
    }
}

/// Reads both pipes of a command until they end, or until `stop` is signalled.
fn copy(
    mut pipes: [Option<io::PipeReader>; 2],
    stop: &OwnedFd,
    sink: &mut impl Sink,
) -> io::Result<()> {
    let mut buffer = vec![0u8; CHUNK_SIZE];
    while pipes.iter().any(Option::is_some) {
        let mut fds = [
            sys::pollfd(stop.as_raw_fd()),
            // A negative descriptor is left alone.
            sys::pollfd(pipes[0].as_ref().map_or(-1, AsRawFd::as_raw_fd)),
            sys::pollfd(pipes[1].as_ref().map_or(-1, AsRawFd::as_raw_fd)),
        ];
        sys::poll(&mut fds, None)?;
        if fds[0].revents != 0 {
            // What the pipes hold by now was written before the stop, and is still passed on: the
            // stop only ends the wait for more. A copier that was held up loses nothing.
            for (pipe, stream) in pipes.iter_mut().zip([Stream::Stdout, Stream::Stderr]) {
                let Some(pipe) = pipe else {
                    continue;
                };
                let mut left = sys::buffered(pipe.as_raw_fd())?;
                while left > 0 {
                    let most = left.min(buffer.len());
                    let n = pipe.read(&mut buffer[..most])?;
                    if n == 0 || !sink.write(stream, &buffer[..n]) {
                        break;
                    }
                    left -= n;
                }
            }
            break;
        }
        for (at, stream) in [Stream::Stdout, Stream::Stderr].into_iter().enumerate() {
            if fds[at + 1].revents == 0 {
                continue;
            }
            let Some(pipe) = &mut pipes[at] else {
                continue;
            };
            match pipe.read(&mut buffer) {
                Ok(n) if n > 0 && sink.write(stream, &buffer[..n]) => {}
                Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
                _ => pipes[at] = None,
            }
        }
    }
    Ok(())
}

/// A started command. Only the thread that holds it signals the command's processes by number, and
/// it reaps the leader after that: the number of a reaped leader may be another process's.
pub(crate) struct Running<S> {
    child: Child,
    exited: OwnedFd,
    mark: String,
    copier: JoinHandle<S>,
    stop: Arc<OwnedFd>,
    copied: Arc<OwnedFd>,
}

/// Starts a command whose output goes to `sink`.
pub(crate) fn start<S: Sink>(prepared: Prepared, mut sink: S) -> io::Result<Running<S>> {
    let Prepared {
        mut command,
        mark,
        _cwd,
    } = prepared;
    let (stdout, to_stdout) = io::pipe()?;
    let (stderr, to_stderr) = io::pipe()?;
    let stop = Arc::new(sys::event()?);
    let copied = Arc::new(sys::event()?);
    command.stdout(to_stdout).stderr(to_stderr);
    // Before the command, so that nothing is started whose output nobody reads.
    let copier = {
        let (stop, copied) = (Arc::clone(&stop), Arc::clone(&copied));
        thread::Builder::new().spawn(move || {
            if let Err(error) = copy([Some(stdout), Some(stderr)], &stop, &mut sink) {
                eprintln!("cosmo-executor: a command's output was lost: {error}");
            }
            sys::signal_event(copied.as_raw_fd());
            sink
        })?
    };
    let spawned = command.spawn();
    // The command holds the writing ends of the pipes: they end only once it is gone.
    drop(command);
    let spawned = spawned.and_then(|child| match sys::pidfd(child.id()) {
        Ok(exited) => Ok((child, exited)),
        Err(error) => {
            kill_all(child.id(), &mark);
            abandon(child);
            Err(error)
        }
    });
    match spawned {
        Ok((child, exited)) => Ok(Running {
            child,
            exited,
            mark,
            copier,
            stop,
            copied,
        }),
        Err(error) => {
            sys::signal_event(stop.as_raw_fd());
            let _ = copier.join();
            Err(error)
        }
    }
}

impl<S: Sink> Running<S> {
    /// Waits for the command, ends what it left running and says how it ended. It is killed when
    /// `cancel` is, or `deadline` passes.
    pub(crate) fn wait(
        self,
        cancel: &Cancel,
        deadline: Instant,
    ) -> (Result<ExecResult, Failure>, Option<S>) {
        let Running {
            mut child,
            exited,
            mark,
            copier,
            stop,
            copied,
        } = self;
        let leader = child.id();
        let exited = exited.as_raw_fd();
        let mut fds = vec![sys::pollfd(exited)];
        match cancel.event() {
            Ok(event) => fds.push(sys::pollfd(event)),
            Err(error) => eprintln!("cosmo-executor: a command cannot be killed early: {error}"),
        }
        match sys::poll(&mut fds, Some(deadline)) {
            Ok(true) if fds[0].revents != 0 => {}
            Ok(true) => kill_all(leader, &mark),
            Ok(false) => {
                cancel.cancel(Cause::TimedOut);
                kill_all(leader, &mark);
            }
            Err(error) => {
                eprintln!("cosmo-executor: a command could not be watched: {error}");
                kill_all(leader, &mark);
            }
        }
        let ended = await_exit(exited, || kill_all(leader, &mark), KILL_GRACE);

        // Whatever it left is looked for every time, one that is given up included: nothing short of
        // /proc says that a process has not left both the group and the session. The leader is not
        // reaped yet, so its number is still its own.
        kill_all(leader, &mark);
        let status = if ended {
            child.wait()
        } else {
            abandon(child);
            Err(io::Error::new(
                io::ErrorKind::TimedOut,
                "it did not end when killed",
            ))
        };

        let grace = Instant::now() + OUTPUT_GRACE;
        if !ended
            || !matches!(
                sys::poll(&mut [sys::pollfd(copied.as_raw_fd())], Some(grace)),
                Ok(true)
            )
        {
            sys::signal_event(stop.as_raw_fd());
        }
        let sink = copier.join().ok();

        let result = match status {
            Ok(status) => Ok(ExecResult {
                exit_code: status.code().unwrap_or(-1),
                signal: status.signal().map(signal_name),
                ..ExecResult::lost()
            }
            .cut(cancel)),
            Err(error) => {
                eprintln!("cosmo-executor: the end of a process was lost: {error}");
                Err(fail(
                    "internal",
                    format!("the command's end was lost: {}", reason(&error)),
                ))
            }
        };
        (result, sink)
    }
}

/// The names that the protocol gives signals (those of Go's syscall package on Linux).
fn signal_name(signal: i32) -> String {
    const NAMES: [&str; 31] = [
        "hangup",
        "interrupt",
        "quit",
        "illegal instruction",
        "trace/breakpoint trap",
        "aborted",
        "bus error",
        "floating point exception",
        "killed",
        "user defined signal 1",
        "segmentation fault",
        "user defined signal 2",
        "broken pipe",
        "alarm clock",
        "terminated",
        "stack fault",
        "child exited",
        "continued",
        "stopped (signal)",
        "stopped",
        "stopped (tty input)",
        "stopped (tty output)",
        "urgent I/O condition",
        "CPU time limit exceeded",
        "file size limit exceeded",
        "virtual timer expired",
        "profiling timer expired",
        "window changed",
        "I/O possible",
        "power failure",
        "bad system call",
    ];
    usize::try_from(signal - 1)
        .ok()
        .and_then(|at| NAMES.get(at))
        .map_or_else(|| format!("signal {signal}"), |name| name.to_string())
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ExecRequest {
    #[serde(rename = "id")]
    _id: IgnoredAny,
    #[serde(rename = "op")]
    _op: IgnoredAny,
    argv: Option<Vec<String>>,
    cwd: Option<String>,
    env: Option<BTreeMap<String, String>>,
    timeout_ms: Option<i64>,
    max_output_bytes: Option<i64>,
}

impl Server {
    /// Runs one command and streams its output. Every process that it started is killed when the
    /// command ends, runs out of time or is killed: each one in its session, whichever process group
    /// it moved to, and each one that still carries the request's mark in its environment, whichever
    /// session it moved to. Only a process that does both, leaving the session and clearing its
    /// environment, outlives the command until the machine goes.
    pub(crate) fn exec(
        &self,
        out: &Arc<FrameWriter>,
        cancel: &Cancel,
        id: &str,
        frame: &[u8],
    ) -> Result<ExecResult, Failure> {
        let request: ExecRequest = decode(frame, "not an exec request")?;
        let argv = request.argv.unwrap_or_default();
        let env = request.env.unwrap_or_default();
        check_command(&argv, &env)?;
        let timeout = request.timeout_ms.unwrap_or(0);
        if !(0..=MAX_TIMEOUT_MS).contains(&timeout) {
            return Err(fail("bad_request", "timeout_ms is out of range"));
        }
        let timeout = if timeout == 0 {
            DEFAULT_TIMEOUT_MS
        } else {
            timeout
        };
        let limit = request.max_output_bytes.unwrap_or(0);
        if !(0..=MAX_OUTPUT).contains(&limit) {
            return Err(fail("bad_request", "max_output_bytes is out of range"));
        }
        let limit = if limit == 0 {
            DEFAULT_MAX_OUTPUT
        } else {
            limit
        };

        let deadline = Instant::now() + Duration::from_millis(timeout as u64);
        let prepared = self.prepare(&argv, request.cwd.as_deref().unwrap_or_default(), &env)?;
        if cancel.is_cancelled() {
            return Ok(ExecResult::lost().cut(cancel));
        }
        let sink = Frames::new(Arc::clone(out), id.to_string(), limit as usize);
        let running = start(prepared, sink).map_err(|error| start_failed(&error))?;
        let (result, sink) = running.wait(cancel, deadline);
        let mut result = result?;
        if let Some(sink) = sink {
            result.stdout_truncated = sink.truncated[0];
            result.stderr_truncated = sink.truncated[1];
        }
        Ok(result)
    }
}
