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

use omega_core::errors::CoreError;
use omega_core::loop_engine::Completion;
use omega_core::types::AgentEvent;
use omega_core::{EventLog, LoopEngine, PromptItem, ScriptedModel};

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
    module.add_class::<PyEventLog>()?;
    module.add_class::<PyLoopEngine>()?;
    module.add_class::<PyScriptedModel>()?;
    Ok(())
}
