//! One isolated place where omp + GSD run. Paths passed to exec/spawn are sandbox-side paths.
//! Port of src/core/providers/types.ts (ChildProcessWithoutNullStreams -> StdioProc).
use serde_json::Value;

use crate::util::StdioProc;

pub type TierName = &'static str;

#[derive(Debug, Clone, Default)]
pub struct ExecOptsTier {
    pub cwd: Option<String>,
    pub env: Vec<(String, String)>,
    pub timeout_ms: Option<u64>,
    pub input: Option<String>,
}

#[derive(Debug, Clone, Default)]
pub struct SpawnOptsTier {
    pub cwd: Option<String>,
    pub env: Vec<(String, String)>,
}

pub type TierErr = Box<dyn std::error::Error + Send + Sync>;

/// `start` is the only exclusive call; everything after it is `&self` so a status, abort or teardown never waits
/// behind a long exec.
pub trait SandboxTier: Sync {
    fn name(&self) -> &'static str;
    fn id(&self) -> &str;
    /// Sandbox-side project directory (GSD + omp cwd).
    fn workdir(&self) -> String;
    /// Sandbox-side root that agentOS mounts at /mnt/sandbox.
    fn sandbox_root(&self) -> String;
    /// Human-readable isolation summary for receipts.
    fn isolation(&self) -> &str;
    fn start(&mut self, env: &[(String, String)]) -> Result<(), TierErr>;
    /// Host directory bind-mounted read-write at `workdir`, when the job brought its own worktree.
    fn workspace_host_path(&self) -> Option<&str> {
        None
    }
    /// Host path for writing into the mounted worktree, tied to the directory checked at start.
    fn workspace_host_dir(&self) -> Option<String> {
        None
    }
    /// Host-side private root (tiers that have one); used by gsd.ts' hostWorkDir.
    fn host_root(&self) -> Option<String> {
        None
    }
    /// Base URL + token of the Sandbox Agent server inside the sandbox (agentOS external-sandbox contract).
    fn sandbox_agent(&self) -> (String, String);
    /// Long-lived process with piped stdio (omp --mode rpc).
    fn spawn_stdio(&self, argv: &[String], opts: &SpawnOptsTier) -> std::io::Result<StdioProc>;
    /// Resolves once everything `proc` started inside the sandbox is gone, not just the local process.
    /// Err if that cleanup failed, in which case the workdir may still be changing.
    fn settled(&self, _proc: &StdioProc) -> Result<(), String> {
        Ok(())
    }
    fn exec(
        &self,
        argv: &[String],
        opts: &ExecOptsTier,
    ) -> Result<crate::util::ExecResult, TierErr>;
    /// Host file -> sandbox path (tiers with an upload channel; Core falls back to exec stdin).
    fn upload(
        &self,
        _local: &str,
        _dest: &str,
    ) -> Option<Result<crate::util::ExecResult, TierErr>> {
        None
    }
    /// Whether this tier has an upload channel at all (seed_repo's `via` string names it).
    fn has_upload(&self) -> bool {
        false
    }
    /// Sandbox file -> host dir (export_commits' bundle channel).
    fn download(
        &self,
        _path: &str,
        _dest_dir: &str,
    ) -> Option<Result<crate::util::ExecResult, TierErr>> {
        None
    }
    /// Resources this tier owns that must be gone after dispose (pids, sandbox names, dirs).
    fn owned(&self) -> Value;
    /// Stop everything the tier owns. Safe to call while an exec is running: that is how it gets stopped.
    fn dispose(&self) -> Vec<String>;
}

#[derive(Debug)]
pub struct TierUnavailable {
    pub tier: String,
    pub detail: String,
}

impl std::fmt::Display for TierUnavailable {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{} unavailable: {}", self.tier, self.detail)
    }
}
impl std::error::Error for TierUnavailable {}

impl TierUnavailable {
    pub fn new(tier: &str, detail: impl Into<String>) -> TierUnavailable {
        TierUnavailable {
            tier: tier.to_string(),
            detail: detail.into(),
        }
    }
}

#[derive(Debug, Clone, Default)]
pub struct TierOptions {
    pub workspace_host_path: Option<String>,
}
