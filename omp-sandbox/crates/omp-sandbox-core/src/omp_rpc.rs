//! omp RPC client: drives `omp --mode rpc` (newline-delimited JSON over stdio) through whatever
//! exec channel the sandbox tier provides. One client = one omp session.
//! Port of src/core/omp-rpc.ts.
//! Protocol facts (omp 18.8.4, src/modes/rpc/rpc-types.ts):
//!   in : {id,type:"prompt",message} | {type:"set_ask_dialog",enabled} | {type:"abort"} | {type:"get_state"}
//!        {type:"get_available_commands"} | {type:"extension_ui_response",id,answers|value|confirmed|cancelled}
//!   out: {type:"response",command,success,...} | {type:"prompt_result",id,status,agentInvoked,sessionSettled}
//!        {type:"extension_ui_request",id,method:"ask"|"select"|"confirm"|"input"|"notify"|...} | session events
use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use serde_json::{json, Value};

use crate::config::random_hex;
use crate::util::StdioProc;

pub type RpcFrame = Value;

#[derive(Debug, Clone)]
pub struct PendingQuestion {
    pub request_id: String,
    pub method: String,
    pub questions: Option<Value>,
    pub title: Option<String>,
    pub options: Option<Vec<String>>,
    pub asked_at: u64,
}

#[derive(Debug, Clone, Default)]
pub struct AnswerInput {
    pub selected: Option<Vec<String>>,
    pub text: Option<String>,
    pub per_question: Option<HashMap<String, AnswerInput>>,
}

impl AnswerInput {
    pub fn from_json(v: &Value) -> AnswerInput {
        let mut a = AnswerInput::default();
        if let Some(s) = v.get("selected").and_then(|x| x.as_array()) {
            a.selected = Some(
                s.iter()
                    .filter_map(|x| x.as_str().map(|s| s.to_string()))
                    .collect(),
            );
        }
        if let Some(t) = v.get("text").and_then(|x| x.as_str()) {
            a.text = Some(t.to_string());
        }
        if let Some(pq) = v.get("perQuestion").and_then(|x| x.as_object()) {
            a.per_question = Some(
                pq.iter()
                    .map(|(k, val)| (k.clone(), AnswerInput::from_json(val)))
                    .collect(),
            );
        }
        a
    }
    pub fn to_json(&self) -> Value {
        let mut m = serde_json::Map::new();
        if let Some(s) = &self.selected {
            m.insert("selected".into(), json!(s));
        }
        if let Some(t) = &self.text {
            m.insert("text".into(), json!(t));
        }
        if let Some(pq) = &self.per_question {
            m.insert(
                "perQuestion".into(),
                Value::Object(pq.iter().map(|(k, v)| (k.clone(), v.to_json())).collect()),
            );
        }
        Value::Object(m)
    }
}

#[derive(Debug)]
pub struct StaleAnswerError {
    pub request_id: String,
    pub message: String,
}

impl std::fmt::Display for StaleAnswerError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.message)
    }
}
impl std::error::Error for StaleAnswerError {}

impl StaleAnswerError {
    pub fn new(request_id: &str, why: &str) -> StaleAnswerError {
        StaleAnswerError {
            request_id: request_id.to_string(),
            message: format!("stale answer for {request_id}: {why}"),
        }
    }
}

const UI_INPUT_METHODS: [&str; 5] = ["ask", "select", "confirm", "input", "editor"];

type WaiterSlot = Arc<(Mutex<Option<Result<RpcFrame, String>>>, Condvar)>;

#[derive(Default)]
struct ClientState {
    waiters: HashMap<String, WaiterSlot>,
    pending: HashMap<String, PendingQuestion>,
    answered: HashSet<String>,
    models: Vec<String>,
    input_error: Option<String>,
}

pub struct OmpRpcClient {
    pub proc: Arc<StdioProc>,
    pub label: String,
    state: Arc<Mutex<ClientState>>,
    closed_flag: Arc<AtomicBool>,
    exit_code: Arc<Mutex<Option<i32>>>,
    question_cbs: Arc<Mutex<Vec<Arc<dyn Fn(PendingQuestion) + Send + Sync>>>>,
    frame_cbs: Arc<Mutex<Vec<Arc<dyn Fn(RpcFrame) + Send + Sync>>>>,
    question_cancelled_cbs: Arc<Mutex<Vec<Arc<dyn Fn(String) + Send + Sync>>>>,
}

