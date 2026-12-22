//! `omega_prime._native` — the PyO3 binding over `omega-core`.
//!
//! Plumbing only (pyo3-contract.md L5): values cross as contract-typed
//! dicts, core errors map to the Python exception vocabulary, and a Rust
//! panic is caught at this boundary and surfaces as
//! `omega_prime.native.errors.NativeCoreError` — a panic never crosses
//! as a process abort (§5).
//!
//! The engine is driven split-phase: `start_next` settles the borrow
//! before the Python runner is invoked, so a runner may call back into
//! the engine (submit a steer, pause, finish) exactly as it may with
//! the pure-Python `RunHandle`.

use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::{Arc, Mutex};

use pyo3::exceptions::{PyPermissionError, PyRuntimeError, PyTypeError, PyValueError};
use pyo3::prelude::*;
use pyo3::types::{PyDict, PyList, PyTuple};
use serde_json::Value;

use omega_core::dispatch::{ArgSource, DispatchRound, ToolCall};
use omega_core::errors::CoreError;
use omega_core::loop_engine::Completion;
use omega_core::types::AgentEvent;
use omega_core::{
    EventLog, LiveSteerChannel, LoopEngine, PauseGate, PromptItem, ScriptedModel, TurnCycle,
};

// ---------------------------------------------------------------------------
// Value conversion (serde_json::Value is the interchange shape)
// ---------------------------------------------------------------------------

fn value_to_py(py: Python<'_>, value: &Value) -> PyResult<Py<PyAny>> {
    Ok(match value {
        Value::Null => py.None(),
        Value::Bool(b) => (*b).into_pyobject(py)?.to_owned().into_any().unbind(),
        Value::Number(n) => {
            if let Some(i) = n.as_i64() {
                i.into_pyobject(py)?.into_any().unbind()
            } else if let Some(u) = n.as_u64() {
                u.into_pyobject(py)?.into_any().unbind()
            } else {
                n.as_f64().unwrap_or(0.0).into_pyobject(py)?.into_any().unbind()
            }
        }
        Value::String(s) => s.into_pyobject(py)?.into_any().unbind(),
        Value::Array(items) => {
            let list = PyList::empty(py);
            for item in items {
                list.append(value_to_py(py, item)?)?;
            }
            list.into_any().unbind()
        }
        Value::Object(map) => {
            let dict = PyDict::new(py);
            for (key, item) in map {
                dict.set_item(key, value_to_py(py, item)?)?;
            }
            dict.into_any().unbind()
        }
    })
}

fn py_to_value(obj: &Bound<'_, PyAny>) -> PyResult<Value> {
    if obj.is_none() {
        return Ok(Value::Null);
    }
    if let Ok(b) = obj.extract::<bool>() {
        return Ok(Value::Bool(b));
    }
    if let Ok(i) = obj.extract::<i64>() {
        return Ok(Value::Number(i.into()));
    }
    if let Ok(u) = obj.extract::<u64>() {
        return Ok(Value::Number(u.into()));
    }
    if let Ok(f) = obj.extract::<f64>() {
        return Ok(serde_json::Number::from_f64(f).map_or(Value::Null, Value::Number));
    }
    if let Ok(s) = obj.extract::<String>() {
        return Ok(Value::String(s));
    }
    if let Ok(list) = obj.cast::<PyList>() {
        let mut out = Vec::new();
        for item in list.iter() {
            out.push(py_to_value(&item)?);
        }
        return Ok(Value::Array(out));
    }
    if let Ok(tuple) = obj.cast::<PyTuple>() {
        let mut out = Vec::new();
        for item in tuple.iter() {
            out.push(py_to_value(&item)?);
        }
        return Ok(Value::Array(out));
    }
    if let Ok(dict) = obj.cast::<PyDict>() {
        let mut map = serde_json::Map::new();
        for (key, value) in dict.iter() {
            let key: String = key.extract().map_err(|_| {
                PyTypeError::new_err("contract payload dict keys must be strings")
            })?;
            map.insert(key, py_to_value(&value)?);
        }
        return Ok(Value::Object(map));
    }
    Err(PyTypeError::new_err(
        "value is not representable in the contract payload types",
    ))
}

fn item_to_py(py: Python<'_>, item: &PromptItem) -> PyResult<Py<PyAny>> {
    let value = serde_json::to_value(item)
        .map_err(|e| PyRuntimeError::new_err(format!("contract serialization failed: {e}")))?;
    value_to_py(py, &value)
}

fn event_to_py(py: Python<'_>, seq: u64, event: &AgentEvent) -> PyResult<Py<PyAny>> {
    let dict = PyDict::new(py);
    dict.set_item("seq", seq)?;
    dict.set_item("kind", &event.kind)?;
    dict.set_item("run_id", &event.run_id)?;
    dict.set_item("detail", value_to_py(py, &Value::Object(event.detail.clone()))?)?;
    dict.set_item("at", event.at)?;
    Ok(dict.into_any().unbind())
}

