// Origin: wanda

//! What the executor does beside serving, in a guest machine that is its session's alone.

use std::io::{self, Read};
use std::os::fd::{AsFd, AsRawFd, BorrowedFd, OwnedFd};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicI32, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use crate::frame::{read_frame, FrameError};
use crate::fs::{kind, names};
use crate::sys;

pub(crate) const MAX_TOKEN: usize = 256;
/// What the first process of a guest is: this program, holding it.
const PROGRAM: &str = "cosmo-executor";
const HOLD_FLAG: &str = "--hold";

/// The processes of the caller's own control group, which is what a guest is made of. Its process
/// numbers do not say which one is first: in a Kata guest they are the whole machine's.
const GROUP_PROCS: &str = "/sys/fs/cgroup/cgroup.procs";

const CLEARING: Duration = Duration::from_secs(10);

fn not_a_guest() -> io::Error {
    io::Error::new(
        io::ErrorKind::Unsupported,
        "the first process of this control group is not cosmo-executor --hold, so this is no guest",
    )
}

/// The token that the host sends as its first frame, where there is no environment to put it in.
/// It reads that frame and nothing after it, so `input` must not be buffered.
pub fn read_token(input: &mut impl Read) -> io::Result<String> {
    let invalid = |what| io::Error::new(io::ErrorKind::InvalidData, what);
    match read_frame(input, MAX_TOKEN) {
        Ok(Some(frame)) if !frame.is_empty() => {
            String::from_utf8(frame).map_err(|_| invalid("the first frame is no token"))
        }
        Ok(_) | Err(FrameError::TooLarge) => Err(invalid("the first frame is no token")),
        Err(FrameError::CutShort) => Err(io::ErrorKind::UnexpectedEof.into()),
        Err(FrameError::Io(error)) => Err(error),
    }
}

static WAKE: AtomicI32 = AtomicI32::new(-1);
static STOPPING: AtomicBool = AtomicBool::new(false);

extern "C" fn on_signal(signal: libc::c_int) {
    if signal != libc::SIGCHLD {
        STOPPING.store(true, Ordering::SeqCst);
    }
    let byte = 1u8;
    // SAFETY: write is safe in a signal handler. A full pipe already wakes the reader.
    unsafe { libc::write(WAKE.load(Ordering::SeqCst), (&byte as *const u8).cast(), 1) };
}

/// Sets a signal's handler and gives the action that it replaces.
fn set_handler(signal: libc::c_int, handler: libc::sighandler_t) -> io::Result<libc::sigaction> {
    // SAFETY: a zeroed sigaction with a handler and SA_RESTART is valid.
    unsafe {
        let mut action: libc::sigaction = std::mem::zeroed();
        action.sa_sigaction = handler;
        action.sa_flags = libc::SA_RESTART;
        let mut replaced: libc::sigaction = std::mem::zeroed();
        if libc::sigaction(signal, &action, &mut replaced) != 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(replaced)
    }
}

/// Signals that are taken as bytes on a pipe. A command gets their defaults back when it starts.
pub struct Signals {
    reader: io::PipeReader,
    _writer: io::PipeWriter,
    stops: &'static [libc::c_int],
    /// The actions that were there before, which come back when this is dropped.
    replaced: Vec<(libc::c_int, libc::sigaction)>,
}

impl Signals {
    /// Catches `stops`, and SIGCHLD with `children`. One of these at a time in a process.
    pub fn catch(stops: &'static [libc::c_int], children: bool) -> io::Result<Signals> {
        let (reader, writer) = io::pipe()?;
        // SAFETY: no pointers. The handler must not block on a full pipe.
        if unsafe { libc::fcntl(writer.as_raw_fd(), libc::F_SETFL, libc::O_NONBLOCK) } != 0 {
            return Err(io::Error::last_os_error());
        }
        WAKE.store(writer.as_raw_fd(), Ordering::SeqCst);
        let handler = on_signal as extern "C" fn(libc::c_int) as libc::sighandler_t;
        // Whole from here on, so that a failure below puts back what was set.
        let mut signals = Signals {
            reader,
            _writer: writer,
            stops,
            replaced: Vec::new(),
        };
        let children = children.then_some(libc::SIGCHLD);
        for signal in stops.iter().copied().chain(children) {
            let replaced = set_handler(signal, handler)?;
            signals.replaced.push((signal, replaced));
        }
        Ok(signals)
    }

    /// Waits for a signal, and says whether one of those that stop has come. They are then let go,
    /// so that a second one ends the process, should ending take too long.
    pub fn wait(&mut self) -> io::Result<bool> {
        let mut bytes = [0u8; 64];
        // However many signals there were, one look at the flag answers them.
        while let Err(error) = self.reader.read(&mut bytes) {
            if error.kind() != io::ErrorKind::Interrupted {
                return Err(error);
            }
        }
        let stopping = STOPPING.load(Ordering::SeqCst);
        if stopping {
            for signal in self.stops {
                set_handler(*signal, libc::SIG_DFL)?;
            }
        }
        Ok(stopping)
    }
}

