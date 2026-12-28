// Origin: wanda

//! What is tested without a served host: the guest's processes, jobs, output and the kernel.

use std::cell::RefCell;
use std::io::{self, Read};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{symlink, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use super::*;
use crate::cancel::Cancel;
use crate::exec::{await_exit, start, Frames, Sink, Stream, CHUNK_SIZE, OUTPUT_GRACE};
use crate::frame::FrameWriter;
use crate::guest::{clear_guest, members, read_token, wipe, Signals, MAX_TOKEN};
use crate::jobs::{Job, Jobs, Ring, JOB_BUFFER, MAX_ENDED_JOBS, MAX_RUNNING_JOBS};
use crate::server::check_proc;

fn framed(payload: &[u8]) -> Vec<u8> {
    let mut frame = (payload.len() as u32).to_be_bytes().to_vec();
    frame.extend_from_slice(payload);
    frame
}

#[test]
fn the_token_frame_is_read_and_nothing_after_it() {
    let mut frame = framed(b"abc");
    frame.extend_from_slice(b"rest");
    let mut input = &frame[..];
    assert_eq!(read_token(&mut input).unwrap(), "abc");
    assert_eq!(input, b"rest");
}

#[test]
fn an_empty_or_long_token_is_refused() {
    for length in [0, MAX_TOKEN + 1] {
        let frame = framed("a".repeat(length).as_bytes());
        assert!(
            read_token(&mut &frame[..]).is_err(),
            "{length} bytes were taken"
        );
    }
}

/// What the kernel would say of a guest: its group and its processes, as (pid, cmdline, state).
fn fake_guest(group: &str, processes: &[(u32, &str, &str)]) -> (TempDir, PathBuf) {
    let proc = TempDir::new();
    let procs = proc.path().join("cgroup.procs");
    let mut listed = String::new();
    for (pid, line, state) in processes {
        listed.push_str(&format!("{pid}\n"));
        let dir = format!("{pid}");
        file(proc.path(), &format!("{dir}/cmdline"), line);
        file(
            proc.path(),
            &format!("{dir}/stat"),
            &format!("{pid} (a ) b) {state} 1 1"),
        );
    }
    file(proc.path(), "self/cgroup", group);
    std::fs::write(&procs, listed).unwrap();
    (proc, procs)
}

const HOLDING: &str = "/usr/local/bin/cosmo-executor\0--hold\0";

#[test]
fn a_held_guest_is_told_apart() {
    // A held guest under Kata: the numbers are the machine's, and a session has started a process
    // that carries the holder's name.
    let (proc, procs) = fake_guest(
        "0::/\n",
        &[
            (105, "sleep\x00600\0", "S"),
            (97, HOLDING, "S"),
            (104, "cosmo-executor\0--sole\0", "R"),
            (110, HOLDING, "S"),
            (111, "", "Z"),
        ],
    );
    assert_eq!(
        members(proc.path(), &procs, 104).unwrap(),
        (97, vec![105, 110])
    );
}

#[test]
fn only_a_held_guest_is_cleared() {
    for (name, group, first, own) in [
        (
            "a machine that is no container",
            "0::/user.slice/session-1.scope\n",
            HOLDING,
            7,
        ),
        (
            "a container that nothing holds",
            "0::/\n",
            "/sbin/init\0",
            7,
        ),
        (
            "a service manager",
            "0::/\n",
            "/usr/lib/systemd/systemd\0--switched-root\0",
            7,
        ),
        (
            "another use of the executor",
            "0::/\n",
            "cosmo-executor\0--root\0/tmp\0",
            7,
        ),
        ("another program", "0::/\n", "sleep\0--hold\0", 7),
        ("the holder itself", "0::/\n", HOLDING, 1),
    ] {
        let (proc, procs) = fake_guest(group, &[(1, first, "S"), (7, "sleep\x009\0", "S")]);
        let kill = |pid, _| -> io::Result<()> { panic!("{name}: killed {pid}") };
        let error =
            clear_guest(proc.path(), &procs, own, kill, Duration::from_secs(1)).expect_err(name);
        assert_eq!(error.kind(), io::ErrorKind::Unsupported, "{name}: {error}");
    }
}

#[test]
fn every_process_is_stopped_before_any_is_killed() {
    let (proc, procs) = fake_guest(
        "0::/\n",
        &[
            (1, HOLDING, "S"),
            (7, "sh\0", "S"),
            (8, "cosmo-executor\0", "R"),
        ],
    );
    let sent = RefCell::new(Vec::new());
    let listed = RefCell::new(vec![1, 7, 8]);
    // The first to be stopped has started one more, which is stopped in turn before either is killed.
    let kill = |pid: u32, signal: libc::c_int| {
        sent.borrow_mut().push((pid, signal));
        if signal == libc::SIGSTOP && pid == 7 {
            listed.borrow_mut().push(9);
            file(proc.path(), "9/stat", "9 (sh) R 1");
        } else if signal == libc::SIGKILL {
            listed.borrow_mut().retain(|one| *one != pid);
        }
        let words: Vec<String> = listed.borrow().iter().map(|pid| pid.to_string()).collect();
        std::fs::write(&procs, words.join("\n"))
    };
    clear_guest(proc.path(), &procs, 8, kill, Duration::from_secs(1)).unwrap();
    assert_eq!(
        *sent.borrow(),
        [
            (7, libc::SIGSTOP),
            (9, libc::SIGSTOP),
            (7, libc::SIGKILL),
            (9, libc::SIGKILL)
        ]
    );
}

#[test]
fn a_process_that_will_not_end_is_reported() {
    let (proc, procs) = fake_guest("0::/\n", &[(1, HOLDING, "S"), (7, "sh\0", "D")]);
    let patience = Duration::from_millis(20);
    let error = clear_guest(proc.path(), &procs, 8, |_, _| Ok(()), patience).unwrap_err();
    assert_eq!(error.kind(), io::ErrorKind::TimedOut, "{error}");
}

fn mode(path: &Path, mode: u32) {
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode)).unwrap();
}

