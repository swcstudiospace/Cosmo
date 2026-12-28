// Origin: wanda

//! Frames, dispatch, commands and jobs, through a served host.

use std::collections::HashMap;
use std::io::{self, Write};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::Duration;

use serde_json::{json, Value};

use super::*;
use crate::frame::MAX_REQUEST_FRAME;
use crate::jobs::{JOB_BUFFER, MAX_ENDED_JOBS, MAX_JOB_OUTPUT, MAX_RUNNING_JOBS, MAX_WAITING};
use crate::server::{MAX_HELD, MAX_RUNNING};

#[test]
fn a_host_with_the_wrong_token_or_version_is_refused() {
    for (reason, hello) in [
        (
            "token",
            json!({"type": "hello", "v": VERSION, "token": "another"}),
        ),
        (
            "version",
            json!({"type": "hello", "v": VERSION + 1, "token": TOKEN}),
        ),
    ] {
        let mut host = Host::start();
        host.send(hello);
        assert_eq!(host.next(), json!({"type": "error", "reason": reason}));
        assert!(host.served().is_err(), "{reason}: served on");
    }
}

#[test]
fn a_command_runs_in_the_tree_with_an_environment_of_its_own() {
    let mut host = Host::greeted();
    std::fs::create_dir(host.path("sub")).unwrap();
    // Cargo sets CARGO_MANIFEST_DIR for the tests: it stands for what the host holds.
    assert!(std::env::var_os("CARGO_MANIFEST_DIR").is_some());
    let mut fields =
        shell(r#"pwd -P; echo "$HOME|$EXTRA|$CARGO_MANIFEST_DIR"; echo bad >&2; exit 3"#);
    fields["cwd"] = json!("sub");
    fields["env"] = json!({"EXTRA": "e"});
    let ran = host.ask("1", "exec", fields);
    let outcome = result(&ran.reply);
    assert_eq!(
        (
            &outcome["exit_code"],
            &outcome["killed"],
            &outcome["timed_out"]
        ),
        (&json!(3), &json!(false), &json!(false))
    );
    assert_eq!(ran.stderr, "bad\n");
    let dir = host.dir.path().display();
    assert_eq!(ran.stdout, format!("{dir}/sub\n{dir}|e|\n"));

    let argv = json!({"argv": ["cosmo-no-such-program"]});
    assert_eq!(host.code("2", "exec", argv), "exec_failed");
    let argv = json!({"argv": ["/bin/sh", "-c", "kill -TERM $$"]});
    let ended = host.ok("3", "exec", argv);
    assert_eq!(
        (&ended["exit_code"], &ended["signal"], &ended["killed"]),
        (&json!(-1), &json!("terminated"), &json!(false))
    );
}

#[test]
fn output_streams_while_the_command_runs() {
    let mut host = Host::greeted();
    host.send(json!({"id": "1", "op": "exec", "argv": [
        "/bin/sh", "-c", "echo ready; while [ ! -e go ]; do sleep 0.01; done; echo done"
    ]}));
    assert_eq!(data(&host.next()), b"ready\n");
    std::fs::write(host.path("go"), "").unwrap();
    assert_eq!(data(&host.next()), b"done\n");
    result(&host.next());
}

#[test]
fn output_past_its_limit_is_dropped_and_said_so() {
    let mut host = Host::greeted();
    let mut fields = shell("head -c 200000 /dev/zero; echo small >&2");
    fields["max_output_bytes"] = json!(100000);
    let ran = host.ask("1", "exec", fields);
    let outcome = result(&ran.reply);
    assert_eq!(
        (
            &outcome["exit_code"],
            &outcome["stdout_truncated"],
            &outcome["stderr_truncated"]
        ),
        (&json!(0), &json!(true), &json!(false))
    );
    assert_eq!((ran.stdout.len(), ran.stderr.as_str()), (100000, "small\n"));
}

/// The finals of as many requests, by id.
fn finals(host: &mut Host, count: usize) -> HashMap<String, Value> {
    let mut found = HashMap::new();
    while found.len() < count {
        let reply = host.next();
        if reply["type"] == "final" {
            found.insert(reply["id"].as_str().unwrap().to_string(), reply);
        }
    }
    found
}

fn first_pid(reply: &Value) -> i32 {
    pids(&String::from_utf8(data(reply)).unwrap())[0]
}

#[test]
fn nothing_that_a_command_started_is_left_behind() {
    let mut host = Host::greeted();

    // Out of time.
    let mut fields = shell("sleep 100 & echo $!; wait");
    fields["timeout_ms"] = json!(5000);
    let ran = host.ask("1", "exec", fields);
    let outcome = result(&ran.reply);
    assert_eq!(
        (
            &outcome["timed_out"],
            &outcome["killed"],
            &outcome["signal"]
        ),
        (&json!(true), &json!(false), &json!("killed"))
    );
    gone(pids(&ran.stdout)[0]);

    // In a process group of its own, as the command that timeout runs is.
    let mut fields = shell("timeout 100 sh -c 'echo $$; exec sleep 100'");
    fields["timeout_ms"] = json!(5000);
    let ran = host.ask("timeout", "exec", fields);
    assert_eq!(result(&ran.reply)["timed_out"], true);
    gone(pids(&ran.stdout)[0]);

    // In a session of its own, as a daemon is.
    let ran = host.ask(
        "daemon",
        "exec",
        shell("setsid sleep 100 >/dev/null 2>&1 & echo $!"),
    );
    assert_eq!(result(&ran.reply)["exit_code"], 0);
    gone(pids(&ran.stdout)[0]);

    // Ended, with something still holding its output.
    let ran = host.ask("2", "exec", shell("sleep 100 & echo $!"));
    let outcome = result(&ran.reply);
    assert_eq!(
        (
            &outcome["exit_code"],
            &outcome["timed_out"],
            &outcome["killed"]
        ),
        (&json!(0), &json!(false), &json!(false))
    );
    gone(pids(&ran.stdout)[0]);

    // Killed. The kill has a reply of its own, and the command still has its one.
    host.send(
        json!({"id": "3", "op": "exec", "argv": ["/bin/sh", "-c", "sleep 100 & echo $!; wait"]}),
    );
    let child = first_pid(&host.next());
    host.send(json!({"id": "4", "op": "kill", "target": "3"}));
    let done = finals(&mut host, 2);
    let ran = result(&done["3"]);
    assert_eq!(
        (&ran["killed"], &ran["timed_out"]),
        (&json!(true), &json!(false))
    );
    assert_eq!(result(&done["4"]), json!({"killed": true}));
    gone(child);

    assert_eq!(
        host.ok("5", "kill", json!({"target": "3"})),
        json!({"killed": false})
    );
}

/// What an ended command left in its group or session, which holds no pipe of its.
#[test]
fn what_an_ended_command_left_in_its_group_or_session_is_killed() {
    let mut host = Host::greeted();
    let ran = host.ask(
        "1",
        "exec",
        shell("sleep 100 >/dev/null 2>&1 & echo $!; setsid sleep 100 >/dev/null 2>&1 & echo $!"),
    );
    assert_eq!(result(&ran.reply)["exit_code"], 0);
    let left = pids(&ran.stdout);
    assert_eq!(left.len(), 2);
    left.into_iter().for_each(gone);
}

/// A name with a space and a bracket, and no mark in the environment: only the session, read past
/// the name in /proc, tells that the command left it.
#[test]
fn a_child_whose_name_holds_spaces_and_brackets_is_killed() {
    let mut host = Host::greeted();
    let ran = host.ask(
        "1",
        "exec",
        shell("cp /bin/sleep 'a) Z 1'; env -i './a) Z 1' 100 >/dev/null 2>&1 & echo $!"),
    );
    assert_eq!(result(&ran.reply)["exit_code"], 0);
    gone(pids(&ran.stdout)[0]);
}

#[test]
fn a_host_that_goes_away_takes_the_commands_with_it() {
    let mut host = Host::greeted();
    host.send(
        json!({"id": "1", "op": "exec", "argv": ["/bin/sh", "-c", "echo $$; exec sleep 100"]}),
    );
    let leader = first_pid(&host.next());
    host.close();
    gone(leader);
    host.served().unwrap();
}

#[test]
fn a_request_that_cannot_be_taken_is_answered_or_ends_the_connection() {
    let mut host = Host::greeted();
    for (at, mut request) in [
        json!({"op": "frobnicate"}),
        json!({"op": 5}),
        json!({}),
        json!({"op": "read", "path": "a", "extra": true}),
        json!({"op": "read", "path": "a", "limit": (1 << 20) + 1}),
        json!({"op": "write", "path": "a", "expect_hash": "absent"}),
        json!({"op": "write", "path": "a", "data_b64": "", "expect_hash": ""}),
        json!({"op": "exec", "argv": []}),
        json!({"op": "exec", "argv": ["true"], "env": {"A=B": "c"}}),
        json!({"op": "exec", "argv": ["true"], "timeout_ms": -1}),
        json!({"op": "kill"}),
        json!({"op": "stat", "Path": "."}),
        json!({"op": "kill", "Target": "x"}),
    ]
    .into_iter()
    .enumerate()
    {
        let id = format!("bad{at}");
        request["id"] = json!(id);
        host.send(request.clone());
        assert_eq!(code(&host.finish(&id).reply), "bad_request", "{request}");
    }

    // A field that is named twice.
    host.raw(br#"{"id":"twice","op":"stat","op":"stat","path":"."}"#);
    assert_eq!(code(&host.finish("twice").reply), "bad_request");

    host.raw(b"not json");
    assert!(matches!(host.served(), Err(ServeError::Protocol(_))));
}

fn fill(host: &mut Host) {
    for at in 0..MAX_RUNNING {
        host.send(json!({"id": format!("busy{at}"), "op": "exec", "argv": [
            "/bin/sh", "-c", "echo up; while [ ! -e go ]; do sleep 0.01; done"
        ]}));
    }
    for _ in 0..MAX_RUNNING {
        assert_eq!(host.next()["type"], "stdout");
    }
}

/// Lets the commands of `fill` end and gives the answers to them and to as many others.
fn release(host: &mut Host, others: usize) -> HashMap<String, Value> {
    std::fs::write(host.path("go"), "").unwrap();
    finals(host, MAX_RUNNING + others)
}

#[test]
fn requests_past_those_that_run_wait_their_turn() {
    let mut host = Host::greeted();
    fill(&mut host);
    host.send(json!({"id": "waits", "op": "stat", "path": "."}));
    host.send(json!({"id": "dropped", "op": "stat", "path": "."}));
    host.send(json!({"id": "kill", "op": "kill", "target": "dropped"}));

    let answered = finals(&mut host, 2);
    assert_eq!(result(&answered["kill"]), json!({"killed": true}));
    assert_eq!(code(&answered["dropped"]), "killed");
    let answered = release(&mut host, 1);
    result(&answered["waits"]);
}

#[test]
fn a_request_past_those_that_are_held_is_refused_as_busy() {
    let mut host = Host::greeted();
    fill(&mut host);
    for at in 0..MAX_HELD - MAX_RUNNING {
        host.send(json!({"id": format!("waits{at}"), "op": "stat", "path": "."}));
    }
    assert_eq!(host.code("over", "stat", json!({"path": "."})), "busy");
    assert_eq!(
        host.ok("kill", "kill", json!({"target": "over"})),
        json!({"killed": false})
    );
    for reply in release(&mut host, MAX_HELD - MAX_RUNNING).values() {
        result(reply);
    }
}

#[test]
fn held_frames_are_bounded_in_bytes() {
    let mut host = Host::greeted();
    fill(&mut host);
    // Nine of these fit beside the commands, and ten do not.
    let large = "a".repeat(7 << 20);
    for at in 0..9 {
        host.send(json!({"id": format!("large{at}"), "op": "stat", "path": large}));
    }
    assert_eq!(host.code("over", "stat", json!({"path": large})), "busy");
    let answered = release(&mut host, 9);
    for at in 0..9 {
        assert_eq!(code(&answered[&format!("large{at}")]), "bad_request");
    }
    // What was held is let go.
    for at in 0..10 {
        let id = format!("after{at}");
        assert_eq!(
            host.code(&id, "stat", json!({"path": large})),
            "bad_request"
        );
    }
}

#[test]
fn an_id_is_free_once_its_answer_is_seen() {
    let mut host = Host::greeted();
    for _ in 0..200 {
        host.ok("same", "stat", json!({"path": "."}));
    }
}

#[test]
fn a_hello_may_say_more() {
    let mut host = Host::start();
    host.send(json!({"type": "hello", "v": VERSION, "token": TOKEN, "client": "later"}));
    assert_eq!(host.next(), json!({"type": "hello", "v": VERSION}));
}

#[test]
fn a_requests_id_and_op_are_found_among_its_other_fields() {
    let mut host = Host::greeted();
    host.raw(br#" {"argv":["/bin/sh","-c",":","a\"}]\\"] , "env":{"A":"{\\","id":"}"},"timeout_ms":5000,"id":"n","op":"exec"} "#);
    result(&host.finish("n").reply);
    // One that names itself but cannot be parsed is told so.
    host.raw(br#"{"id":"b","op":"stat","path":tru}"#);
    assert_eq!(code(&host.finish("b").reply), "bad_request");
}

#[test]
fn a_frame_that_is_no_request_ends_the_connection() {
    for frame in [
        "",
        "[]",
        "{",
        r#"{"id":"1""#,
        r#"{"id":"1","op":}"#,
        r#"{"id":"1"} {}"#,
        r#"{"id":"1",}"#,
        r#"{"ID":"1","op":"stat"}"#,
        r#"{"id":1,"op":"stat"}"#,
        r#"{"id":"1","path":""#,
    ] {
        let mut host = Host::greeted();
        host.raw(frame.as_bytes());
        assert!(host.served().is_err(), "{frame:?}: served on");
    }
}

#[test]
fn an_id_that_is_in_use_ends_the_connection() {
    let mut host = Host::greeted();
    let request = json!({"id": "1", "op": "exec", "argv": ["sleep", "100"]});
    host.send(request.clone());
    host.send(request);
    assert!(matches!(host.served(), Err(ServeError::Protocol(_))));
}

#[test]
fn a_frame_that_is_too_long_ends_the_connection() {
    let mut host = Host::greeted();
    host.write_input(&(MAX_REQUEST_FRAME as u32 + 1).to_be_bytes())
        .unwrap();
    assert!(matches!(host.served(), Err(ServeError::FrameTooLarge)));
}

#[test]
fn a_frame_that_is_cut_short_ends_the_connection() {
    let mut host = Host::greeted();
    host.write_input(b"\0\0\0\x0aabc").unwrap();
    host.close();
    assert!(matches!(host.served(), Err(ServeError::CutShort)));
}

/// An output that takes the hello and then nothing until it is released, when it fails.
struct Stalled {
    taken: usize,
    released: Arc<(Mutex<bool>, Condvar)>,
}

impl Write for Stalled {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        self.taken += 1;
        if self.taken == 1 {
            return Ok(bytes.len());
        }
        let (released, told) = &*self.released;
        drop(told.wait_while(released.lock().unwrap(), |released| !*released));
        Err(io::ErrorKind::BrokenPipe.into())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

#[test]
fn a_stalled_host_does_not_hold_up_a_kill_or_a_shutdown() {
    let dir = TempDir::new();
    let mut server = Server::new(dir.path(), TOKEN).unwrap();
    server.patience = Duration::from_millis(100);
    let stopper = server.stopper();
    let released = Arc::new((Mutex::new(false), Condvar::new()));
    let output = Stalled {
        taken: 0,
        released: Arc::clone(&released),
    };
    let (requests, mut input) = io::pipe().unwrap();
    let (served_to, served) = std::sync::mpsc::channel();
    thread::spawn(move || served_to.send(server.serve(requests, output)));

    let mut send = |payload: String| {
        let mut frame = (payload.len() as u32).to_be_bytes().to_vec();
        frame.extend(payload.into_bytes());
        input.write_all(&frame).unwrap();
    };
    let started = |name: &str| {
        for _ in 0..1000 {
            match std::fs::read_to_string(dir.path().join(name)) {
                Ok(data) if data.ends_with('\n') => return pids(&data)[0],
                _ => thread::sleep(Duration::from_millis(10)),
            }
        }
        panic!("{name} did not start");
    };
    let sleeper = |id: &str| {
        json!({"id": id, "op": "exec", "argv": ["/bin/sh", "-c", format!("echo $$ >{id}; exec sleep 100")]})
            .to_string()
    };

    send(json!({"type": "hello", "v": VERSION, "token": TOKEN}).to_string());
    send(sleeper("killed"));
    send(sleeper("left"));
    let (killed, left) = (started("killed"), started("left"));

    // Its answer stays where it is written.
    send(r#"{"id":"stuck","op":"stat","path":"."}"#.into());
    send(r#"{"id":"nothing","op":"kill","target":"gone"}"#.into());
    send(r#"{"id":"more","op":"stat","path":"."}"#.into());
    send(r#"{"id":"kill","op":"kill","target":"killed"}"#.into());
    gone(killed);

    stopper.stop();
    let done = served
        .recv_timeout(Duration::from_secs(10))
        .expect("did not shut down");
    assert!(matches!(done, Err(ServeError::Stopped)), "{done:?}");
    gone(left);
    // Lets go of what is still writing.
    *released.0.lock().unwrap() = true;
    released.1.notify_all();
}

fn start_job(host: &mut Host, script: &str, extra: Value) -> String {
    let mut request = shell(script);
    for (name, value) in extra.as_object().unwrap() {
        request[name] = value.clone();
    }
    host.ok("start", "job_start", request)["job"]
        .as_str()
        .unwrap()
        .to_string()
}

fn wait_job(host: &mut Host, job: &str, mut fields: Value) -> (Value, String) {
    fields["job"] = json!(job);
    let answered = host.ask("wait", "job_wait", fields);
    (result(&answered.reply), answered.stdout)
}

#[test]
fn a_job_runs_on_after_its_start_and_is_read_in_pieces() {
    let mut host = Host::greeted();
    let job = start_job(
        &mut host,
        "echo one; while [ ! -e go ]; do sleep 0.01; done; echo two; exit 3",
        json!({}),
    );

    // A wait that runs out leaves the job as it is.
    let (first, out) = wait_job(&mut host, &job, json!({"timeout_ms": 500}));
    assert_eq!(
        (first["state"].as_str(), out.as_str()),
        (Some("running"), "one\n")
    );
    assert_eq!(
        (&first["stdout_next"], &first["more"]),
        (&json!(4), &json!(false))
    );
    assert!(first.get("exit_code").is_none());
    std::fs::write(host.path("go"), "").unwrap();
    let (second, out) = wait_job(
        &mut host,
        &job,
        json!({"timeout_ms": 20000, "stdout_from": 4}),
    );
    assert_eq!(
        (&second["state"], &second["exit_code"]),
        (&json!("exited"), &json!(3))
    );
    assert_eq!((out.as_str(), &second["stdout_next"]), ("two\n", &json!(8)));
    // The output is still there, and can be read a few bytes at a time. An ended job says so while
    // there is still output to read.
    let (third, out) = wait_job(&mut host, &job, json!({"max_output_bytes": 5}));
    assert_eq!(out, "one\nt");
    assert_eq!(
        (
            &third["more"],
            &third["state"],
            &third["exit_code"],
            &third["stdout_next"]
        ),
        (&json!(true), &json!("exited"), &json!(3), &json!(5))
    );
}

#[test]
fn a_job_that_runs_out_of_time_or_is_killed_leaves_nothing() {
    let mut host = Host::greeted();

    let job = start_job(
        &mut host,
        "sleep 100 & echo $!; wait",
        json!({"timeout_ms": 5000}),
    );
    let (ended, out) = wait_job(&mut host, &job, json!({"timeout_ms": 20000}));
    assert_eq!(
        (&ended["state"], &ended["timed_out"], &ended["killed"]),
        (&json!("exited"), &json!(true), &json!(false))
    );
    gone(pids(&out)[0]);

    let job = start_job(
        &mut host,
        "setsid sleep 100 >/dev/null 2>&1 & echo $!; exec sleep 100",
        json!({}),
    );
    let (going, out) = wait_job(&mut host, &job, json!({"timeout_ms": 1000}));
    assert_eq!(going["state"], "running");
    let daemon = pids(&out)[0];
    let done = host.ok("kill", "job_kill", json!({"job": job}));
    assert_eq!(
        (&done["ended_it"], &done["killed"]),
        (&json!(true), &json!(true))
    );
    gone(daemon);
    assert_eq!(
        host.ok("again", "job_kill", json!({"job": job}))["ended_it"],
        false
    );
    for op in ["job_kill", "job_wait"] {
        assert_eq!(
            host.code("unknown", op, json!({"job": "job-0"})),
            "not_found"
        );
    }
}

#[test]
fn killing_a_wait_leaves_the_job_and_a_host_that_goes_takes_it() {
    let mut host = Host::greeted();
    let job = start_job(&mut host, "echo $$; exec sleep 100", json!({}));
    host.send(json!({"id": "w", "op": "job_wait", "job": job, "timeout_ms": 100000}));
    let leader = first_pid(&host.next());
    host.send(json!({"id": "k", "op": "kill", "target": "w"}));
    let done = finals(&mut host, 2);
    assert_eq!(result(&done["w"])["state"], "running");
    assert!(running(leader), "the job ended with the wait");
    host.close();
    gone(leader);
    host.served().unwrap();
}

#[test]
fn a_wait_ends_when_an_answer_is_full() {
    let mut host = Host::greeted();
    let job = start_job(&mut host, "printf abcd; exec sleep 100", json!({}));
    // Exactly as much as one answer holds, with nothing after it.
    let fields = json!({"timeout_ms": 600000, "max_output_bytes": 4});
    let (waited, out) = wait_job(&mut host, &job, fields);
    assert_eq!(
        (waited["state"].as_str(), out.as_str(), &waited["more"]),
        (Some("running"), "abcd", &json!(false))
    );
    host.ok("k", "job_kill", json!({"job": job}));
}

#[test]
fn a_job_is_its_owners_alone() {
    let mut host = Host::greeted();
    let job = start_job(&mut host, "exec sleep 100", json!({"owner": "mine"}));
    for op in ["job_wait", "job_kill"] {
        for owner in ["", "another"] {
            let fields = json!({"job": job, "owner": owner});
            assert_eq!(
                host.code("other", op, fields),
                "not_found",
                "{op} as {owner:?}"
            );
        }
    }
    let done = host.ok("mine", "job_kill", json!({"job": job, "owner": "mine"}));
    assert_eq!(done["ended_it"], true);
}

#[test]
fn only_so_many_wait_at_once() {
    let mut host = Host::greeted();
    let job = start_job(&mut host, "exec sleep 100", json!({}));
    // One more than there are places. Whichever of them finds none is answered at once, though it
    // asked to wait as long as the others.
    for at in 0..=MAX_WAITING {
        host.send(
            json!({"id": format!("w{at}"), "op": "job_wait", "job": job, "timeout_ms": 100000}),
        );
    }
    let over = host.next();
    assert_eq!(result(&over)["state"], "running");
    host.send(json!({"id": "k", "op": "job_kill", "job": job}));
    for _ in 0..=MAX_WAITING {
        let reply = host.next();
        result(&reply);
        assert_ne!(reply["id"], over["id"]);
    }
}

#[test]
fn old_output_and_old_jobs_are_let_go() {
    let mut host = Host::greeted();
    let job = start_job(
        &mut host,
        "head -c 3000000 /dev/zero | tr '\\0' x; echo end",
        json!({}),
    );
    loop {
        let fields = json!({"timeout_ms": 20000, "stdout_from": 3_000_000});
        if wait_job(&mut host, &job, fields).0["state"] == "exited" {
            break;
        }
    }
    let (ended, out) = wait_job(&mut host, &job, json!({"max_output_bytes": MAX_JOB_OUTPUT}));
    assert_eq!(ended["stdout_lost"], 3_000_004 - JOB_BUFFER);
    assert_eq!(out.len(), JOB_BUFFER);
    assert!(out.ends_with("xend\n"));

    let ids: Vec<String> = (0..MAX_RUNNING_JOBS)
        .map(|_| start_job(&mut host, "exec sleep 100", json!({})))
        .collect();
    assert_eq!(host.code("over", "job_start", shell("true")), "busy");
    for id in ids {
        host.ok("k", "job_kill", json!({"job": id}));
    }
    for _ in 0..MAX_ENDED_JOBS {
        let next = start_job(&mut host, "true", json!({}));
        wait_job(&mut host, &next, json!({"timeout_ms": 20000}));
    }
    assert_eq!(
        host.code("first", "job_wait", json!({"job": job})),
        "not_found",
        "the oldest job was kept"
    );
}
