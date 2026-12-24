//! Cosmo native core: the NIF boundary over the Rust kernel twin (`cosmo_kernel`).
//!
//! Every function is a pure, bounded step, so it runs on a regular scheduler. Arguments of the
//! wrong type raise `badarg`, and a panic is contained by Rustler; neither takes the BEAM down.

use cosmo_kernel::cycle::{Cycle, Event};
use cosmo_kernel::phase;
use rustler::{Atom, Error, NifResult, NifTaggedEnum, Resource, ResourceArc, Term};

mod atoms {
    rustler::atoms! {
        unknown_state,
        unknown_event,
        unknown_origin,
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