// ---------------------------------------------------------------------------
// Errors and the panic boundary
// ---------------------------------------------------------------------------

fn core_err(err: CoreError) -> PyErr {
    match err {
        CoreError::Value(m) => PyValueError::new_err(m),
        CoreError::Permission(m) => PyPermissionError::new_err(m),
        CoreError::Runtime(m) => PyRuntimeError::new_err(m),
    }
}

fn native_core_error(py: Python<'_>, message: String) -> PyErr {
    if let Ok(module) = py.import("omega_prime.native.errors") {
        if let Ok(cls) = module.getattr("NativeCoreError") {
            if let Ok(instance) = cls.call1((message.clone(),)) {
                return PyErr::from_value(instance);
            }
        }
    }
    PyRuntimeError::new_err(message)
}

/// Run `f`, converting any Rust panic into `NativeCoreError`
/// (pyo3-contract.md §5: a panic never crosses the boundary as an abort).
fn guard<T>(py: Python<'_>, f: impl FnOnce() -> PyResult<T>) -> PyResult<T> {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(result) => result,
        Err(payload) => {
            let detail = if let Some(s) = payload.downcast_ref::<&str>() {
                (*s).to_string()
            } else if let Some(s) = payload.downcast_ref::<String>() {
                s.clone()
            } else {
                "unknown panic".to_string()
            };
            Err(native_core_error(py, format!("native core panicked: {detail}")))
        }
    }
}

/// Format a Python exception the way the Python handle records runner
/// failures: `f"{type(exc).__name__}: {exc}"`.
fn format_py_err(err: &PyErr, py: Python<'_>) -> String {
    let type_name = err
        .get_type(py)
        .getattr("__name__")
        .and_then(|n| n.extract::<String>())
        .unwrap_or_else(|_| "Exception".to_string());
    let message = err
        .value(py)
        .str()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_else(|_| err.to_string());
    format!("{type_name}: {message}")
}

// ---------------------------------------------------------------------------
// EventLog (R3)
// ---------------------------------------------------------------------------

#[pyclass(name = "EventLog")]
struct PyEventLog {
    inner: Mutex<EventLog>,
}

#[pymethods]
impl PyEventLog {
    #[new]
    #[pyo3(signature = (capacity=None))]
    fn new(capacity: Option<usize>) -> PyEventLog {
        PyEventLog {
            inner: Mutex::new(EventLog::new(capacity.unwrap_or(0))),
        }
    }

    fn append(&self, py: Python<'_>, event: Bound<'_, PyDict>) -> PyResult<u64> {
        guard(py, || {
            let value = py_to_value(&event.clone().into_any())?;
            let parsed: AgentEvent = serde_json::from_value(value)
                .map_err(|e| PyValueError::new_err(format!("invalid contract event: {e}")))?;
            let mut log = self.inner.lock().expect("event log mutex");
            Ok(log.append(parsed))
        })
    }

    #[pyo3(signature = (after_seq=0, max=None))]
    fn drain(
        &self,
        py: Python<'_>,
        after_seq: u64,
        max: Option<usize>,
    ) -> PyResult<Vec<Py<PyAny>>> {
        guard(py, || {
            let log = self.inner.lock().expect("event log mutex");
            let mut out = Vec::new();
            for (seq, event) in log.drain(after_seq, max) {
                out.push(event_to_py(py, seq, &event)?);
            }
            Ok(out)
        })
    }

    fn cursor(&self) -> u64 {
        self.inner.lock().expect("event log mutex").cursor()
    }

    fn dropped_count(&self) -> u64 {
        self.inner.lock().expect("event log mutex").dropped_count()
    }

    fn __len__(&self) -> usize {
        self.inner.lock().expect("event log mutex").len()
    }
}

// ---------------------------------------------------------------------------
// ScriptedModel (PA-5 test seam)
// ---------------------------------------------------------------------------

#[pyclass(name = "ScriptedModel")]
struct PyScriptedModel {
    // Shared with any LoopEngine this model drives, so `seen()` on the
    // caller's handle reflects the calls the engine made.
    inner: Arc<Mutex<ScriptedModel>>,
}

#[pymethods]
impl PyScriptedModel {
    #[new]
    fn new(script: Bound<'_, PyAny>) -> PyResult<PyScriptedModel> {
        let value = py_to_value(&script)?;
        let model = ScriptedModel::from_json(&value).map_err(PyValueError::new_err)?;
        Ok(PyScriptedModel {
            inner: Arc::new(Mutex::new(model)),
        })
    }