#[test]
fn wipe_empties_the_tree_and_follows_no_link() {
    let outside = TempDir::new();
    let kept = outside.path().join("kept");
    std::fs::write(&kept, "x").unwrap();
    mode(outside.path(), 0o755);
    let tree = TempDir::new();
    let at = |name: &str| tree.path().join(name);
    file(tree.path(), "a/locked/file", "x");
    mode(&at("a/locked/file"), 0o400);
    // Directories that cannot even be listed until the wipe has opened them.
    file(tree.path(), "shut/inner/file", "x");
    mode(&at("shut/inner"), 0);
    mode(&at("shut"), 0);
    file(tree.path(), ".hidden", "x");
    symlink(outside.path(), at("out")).unwrap();
    symlink(&kept, at("a/kept")).unwrap();
    mode(&at("a/locked"), 0o500);
    mode(&at("a"), 0o500);
    mode(tree.path(), 0o500);

    wipe(tree.path()).unwrap();
    assert_eq!(
        std::fs::read_dir(tree.path()).unwrap().count(),
        0,
        "left in the tree"
    );
    assert!(kept.exists(), "a file outside the tree");
}

#[test]
fn the_executor_needs_proc() {
    let empty = TempDir::new();
    assert!(check_proc(empty.path()).is_err());
    check_proc(Path::new("/proc")).unwrap();
}

#[test]
fn output_that_cannot_be_sent_stops_the_copy() {
    let (reader, writer) = io::pipe().unwrap();
    drop(reader);
    let out = Arc::new(FrameWriter::new(Box::new(writer), || {}));
    let mut frames = Frames::new(out, "1".into(), 4 << 20);
    let mut source = io::repeat(b'x').take(4 * CHUNK_SIZE as u64);
    let mut piece = vec![0; CHUNK_SIZE];
    source.read_exact(&mut piece).unwrap();
    assert!(!frames.write(Stream::Stdout, &piece), "the copy went on");
}

