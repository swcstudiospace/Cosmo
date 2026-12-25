//! Newline-JSON stdio protocol between the Rust wrapper and the core.
//! in : {"id":"1","op":"up"|"run_gsd_stage"|"answer_question"|"sandbox_status"|"abort"|"run_check"|"export_commits"|"down","args":{...}}
//! out: {"id":"1","ok":true,"result":...} | {"id":"1","ok":false,"error":"...","code":"stale_answer"|"path_refused"?}
//!      {"event":"question"|"stage_done"|"fallback",...}   (unsolicited)
//! Port of src/core/server.ts. The Rust Anda wrapper launches this binary
//! (crates/omp-sandbox-anda/src/core_child.rs) instead of the TS file.
use std::io::{BufRead, Write};
use std::sync::{Arc, Mutex};

use serde_json::{json, Value};

use crate::core::{Core, UpOpts};
use crate::omp_rpc::{AnswerInput, StaleAnswerError};
use crate::paths::PathRefused;

/// Pure failure mapping for the protocol: a refused path is distinguishable from a stale answer and from any other failure.
pub fn error_reply(e: &(dyn std::error::Error + 'static)) -> Value {
    let code = if e.downcast_ref::<PathRefused>().is_some() {
        "path_refused"
    } else if e.downcast_ref::<StaleAnswerError>().is_some() {
        "stale_answer"
    } else {
        "error"
    };
    json!({"ok": false, "error": format!("{e}"), "code": code})
}

pub fn error_reply_str(msg: &str, code: &str) -> Value {
    json!({"ok": false, "error": msg, "code": code})
}

/// Map a boxed error from a Core call onto the wire reply, preserving the PathRefused /
/// StaleAnswerError distinction through the Box (downcast on the Box itself).
#[allow(clippy::borrowed_box)] // downcast on the Box itself, as documented above
pub fn error_reply_boxed(e: &Box<dyn std::error::Error>) -> Value {
    error_reply(e.as_ref())
}

fn handle(core: &Arc<Mutex<Core>>, req: &Value) -> Result<Value, Box<dyn std::error::Error>> {
    let a = req.get("args").cloned().unwrap_or(json!({}));
    // Set by the Rust Anda layer after it verified the signed envelope (via/caller principal).
    if let Some(access) = req.get("access") {
        let mut g = core.lock().unwrap();
        g.access = Some(
            json!({"via": access.get("via").map(string_of), "caller": access.get("caller").map(string_of)}),
        );
    }
    let op = req.get("op").and_then(|x| x.as_str()).unwrap_or("");
    match op {
        "up" => Core::up_shared(core, &UpOpts::from_json(&a)),
        "run_gsd_stage" => {
            let args = json!({
                "stage": a.get("stage"), "gsdCommand": a.get("gsd_command"), "task": a.get("task"),
                "thinking": a.get("thinking"), "model": a.get("model"), "plan": a.get("plan"),
                "fallbackPlan": if a.get("fallback_plan").is_some() { a.get("fallback_plan").cloned().unwrap() } else { Value::Null },
                "fallbackModel": a.get("fallback_model").cloned().unwrap_or(Value::Null),
            });
            // fallbackPlan must distinguish "absent" (keep route default) from null (no fallback):
            let mut args = args;
            if a.get("fallback_plan").is_none() {
                args.as_object_mut().unwrap().remove("fallbackPlan");
            }
            if a.get("fallback_model").is_none() {
                args.as_object_mut().unwrap().remove("fallbackModel");
            }
            Core::run_stage(core, &args)
        }
        "answer_question" => {
            let input = AnswerInput::from_json(
                &json!({"selected": a.get("selected"), "text": a.get("text"), "perQuestion": a.get("per_question")}),
            );
            core.lock().unwrap().answer(
                a.get("stage_id").and_then(|x| x.as_str()).unwrap_or(""),
                a.get("request_id").and_then(|x| x.as_str()).unwrap_or(""),
                &input,
            )
        }
        "sandbox_status" => core
            .lock()
            .unwrap()
            .status(a.get("stage_id").and_then(|x| x.as_str())),
        "abort" => Core::abort_stage(
            core,
            a.get("stage_id").and_then(|x| x.as_str()).unwrap_or(""),
        ),
        "run_check" => {
            let args = json!({"argv": a.get("argv"), "cwd": a.get("cwd"), "timeout_ms": a.get("timeout_ms"), "label": a.get("label")});
            Core::run_check(core, &args)
        }
        "export_commits" => {
            let args = json!({"includeDirty": a.get("include_dirty").and_then(|x| x.as_bool()).unwrap_or(false)});
            Core::export_commits(core, &args)
        }
        // Terminal: the server exits after replying.
        "down" => Ok(Core::shutdown(core).to_json()),
        other => Err(format!("unknown op {other}").into()),
    }
}

fn string_of(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Null => String::new(),
        other => other.to_string(),
    }
}