    fn run(&self, py: Python<'_>, item: Bound<'_, PyDict>) -> PyResult<Py<PyAny>> {
        let value = py_to_value(&item.clone().into_any())?;
        let parsed: PromptItem = serde_json::from_value(value)
            .map_err(|e| PyValueError::new_err(format!("invalid contract item: {e}")))?;
        let mut model = self.inner.lock().expect("scripted model mutex");
        match model.run(&parsed) {
            Ok(result) => value_to_py(py, &result),
            Err(message) => Err(PyRuntimeError::new_err(message)),
        }
    }

    fn seen(&self) -> Vec<String> {
        self.inner
            .lock()
            .expect("scripted model mutex")
            .seen()
            .to_vec()
    }
}

// ---------------------------------------------------------------------------
// LoopEngine (R1)
// ---------------------------------------------------------------------------

enum RunnerKind {
    Callable(Py<PyAny>),
    Scripted(Arc<Mutex<ScriptedModel>>),
    None,
}

enum Step {
    Done(PromptItem),
    Failed(PromptItem),
    /// The item was cancelled by `finish()` while inside the runner;
    /// its late outcome was discarded (the Python handle returns the
    /// cancelled item from `run_next` in this path).
    Discarded(PromptItem),
    Empty,
}

#[pyclass(name = "LoopEngine")]
struct PyLoopEngine {
    inner: Mutex<LoopEngine>,
    runner: Mutex<RunnerKind>,
}

impl PyLoopEngine {
    fn classify_runner(runner: Option<Py<PyAny>>, py: Python<'_>) -> PyResult<RunnerKind> {
        match runner {
            None => Ok(RunnerKind::None),
            Some(obj) => {
                let bound = obj.bind(py);
                if let Ok(model) = bound.cast::<PyScriptedModel>() {
                    Ok(RunnerKind::Scripted(Arc::clone(&model.borrow().inner)))
                } else {
                    Ok(RunnerKind::Callable(obj))
                }
            }
        }
    }

    fn has_runner(&self) -> bool {
        !matches!(*self.runner.lock().expect("runner mutex"), RunnerKind::None)
    }

    fn invoke_runner(&self, py: Python<'_>, item: &PromptItem) -> Result<Value, String> {
        let runner = self.runner.lock().expect("runner mutex");
        match &*runner {
            RunnerKind::None => Err("RuntimeError: no runner attached to this RunHandle".to_string()),
            RunnerKind::Scripted(model) => {
                let mut model = model.lock().expect("scripted model mutex");
                model.run(item)
            }
            RunnerKind::Callable(callable) => {
                let item_py = item_to_py(py, item)
                    .map_err(|e| format_py_err(&e, py))?;
                match callable.call1(py, (item_py,)) {
                    Ok(result) => py_to_value(result.bind(py)).map_err(|e| format_py_err(&e, py)),
                    Err(e) => Err(format_py_err(&e, py)),
                }
            }
        }
    }

    /// One split-phase step: pop, run (borrow released), settle.
    fn step(&self, py: Python<'_>) -> PyResult<Step> {
        let started = {
            let mut engine = self.inner.lock().expect("loop engine mutex");
            engine.start_next()
        };
        let Some(item) = started else {
            return Ok(Step::Empty);
        };
        let outcome = self.invoke_runner(py, &item);
        let mut engine = self.inner.lock().expect("loop engine mutex");
        match outcome {
            Ok(value) => match engine.complete_active(value) {
                Some(Completion::Completed(item)) => Ok(Step::Done(item)),
                Some(Completion::Discarded(item)) => Ok(Step::Discarded(item)),
                None => Ok(Step::Discarded(item)),
            },
            Err(error) => match engine.fail_active(error) {
                Some(failure) => Ok(Step::Failed(failure.item)),
                None => Ok(Step::Discarded(item)),
            },
        }
    }

    fn require_runner(&self) -> PyResult<()> {
        if self.has_runner() {
            Ok(())
        } else {
            Err(PyRuntimeError::new_err(
                "no runner attached to this RunHandle",
            ))
        }
    }

    fn drain_impl(&self, py: Python<'_>) -> PyResult<Vec<Py<PyAny>>> {
        self.require_runner()?;
        let mut out = Vec::new();
        loop {
            match self.step(py)? {
                Step::Done(item) => out.push(item_to_py(py, &item)?),
                Step::Failed(item) => {
                    out.push(item_to_py(py, &item)?);
                    return Ok(out);
                }
                Step::Discarded(_) | Step::Empty => return Ok(out),
            }
        }
    }
}

