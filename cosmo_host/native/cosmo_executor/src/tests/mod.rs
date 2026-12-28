// Origin: wanda

//! The Go executor's tests, each under its name in snake case.

mod files;
mod protocol;
mod units;

use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, Receiver};
use std::thread;
use std::time::Duration;

use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

use crate::{sys, ServeError, Server, VERSION};

pub(crate) const TOKEN: &str = "a-token";
/// Only tells a hang from a slow host: no assertion rests on it.
const PATIENCE: Duration = Duration::from_secs(120);

/// A directory that is removed with it.
pub(crate) struct TempDir(PathBuf);

impl TempDir {
    pub(crate) fn new() -> TempDir {
        let name = format!(
            "cosmo-executor-test-{}",
            sys::hex(&sys::random::<8>().unwrap())
        );
        let path = std::env::temp_dir().join(name);
        std::fs::create_dir(&path).unwrap();
        TempDir(std::fs::canonicalize(path).unwrap())
    }

    pub(crate) fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        // Opens what a test closed.
        let _ = crate::guest::wipe(&self.0);
        let _ = std::fs::remove_dir(&self.0);
    }
}

/// The other end of one server.
pub(crate) struct Host {
    pub(crate) dir: TempDir,
    input: Option<io::PipeWriter>,
    replies: Receiver<Value>,
    served: Receiver<Result<(), ServeError>>,
}

/// One final answer and what streamed before it.
pub(crate) struct Answered {
    pub(crate) reply: Value,
    pub(crate) stdout: String,
    pub(crate) stderr: String,
}

impl Host {
    pub(crate) fn start_with(change: impl FnOnce(&mut Server)) -> Host {
        let dir = TempDir::new();
        let mut server = Server::new(dir.path(), TOKEN).unwrap();
        change(&mut server);
        let (requests, input) = io::pipe().unwrap();
        let (mut output, answers) = io::pipe().unwrap();
        let (served_to, served) = mpsc::channel();
        thread::spawn(move || {
            let _ = served_to.send(server.serve(requests, answers));
        });
        let (replies_to, replies) = mpsc::channel();
        thread::spawn(move || loop {
            let mut length = [0; 4];
            if output.read_exact(&mut length).is_err() {
                return;
            }
            let mut payload = vec![0; u32::from_be_bytes(length) as usize];
            if output.read_exact(&mut payload).is_err() {
                return;
            }
            let reply = serde_json::from_slice(&payload).expect("a reply that is not JSON");
            if replies_to.send(reply).is_err() {
                return;
            }
        });
        Host {
            dir,
            input: Some(input),
            replies,
            served,
        }
    }

    pub(crate) fn start() -> Host {
        Host::start_with(|_| {})
    }

    pub(crate) fn greeted_with(change: impl FnOnce(&mut Server)) -> Host {
        let mut host = Host::start_with(change);
        host.send(json!({"type": "hello", "v": VERSION, "token": TOKEN}));
        assert_eq!(host.next(), json!({"type": "hello", "v": VERSION}));
        host
    }

    pub(crate) fn greeted() -> Host {
        Host::greeted_with(|_| {})
    }

    pub(crate) fn path(&self, name: &str) -> PathBuf {
        self.dir.path().join(name)
    }

    pub(crate) fn write_input(&mut self, bytes: &[u8]) -> io::Result<()> {
        self.input.as_mut().unwrap().write_all(bytes)
    }

    pub(crate) fn raw(&mut self, payload: &[u8]) {
        let mut frame = (payload.len() as u32).to_be_bytes().to_vec();
        frame.extend_from_slice(payload);
        self.write_input(&frame).unwrap();
    }

    pub(crate) fn send(&mut self, message: Value) {
        self.raw(message.to_string().as_bytes());
    }

    pub(crate) fn close(&mut self) {
        self.input = None;
    }

    pub(crate) fn served(&self) -> Result<(), ServeError> {
        self.served
            .recv_timeout(PATIENCE)
            .expect("the server did not end")
    }

    pub(crate) fn next(&mut self) -> Value {
        self.replies.recv_timeout(PATIENCE).expect("no reply")
    }

