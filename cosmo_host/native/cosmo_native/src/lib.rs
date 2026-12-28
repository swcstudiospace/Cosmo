//! Cosmo native core: the NIF boundary over the Rust kernel twin (`cosmo_kernel`).
//!
//! Every function is a bounded step. All run on a regular scheduler except `turn_frame`, which
//! parses up to a whole frame and so runs on a dirty CPU scheduler. Arguments of the wrong type
//! raise `badarg`, and a panic is contained by Rustler; neither takes the BEAM down. The parts
//! that are not the kernel twin are `fs`, the confined file access of the workspace tools, and
//! `journal`, the frame codec of the session journal, which runs on dirty CPU schedulers.

mod compute;
mod fs;
mod journal;

use std::sync::{Mutex, PoisonError};

use cosmo_kernel::cycle::{Cycle, Event};
use cosmo_kernel::phase;
use cosmo_kernel::protocol::{Answer, Session};
use cosmo_kernel::turn::edit::{self, Span, Verdict, Why};
use rustler::{
    Atom, Binary, Env, Error, NewBinary, NifResult, NifTaggedEnum, Resource, ResourceArc, Term,
};

mod atoms {
    rustler::atoms! {
        unknown_state,
        unknown_event,
        unknown_origin,
        reply,
        echo,
        fatal,
        accepted,
        no_edits,
        too_many,
        out_of_range,
        unseen_lines,
        overlap,
    }
}

/// One turn of the proved kernel. It changes with every frame, so it sits behind a lock.
struct TurnState(Mutex<Session>);

#[rustler::resource_impl]
impl Resource for TurnState {}

/// A turn that is not open yet.
#[rustler::nif]
fn turn_new() -> ResourceArc<TurnState> {
    ResourceArc::new(TurnState(Mutex::new(Session::new())))
}

fn binary<'a>(env: Env<'a>, bytes: &[u8]) -> Binary<'a> {
    let mut out = NewBinary::new(env, bytes.len());
    out.as_mut_slice().copy_from_slice(bytes);
    out.into()
}

/// Answers one frame's payload: `{:reply, frames}`, `{:echo, [payload]}` or `{:fatal, [frame]}`.
#[rustler::nif(schedule = "DirtyCpu")]
fn turn_frame<'a>(
    env: Env<'a>,
    turn: ResourceArc<TurnState>,
    payload: Binary<'a>,
) -> (Atom, Vec<Binary<'a>>) {
    let answer = turn
        .0
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .handle(payload.as_slice());
    match answer {
        Answer::Reply(frames) => (
            atoms::reply(),
            frames.iter().map(|frame| binary(env, frame)).collect(),
        ),
        Answer::Echo => (atoms::echo(), vec![payload]),
        // An answer over the frame cap ends the turn like any other fatal one.
        Answer::Fatal(frame) | Answer::TooLarge(frame) => {
            (atoms::fatal(), vec![binary(env, &frame)])
        }
    }
}

/// The kernel's edit check: may these parts of a file of `total` lines be changed, given the runs
/// of lines that were shown? Lines count from 0 and every `(start, end)` leaves its end out. A
/// refusal names why, the part and the line, both from 0.
#[rustler::nif(schedule = "DirtyCpu")]
fn edit_check(
    total: u64,
    shown: Vec<(u64, u64)>,
    edits: Vec<(u64, u64)>,
) -> Result<Atom, (Atom, usize, u64)> {
    let spans = |runs: Vec<(u64, u64)>| -> Vec<Span> {
        runs.into_iter()
            .map(|(start, end)| Span { start, end })
            .collect()
    };
    match edit::check(total, &spans(shown), &spans(edits)) {
        Verdict::Accepted => Ok(atoms::accepted()),
        Verdict::Refused { why, edit, line } => {
            let why = match why {
                Why::NoEdits => atoms::no_edits(),
                Why::TooMany => atoms::too_many(),
                Why::OutOfRange => atoms::out_of_range(),
                Why::Unseen => atoms::unseen_lines(),
                Why::Overlap => atoms::overlap(),
            };
            Err((why, edit, line))
        }
    }
}

/// The version of the kernel twin that is loaded.
#[rustler::nif]
fn kernel_version() -> &'static str {
    cosmo_kernel::VERSION
}

/// One step of the phase machine: `(accepted, state, origin)`.
#[rustler::nif]
fn phase_step(
    state: &str,
    event: &str,
    origin: &str,
    evidence: bool,
) -> Result<(bool, &'static str, &'static str), Atom> {
    let state = phase::State::from_name(state).ok_or_else(atoms::unknown_state)?;
    let event = phase::Event::from_name(event).ok_or_else(atoms::unknown_event)?;
    let origin = phase::Origin::from_name(origin).ok_or_else(atoms::unknown_origin)?;
    let next = phase::step(state, event, origin, evidence);
    Ok((next.accepted, next.state.name(), next.origin.name()))
}

/// A cycle, held immutably: a step gives a new one, so the Elixir side cannot forge a state.
struct CycleState(Cycle);

#[rustler::resource_impl]
impl Resource for CycleState {}

#[derive(NifTaggedEnum)]
enum CycleEvent {
    Open {
        branches: usize,
    },
    Score {
        branch: usize,
        truth: u32,
        beauty: u32,
        power: u32,
        power_veto: bool,
    },
    CollapseChoice {
        branch: usize,
    },
    CollapseSurge,
    Emit,
    Archive,
}

impl From<CycleEvent> for Event {
    fn from(event: CycleEvent) -> Self {
        match event {
            CycleEvent::Open { branches } => Event::Open { branches },
            CycleEvent::Score {
                branch,
                truth,
                beauty,
                power,
                power_veto,
            } => Event::Score {
                branch,
                truth,
                beauty,
                power,
                power_veto,
            },
            CycleEvent::CollapseChoice { branch } => Event::CollapseChoice { branch },
            CycleEvent::CollapseSurge => Event::CollapseSurge,
            CycleEvent::Emit => Event::Emit,
            CycleEvent::Archive => Event::Archive,
        }
    }
}

/// A cycle that observes.
#[rustler::nif]
fn cycle_new() -> ResourceArc<CycleState> {
    ResourceArc::new(CycleState(Cycle::new()))
}

/// What a step gives: `(accepted, cycle, stage, chosen, deadlocked)`.
type CycleStep = (
    bool,
    ResourceArc<CycleState>,
    &'static str,
    Option<usize>,
    bool,
);

/// One step of the cycle machine.
#[rustler::nif]
fn cycle_step(cycle: ResourceArc<CycleState>, event: Term<'_>) -> NifResult<CycleStep> {
    // A malformed event is a badarg, like any other wrongly typed argument.
    let event: CycleEvent = event.decode().map_err(|_| Error::BadArg)?;
    let mut next = cycle.0.clone();
    let accepted = next.step(event.into());
    let (stage, chosen, deadlocked) = (next.stage().name(), next.chosen(), next.deadlocked());
    let cycle = if accepted {
        ResourceArc::new(CycleState(next))
    } else {
        cycle
    };
    Ok((accepted, cycle, stage, chosen, deadlocked))
}

rustler::init!("Elixir.CosmoHost.Native");
