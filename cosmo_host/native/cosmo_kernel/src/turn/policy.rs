//! Origin: wanda
//!
//! What may happen to a call. It is decided from the effect class of the tool, what the host
//! declared for it and the mode, and from nothing that a model or a hook wrote.

use super::{Class, Decision, Mode};

/// The verdict for a tool of `class`, for which the host declared `declared`.
///
/// Plan mode is an allow-list: only what reads runs. Outside it the host's word holds, and where
/// the host says nothing a read runs, a change to a file or a command asks, and an external action
/// is denied. An external action is never allowed outright, whatever the host says: it asks each
/// time.
#[must_use]
pub fn resolve(class: Class, declared: Option<Decision>, mode: Mode) -> Decision {
    if mode == Mode::Plan && class != Class::Read {
        return Decision::Deny;
    }
    let chosen = declared.unwrap_or(match class {
        Class::Read => Decision::Allow,
        Class::Write | Class::Execute => Decision::Ask,
        Class::External => Decision::Deny,
    });
    if class == Class::External && chosen == Decision::Allow {
        return Decision::Ask;
    }
    chosen
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_verdict_follows_the_policy() {
        use Decision::{Allow, Ask, Deny};
        // For each class: the verdicts in work mode for a declaration of none, allow, ask, deny.
        let work = [
            (Class::Read, [Allow, Allow, Ask, Deny]),
            (Class::Write, [Ask, Allow, Ask, Deny]),
            (Class::Execute, [Ask, Allow, Ask, Deny]),
            (Class::External, [Deny, Ask, Ask, Deny]),
        ];
        for (class, verdicts) in work {
            let declarations = [None, Some(Allow), Some(Ask), Some(Deny)];
            for (declared, verdict) in declarations.into_iter().zip(verdicts) {
                assert_eq!(resolve(class, declared, Mode::Work), verdict, "{class:?}");
                let planned = if class == Class::Read { verdict } else { Deny };
                assert_eq!(resolve(class, declared, Mode::Plan), planned, "{class:?}");
            }
        }
    }
}