#[pymethods]
impl PyLoopEngine {
    #[new]
    #[pyo3(signature = (runner=None, *, run_id=None, max_consecutive_steers=3, allowed_steer_origins=None, steer_token=None))]
    fn new(
        py: Python<'_>,
        runner: Option<Py<PyAny>>,
        run_id: Option<String>,
        max_consecutive_steers: usize,
        allowed_steer_origins: Option<Vec<String>>,
        steer_token: Option<String>,
    ) -> PyResult<PyLoopEngine> {
        let origins = allowed_steer_origins.unwrap_or_else(|| vec!["operator".to_string(), "host".to_string()]);
        let engine = LoopEngine::new(run_id, max_consecutive_steers, origins, steer_token)
            .map_err(core_err)?;
        Ok(PyLoopEngine {
            inner: Mutex::new(engine),
            runner: Mutex::new(Self::classify_runner(runner, py)?),
        })
    }

    fn set_runner(&self, py: Python<'_>, runner: Option<Py<PyAny>>) -> PyResult<()> {
        let kind = Self::classify_runner(runner, py)?;
        *self.runner.lock().expect("runner mutex") = kind;
        Ok(())
    }

    #[pyo3(signature = (text, kind="prompt", origin=None, steer_token=None, item_id=None))]
    fn submit(
        &self,
        py: Python<'_>,
        text: String,
        kind: &str,
        origin: Option<String>,
        steer_token: Option<String>,
        item_id: Option<String>,
    ) -> PyResult<Py<PyAny>> {
        guard(py, || {
            let mut engine = self.inner.lock().expect("loop engine mutex");
            let item = engine
                .submit(&text, kind, origin.as_deref(), steer_token.as_deref(), item_id)
                .map_err(core_err)?;
            item_to_py(py, &item)
        })
    }

    fn run_next(&self, py: Python<'_>) -> PyResult<Option<Py<PyAny>>> {
        guard(py, || {
            self.require_runner()?;
            match self.step(py)? {
                Step::Done(item) | Step::Failed(item) | Step::Discarded(item) => {
                    Ok(Some(item_to_py(py, &item)?))
                }
                Step::Empty => Ok(None),
            }
        })
    }

    fn drain(&self, py: Python<'_>) -> PyResult<Vec<Py<PyAny>>> {
        guard(py, || self.drain_impl(py))
    }

    fn resume(&self, py: Python<'_>) -> PyResult<Vec<Py<PyAny>>> {
        guard(py, || {
            let plan = {
                let mut engine = self.inner.lock().expect("loop engine mutex");
                engine.begin_resume(self.has_runner()).map_err(core_err)?
            };
            match plan {
                omega_core::ResumePlan::ReturnEmpty => Ok(Vec::new()),
                omega_core::ResumePlan::Drain => self.drain_impl(py),
            }
        })
    }

    fn pause(&self, py: Python<'_>) -> PyResult<()> {
        guard(py, || {
            self.inner.lock().expect("loop engine mutex").pause();
            Ok(())
        })
    }

    #[pyo3(signature = (reason="completed"))]
    fn finish(&self, py: Python<'_>, reason: &str) -> PyResult<(bool, Vec<Py<PyAny>>)> {
        guard(py, || {
            let outcome = self.inner.lock().expect("loop engine mutex").finish(reason);
            let mut cancelled = Vec::new();
            for item in &outcome.cancelled {
                cancelled.push(item_to_py(py, item)?);
            }
            Ok((!outcome.already_terminal, cancelled))
        })
    }

    #[pyo3(signature = (reason="cancelled"))]
    fn cancel_all(&self, py: Python<'_>, reason: &str) -> PyResult<Vec<Py<PyAny>>> {
        guard(py, || {
            let items = self.inner.lock().expect("loop engine mutex").cancel_all(reason);
            let mut out = Vec::new();
            for item in &items {
                out.push(item_to_py(py, item)?);
            }
            Ok(out)
        })
    }

    #[pyo3(signature = (after_seq=0, max=None))]
    fn poll_events(
        &self,
        py: Python<'_>,
        after_seq: u64,
        max: Option<usize>,
    ) -> PyResult<Vec<Py<PyAny>>> {
        guard(py, || {
            let engine = self.inner.lock().expect("loop engine mutex");
            let mut out = Vec::new();
            for (seq, event) in engine.poll_events(after_seq, max) {
                out.push(event_to_py(py, seq, &event)?);
            }
            Ok(out)
        })
    }

    fn state(&self) -> String {
        self.inner
            .lock()
            .expect("loop engine mutex")
            .state()
            .as_str()
            .to_string()
    }

    fn run_id(&self) -> String {
        self.inner.lock().expect("loop engine mutex").run_id().to_string()
    }

    fn finish_reason(&self) -> Option<String> {
        self.inner
            .lock()
            .expect("loop engine mutex")
            .finish_reason()
            .map(str::to_string)
    }

    fn pending_len(&self) -> usize {
        self.inner.lock().expect("loop engine mutex").pending_len()
    }

    fn events_cursor(&self) -> u64 {
        self.inner.lock().expect("loop engine mutex").events_cursor()
    }
}