impl OmpRpcClient {
    pub fn new(proc: StdioProc, label: &str) -> Arc<OmpRpcClient> {
        let stdout_rx = proc.take_stdout_rx();
        let _ = proc.take_stderr_rx(); // drained by StdioProc's line thread; stderr events are not consumed by Core
        let proc = Arc::new(proc);
        let client = Arc::new(OmpRpcClient {
            proc: proc.clone(),
            label: label.to_string(),
            state: Arc::new(Mutex::new(ClientState::default())),
            closed_flag: Arc::new(AtomicBool::new(false)),
            exit_code: Arc::new(Mutex::new(None)),
            question_cbs: Arc::new(Mutex::new(Vec::new())),
            frame_cbs: Arc::new(Mutex::new(Vec::new())),
            question_cancelled_cbs: Arc::new(Mutex::new(Vec::new())),
        });
        {
            // TS parity: `closed` tracks the child process's exit, not stdout EOF — a grandchild
            // that inherited the stdout pipe must not keep the session "open" after omp died.
            let c = client.clone();
            let p = proc.clone();
            std::thread::spawn(move || {
                p.wait_exit(None);
                c.on_exit(p.exit_code());
            });
        }
        if let Some(rx) = stdout_rx {
            let c = client.clone();
            std::thread::spawn(move || {
                let mut buf = String::new();
                // StdioProc already splits stdout into lines; each message is one line. The TS
                // client buffered partial lines itself; line-splitting in StdioProc is equivalent
                // for newline-delimited JSON.
                while let Ok(line) = rx.recv() {
                    buf.push_str(&line);
                    let l = buf.trim().to_string();
                    buf.clear();
                    if l.is_empty() {
                        continue;
                    }
                    // A line that is not a frame is noise (TS emitted "noise"; no consumer in Core).
                    if let Ok(f) = serde_json::from_str::<RpcFrame>(&l) {
                        c.route(f);
                    }
                }
                // stdout closed: the process exited (or its pipe broke).
                c.on_exit(proc.exit_code());
            });
        }
        client
    }

    pub fn closed(&self) -> bool {
        self.closed_flag.load(Ordering::SeqCst)
    }

    pub fn exit_code(&self) -> Option<i32> {
        *self.exit_code.lock().unwrap()
    }

    pub fn input_error(&self) -> Option<String> {
        if let Some(e) = self.state.lock().unwrap().input_error.clone() {
            return Some(e);
        }
        self.proc
            .input_error
            .lock()
            .unwrap()
            .clone()
            .map(|m| format!("{}: rpc input pipe failed ({})", self.label, code_of(&m)))
    }

    pub fn models(&self) -> Vec<String> {
        self.state.lock().unwrap().models.clone()
    }

    pub fn pending_questions(&self) -> Vec<PendingQuestion> {
        self.state
            .lock()
            .unwrap()
            .pending
            .values()
            .cloned()
            .collect()
    }

    pub fn on_question(&self, cb: Arc<dyn Fn(PendingQuestion) + Send + Sync>) {
        self.question_cbs.lock().unwrap().push(cb);
    }

    pub fn on_frame(&self, cb: Arc<dyn Fn(RpcFrame) + Send + Sync>) {
        self.frame_cbs.lock().unwrap().push(cb);
    }

    pub fn on_question_cancelled(&self, cb: Arc<dyn Fn(String) + Send + Sync>) {
        self.question_cancelled_cbs.lock().unwrap().push(cb);
    }

    fn on_exit(&self, code: Option<i32>) {
        if self.closed_flag.swap(true, Ordering::SeqCst) {
            return;
        }
        *self.exit_code.lock().unwrap() = code;
        let waiters: Vec<WaiterSlot> = {
            let mut st = self.state.lock().unwrap();
            st.pending.clear();
            st.waiters.drain().map(|(_, v)| v).collect()
        };
        let reason = format!(
            "rpc exited ({})",
            code.map(|c| c.to_string()).unwrap_or_else(|| "null".into())
        );
        for w in waiters {
            settle_slot(&w, Err(reason.clone()));
        }
    }

    fn input_failed(&self, msg: String) {
        {
            let mut st = self.state.lock().unwrap();
            if st.input_error.is_some() || self.closed() {
                return;
            }
            st.input_error = Some(msg.clone());
        }
        let waiters: Vec<WaiterSlot> = {
            let mut st = self.state.lock().unwrap();
            st.pending.clear();
            st.waiters.drain().map(|(_, v)| v).collect()
        };
        for w in waiters {
            settle_slot(&w, Err(msg.clone()));
        }
        self.proc.kill(false);
    }

