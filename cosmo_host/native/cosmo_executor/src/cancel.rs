// Origin: wanda

//! The cancellation of one request or job, seen by polls, by condition variables and by code that
//! only looks.

use std::os::fd::{AsRawFd, OwnedFd, RawFd};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};

use crate::sys;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) enum Cause {
    Killed,
    TimedOut,
}

/// Takes a lock whatever a thread that panicked left it in: each guarded value stays whole.
pub(crate) fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

type Hook = Box<dyn Fn() + Send>;

#[derive(Default)]
struct State {
    cause: Option<Cause>,
    hooks: Vec<(u64, Hook)>,
    next: u64,
}

#[derive(Default)]
pub(crate) struct Cancel {
    state: Mutex<State>,
    event: OnceLock<OwnedFd>,
}

impl Cancel {
    pub(crate) fn new() -> Arc<Cancel> {
        Arc::default()
    }

    /// The first cause is the one that is kept.
    pub(crate) fn cancel(&self, cause: Cause) {
        let hooks = {
            let mut state = lock(&self.state);
            if state.cause.is_some() {
                return;
            }
            state.cause = Some(cause);
            if let Some(event) = self.event.get() {
                sys::signal_event(event.as_raw_fd());
            }
            std::mem::take(&mut state.hooks)
        };
        for (_, hook) in hooks {
            hook();
        }
    }

    pub(crate) fn cause(&self) -> Option<Cause> {
        lock(&self.state).cause
    }

    pub(crate) fn is_cancelled(&self) -> bool {
        self.cause().is_some()
    }

    /// A descriptor that is readable once cancelled.
    pub(crate) fn event(&self) -> std::io::Result<RawFd> {
        let state = lock(&self.state);
        if let Some(event) = self.event.get() {
            return Ok(event.as_raw_fd());
        }
        let event = sys::event()?;
        if state.cause.is_some() {
            sys::signal_event(event.as_raw_fd());
        }
        Ok(self.event.get_or_init(|| event).as_raw_fd())
    }

    /// Runs `hook` when cancelled, until the guard is dropped. One that is registered after the
    /// cancellation is not run: the caller looks before it waits.
    pub(crate) fn on_cancel(&self, hook: impl Fn() + Send + 'static) -> Registration<'_> {
        let mut state = lock(&self.state);
        state.next += 1;
        let id = state.next;
        if state.cause.is_none() {
            state.hooks.push((id, Box::new(hook)));
        }
        Registration { cancel: self, id }
    }
}

pub(crate) struct Registration<'a> {
    cancel: &'a Cancel,
    id: u64,
}

impl Drop for Registration<'_> {
    fn drop(&mut self) {
        lock(&self.cancel.state)
            .hooks
            .retain(|(id, _)| *id != self.id);
    }
}