#[test]
fn a_job_that_ends_before_it_starts_was_killed_and_did_not_fail() {
    let dir = TempDir::new();
    let server = Arc::new(Server::new(dir.path(), TOKEN).unwrap());
    server.jobs.close();
    let frame = br#"{"id":"1","op":"job_start","argv":["/bin/sh","-c",":"]}"#;
    let failure = server
        .job_start(&Cancel::new(), frame)
        .err()
        .expect("started");
    assert_eq!(failure.code, "killed");
}

#[test]
fn only_so_many_jobs_run_and_are_remembered() {
    let jobs = Jobs::default();
    let add = |id: usize| jobs.add(&id.to_string(), Arc::new(Job::default()), || Ok(()));
    for id in 0..MAX_RUNNING_JOBS {
        add(id).unwrap();
    }
    let over = jobs.add("over", Arc::new(Job::default()), || {
        panic!("a job past the limit was started")
    });
    assert_eq!(over.unwrap_err().code, "busy");

    for id in 0..MAX_RUNNING_JOBS {
        jobs.end(&id.to_string());
    }
    let all = MAX_ENDED_JOBS + 8;
    for id in MAX_RUNNING_JOBS..all {
        add(id).unwrap();
        jobs.end(&id.to_string());
    }
    assert_eq!(jobs.counts(), (MAX_ENDED_JOBS, MAX_ENDED_JOBS));
    let oldest = all - MAX_ENDED_JOBS;
    assert!(
        jobs.find(&(oldest - 1).to_string(), "").is_err(),
        "still there"
    );
    assert!(jobs.find(&oldest.to_string(), "").is_ok());
}

#[test]
fn one_write_larger_than_the_ring_keeps_its_end() {
    let written: Vec<u8> = (0..JOB_BUFFER + 10).map(|i| (i % 251) as u8).collect();
    let mut kept = Ring::default();
    kept.write(&written);
    assert_eq!(kept.end(), written.len() as u64);
    let (data, from, lost) = kept.after(0, 4);
    assert_eq!((from, lost), (10, 10));
    assert_eq!(data, written[10..14]);
}

#[test]
fn wipe_refuses_a_root_that_is_a_link() {
    let outside = TempDir::new();
    file(outside.path(), "kept", "x");
    let tree = TempDir::new();
    let link = tree.path().join("work");
    symlink(outside.path(), &link).unwrap();
    for root in [link.clone(), link.join(""), link.join(".")] {
        assert!(wipe(&root).is_err(), "{root:?}");
    }
    assert!(outside.path().join("kept").exists(), "followed the link");
}

#[test]
fn a_command_that_does_not_end_is_killed_again_and_then_given_up() {
    let mut child = std::process::Command::new("sleep")
        .arg("100")
        .spawn()
        .unwrap();
    let exited = crate::sys::pidfd(child.id()).unwrap();
    let patience = Duration::from_millis(20);
    let mut kills = 0;
    assert!(!await_exit(exited.as_raw_fd(), || kills += 1, patience));
    assert_eq!(kills, 1);
    let kill = || child.kill().unwrap();
    assert!(await_exit(exited.as_raw_fd(), kill, Duration::from_secs(5)));
    child.wait().unwrap();
}

#[test]
fn short_and_interrupted_random_reads_are_finished() {
    let mut calls = 0;
    let mut bytes = [0u8; 8];
    crate::sys::fill(&mut bytes, |into| {
        calls += 1;
        if calls % 2 == 1 {
            return Err(io::ErrorKind::Interrupted.into());
        }
        let got = into.len().min(3);
        into[..got].fill(calls);
        Ok(got)
    })
    .unwrap();
    assert_eq!(bytes, [2, 2, 2, 4, 4, 4, 6, 6]);
    assert!(crate::sys::fill(&mut bytes, |_| Ok(0)).is_err());
}

fn handler_of(signal: libc::c_int) -> libc::sighandler_t {
    // SAFETY: a query, which changes nothing.
    unsafe {
        let mut action: libc::sigaction = std::mem::zeroed();
        assert_eq!(libc::sigaction(signal, std::ptr::null(), &mut action), 0);
        action.sa_sigaction
    }
}