    fn route(&self, f: RpcFrame) {
        let ftype = f
            .get("type")
            .and_then(|x| x.as_str())
            .unwrap_or("")
            .to_string();
        if ftype == "message_end" || ftype == "message_start" {
            let m = f.get("message").cloned().unwrap_or(Value::Null);
            if m.get("role").and_then(|x| x.as_str()) == Some("assistant")
                && (m.get("model").is_some() || m.get("provider").is_some())
            {
                let key = format!(
                    "{}/{}",
                    m.get("provider").and_then(|x| x.as_str()).unwrap_or("?"),
                    m.get("model").and_then(|x| x.as_str()).unwrap_or("?")
                );
                let mut st = self.state.lock().unwrap();
                if !st.models.contains(&key) {
                    st.models.push(key);
                }
            }
        }
        if ftype == "extension_ui_request" {
            let method = f
                .get("method")
                .and_then(|x| x.as_str())
                .unwrap_or("")
                .to_string();
            if method == "cancel" {
                if let Some(target) = f
                    .get("targetId")
                    .and_then(|x| x.as_str())
                    .map(|s| s.to_string())
                {
                    {
                        let mut st = self.state.lock().unwrap();
                        st.pending.remove(&target);
                        st.answered.insert(target.clone());
                    }
                    for cb in self.question_cancelled_cbs.lock().unwrap().iter() {
                        cb(target.clone());
                    }
                }
            } else if UI_INPUT_METHODS.contains(&method.as_str()) {
                let q = PendingQuestion {
                    request_id: f
                        .get("id")
                        .and_then(|x| x.as_str())
                        .unwrap_or("")
                        .to_string(),
                    method: method.clone(),
                    questions: f.get("questions").cloned(),
                    title: f
                        .get("title")
                        .and_then(|x| x.as_str())
                        .map(|s| s.to_string()),
                    options: f.get("options").and_then(|x| x.as_array()).map(|a| {
                        a.iter()
                            .filter_map(|x| x.as_str().map(|s| s.to_string()))
                            .collect()
                    }),
                    asked_at: crate::config::now_ms(),
                };
                self.state
                    .lock()
                    .unwrap()
                    .pending
                    .insert(q.request_id.clone(), q.clone());
                for cb in self.question_cbs.lock().unwrap().iter() {
                    cb(q.clone());
                }
            }
        }
        let key = if ftype == "prompt_result" {
            Some(format!(
                "prompt_result:{}",
                f.get("id").and_then(|x| x.as_str()).unwrap_or("")
            ))
        } else if ftype == "response" {
            Some(format!(
                "response:{}",
                f.get("id").and_then(|x| x.as_str()).unwrap_or("")
            ))
        } else {
            None
        };
        if let Some(key) = key {
            let slot = self.state.lock().unwrap().waiters.remove(&key);
            if let Some(slot) = slot {
                settle_slot(&slot, Ok(f.clone()));
            }
        }
        for cb in self.frame_cbs.lock().unwrap().iter() {
            cb(f.clone());
        }
    }

    pub fn send(&self, obj: &Value) -> Result<(), String> {
        // A broken input pipe kills the child, so it is reported before "closed".
        if let Some(e) = self.input_error() {
            return Err(e);
        }
        if self.closed() {
            return Err(format!("{}: rpc process is closed", self.label));
        }
        let line = serde_json::to_string(obj).unwrap();
        match self.proc.write_line(&line) {
            Ok(()) => Ok(()),
            Err(e) => {
                let msg = format!("{}: rpc input pipe failed ({})", self.label, code_of(&e));
                self.input_failed(msg.clone());
                Err(msg)
            }
        }
    }

    /// Resolve a still-registered waiter as closed (which clears its timer and rejects its promise).
    fn settle_waiter(&self, key: &str, reason: &str) {
        let slot = self.state.lock().unwrap().waiters.remove(key);
        if let Some(slot) = slot {
            settle_slot(&slot, Err(reason.to_string()));
        }
    }