// ---------------------------------------------------------------------------
// PauseGate (O-2: oh-my-pi pause.ts)
// ---------------------------------------------------------------------------

#[pyclass(name = "PauseGate")]
struct PyPauseGate {
    inner: Mutex<PauseGate>,
}

#[pymethods]
impl PyPauseGate {
    #[new]
    fn new() -> PyPauseGate {
        PyPauseGate {
            inner: Mutex::new(PauseGate::new()),
        }
    }

    fn pause(&self) -> bool {
        self.inner.lock().expect("pause gate mutex").pause()
    }

    fn resume(&self) -> Option<f64> {
        self.inner.lock().expect("pause gate mutex").resume()
    }

    fn hold(&self) {
        self.inner.lock().expect("pause gate mutex").hold();
    }

    fn release_hold(&self) -> bool {
        self.inner.lock().expect("pause gate mutex").release_hold()
    }

    fn paused(&self) -> bool {
        self.inner.lock().expect("pause gate mutex").paused()
    }

    fn user_paused(&self) -> bool {
        self.inner.lock().expect("pause gate mutex").user_paused()
    }

    fn holds(&self) -> usize {
        self.inner.lock().expect("pause gate mutex").holds()
    }

    fn paused_at(&self) -> Option<f64> {
        self.inner.lock().expect("pause gate mutex").paused_at()
    }

    fn transitions(&self) -> Vec<bool> {
        self.inner
            .lock()
            .expect("pause gate mutex")
            .transitions()
            .to_vec()
    }
}

// ---------------------------------------------------------------------------
// LiveSteerChannel (O-2: oh-my-pi live-steering.ts)
// ---------------------------------------------------------------------------

#[pyclass(name = "LiveSteerChannel")]
struct PyLiveSteerChannel {
    inner: Mutex<LiveSteerChannel>,
}

#[pymethods]
impl PyLiveSteerChannel {
    #[new]
    fn new() -> PyLiveSteerChannel {
        PyLiveSteerChannel {
            inner: Mutex::new(LiveSteerChannel::new()),
        }
    }

    fn enqueue(&self, messages: Vec<String>) {
        self.inner.lock().expect("live steer mutex").enqueue(messages);
    }

    fn begin_claim(&self) -> Option<(u64, Vec<String>)> {
        self.inner.lock().expect("live steer mutex").begin_claim()
    }

    fn accept(&self, claim: u64) -> bool {
        self.inner.lock().expect("live steer mutex").accept(claim)
    }

    fn reject(&self, claim: u64) -> bool {
        self.inner.lock().expect("live steer mutex").reject(claim)
    }

    fn can_claim(&self) -> bool {
        self.inner.lock().expect("live steer mutex").can_claim()
    }

    fn queued_len(&self) -> usize {
        self.inner.lock().expect("live steer mutex").queued_len()
    }

    fn accepted_len(&self) -> usize {
        self.inner.lock().expect("live steer mutex").accepted_len()
    }

    fn deferred_len(&self) -> usize {
        self.inner.lock().expect("live steer mutex").deferred_len()
    }

    fn take_accepted(&self) -> Vec<String> {
        self.inner.lock().expect("live steer mutex").take_accepted()
    }

    fn take_deferred(&self) -> Vec<String> {
        self.inner.lock().expect("live steer mutex").take_deferred()
    }
}

// ---------------------------------------------------------------------------
// TurnCycle (O-1: oh-my-pi agent-loop.ts)
// ---------------------------------------------------------------------------

#[pyclass(name = "TurnCycle")]
struct PyTurnCycle {
    inner: Mutex<TurnCycle>,
}

#[pymethods]
impl PyTurnCycle {
    #[new]
    fn new() -> PyTurnCycle {
        PyTurnCycle {
            inner: Mutex::new(TurnCycle::new()),
        }
    }

    #[pyo3(signature = (gate_engaged=false))]
    fn action(&self, gate_engaged: bool) -> String {
        self.inner
            .lock()
            .expect("turn cycle mutex")
            .action(gate_engaged)
            .as_str()
            .to_string()
    }

    fn phase(&self) -> String {
        self.inner
            .lock()
            .expect("turn cycle mutex")
            .phase()
            .as_str()
            .to_string()
    }

    fn model_started(&self, py: Python<'_>) -> PyResult<()> {
        guard(py, || {
            self.inner
                .lock()
                .expect("turn cycle mutex")
                .model_started()
                .map_err(core_err)
        })
    }

    fn model_done(&self, py: Python<'_>, tool_calls: usize) -> PyResult<()> {
        guard(py, || {
            self.inner
                .lock()
                .expect("turn cycle mutex")
                .model_done(tool_calls)
                .map_err(core_err)
        })
    }