impl Drop for Signals {
    fn drop(&mut self) {
        for (signal, action) in &self.replaced {
            // SAFETY: an action that sigaction itself gave.
            unsafe { libc::sigaction(*signal, action, std::ptr::null_mut()) };
        }
        // Before the pipe is closed: its number may be another file's afterwards.
        WAKE.store(-1, Ordering::SeqCst);
        STOPPING.store(false, Ordering::SeqCst);
    }
}

fn reap() {
    loop {
        let mut status = 0;
        // SAFETY: status is a live integer.
        let pid = unsafe { libc::waitpid(-1, &mut status, libc::WNOHANG) };
        let interrupted =
            pid < 0 && io::Error::last_os_error().kind() == io::ErrorKind::Interrupted;
        if pid <= 0 && !interrupted {
            // No child has ended, or none is left.
            return;
        }
    }
}

/// Keeps a guest up as its first process, and collects the processes that are left to it, until it
/// is told to stop.
pub fn hold() -> io::Result<()> {
    let mut signals = Signals::catch(&[libc::SIGINT, libc::SIGTERM], true)?;
    loop {
        reap();
        if signals.wait()? {
            return Ok(());
        }
    }
}

/// Leaves the caller the only process of its guest beside the one that holds it: an executor whose
/// host went away without closing it, and what that one started, end here. It fails, and ends
/// nothing, unless the first process of the caller's control group is `cosmo-executor --hold`.
pub fn sole() -> io::Result<()> {
    clear_guest(
        Path::new("/proc"),
        Path::new(GROUP_PROCS),
        std::process::id(),
        |pid, signal| sys::kill(pid as libc::pid_t, signal),
        CLEARING,
    )
}

/// Asks the process that holds the guest to stop, which ends the guest and all in it. It fails
/// where `sole` does.
pub fn end() -> io::Result<()> {
    let (hold, _) = members(
        Path::new("/proc"),
        Path::new(GROUP_PROCS),
        std::process::id(),
    )?;
    match sys::kill(hold as libc::pid_t, libc::SIGTERM) {
        Err(error) if error.raw_os_error() != Some(libc::ESRCH) => Err(error),
        _ => Ok(()),
    }
}

/// Kills the guest's other processes until none is left. It first stops each one, and reads the
/// list again until it holds none that runs: a stopped process starts no other, so one that keeps
/// starting processes cannot stay ahead of the kills.
pub(crate) fn clear_guest(
    proc: &Path,
    procs: &Path,
    own: u32,
    mut kill: impl FnMut(u32, libc::c_int) -> io::Result<()>,
    patience: Duration,
) -> io::Result<()> {
    let deadline = Instant::now() + patience;
    let mut stopped = std::collections::HashSet::new();
    loop {
        let (_, others) = members(proc, procs, own)?;
        if others.is_empty() {
            return Ok(());
        }
        if Instant::now() > deadline {
            return Err(io::Error::new(
                io::ErrorKind::TimedOut,
                format!("{} processes of the guest did not end", others.len()),
            ));
        }
        let running: Vec<u32> = others
            .iter()
            .copied()
            .filter(|pid| !stopped.contains(pid))
            .collect();
        let (signal, targets) = if running.is_empty() {
            (libc::SIGKILL, others)
        } else {
            (libc::SIGSTOP, running)
        };
        for pid in targets {
            match kill(pid, signal) {
                Err(error) if error.raw_os_error() != Some(libc::ESRCH) => return Err(error),
                _ => stopped.insert(pid),
            };
        }
        if signal == libc::SIGKILL {
            thread::sleep(Duration::from_millis(10));
        }
    }
}

/// Tells the guest's processes apart: the one that holds it, and the others beside the caller. The
/// holder is the group's lowest numbered process, so that one which a session starts under the
/// holder's name is not taken for it.
pub(crate) fn members(proc: &Path, procs: &Path, own: u32) -> io::Result<(u32, Vec<u32>)> {
    // A process at the root of its own control group namespace sees only its container there. On a
    // machine that is no container, the group has a longer name.
    if std::fs::read(proc.join("self/cgroup"))?.trim_ascii() != b"0::/" {
        return Err(not_a_guest());
    }
    let listed = std::fs::read_to_string(procs)?;
    let mut pids = listed
        .split_ascii_whitespace()
        .map(|word| {
            word.parse::<u32>()
                .ok()
                .filter(|pid| *pid > 0)
                .ok_or_else(|| {
                    io::Error::new(
                        io::ErrorKind::InvalidData,
                        format!("{word:?} is no process number"),
                    )
                })
        })
        .collect::<io::Result<Vec<_>>>()?;
    pids.sort_unstable();
    pids.dedup();
    let Some((&hold, rest)) = pids.split_first() else {
        return Err(not_a_guest());
    };
    let line = std::fs::read(proc.join(hold.to_string()).join("cmdline"))?;
    let words: Vec<&[u8]> = line
        .strip_suffix(b"\0")
        .unwrap_or(&line)
        .split(|byte| *byte == 0)
        .collect();
    let holds = words.len() == 2
        && words[0].rsplit(|byte| *byte == b'/').next() == Some(PROGRAM.as_bytes())
        && words[1] == HOLD_FLAG.as_bytes();
    if own == hold || !holds {
        return Err(not_a_guest());
    }
    let others = rest
        .iter()
        .copied()
        .filter(|pid| *pid != own && !ended(proc, *pid))
        .collect();
    Ok((hold, others))
}