/// One test, as a process has one `Signals` at a time.
#[test]
fn signals_outlast_an_interrupted_wait_and_give_their_handlers_back() {
    // SAFETY: a handler that does nothing, without SA_RESTART, so that a read is interrupted.
    unsafe {
        let mut action: libc::sigaction = std::mem::zeroed();
        action.sa_sigaction = nothing as extern "C" fn(libc::c_int) as libc::sighandler_t;
        libc::sigaction(libc::SIGUSR1, &action, std::ptr::null_mut());
    }
    let mut waiting = Signals::catch(&[libc::SIGUSR2], false).unwrap();
    let (told, done) = std::sync::mpsc::channel();
    let waiter = std::thread::spawn(move || {
        let _ = told.send(waiting.wait().map_err(|error| error.kind()));
    });
    // The standard library and libc do not give it the same type on musl.
    let thread = std::os::unix::thread::JoinHandleExt::as_pthread_t(&waiter) as libc::pthread_t;
    for _ in 0..20 {
        std::thread::sleep(Duration::from_millis(5));
        // SAFETY: the thread is not joined yet.
        unsafe { libc::pthread_kill(thread, libc::SIGUSR1) };
    }
    assert!(
        done.try_recv().is_err(),
        "the wait ended at another's signal"
    );
    // SAFETY: as above.
    unsafe { libc::pthread_kill(thread, libc::SIGUSR2) };
    assert_eq!(done.recv_timeout(Duration::from_secs(5)), Ok(Ok(true)));
    waiter.join().unwrap();

    let before = handler_of(libc::SIGUSR2);
    let signals = Signals::catch(&[libc::SIGUSR2], false).unwrap();
    assert_ne!(handler_of(libc::SIGUSR2), before);
    drop(signals);
    assert_eq!(handler_of(libc::SIGUSR2), before);
}

/// Refused by its length alone: nothing of a large one is allocated or waited for.
#[test]
fn a_long_token_is_refused_before_it_is_read() {
    let header = (1u32 << 20).to_be_bytes();
    let error = read_token(&mut &header[..]).unwrap_err();
    assert_eq!(error.kind(), io::ErrorKind::InvalidData);
}

#[test]
fn a_very_deep_nest_is_wiped() {
    let tree = TempDir::new();
    nest(tree.path(), 10_000);
    wipe(tree.path()).unwrap();
    assert_eq!(std::fs::read_dir(tree.path()).unwrap().count(), 0);
}

extern "C" fn nothing(_: libc::c_int) {}

/// `/proc` is a mount below `/`. Making one needs rights that a test has not got.
#[test]
fn a_wipe_does_not_enter_a_mount() {
    use std::os::fd::AsFd;
    let root = std::fs::File::open("/").unwrap();
    let error = crate::guest::open_below(root.as_fd(), b"proc").unwrap_err();
    assert_eq!(error.raw_os_error(), Some(libc::EXDEV), "{error}");
}

/// What a path gives below `dir`: the file that was opened, or the error's number.
fn opened(result: io::Result<std::os::fd::OwnedFd>) -> Result<(u64, u64), i32> {
    let stat = result.and_then(|fd| crate::sys::fstat(fd.as_raw_fd()));
    stat.map(|stat| (stat.st_dev, stat.st_ino))
        .map_err(|error| error.raw_os_error().unwrap())
}