    #[pyo3(signature = (steering_pending=false, followup_pending=false))]
    fn boundary(
        &self,
        py: Python<'_>,
        steering_pending: bool,
        followup_pending: bool,
    ) -> PyResult<String> {
        guard(py, || {
            let decision = self
                .inner
                .lock()
                .expect("turn cycle mutex")
                .boundary(steering_pending, followup_pending)
                .map_err(core_err)?;
            Ok(match decision {
                omega_core::BoundaryDecision::Continue => "continue".to_string(),
                omega_core::BoundaryDecision::Stop => "stop".to_string(),
            })
        })
    }

    fn tool_started(&self, py: Python<'_>) -> PyResult<()> {
        guard(py, || {
            self.inner
                .lock()
                .expect("turn cycle mutex")
                .tool_started()
                .map_err(core_err)
        })
    }

    fn tool_done(&self, py: Python<'_>) -> PyResult<()> {
        guard(py, || {
            self.inner
                .lock()
                .expect("turn cycle mutex")
                .tool_done()
                .map_err(core_err)
        })
    }

    fn abort(&self) {
        self.inner.lock().expect("turn cycle mutex").abort();
    }

    fn turns(&self) -> usize {
        self.inner.lock().expect("turn cycle mutex").turns()
    }

    fn tool_rounds(&self) -> usize {
        self.inner.lock().expect("turn cycle mutex").tool_rounds()
    }

    fn skipped_tools(&self) -> usize {
        self.inner.lock().expect("turn cycle mutex").skipped_tools()
    }

    fn is_terminal(&self) -> bool {
        self.inner.lock().expect("turn cycle mutex").is_terminal()
    }
}

// ---------------------------------------------------------------------------
// DispatchRound (O-4: oh-my-pi wire-tools / tool-arguments / tool-context)
// ---------------------------------------------------------------------------

fn settled_to_py(py: Python<'_>, settled: &omega_core::SettledResult) -> PyResult<Py<PyAny>> {
    let value = serde_json::to_value(settled)
        .map_err(|e| PyRuntimeError::new_err(format!("contract serialization failed: {e}")))?;
    value_to_py(py, &value)
}

#[pyclass(name = "DispatchRound")]
struct PyDispatchRound {
    inner: Mutex<DispatchRound>,
}

#[pymethods]
impl PyDispatchRound {
    #[new]
    #[pyo3(signature = (calls, max_parallel=1, timeout_ms=None))]
    fn new(
        py: Python<'_>,
        calls: Vec<Bound<'_, PyDict>>,
        max_parallel: usize,
        timeout_ms: Option<u64>,
    ) -> PyResult<PyDispatchRound> {
        guard(py, || {
            let mut parsed = Vec::new();
            for call in &calls {
                let value = py_to_value(&call.clone().into_any())?;
                let obj = value
                    .as_object()
                    .ok_or_else(|| PyValueError::new_err("tool call must be a dict"))?;
                let get_str = |key: &str| -> PyResult<String> {
                    obj.get(key)
                        .and_then(Value::as_str)
                        .map(str::to_string)
                        .ok_or_else(|| {
                            PyValueError::new_err(format!("tool call requires a '{key}' string"))
                        })
                };
                let source_raw = obj
                    .get("source")
                    .and_then(Value::as_str)
                    .unwrap_or("parsed");
                let source = ArgSource::parse(source_raw).ok_or_else(|| {
                    PyValueError::new_err(format!("unknown argument source: '{source_raw}'"))
                })?;
                parsed.push(ToolCall {
                    call_id: get_str("call_id")?,
                    name: get_str("name")?,
                    arguments: obj.get("arguments").cloned().unwrap_or(Value::Null),
                    schema: obj.get("schema").cloned().unwrap_or(Value::Null),
                    lenient: obj
                        .get("lenient")
                        .and_then(Value::as_bool)
                        .unwrap_or(false),
                    source,
                });
            }
            let round = DispatchRound::new(parsed, max_parallel, timeout_ms).map_err(core_err)?;
            Ok(PyDispatchRound {
                inner: Mutex::new(round),
            })
        })
    }

    fn validate_all(&self, py: Python<'_>) -> PyResult<Vec<Py<PyAny>>> {
        guard(py, || {
            let mut round = self.inner.lock().expect("dispatch mutex");
            let mut out = Vec::new();
            for (call_id, verdict) in round.validate_all() {
                let dict = PyDict::new(py);
                dict.set_item("call_id", call_id)?;
                match verdict {
                    Ok(args) => {
                        dict.set_item("ok", true)?;
                        dict.set_item("args", value_to_py(py, &args)?)?;
                        dict.set_item("error", py.None())?;
                    }
                    Err(error) => {
                        dict.set_item("ok", false)?;
                        dict.set_item("args", py.None())?;
                        dict.set_item("error", error)?;
                    }
                }
                out.push(dict.into_any().unbind());
            }
            Ok(out)
        })
    }