    /// The final answer to `id`, checking that the output before it is numbered from 1.
    pub(crate) fn finish(&mut self, id: &str) -> Answered {
        let (mut stdout, mut stderr, mut seq) = (Vec::new(), Vec::new(), 0);
        loop {
            let reply = self.next();
            assert_eq!(reply["id"], id, "{reply}");
            match reply["type"].as_str().unwrap() {
                "final" => {
                    return Answered {
                        reply,
                        stdout: String::from_utf8_lossy(&stdout).into_owned(),
                        stderr: String::from_utf8_lossy(&stderr).into_owned(),
                    }
                }
                "stdout" => stdout.extend(data(&reply)),
                "stderr" => stderr.extend(data(&reply)),
                other => panic!("an unknown frame: {other}"),
            }
            seq += 1;
            assert_eq!(reply["seq"], seq);
        }
    }

    pub(crate) fn ask(&mut self, id: &str, op: &str, mut fields: Value) -> Answered {
        fields["id"] = json!(id);
        fields["op"] = json!(op);
        self.send(fields);
        self.finish(id)
    }

    /// The final reply to a request.
    pub(crate) fn reply(&mut self, id: &str, op: &str, fields: Value) -> Value {
        self.ask(id, op, fields).reply
    }

    /// The result of a request that has to succeed.
    pub(crate) fn ok(&mut self, id: &str, op: &str, fields: Value) -> Value {
        result(&self.reply(id, op, fields))
    }

    /// The error code of a request, "" for none.
    pub(crate) fn code(&mut self, id: &str, op: &str, fields: Value) -> String {
        code(&self.reply(id, op, fields))
    }
}

impl Drop for Host {
    fn drop(&mut self) {
        self.input = None;
        // Read on, so that nothing blocks the server's end.
        while self.replies.recv_timeout(PATIENCE).is_ok() {}
    }
}

pub(crate) fn result(reply: &Value) -> Value {
    assert_eq!(reply["ok"], true, "failed: {reply}");
    reply["result"].clone()
}

pub(crate) fn code(reply: &Value) -> String {
    reply["error"]["code"]
        .as_str()
        .unwrap_or_default()
        .to_string()
}

pub(crate) fn data(reply: &Value) -> Vec<u8> {
    reply["data_b64"]
        .as_str()
        .map(|encoded| STANDARD.decode(encoded).unwrap())
        .unwrap_or_default()
}

pub(crate) fn b64(data: &[u8]) -> String {
    STANDARD.encode(data)
}

pub(crate) fn hash_of(data: &str) -> String {
    sys::hex(&Sha256::digest(data.as_bytes()))
}

pub(crate) fn shell(script: &str) -> Value {
    json!({"argv": ["/bin/sh", "-c", script]})
}

pub(crate) fn file(dir: &Path, name: &str, contents: &str) {
    let path = dir.join(name);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, contents).unwrap();
}

/// Directories named "d" below one another, and a file "deepest" in the last.
pub(crate) fn nest(dir: &Path, levels: usize) {
    use std::os::fd::{AsFd, OwnedFd};
    let mut at = OwnedFd::from(std::fs::File::open(dir).unwrap());
    for _ in 0..levels {
        sys::mkdir_at(at.as_fd(), b"d", 0o755).unwrap();
        at = sys::open_at(at.as_fd(), b"d", libc::O_PATH | libc::O_DIRECTORY, 0).unwrap();
    }
    let flags = libc::O_WRONLY | libc::O_CREAT;
    let file = sys::open_at(at.as_fd(), b"deepest", flags, 0o644).unwrap();
    std::fs::File::from(file).write_all(b"wanda\n").unwrap();
}

pub(crate) fn content(path: &Path) -> String {
    std::fs::read_to_string(path).unwrap()
}

/// Whether a process is there and not only waiting to be reaped.
pub(crate) fn running(pid: i32) -> bool {
    std::fs::read_to_string(format!("/proc/{pid}/stat")).is_ok_and(|stat| !stat.contains(") Z "))
}

/// Waits for a process to end.
pub(crate) fn gone(pid: i32) {
    for _ in 0..500 {
        if !running(pid) {
            return;
        }
        thread::sleep(Duration::from_millis(10));
    }
    panic!("process {pid} is still running");
}

pub(crate) fn pids(stdout: &str) -> Vec<i32> {
    stdout
        .split_whitespace()
        .map(|word| word.parse().unwrap())
        .collect()
}