/// The walk that stands in for `openat2` answers as the call does.
#[test]
fn a_walk_opens_what_openat2_opens() {
    use std::os::fd::AsFd;
    let tree = TempDir::new();
    file(tree.path(), "d/e/f", "x");
    let outside = tree.path().parent().unwrap();
    for (target, name) in [
        ("d", "to_dir"),
        ("d/e/f", "to_file"),
        ("d/", "slashed"),
        ("d/e/f/", "file_slashed"),
        ("..", "up"),
        ("d/e/../../to_dir/./e", "winding"),
        ("../d", "d/self"),
        ("../../..", "d/e/too_far"),
        ("gone", "dangling"),
        ("loop", "loop"),
        ("to_file", "d/../twice"),
    ] {
        symlink(target, tree.path().join(name)).unwrap();
    }
    symlink(outside, tree.path().join("absolute")).unwrap();
    let dir = std::fs::File::open(tree.path()).unwrap();
    let paths = [
        ".",
        "..",
        "d",
        "d/",
        "d/e",
        "d/e/f",
        "d/e/f/",
        "d/e/f/g",
        "d/..",
        "d/../..",
        "gone",
        "gone/x",
        "to_dir",
        "to_dir/",
        "to_dir/e/f",
        "to_file",
        "to_file/x",
        "slashed/e",
        "file_slashed",
        "up",
        "up/x",
        "winding/f",
        "d/self/e",
        "d/e/too_far",
        "dangling",
        "loop",
        "loop/x",
        "twice",
        "absolute",
        "absolute/x",
        "d/e/../e/f",
        "../d",
    ];
    let flags = [
        libc::O_PATH,
        libc::O_PATH | libc::O_NOFOLLOW,
        libc::O_PATH | libc::O_DIRECTORY,
        libc::O_PATH | libc::O_DIRECTORY | libc::O_NOFOLLOW,
        libc::O_RDONLY | libc::O_NONBLOCK,
        libc::O_RDONLY | libc::O_NONBLOCK | libc::O_NOFOLLOW,
        libc::O_RDONLY | libc::O_DIRECTORY,
    ];
    for path in paths {
        for flags in flags {
            let called = crate::sys::openat2_call(dir.as_fd(), path.as_bytes(), flags, 0);
            let walked = crate::sys::open_walked(dir.as_fd(), path.as_bytes(), flags, false);
            assert_eq!(opened(walked), opened(called), "{path:?} with {flags:#o}");
        }
    }
    // Every path of up to three of these, so that ".." follows every kind of link in every place.
    symlink("d/e", tree.path().join("to_e")).unwrap();
    symlink("../..", tree.path().join("d/e/back")).unwrap();
    symlink("/", tree.path().join("to_root")).unwrap();
    let names = [
        "d", "e", "f", ".", "..", "to_dir", "to_e", "to_file", "back", "up", "self", "too_far",
        "dangling", "loop", "absolute", "to_root", "",
    ];
    let mut longer = vec![String::new()];
    for _ in 0..3 {
        longer = longer
            .iter()
            .flat_map(|path| {
                names.iter().map(move |name| match path.as_str() {
                    "" => name.to_string(),
                    _ => format!("{path}/{name}"),
                })
            })
            .collect();
        for path in &longer {
            for flags in flags {
                let path = path.as_bytes();
                let called = crate::sys::openat2_call(dir.as_fd(), path, flags, 0);
                let walked = crate::sys::open_walked(dir.as_fd(), path, flags, false);
                let (walked, called) = (opened(walked), opened(called));
                let path = String::from_utf8_lossy(path);
                assert_eq!(walked, called, "{path:?} with {flags:#o}");
            }
        }
    }
    // Mounts: `/proc` is one below `/`.
    let root = std::fs::File::open("/").unwrap();
    for path in [".", "usr", "proc", "proc/self", "proc/self/fd"] {
        let flags = libc::O_PATH | libc::O_DIRECTORY;
        let xdev = crate::sys::RESOLVE_NO_XDEV;
        let called = crate::sys::openat2_call(root.as_fd(), path.as_bytes(), flags, xdev);
        let walked = crate::sys::open_walked(root.as_fd(), path.as_bytes(), flags, true);
        assert_eq!(opened(walked).err(), opened(called).err(), "{path:?}");
    }
}