    fn validated_args(&self, py: Python<'_>, call_id: &str) -> PyResult<Py<PyAny>> {
        let round = self.inner.lock().expect("dispatch mutex");
        match round.validated_args(call_id) {
            Some(args) => value_to_py(py, &args),
            None => Ok(py.None()),
        }
    }

    fn next_batch(&self) -> Vec<String> {
        self.inner.lock().expect("dispatch mutex").next_batch()
    }

    #[pyo3(signature = (call_id, result, elapsed_ms=0))]
    fn settle(
        &self,
        py: Python<'_>,
        call_id: &str,
        result: Bound<'_, PyAny>,
        elapsed_ms: u64,
    ) -> PyResult<Py<PyAny>> {
        guard(py, || {
            let value = py_to_value(&result)?;
            let settled = self
                .inner
                .lock()
                .expect("dispatch mutex")
                .settle(call_id, value, elapsed_ms)
                .map_err(core_err)?;
            settled_to_py(py, &settled)
        })
    }

    #[pyo3(signature = (call_id, error, elapsed_ms=0))]
    fn fail(
        &self,
        py: Python<'_>,
        call_id: &str,
        error: String,
        elapsed_ms: u64,
    ) -> PyResult<Py<PyAny>> {
        guard(py, || {
            let settled = self
                .inner
                .lock()
                .expect("dispatch mutex")
                .fail(call_id, error, elapsed_ms)
                .map_err(core_err)?;
            settled_to_py(py, &settled)
        })
    }

    #[pyo3(signature = (call_id, reason="aborted"))]
    fn abort(&self, call_id: &str, reason: &str) -> bool {
        self.inner.lock().expect("dispatch mutex").abort(call_id, reason)
    }

    #[pyo3(signature = (reason="aborted"))]
    fn abort_all(&self, reason: &str) -> usize {
        self.inner.lock().expect("dispatch mutex").abort_all(reason)
    }

    fn in_flight(&self) -> usize {
        self.inner.lock().expect("dispatch mutex").in_flight()
    }

    fn pending_count(&self) -> usize {
        self.inner.lock().expect("dispatch mutex").pending_count()
    }

    fn is_complete(&self) -> bool {
        self.inner.lock().expect("dispatch mutex").is_complete()
    }

    fn assemble(&self, py: Python<'_>) -> PyResult<Vec<Py<PyAny>>> {
        guard(py, || {
            let round = self.inner.lock().expect("dispatch mutex");
            let results = round.assemble().map_err(core_err)?;
            let mut out = Vec::new();
            for settled in &results {
                out.push(settled_to_py(py, settled)?);
            }
            Ok(out)
        })
    }

    fn summary(&self, py: Python<'_>) -> PyResult<Py<PyAny>> {
        let round = self.inner.lock().expect("dispatch mutex");
        value_to_py(py, &round.summary())
    }
}

// ---------------------------------------------------------------------------
// Free functions (O-4 wire helpers, O-5 primitives)
// ---------------------------------------------------------------------------

#[pyfunction]
#[pyo3(signature = (schema, args, lenient=false, source="parsed"))]
fn validate_arguments(
    py: Python<'_>,
    schema: Bound<'_, PyAny>,
    args: Bound<'_, PyAny>,
    lenient: bool,
    source: &str,
) -> PyResult<Py<PyAny>> {
    guard(py, || {
        let schema = py_to_value(&schema)?;
        let args = py_to_value(&args)?;
        let source = ArgSource::parse(source).ok_or_else(|| {
            PyValueError::new_err(format!("unknown argument source: '{source}'"))
        })?;
        let validated = omega_core::validate_arguments(&schema, &args, lenient, source)
            .map_err(PyValueError::new_err)?;
        value_to_py(py, &validated)
    })
}

#[pyfunction]
fn same_tool_schemas(
    py: Python<'_>,
    left: Bound<'_, PyAny>,
    right: Bound<'_, PyAny>,
) -> PyResult<bool> {
    guard(py, || {
        let left = py_to_value(&left)?;
        let right = py_to_value(&right)?;
        Ok(omega_core::same_tool_schemas(&left, &right))
    })
}

#[pyfunction]
fn content_hash(py: Python<'_>, value: Bound<'_, PyAny>) -> PyResult<String> {
    guard(py, || {
        let value = py_to_value(&value)?;
        Ok(omega_core::content_hash(&value))
    })
}

#[pyfunction]
fn join_additional_context(py: Python<'_>, values: Bound<'_, PyAny>) -> PyResult<Py<PyAny>> {
    guard(py, || {
        let value = py_to_value(&values)?;
        let items = value.as_array().cloned().unwrap_or_default();
        match omega_core::join_additional_context(&items) {
            Some(joined) => Ok(joined.into_pyobject(py)?.into_any().unbind()),
            None => Ok(py.None()),
        }
    })
}

