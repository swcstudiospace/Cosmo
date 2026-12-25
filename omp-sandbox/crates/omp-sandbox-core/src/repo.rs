//! Real-repo support for the sandbox: seed a ref from a host repo (git bundle over the tier's upload or exec stdin),
//! run allowlisted build/test commands, and export the new commits back (git bundle via the tier's download). No host mounts.
//! Port of src/core/repo.ts.

#[derive(Debug, Clone, Default, serde::Deserialize, serde::Serialize)]
pub struct SeedRepo {
    pub path: String,
    pub ref_: String,
    #[serde(rename = "authorName")]
    pub author_name: Option<String>,
    #[serde(rename = "authorEmail")]
    pub author_email: Option<String>,
}

impl SeedRepo {
    pub fn from_json(v: &serde_json::Value) -> SeedRepo {
        SeedRepo {
            path: v
                .get("path")
                .and_then(|x| x.as_str())
                .unwrap_or("")
                .to_string(),
            ref_: v
                .get("ref")
                .and_then(|x| x.as_str())
                .unwrap_or("")
                .to_string(),
            author_name: v
                .get("authorName")
                .and_then(|x| x.as_str())
                .map(|s| s.to_string()),
            author_email: v
                .get("authorEmail")
                .and_then(|x| x.as_str())
                .map(|s| s.to_string()),
        }
    }
}

/// Logical sandbox home in API arguments (`stage[].to`); each tier maps it onto its own home (sandboxHome).
pub const LOGICAL_HOME: &str = "/sandbox/home";
/// Binaries run_check may start (argv[0]); no shells.
pub const CHECK_BINS: [&str; 5] = ["npm", "npx", "node", "python3", "git"];
/// Default bound for one run_check call (a watch-mode or hung test cannot outlive it).
pub const CHECK_TIMEOUT_MS: u64 = 3_600_000;

/// The sandbox-side home of a tier: `<sandboxRoot>/home` (/sandbox/home on OpenShell, /sbx/home on bwrap, the private host dir on agentos-local).
pub fn sandbox_home(sandbox_root: &str) -> String {
    format!("{}/home", sandbox_root.trim_end_matches('/'))
}

/// Map a logical `/sandbox/home/...` path onto the tier's own home.
pub fn sandbox_path(sandbox_root: &str, logical: &str) -> Result<String, String> {
    if logical != LOGICAL_HOME && !logical.starts_with(&format!("{LOGICAL_HOME}/")) {
        return Err(format!("not a sandbox home path: {logical}"));
    }
    Ok(format!(
        "{}{}",
        sandbox_home(sandbox_root),
        &logical[LOGICAL_HOME.len()..]
    ))
}

/// A seedable branch name. `refs/heads/<b>` is shortened to `<b>`; any other full ref, a tag-like or detached
/// form, or a name git would reject is refused — the sandbox must check out a writable branch so its new commits
/// move the ref that export_commits reads.
pub fn seed_ref(ref_: &str) -> Result<String, String> {
    let short = ref_.strip_prefix("refs/heads/").unwrap_or(ref_);
    let ok = {
        let len_ok = !short.is_empty() && short.len() <= 200;
        let chars_ok = short
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '/' | '-'));
        len_ok
            && chars_ok
            && !short.starts_with("refs/")
            && !short.starts_with('-')
            && !short.starts_with('/')
            && !short.ends_with('/')
            && !short.ends_with('.')
            && !short.ends_with(".lock")
            && !short.contains("..")
            && !short.contains("//")
            && !short.split('/').any(|c| c.starts_with('.'))
            && short != "HEAD"
    };
    if !ok {
        return Err(format!(
            "seed_repo.ref must be a branch name (got {})",
            serde_json::to_string(ref_).unwrap()
        ));
    }
    Ok(short.to_string())
}

/// sh -c script: $1 branch, $2 author name, $3 author email, $4 bundle path. Checks the branch out as a real local
/// branch (refusing a detached HEAD), then prints the base commit and the untracked count last.
pub const REPO_SEED_SCRIPT: &str = "set -e\ngit init -q\ngit bundle verify -q \"$4\" >/dev/null\ngit config user.name \"$2\"\ngit config user.email \"$3\"\ngit config commit.gpgsign false\ngit fetch -q \"$4\" \"refs/heads/$1:refs/heads/$1\"\ngit checkout -q -f \"$1\"\n[ \"$(git symbolic-ref -q HEAD)\" = \"refs/heads/$1\" ] || { echo \"seed checkout is not on branch $1\" >&2; exit 3; }\nprintf '.claude/\\n.omp/\\n.agentos-probe.txt\\n' >> .git/info/exclude\nrm -f \"$4\"\ngit rev-parse HEAD\ngit status --porcelain | wc -l";
