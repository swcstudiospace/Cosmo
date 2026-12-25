//! Tier selection: OpenShell on rootless Podman first, then OpenShell MicroVM (opt-in, needs working KVM),
//! then bwrap. agentos-local has no isolation and is only tried when the tier configuration
//! (`tiers` or OMP_SANDBOX_TIERS) names it. The chosen tier and every refusal reason are
//! returned so receipts say exactly what ran.
//! Port of src/core/providers/tiers.ts.
use serde_json::json;

use super::bwrap::BwrapTier;
use super::local::LocalTier;
use super::openshell::OpenShellTier;
use super::openshell_podman::OpenShellPodmanTier;
use super::types::{SandboxTier, TierOptions, TierUnavailable};

/// Tiers that can bind-mount a job's worktree. The others are skipped (with a reason) when one is requested.
pub const MOUNT_TIERS: [&str; 2] = ["openshell-podman", "bwrap"];

pub const TIER_NAMES: [&str; 4] = ["openshell-podman", "openshell", "bwrap", "agentos-local"];

/// Refuse unknown tier names up front: a typo must never fall through to the unisolated local tier.
pub fn validate_tiers(order: &[String]) -> Result<Vec<String>, String> {
    if order.is_empty() {
        return Err("tier order is empty".into());
    }
    let bad: Vec<&String> = order
        .iter()
        .filter(|n| !TIER_NAMES.contains(&n.as_str()))
        .collect();
    if !bad.is_empty() {
        return Err(format!(
            "unknown sandbox tier(s) {}; expected one of {}",
            serde_json::to_string(&bad).unwrap(),
            TIER_NAMES.join(", ")
        ));
    }
    Ok(order.to_vec())
}

fn make_tier(name: &str, ws: Option<String>) -> Box<dyn SandboxTier + Send> {
    match name {
        "openshell-podman" => Box::new(OpenShellPodmanTier::new(ws)),
        "openshell" => Box::new(OpenShellTier::new()),
        "bwrap" => Box::new(BwrapTier::new(None, ws, None)),
        _ => Box::new(LocalTier::new()),
    }
}

pub fn default_order() -> Vec<String> {
    match std::env::var("OMP_SANDBOX_TIERS") {
        Ok(v) => v.split(',').map(|s| s.to_string()).collect(),
        // Isolating tiers only: falling through to host processes must be asked for by name.
        Err(_) => TIER_NAMES
            .iter()
            .filter(|s| **s != "agentos-local")
            .map(|s| s.to_string())
            .collect(),
    }
}

pub fn start_tier(
    env: &[(String, String)],
    order: Option<Vec<String>>,
    opts: &TierOptions,
) -> Result<(Box<dyn SandboxTier + Send>, Vec<serde_json::Value>), String> {
    let order = validate_tiers(&order.unwrap_or_else(default_order))?;
    let mut skipped: Vec<serde_json::Value> = Vec::new();
    let ws = opts.workspace_host_path.clone();
    for name in &order {
        if ws.is_some() && !MOUNT_TIERS.contains(&name.as_str()) {
            skipped.push(json!({"tier": name, "reason": "cannot bind-mount workspace_host_path"}));
            continue;
        }
        let mut t = make_tier(name, ws.clone());
        match t.start(env) {
            Ok(()) => return Ok((t, skipped)),
            Err(e) => {
                let reason = match e.downcast_ref::<TierUnavailable>() {
                    Some(tu) => tu.detail.clone(),
                    None => format!("{e}"),
                };
                let leftovers = t.dispose();
                let mut entry = json!({"tier": name, "reason": reason});
                if !leftovers.is_empty() {
                    entry["leftovers"] = json!(leftovers);
                }
                skipped.push(entry);
            }
        }
    }
    Err(format!(
        "no sandbox tier available: {}",
        serde_json::to_string(&skipped).unwrap()
    ))
}