/// Whether a process is gone, or is only waiting for its parent to ask how it ended.
fn ended(proc: &Path, pid: u32) -> bool {
    match std::fs::read(proc.join(pid.to_string()).join("stat")) {
        Err(error) => {
            error.kind() == io::ErrorKind::NotFound || error.raw_os_error() == Some(libc::ESRCH)
        }
        // The state follows the name, which is in brackets and may hold any byte.
        Ok(stat) => {
            let after = stat.iter().rposition(|b| *b == b')').map_or(0, |at| at + 1);
            matches!(stat[after..].trim_ascii_start().first(), Some(b'Z' | b'X'))
        }
    }
}

/// Removes all that is in `dir`, and leaves `dir`, which must itself be a directory and no link.
/// A link below it is removed, never followed. Call it only after `sole`, so that nothing writes
/// while it runs. A directory closed to writing is opened first.
pub fn wipe(dir: impl AsRef<Path>) -> io::Result<()> {
    // Without a last "/" or "/.", which would follow a link that is named before it.
    let dir: std::path::PathBuf = dir.as_ref().components().collect();
    let named = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_PATH | libc::O_DIRECTORY | libc::O_NOFOLLOW)
        .open(dir)?;
    // The tree's own root too: nothing leaves one that its owner may not write to.
    wipe_directory(open_closed(named.into())?.as_fd())
}

/// Opens for listing a directory that is held by an `O_PATH` descriptor, after giving its owner
/// the use of it. Both act on the directory that is held, whatever its name leads to by now.
fn open_closed(held: OwnedFd) -> io::Result<OwnedFd> {
    let mode = sys::fstat(held.as_raw_fd())?.st_mode & 0o7777;
    let path = format!("/proc/self/fd/{}", held.as_raw_fd());
    // One that is another's cannot be changed, and says so when it cannot be emptied.
    let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode | 0o700));
    sys::open_at(held.as_fd(), b".", libc::O_RDONLY | libc::O_DIRECTORY, 0)
}

/// Opens a directory named in `directory`, never through a link or into a mount, and gives its
/// owner the use of it. So a wipe leaves what is mounted in the tree as it was, and reports it.
pub(crate) fn open_below(directory: BorrowedFd, name: &[u8]) -> io::Result<OwnedFd> {
    let flags = libc::O_PATH | libc::O_DIRECTORY | libc::O_NOFOLLOW;
    open_closed(sys::open_on_mount(directory, name, flags)?)
}

/// Removes what is in an opened directory, and gives the first failure after trying all of it.
/// Nothing recurses: a directory's own directories are moved up to `root` before it is removed, so
/// a nest of any depth takes no more stack or descriptors than a flat one.
fn wipe_directory(root: BorrowedFd) -> io::Result<()> {
    let mut failed = Ok(());
    // What could not be removed is not tried again.
    let mut left = std::collections::HashSet::new();
    loop {
        let mut found = names(root, usize::MAX)?;
        found.retain(|name| !left.contains(name));
        if found.is_empty() {
            return failed;
        }
        for name in found {
            if let Err(error) = remove_entry(root, &name) {
                left.insert(name);
                failed = failed.and(Err(error));
            }
        }
    }
}

/// Removes one entry of `root`. The directories in it become entries of `root` instead.
fn remove_entry(root: BorrowedFd, name: &[u8]) -> io::Result<()> {
    if kind(sys::lstat_at(root, name)?.st_mode) != libc::S_IFDIR {
        return sys::unlink_at(root, name, false);
    }
    // A directory that its owner may not write to would keep what is in it.
    let directory = open_below(root, name)?;
    let mut failed = Ok(());
    for child in names(directory.as_fd(), usize::MAX)? {
        let child_of = directory.as_fd();
        let removed = sys::lstat_at(child_of, &child).and_then(|stat| {
            if kind(stat.st_mode) != libc::S_IFDIR {
                return sys::unlink_at(child_of, &child, false);
            }
            // A directory is moved only by one who may write to it.
            drop(open_below(child_of, &child)?);
            let random = sys::random::<16>()?;
            let moved = format!(".cosmo-wipe-{}", sys::hex(&random));
            sys::rename_at(child_of, &child, root, moved.as_bytes())
        });
        failed = failed.and(removed);
    }
    failed.and_then(|()| sys::unlink_at(root, name, true))
}
