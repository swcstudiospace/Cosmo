//! omp-sandbox CLI (thin, for humans). The Rust wrapper uses the omp-sandbox-core binary directly.
//!   omp-sandbox up                         boot broker + tier + agentOS VM + GSD, print the up report, then down
//!   omp-sandbox run <plan|execute> <gsd-command> <task-file>   one stage end to end (auto-answers questions with the recommended option)
//! Port of src/cli.ts.
use std::sync::{Arc, Mutex};

use omp_sandbox_core::core::{Core, UpOpts};
use omp_sandbox_core::omp_rpc::AnswerInput;
use serde_json::json;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let cmd = args.first().map(|s| s.as_str()).unwrap_or("");
    let core = Core::shared();
    let result = run(&core, cmd, &args[1.min(args.len())..]);
    {
        let down = Core::down_core(&core);
        eprintln!("{}", serde_json::to_string(&down.to_json()).unwrap());
    }
    if let Err(e) = result {
        eprintln!("omp-sandbox: {e}");
        std::process::exit(1);
    }
}

fn run(
    core: &Arc<Mutex<Core>>,
    cmd: &str,
    rest: &[String],
) -> Result<(), Box<dyn std::error::Error>> {
    let up = Core::up_shared(core, &UpOpts::from_json(&json!({})))?;
    eprintln!("{}", serde_json::to_string_pretty(&up).unwrap());
    if cmd == "run" {
        let stage = rest.first().cloned().unwrap_or_default();
        let gsd_command = rest.get(1).cloned().unwrap_or_default();
        let file = rest.get(2).cloned().unwrap_or_default();
        let task = std::fs::read_to_string(&file)?;
        // Auto-answer questions with the recommended option (empty AnswerInput); a confirm needs an explicit yes.
        let core2 = core.clone();
        core.lock()
            .unwrap()
            .events
            .on(Arc::new(move |e: serde_json::Value| {
                eprintln!("{}", serde_json::to_string(&e).unwrap());
                if e.get("event").and_then(|x| x.as_str()) == Some("question") {
                    let stage_id = e
                        .get("stageId")
                        .and_then(|x| x.as_str())
                        .unwrap_or("")
                        .to_string();
                    let request_id = e
                        .get("requestId")
                        .and_then(|x| x.as_str())
                        .unwrap_or("")
                        .to_string();
                    let selected = (e.get("method").and_then(|x| x.as_str()) == Some("confirm"))
                        .then(|| vec!["yes".to_string()]);
                    let _ = core2.lock().unwrap().answer(
                        &stage_id,
                        &request_id,
                        &AnswerInput {
                            selected,
                            ..Default::default()
                        },
                    );
                }
            }));
        let started = Core::run_stage(
            core,
            &json!({"stage": stage, "gsdCommand": gsd_command, "task": task}),
        )?;
        let stage_id = started
            .get("stageId")
            .and_then(|x| x.as_str())
            .unwrap_or("")
            .to_string();
        // Wait for stage_done for this stage.
        let (done_tx, done_rx) = std::sync::mpsc::channel::<()>();
        let want = stage_id.clone();
        core.lock()
            .unwrap()
            .events
            .on(Arc::new(move |e: serde_json::Value| {
                if e.get("event").and_then(|x| x.as_str()) == Some("stage_done")
                    && e.get("stageId").and_then(|x| x.as_str()) == Some(want.as_str())
                {
                    let _ = done_tx.send(());
                }
            }));
        // Poll status alongside the event: a fast-failing stage can emit stage_done
        // before this listener is registered (run_stage spawns the drive thread first),
        // and waiting on the channel alone would hang forever. (Review F-26.)
        let result = loop {
            let s = core.lock().unwrap().status(Some(&stage_id))?;
            let st = s.get("status").and_then(|x| x.as_str()).unwrap_or("");
            if ["completed", "failed", "aborted"].contains(&st) {
                break s;
            }
            if done_rx
                .recv_timeout(std::time::Duration::from_millis(500))
                .is_ok()
            {
                break core.lock().unwrap().status(Some(&stage_id))?;
            }
        };
        println!("{}", serde_json::to_string_pretty(&result).unwrap());
        // A failed or aborted stage does not throw; scripts must still see a nonzero exit.
        // Return the failure instead of process::exit(1) here: main() runs the down_core
        // teardown before exiting, and exit() would bypass it, leaking the sandbox.
        // (Review F-14; the TS CLI used process.exitCode with a finally-block down.)
        if result.get("status").and_then(|x| x.as_str()) != Some("completed") {
            return Err(format!("stage {stage_id} did not complete").into());
        }
    }
    Ok(())
}