/// A name that turns from a file into a link out of the tree while it is walked.
#[test]
fn a_walk_that_races_a_link_stays_in_the_tree() {
    use std::os::fd::AsFd;
    use std::sync::atomic::{AtomicBool, Ordering};
    let outside = TempDir::new();
    file(outside.path(), "tree/d/inside", "x");
    file(outside.path(), "secret", "s");
    let tree = outside.path().join("tree");
    let dir = std::fs::File::open(&tree).unwrap();
    let secret = opened(Ok(std::fs::File::open(outside.path().join("secret"))
        .unwrap()
        .into()));
    let stop = AtomicBool::new(false);
    std::thread::scope(|scope| {
        scope.spawn(|| {
            while !stop.load(Ordering::Relaxed) {
                for target in [Some("../../secret"), None, Some("inside"), Some("../..")] {
                    let next = tree.join("d/next");
                    match target {
                        Some(target) => symlink(target, &next).unwrap(),
                        None => std::fs::write(&next, "y").unwrap(),
                    }
                    std::fs::rename(next, tree.join("d/raced")).unwrap();
                }
            }
        });
        for _ in 0..20_000 {
            for path in [&b"d/raced"[..], b"d/raced/secret", b"d/raced/../secret"] {
                let walked = crate::sys::open_walked(dir.as_fd(), path, libc::O_RDONLY, false);
                assert_ne!(opened(walked), secret, "left the tree");
            }
        }
        stop.store(true, Ordering::Relaxed);
    });
}

/// The walk's answers where there is no `openat2` to compare with, as in an Asterinas guest.
#[test]
fn a_walk_reads_links_and_stays_below() {
    use std::os::fd::AsFd;
    let tree = TempDir::new();
    file(tree.path(), "d/e/f", "x");
    for (target, name) in [
        ("d/e", "to_e"),
        ("to_e/f", "chain"),
        ("..", "up"),
        ("/etc", "absolute"),
        ("loop", "loop"),
    ] {
        symlink(target, tree.path().join(name)).unwrap();
    }
    let dir = std::fs::File::open(tree.path()).unwrap();
    let walk = |path: &str| {
        let path = path.as_bytes();
        opened(crate::sys::open_walked(
            dir.as_fd(),
            path,
            libc::O_RDONLY,
            true,
        ))
    };
    let at = |path: &str| opened(std::fs::File::open(tree.path().join(path)).map(Into::into));
    for (path, same) in [
        ("to_e/f", "d/e/f"),
        ("chain", "d/e/f"),
        ("to_e/../e/f", "d/e/f"),
        ("to_e/..", "d"),
    ] {
        assert_eq!(walk(path), at(same), "{path}");
    }
    for (path, error) in [
        ("up", libc::EXDEV),
        ("..", libc::EXDEV),
        ("absolute", libc::EXDEV),
        ("to_e/../../..", libc::EXDEV),
        ("loop", libc::ELOOP),
    ] {
        assert_eq!(walk(path), Err(error), "{path}");
    }
}

/// Takes its first write only once the wait for a command's output is over.
struct HeldUp(Vec<u8>);

impl Sink for HeldUp {
    fn write(&mut self, _: Stream, data: &[u8]) -> bool {
        if self.0.is_empty() {
            std::thread::sleep(OUTPUT_GRACE + Duration::from_secs(1));
        }
        self.0.extend_from_slice(data);
        true
    }
}

#[test]
fn output_already_written_survives_a_copier_that_is_held_up() {
    let dir = TempDir::new();
    let server = Server::new(dir.path(), TOKEN).unwrap();
    // The second line is in its pipe long before the stop, and behind the first write.
    let script = "echo one; sleep 0.5; echo two >&2";
    let argv = ["/bin/sh", "-c", script].map(String::from);
    let prepared = server.prepare(&argv, "", &Default::default()).ok().unwrap();
    let running = start(prepared, HeldUp(Vec::new())).unwrap();
    let deadline = std::time::Instant::now() + Duration::from_secs(60);
    let (result, sink) = running.wait(&Cancel::new(), deadline);
    assert_eq!(result.ok().unwrap().exit_code, 0);
    assert_eq!(sink.unwrap().0, b"one\ntwo\n");
}
