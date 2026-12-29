//! The rollout gate. It knows no target by name: every check reads the policy. It mirrors the
//! Rattle crate `cosmo_deploy` under `kernel/core/deploy`. The gate is monotone: no policy can
//! allow an image whose verdict is not `verified`; a policy can only restrict further.

use std::borrow::Cow;

use serde_json::value::RawValue;

use super::evidence::{object, pick, string, Reason, BAD_REQUEST};
use super::{distro_reply, is_digest, is_label, DistroFields};
use crate::json;

/// The most targets in a policy.
const MAX_TARGETS: usize = 64;
/// The most image digests one target may allow.
const MAX_IMAGES: usize = 1024;
/// The most principals one target may name.
const MAX_PRINCIPALS: usize = 256;
/// The most bytes of a target's or a principal's name.
const MAX_NAME: usize = 128;

/// One target of a policy: the image digests it may run, and the principals that may deploy
/// them.
#[derive(Clone, Debug)]
pub struct Target<'a> {
    pub name: Cow<'a, str>,
    pub images: Vec<Cow<'a, str>>,
    pub principals: Vec<Cow<'a, str>>,
}

impl<'a> Target<'a> {
    /// One target of the policy. `Ok(None)` is a target that is not valid; a value that is not
    /// an object, or that repeats a key, is a bad request.
    fn read(value: &'a RawValue) -> Result<Option<Self>, Reason> {
        let members = object(value).ok_or(BAD_REQUEST)?;
        let [name, images, principals] =
            pick(&members, ["name", "images", "principals"]).ok_or(BAD_REQUEST)?;
        Ok(Self::valid(name, images, principals))
    }

    /// The target made of these values, if it is valid.
    fn valid(
        name: Option<&'a RawValue>,
        images: Option<&'a RawValue>,
        principals: Option<&'a RawValue>,
    ) -> Option<Self> {
        let name = string(name?)?;
        if !is_label(&name, MAX_NAME) {
            return None;
        }
        Some(Self {
            name,
            images: digests(images?)?,
            principals: labels(principals?)?,
        })
    }
}

/// The digests that the array value names: at most `MAX_IMAGES`, each exactly 64 lowercase hex
/// characters standing for 32 bytes.
fn digests<'a>(value: &'a RawValue) -> Option<Vec<Cow<'a, str>>> {
    json::items(value, MAX_IMAGES)?
        .into_iter()
        .map(|item| {
            let text = string(item)?;
            is_digest(&text).then_some(text)
        })
        .collect()
}

/// The labels that the array value names: at most `MAX_PRINCIPALS`, each label-like.
fn labels<'a>(value: &'a RawValue) -> Option<Vec<Cow<'a, str>>> {
    json::items(value, MAX_PRINCIPALS)?
        .into_iter()
        .map(|item| {
            let text = string(item)?;
            is_label(&text, MAX_NAME).then_some(text)
        })
        .collect()
}

/// A valid policy.
#[derive(Clone, Debug)]
pub struct Policy<'a> {
    pub targets: Vec<Target<'a>>,
}

impl<'a> Policy<'a> {
    /// The request's policy. `Ok(None)` is a policy that is not valid: too many targets, or a
    /// target that is not valid. A value that is not an object, or that repeats a key, is a
    /// bad request.
    fn read(value: Option<&'a RawValue>) -> Result<Option<Self>, Reason> {
        let members = value.and_then(object).ok_or(BAD_REQUEST)?;
        let [targets] = pick(&members, ["targets"]).ok_or(BAD_REQUEST)?;
        let Some(items) = targets.and_then(|targets| json::items(targets, MAX_TARGETS)) else {
            return Ok(None);
        };
        let mut out = Vec::new();
        for item in items {
            let Some(target) = Target::read(item)? else {
                return Ok(None);
            };
            // Two targets of one name make the policy ambiguous: the gate would judge
            // only the first, so the descriptor itself is invalid.
            if out
                .iter()
                .any(|existing: &Target<'_>| existing.name == target.name)
            {
                return Ok(None);
            }
            out.push(target);
        }
        Ok(Some(Self { targets: out }))
    }
}

/// `GATE`: whether the deployment may proceed. The checks run in the design's fixed order: the
/// policy, the target, the verdict, the image, the principal. Monotonicity: an allow requires
/// the `verified` verdict — there is no path past an unverified one, and the verdict is read
/// from the request, never from the policy — the image digest among the target's allowed
/// digests, and the principal among the target's principals.
///
/// # Errors
///
/// The first check that failed.
pub fn gate(
    policy: Option<&Policy<'_>>,
    target: &str,
    image: &str,
    verdict: &str,
    principal: &str,
) -> Result<(), Reason> {
    let policy = policy.ok_or("descriptor")?;
    let target = policy
        .targets
        .iter()
        .find(|candidate| candidate.name.as_ref() == target)
        .ok_or("target")?;
    if verdict != "verified" {
        return Err("unverified");
    }
    if !target
        .images
        .iter()
        .any(|allowed| allowed.as_ref() == image)
    {
        return Err("image");
    }
    if !target
        .principals
        .iter()
        .any(|allowed| allowed.as_ref() == principal)
    {
        return Err("principal");
    }
    Ok(())
}

/// Answers one event of the deploy machine.
pub(super) fn answer(event: &str, fields: &DistroFields<'_>) -> Result<String, Reason> {
    if event != "GATE" {
        return Err("unknown event");
    }
    let policy = Policy::read(fields.policy)?;
    let target = fields.target.and_then(string).ok_or(BAD_REQUEST)?;
    let image = fields.image.and_then(string).ok_or(BAD_REQUEST)?;
    let verdict = fields.verdict.and_then(string).ok_or(BAD_REQUEST)?;
    let principal = fields.principal.and_then(string).ok_or(BAD_REQUEST)?;
    // The reply names the image digest, so the field must be one: exactly 64 lowercase hex
    // characters. Anything else is a bad request, never echoed into a reply.
    if !is_digest(&image) {
        return Err(BAD_REQUEST);
    }
    Ok(
        match gate(policy.as_ref(), &target, &image, &verdict, &principal) {
            Ok(()) => distro_reply("allowed", "ok", Some(&image)),
            Err(reason) => distro_reply("failed", reason, Some(&image)),
        },
    )
}