/// Run one request and write its reply.
fn serve(core: &Arc<Mutex<Core>>, req: &Value, write_line: &dyn Fn(&Value)) {
    let id = req.get("id").cloned().unwrap_or(Value::Null);
    // A panic must still be answered: the client waits on this id with no timeout.
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| handle(core, req)))
        .unwrap_or_else(|_| Err("request panicked (see stderr)".into()));
    match result {
        Ok(result) => write_line(&json!({"id": id, "ok": true, "result": result})),
        Err(e) => {
            let mut reply = error_reply_boxed(&e);
            reply["id"] = id;
            write_line(&reply);
        }
    }
}

/// Wait, at most `limit`, for requests in flight (each holds a clone of `replies`) to be answered.
fn flush(replies: &Arc<()>, limit: std::time::Duration) {
    let until = std::time::Instant::now() + limit;
    while Arc::strong_count(replies) > 1 && std::time::Instant::now() < until {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
}

static TERM_FLAG: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

extern "C" fn on_term_signal(_sig: i32) {
    TERM_FLAG.store(true, std::sync::atomic::Ordering::SeqCst);
}

/// Run the stdio protocol server on stdin/stdout (the binary's main).
pub fn run_server() {
    let core = Core::shared();
    // The TS server ran core.down() on SIGTERM/SIGINT before exiting; without a handler a
    // direct terminate orphaned the sandbox tier, the VM and the broker. A watchdog thread
    // polls the flag (the handler itself only sets it) and runs the same teardown as the
    // stdin-close path. (Review F-24.)
    unsafe {
        libc::signal(libc::SIGTERM, on_term_signal as extern "C" fn(i32) as usize);
        libc::signal(libc::SIGINT, on_term_signal as extern "C" fn(i32) as usize);
    }
    {
        let core = core.clone();
        std::thread::spawn(move || loop {
            std::thread::sleep(std::time::Duration::from_millis(200));
            if TERM_FLAG.load(std::sync::atomic::Ordering::SeqCst) {
                let _ = Core::shutdown(&core);
                std::process::exit(0);
            }
        });
    }
    let out_lock = Arc::new(Mutex::new(()));
    let out_lock2 = out_lock.clone();
    let write_line = move |v: &Value| {
        let _g = out_lock2.lock().unwrap();
        let mut so = std::io::stdout().lock();
        let _ = writeln!(so, "{}", serde_json::to_string(v).unwrap());
        let _ = so.flush();
    };
    let write_line = Arc::new(write_line);
    {
        let wl = write_line.clone();
        core.lock()
            .unwrap()
            .events
            .on(Arc::new(move |e: Value| wl(&e)));
    }
    write_line(&json!({"event": "ready", "pid": std::process::id()}));
    // One thread per request: a long up, check or export must not delay answers, status, abort or down.
    let replies = Arc::new(());
    // `up` starts processes that outlive the request. bwrap's --die-with-parent fires when the
    // thread that started it exits, so every `up` runs on this one, which lives as long as the server.
    let (ups, queued) = std::sync::mpsc::channel::<(Value, Arc<()>)>();
    {
        let core = core.clone();
        let write_line = write_line.clone();
        std::thread::spawn(move || {
            for (req, _reply) in queued {
                serve(&core, &req, write_line.as_ref());
            }
        });
    }
    let stdin = std::io::stdin();
    for line in stdin.lock().lines() {
        let line = match line {
            Ok(l) => l,
            Err(_) => break,
        };
        if line.trim().is_empty() {
            continue;
        }
        let req: Value = match serde_json::from_str(&line) {
            Ok(v) => v,
            Err(_) => {
                write_line(&json!({"ok": false, "error": "invalid json"}));
                continue;
            }
        };
        let op = req.get("op").and_then(|x| x.as_str());
        if op == Some("down") {
            serve(&core, &req, write_line.as_ref());
            flush(&replies, std::time::Duration::from_secs(5));
            std::process::exit(0);
        }
        let reply = replies.clone();
        if op == Some("up") {
            let _ = ups.send((req, reply));
            continue;
        }
        let core = core.clone();
        let write_line = write_line.clone();
        std::thread::spawn(move || {
            serve(&core, &req, write_line.as_ref());
            drop(reply);
        });
    }
    // Reached only when stdin closes: a `down` op exits the process itself.
    let _ = Core::shutdown(&core);
    flush(&replies, std::time::Duration::from_secs(5));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_request_that_panics_is_still_answered() {
        let core = Core::shared();
        let poisoner = core.clone();
        let _ = std::thread::spawn(move || {
            let _g = poisoner.lock().unwrap();
            panic!("poison the core lock");
        })
        .join();
        let replies = Mutex::new(Vec::new());
        serve(&core, &json!({"id": "7", "op": "sandbox_status"}), &|v| {
            replies.lock().unwrap().push(v.clone())
        });
        let replies = replies.into_inner().unwrap();
        assert_eq!(replies.len(), 1);
        assert_eq!(
            (&replies[0]["id"], &replies[0]["ok"]),
            (&json!("7"), &json!(false))
        );
    }
}