    pub fn command(&self, typ: &str, extra: Value, timeout_ms: u64) -> Result<RpcFrame, String> {
        let timeout_ms = if timeout_ms == 0 { 30_000 } else { timeout_ms };
        let id = format!("c-{}", random_hex(4));
        let key = format!("response:{id}");
        // Register the waiter before sending (TS registered via #wait first, then sent).
        let slot: WaiterSlot = Arc::new((Mutex::new(None), Condvar::new()));
        self.state
            .lock()
            .unwrap()
            .waiters
            .insert(key.clone(), slot.clone());
        let mut obj = extra.as_object().cloned().unwrap_or_default();
        obj.insert("id".into(), json!(id));
        obj.insert("type".into(), json!(typ));
        if let Err(e) = self.send(&Value::Object(obj)) {
            // Nothing will ever answer: settle the waiter now so its later timeout cannot surface later.
            self.settle_waiter(&key, &e);
            return Err(e);
        }
        let r = self.wait_slot(&key, &slot, timeout_ms)?;
        if r.get("success").and_then(|x| x.as_bool()) == Some(false) {
            let err = r
                .get("error")
                .and_then(|x| x.as_str())
                .map(|s| s.to_string())
                .unwrap_or_else(|| {
                    serde_json::to_string(&r)
                        .unwrap()
                        .chars()
                        .take(300)
                        .collect()
                });
            return Err(format!("{}: {typ} failed: {err}", self.label));
        }
        Ok(r)
    }

    fn wait_slot(&self, key: &str, slot: &WaiterSlot, timeout_ms: u64) -> Result<RpcFrame, String> {
        let (m, cv) = &**slot;
        let mut g = m.lock().unwrap();
        let deadline = if timeout_ms > 0 {
            Some(Instant::now() + Duration::from_millis(timeout_ms))
        } else {
            None
        };
        loop {
            if let Some(r) = g.take() {
                return match r {
                    Ok(f) => Ok(f),
                    Err(reason) => Err(format!("{}: {reason} while waiting for {key}", self.label)),
                };
            }
            let wait = match deadline {
                Some(d) => {
                    let now = Instant::now();
                    if now >= d {
                        self.state.lock().unwrap().waiters.remove(key);
                        return Err(format!("{}: timeout waiting for {key}", self.label));
                    }
                    d - now
                }
                None => Duration::from_millis(100),
            };
            let (g2, _) = cv.wait_timeout(g, wait).unwrap();
            g = g2;
        }
    }

    /// Submit a prompt; resolves with the terminal prompt_result frame.
    pub fn prompt(&self, message: &str) -> Result<RpcFrame, String> {
        let id = format!("p-{}", random_hex(4));
        let done_key = format!("prompt_result:{id}");
        let done_slot: WaiterSlot = Arc::new((Mutex::new(None), Condvar::new()));
        self.state
            .lock()
            .unwrap()
            .waiters
            .insert(done_key.clone(), done_slot.clone());
        let acc_key = format!("response:{id}");
        let acc_slot: WaiterSlot = Arc::new((Mutex::new(None), Condvar::new()));
        self.state
            .lock()
            .unwrap()
            .waiters
            .insert(acc_key.clone(), acc_slot.clone());
        let send_result = self.send(&json!({"id": id, "type": "prompt", "message": message}));
        if let Err(e) = send_result {
            self.settle_waiter(&done_key, &e);
            self.settle_waiter(&acc_key, &e);
            return Err(e);
        }
        match self.wait_slot(&acc_key, &acc_slot, 60_000) {
            Ok(acc) => {
                if acc.get("success").and_then(|x| x.as_bool()) == Some(false) {
                    let err = acc.get("error").and_then(|x| x.as_str()).unwrap_or("");
                    self.settle_waiter(&done_key, &format!("prompt rejected: {err}"));
                    return Err(format!("{}: prompt rejected: {err}", self.label));
                }
            }
            Err(e) => {
                self.settle_waiter(&done_key, &e);
                self.settle_waiter(&acc_key, &e);
                return Err(e);
            }
        }
        self.wait_slot(&done_key, &done_slot, 0)
    }

