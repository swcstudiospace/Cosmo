//! One deliberation cycle as a pure state machine: observe, reflect on 3 to 9 branches, collapse
//! to a live one, emit, archive. A refused event changes nothing.

pub const MIN_BRANCHES: usize = 3;
pub const MAX_BRANCHES: usize = 9;
pub const MAX_RETRIES: u8 = 3;
const MAX_MARK: u32 = 1000;
const TRUTH_FLOOR: u32 = 920;
const SURGE_ABOVE: u32 = 920;

/// How far the cycle has come.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Stage {
    #[default]
    Observe,
    Reflect,
    Collapsed,
    Emitted,
    Archived,
}

impl Stage {
    /// The name on the wire.
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Stage::Observe => "observe",
            Stage::Reflect => "reflect",
            Stage::Collapsed => "collapsed",
            Stage::Emitted => "emitted",
            Stage::Archived => "archived",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Mark {
    Unscored,
    Vetoed,
    /// Live, with its score.
    Alive(u32),
}

/// What may happen to a cycle.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Event {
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

/// The state of one cycle.
#[derive(Clone, Debug, Default)]
pub struct Cycle {
    stage: Stage,
    marks: Vec<Mark>,
    retries: u8,
    chosen: Option<usize>,
}

impl Cycle {
    /// A cycle that observes.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// How far the cycle has come.
    #[must_use]
    pub fn stage(&self) -> Stage {
        self.stage
    }

    /// The branch that the cycle collapsed to.
    #[must_use]
    pub fn chosen(&self) -> Option<usize> {
        self.chosen
    }

    /// How often a deadlocked cycle was opened again.
    #[must_use]
    pub fn retries(&self) -> u8 {
        self.retries
    }

    /// Every branch is scored and vetoed.
    #[must_use]
    pub fn deadlocked(&self) -> bool {
        self.stage == Stage::Reflect && self.marks.iter().all(|&mark| mark == Mark::Vetoed)
    }

    /// Takes one event. False means that it was refused.
    #[must_use]
    pub fn step(&mut self, event: Event) -> bool {
        match event {
            Event::Open { branches } => self.open(branches),
            Event::Score {
                branch,
                truth,
                beauty,
                power,
                power_veto,
            } => self.score(branch, truth, beauty, power, power_veto),
            Event::CollapseChoice { branch } => {
                let picked = matches!(self.marks.get(branch), Some(Mark::Alive(_)));
                self.collapse(picked.then_some(branch))
            }
            Event::CollapseSurge => self.collapse(self.surge()),
            Event::Emit => self.advance(Stage::Collapsed, Stage::Emitted),
            Event::Archive => self.advance(Stage::Emitted, Stage::Archived),
        }
    }

    fn open(&mut self, branches: usize) -> bool {
        if !(MIN_BRANCHES..=MAX_BRANCHES).contains(&branches) {
            return false;
        }
        match self.stage {
            Stage::Observe => {}
            Stage::Reflect => {
                if self.retries >= MAX_RETRIES || !self.deadlocked() {
                    return false;
                }
                self.retries += 1;
            }
            Stage::Collapsed | Stage::Emitted | Stage::Archived => return false,
        }
        self.marks.clear();
        self.marks.resize(branches, Mark::Unscored);
        self.stage = Stage::Reflect;
        true
    }

    fn score(
        &mut self,
        branch: usize,
        truth: u32,
        beauty: u32,
        power: u32,
        power_veto: bool,
    ) -> bool {
        if self.stage != Stage::Reflect || truth > MAX_MARK || beauty > MAX_MARK || power > MAX_MARK
        {
            return false;
        }
        match self.marks.get_mut(branch) {
            Some(mark @ Mark::Unscored) => {
                *mark = if truth < TRUTH_FLOOR || power_veto {
                    Mark::Vetoed
                } else {
                    Mark::Alive((truth * 50 + beauty * 25 + power * 25) / 100)
                };
                true
            }
            _ => false,
        }
    }

    /// The one live branch that scores above the surge line, if there is exactly one.
    fn surge(&self) -> Option<usize> {
        let mut above = self
            .marks
            .iter()
            .enumerate()
            .filter(|(_, mark)| matches!(mark, Mark::Alive(score) if *score > SURGE_ABOVE));
        match (above.next(), above.next()) {
            (Some((index, _)), None) => Some(index),
            _ => None,
        }
    }

    fn collapse(&mut self, picked: Option<usize>) -> bool {
        if self.stage != Stage::Reflect || picked.is_none() {
            return false;
        }
        self.chosen = picked;
        self.stage = Stage::Collapsed;
        true
    }

    fn advance(&mut self, from: Stage, to: Stage) -> bool {
        if self.stage != from {
            return false;
        }
        self.stage = to;
        true
    }
}