fn hunk_to_py(py: Python<'_>, hunk: &omega_core::primitives::Hunk) -> PyResult<Py<PyAny>> {
    let dict = PyDict::new(py);
    dict.set_item("old_start", hunk.old_start)?;
    dict.set_item("old_lines", hunk.old_lines)?;
    dict.set_item("new_start", hunk.new_start)?;
    dict.set_item("new_lines", hunk.new_lines)?;
    let lines = PyList::empty(py);
    for line in &hunk.lines {
        let row = PyDict::new(py);
        match line {
            omega_core::primitives::HunkLine::Context(text) => {
                row.set_item("kind", "context")?;
                row.set_item("text", text)?;
            }
            omega_core::primitives::HunkLine::Removed(text) => {
                row.set_item("kind", "removed")?;
                row.set_item("text", text)?;
            }
            omega_core::primitives::HunkLine::Added(text) => {
                row.set_item("kind", "added")?;
                row.set_item("text", text)?;
            }
            omega_core::primitives::HunkLine::NoNewlineAtEof => {
                row.set_item("kind", "no_newline")?;
                row.set_item("text", py.None())?;
            }
        }
        lines.append(row)?;
    }
    dict.set_item("lines", lines)?;
    Ok(dict.into_any().unbind())
}

#[pyfunction]
#[pyo3(signature = (old, new, context=3))]
fn structured_patch(
    py: Python<'_>,
    old: &str,
    new: &str,
    context: usize,
) -> PyResult<Vec<Py<PyAny>>> {
    guard(py, || {
        let mut out = Vec::new();
        for hunk in omega_core::primitives::structured_patch(old, new, context) {
            out.push(hunk_to_py(py, &hunk)?);
        }
        Ok(out)
    })
}

#[pyfunction]
fn diff_changes(py: Python<'_>, old: &str, new: &str) -> PyResult<Vec<Py<PyAny>>> {
    guard(py, || {
        let mut out = Vec::new();
        for change in omega_core::primitives::diff_lines(old, new) {
            let dict = PyDict::new(py);
            dict.set_item("value", change.value)?;
            dict.set_item("count", change.count)?;
            dict.set_item("added", change.added)?;
            dict.set_item("removed", change.removed)?;
            out.push(dict.into_any().unbind());
        }
        Ok(out)
    })
}

#[pyfunction]
#[pyo3(signature = (old, new, context=3, old_label="a", new_label="b"))]
fn unified_diff(
    old: &str,
    new: &str,
    context: usize,
    old_label: &str,
    new_label: &str,
) -> String {
    omega_core::primitives::unified_patch(old, new, context, old_label, new_label)
}

#[pyfunction]
fn apply_edit(
    py: Python<'_>,
    content: &str,
    old_text: &str,
    new_text: &str,
) -> PyResult<String> {
    guard(py, || {
        omega_core::primitives::apply_edit(content, old_text, new_text).map_err(core_err)
    })
}

// ---------------------------------------------------------------------------
// Module
// ---------------------------------------------------------------------------

#[pyfunction]
fn core_version() -> &'static str {
    omega_core::VERSION
}

#[pyfunction]
fn capabilities(py: Python<'_>) -> PyResult<Py<PyAny>> {
    value_to_py(py, &omega_core::capabilities())
}

#[pyfunction]
fn contract_schema(py: Python<'_>) -> PyResult<Py<PyAny>> {
    value_to_py(py, &omega_core::schema::contract_schema())
}

#[pymodule]
fn _native(module: &Bound<'_, PyModule>) -> PyResult<()> {
    module.add_function(wrap_pyfunction!(core_version, module)?)?;
    module.add_function(wrap_pyfunction!(capabilities, module)?)?;
    module.add_function(wrap_pyfunction!(contract_schema, module)?)?;
    module.add_function(wrap_pyfunction!(validate_arguments, module)?)?;
    module.add_function(wrap_pyfunction!(same_tool_schemas, module)?)?;
    module.add_function(wrap_pyfunction!(content_hash, module)?)?;
    module.add_function(wrap_pyfunction!(join_additional_context, module)?)?;
    module.add_function(wrap_pyfunction!(structured_patch, module)?)?;
    module.add_function(wrap_pyfunction!(diff_changes, module)?)?;
    module.add_function(wrap_pyfunction!(unified_diff, module)?)?;
    module.add_function(wrap_pyfunction!(apply_edit, module)?)?;
    module.add_class::<PyEventLog>()?;
    module.add_class::<PyLoopEngine>()?;
    module.add_class::<PyScriptedModel>()?;
    module.add_class::<PyPauseGate>()?;
    module.add_class::<PyLiveSteerChannel>()?;
    module.add_class::<PyTurnCycle>()?;
    module.add_class::<PyDispatchRound>()?;
    Ok(())
}