    /// Answer a live question. Throws StaleAnswerError for unknown / already answered / cancelled ids, and a plain
    /// error (the question stays pending) for a confirm that is not an explicit yes or no.
    pub fn answer(
        &self,
        request_id: &str,
        input: &AnswerInput,
    ) -> Result<Value, Box<dyn std::error::Error + Send + Sync>> {
        let q = {
            let st = self.state.lock().unwrap();
            st.pending.get(request_id).cloned()
        };
        let q = match q {
            Some(q) => q,
            None => {
                let st = self.state.lock().unwrap();
                let why = if st.answered.contains(request_id) {
                    "already answered or cancelled"
                } else if self.closed() {
                    "session closed"
                } else {
                    "no such pending question"
                };
                return Err(StaleAnswerError::new(request_id, why).into());
            }
        };
        let frame: Value = if q.method == "ask" {
            let questions = q
                .questions
                .as_ref()
                .and_then(|x| x.as_array())
                .cloned()
                .unwrap_or_default();
            let answers: Vec<Value> = questions
                .iter()
                .map(|qq| {
                    let qid = qq.get("id").and_then(|x| x.as_str()).unwrap_or("");
                    let per = input
                        .per_question
                        .as_ref()
                        .and_then(|pq| pq.get(qid))
                        .unwrap_or(input);
                    let sel: Vec<String> = match &per.selected {
                        Some(s) => s.clone(),
                        None => {
                            if per.text.is_some() {
                                Vec::new()
                            } else {
                                let rec =
                                    qq.get("recommended").and_then(|x| x.as_u64()).unwrap_or(0)
                                        as usize;
                                qq.get("options")
                                    .and_then(|o| o.as_array())
                                    .and_then(|o| o.get(rec))
                                    .and_then(|o| o.get("label"))
                                    .and_then(|l| l.as_str())
                                    .map(|l| vec![l.to_string()])
                                    .unwrap_or_default()
                            }
                        }
                    };
                    let mut a = json!({"id": qid, "selectedOptions": sel});
                    if let Some(t) = &per.text {
                        a["customInput"] = json!(t);
                    }
                    a
                })
                .collect();
            json!({"type": "extension_ui_response", "id": request_id, "answers": answers})
        } else if q.method == "confirm" {
            let v = input
                .text
                .as_ref()
                .or_else(|| input.selected.as_ref().and_then(|s| s.first()))
                .map(|s| s.trim().to_ascii_lowercase())
                .unwrap_or_default();
            let confirmed = match v.as_str() {
                "yes" | "y" | "true" | "1" => true,
                "no" | "n" | "false" | "0" => false,
                _ => {
                    return Err(format!(
                        "confirm question {request_id} needs an explicit yes or no (got {v:?})"
                    )
                    .into())
                }
            };
            json!({"type": "extension_ui_response", "id": request_id, "confirmed": confirmed})
        } else {
            let v = input
                .text
                .clone()
                .or_else(|| input.selected.as_ref().and_then(|s| s.first().cloned()))
                .or_else(|| q.options.as_ref().and_then(|o| o.first().cloned()))
                .unwrap_or_default();
            json!({"type": "extension_ui_response", "id": request_id, "value": v})
        };
        {
            let mut st = self.state.lock().unwrap();
            st.pending.remove(request_id);
            st.answered.insert(request_id.to_string());
        }
        self.send(&frame).map_err(|e| StaleAnswerError {
            request_id: request_id.to_string(),
            message: e,
        })?;
        Ok(json!({"requestId": request_id, "method": q.method}))
    }

    pub fn abort(&self) {
        let _ = self.command("abort", json!({}), 30_000);
    }

    pub fn close(&self, grace_ms: u64) {
        self.proc.close(if grace_ms == 0 { 5000 } else { grace_ms });
        // TS close() resolves once the exit handlers have run; wait for the exit watcher to
        // publish `closed` so callers can rely on it immediately after close() returns.
        let t0 = std::time::Instant::now();
        while !self.closed() && t0.elapsed() < Duration::from_secs(2) {
            std::thread::sleep(Duration::from_millis(5));
        }
    }
}

fn settle_slot(slot: &WaiterSlot, r: Result<RpcFrame, String>) {
    let (m, cv) = &**slot;
    let mut g = m.lock().unwrap();
    if g.is_none() {
        *g = Some(r);
    }
    cv.notify_all();
}

fn code_of(msg: &str) -> String {
    // Node's ErrnoException message is like "write EPIPE"; surface the code-ish tail for parity of shape.
    msg.to_string()
}

pub fn text_of(m: &Value) -> String {
    if m.is_null() {
        return String::new();
    }
    match m.get("content") {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Array(items)) => items
            .iter()
            .filter(|c| c.get("type").and_then(|x| x.as_str()) == Some("text"))
            .filter_map(|c| c.get("text").and_then(|x| x.as_str()))
            .collect::<Vec<_>>()
            .join(""),
        _ => String::new(),
    }
}
