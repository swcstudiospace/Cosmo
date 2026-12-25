//! GSD-Core inside the sandbox: `npx -y @opengsd/gsd-core@1.18.0 --claude --local` (omp loads project
//! .claude/commands as /gsd-* slash commands). First boot installs inside the sandbox into a fresh, empty
//! staging folder. Only a tier whose work folder is private (no mounted job worktree) fills the shared
//! host-side cache: a mounted worktree is shared with the host and other jobs, so whatever they write
//! into it during the install must never reach later workspaces. Later workspaces get a copy of the cache.
//! Port of src/core/gsd.ts.
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use crate::config::{self, GSD_CORE_VERSION};
use crate::providers::types::{ExecOptsTier, SandboxTier};

pub fn cache_dir() -> PathBuf {
    config::state()
        .join("cache")
        .join(format!("gsd-core-{GSD_CORE_VERSION}"))
}
fn marker_rel() -> PathBuf {
    Path::new(".claude")
        .join("commands")
        .join("gsd-plan-phase.md")
}
fn lock_path() -> PathBuf {
    let c = cache_dir();
    PathBuf::from(format!("{}.lock", c.to_string_lossy()))
}

/// A fill lock older than this is a crashed filler's leftover; it is cleared so the next install can fill.
pub const STALE_LOCK_MS: u64 = 15 * 60_000;

fn read_token(path: &Path) -> Option<String> {
    std::fs::read_to_string(path).ok()
}

fn mtime_ms(path: &Path) -> Option<u64> {
    std::fs::metadata(path)
        .ok()
        .and_then(|m| m.modified().ok())
        .map(|t| {
            t.duration_since(SystemTime::UNIX_EPOCH)
                .map(|d| d.as_millis() as u64)
                .unwrap_or(0)
        })
}

/// Clear a crashed filler's lock without ever removing a live one. The stale lock is moved aside with an atomic
/// rename (only one clearer wins) and its token compared with the one read before the move. If a newer, live lock
/// was moved instead (it replaced the stale one in between), it is linked back without replacing any other lock.
/// `before_move` is a test seam for that race. Returns true when a stale lock was cleared.
pub fn clear_stale_lock(now: u64, before_move: &dyn Fn()) -> bool {
    let lock = lock_path();

    let seen: Option<String> = match mtime_ms(&lock) {
        Some(m) if now.saturating_sub(m) > STALE_LOCK_MS => read_token(&lock),
        _ => return false,
    };
    before_move();
    let aside = PathBuf::from(format!(
        "{}.stale-{}-{}",
        lock.to_string_lossy(),
        std::process::id(),
        config::random_hex(4)
    ));
    if std::fs::rename(&lock, &aside).is_err() {
        return false; // another clearer won
    }
    if read_token(&aside) == seen {
        let _ = std::fs::remove_file(&aside);
        return true;
    }
    let _ = std::fs::hard_link(&aside, &lock);
    let _ = std::fs::remove_file(&aside);
    false
}

/// Fill CACHE from a trusted install tree, best effort: it never throws, so `up` never fails because of the
/// shared cache. Wrappers finishing their first installs together serialise on a cross-process lock file
/// (`<cache>.lock`, created with O_EXCL and holding a random token). The check-and-publish runs under it, so a
/// complete cache another wrapper published wins and is never replaced. A wrapper that finds the lock held skips
/// the fill (its own job already has the install) and clears the lock only if it is stale (see `clear_stale_lock`).
/// A lock is released only by the holder whose token it still carries.
/// Returns true when this call published the cache.
pub fn fill_cache(claude_dir: &Path) -> bool {
    fill_cache_at(claude_dir, config::now_ms())
}

pub fn fill_cache_at(claude_dir: &Path, now: u64) -> bool {
    let cache = cache_dir();
    let lock = lock_path();
    let token = format!("{}-{}", std::process::id(), config::random_hex(8));
    let _ = std::fs::create_dir_all(config::state().join("cache"));
    match std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&lock)
    {
        Ok(mut f) => {
            use std::io::Write;
            let _ = f.write_all(token.as_bytes());
        }
        Err(e) => {
            if e.kind() == std::io::ErrorKind::AlreadyExists {
                clear_stale_lock(now, &|| {});
            }
            return false;
        }
    }
    let result = (|| {
        if cache.join(marker_rel()).exists() {
            return false;
        }
        let tmp = PathBuf::from(format!(
            "{}.tmp-{}-{}",
            cache.to_string_lossy(),
            std::process::id(),
            config::random_hex(3)
        ));
        let published = (|| {
            cp_sync(claude_dir, &tmp.join(".claude")).ok()?;
            if cache.join(marker_rel()).exists() {
                return Some(false); // published meanwhile: it wins
            }
            let _ = std::fs::remove_dir_all(&cache);
            std::fs::rename(&tmp, &cache).ok()?;
            Some(true)
        })();
        let _ = std::fs::remove_dir_all(&tmp);
        published.unwrap_or(false)
    })();
    if read_token(&lock).as_deref() == Some(token.as_str()) {
        let _ = std::fs::remove_file(&lock);
    }
    result
}

/// Remove a destination entry WITHOUT following it if it is a symlink. The destination
/// tree can be a mounted PR worktree other jobs edit: a planted symlink at any depth must
/// never redirect a copy outside the tree (fs::copy / create_dir_all would follow it).
/// (Review F-19 — refuse_linked_claude only guarded the .claude roots, not deeper entries.)
fn unplant(to: &Path) -> std::io::Result<()> {
    match std::fs::symlink_metadata(to) {
        Ok(md) if md.file_type().is_symlink() => std::fs::remove_file(to),
        _ => Ok(()),
    }
}

fn cp_sync(src: &Path, dst: &Path) -> std::io::Result<()> {
    unplant(dst)?;
    std::fs::create_dir_all(dst)?;
    for e in std::fs::read_dir(src)? {
        let e = e?;
        let from = e.path();
        let to = dst.join(e.file_name());
        let ft = e.file_type()?;
        if ft.is_dir() {
            cp_sync(&from, &to)?;
        } else if ft.is_file() {
            unplant(&to)?;
            std::fs::copy(&from, &to)?;
        } else if ft.is_symlink() {
            // cpSync follows symlinks by default (dereference: false is NOT the Node default for cpSync;
            // Node cpSync dereferences only with {dereference:true}; default copies the link itself).
            let target = std::fs::read_link(&from)?;
            unplant(&to)?;
            if std::fs::symlink_metadata(&to).is_ok() {
                // A real file/dir already sits at the destination; replace it with the link.
                let md = std::fs::symlink_metadata(&to)?;
                if md.is_dir() {
                    std::fs::remove_dir_all(&to)?;
                } else {
                    std::fs::remove_file(&to)?;
                }
            }
            #[cfg(unix)]
            std::os::unix::fs::symlink(&target, &to)?;
        }
    }
    Ok(())
}

/// Host-side folder that is the sandbox workdir. On a mounted tier that is the mounted worktree, reached through the
/// tier's pinned descriptor (never the replaceable name). Throws if a mounted tier cannot name its pinned directory.
pub fn host_work_dir(tier: &dyn SandboxTier) -> Result<Option<String>, String> {
    if tier.workspace_host_path().is_some() {
        let pinned = tier.workspace_host_dir();
        return match pinned {
            Some(p) => Ok(Some(p)),
            None => {
                Err("mounted workspace is not pinned; refusing host-side writes by name".into())
            }
        };
    }
    Ok(tier
        .host_root()
        .map(|h| Path::new(&h).join("work").to_string_lossy().into_owned()))
}

fn is_link(p: &Path) -> bool {
    std::fs::symlink_metadata(p)
        .map(|m| m.file_type().is_symlink())
        .unwrap_or(false)
}

/// Refuse any of `dirs` the job replaced with a symlink.
fn refuse_linked(dirs: &[PathBuf], what: &str) -> Result<(), String> {
    for d in dirs {
        if is_link(d) {
            return Err(format!(
                "{} is a symlink; refusing to write {what} through it",
                d.display()
            ));
        }
    }
    Ok(())
}

fn refuse_linked_claude(work: &Path) -> Result<(), String> {
    refuse_linked(
        &[work.join(".claude"), work.join(".claude").join("commands")],
        "GSD commands",
    )
}

fn copy_claude(from: &Path, work: &Path) -> Result<(), String> {
    refuse_linked_claude(work)?;
    cp_sync(from, &work.join(".claude")).map_err(|e| format!("{e}"))
}

/// In-sandbox check-and-copy for a mounted worktree: the staging folder sits in a tree other jobs can edit,
/// so the host never reads it by name (it could be swapped for a link to another host checkout). Inside the
/// sandbox a swapped link can only reach what the sandbox already sees.
pub fn in_sandbox_copy() -> String {
    format!(
        "set -e; s=\"$1\"; test -f \"$s/{}\"; test ! -L .claude; test ! -L .claude/commands; mkdir -p .claude; cp -R \"$s/.claude/.\" .claude/",
        marker_rel().to_string_lossy().replace('\\', "/")
    )
}

/// Convert GSD agents to .omp/agents. With a host work folder the host converts, refusing linked agent folders
/// and files just as copyClaude refuses a linked `.claude`. Without one, the conversion runs inside the sandbox
/// and must produce agents.
fn convert_agents(tier: &dyn SandboxTier, host_work: Option<&Path>) -> Result<usize, String> {
    if let Some(hw) = host_work {
        return write_omp_agents(hw);
    }
    let c = tier
        .exec(
            &["node".into(), "-e".into(), IN_SANDBOX_CONVERT.into()],
            &ExecOptsTier {
                cwd: Some(tier.workdir().to_string()),
                timeout_ms: Some(60_000),
                input: Some(String::new()),
                ..Default::default()
            },
        )
        .map_err(|e| format!("{e}"))?;
    if c.code != Some(0) {
        return Err(format!(
            "GSD agent conversion failed in sandbox: {}",
            tail(&c.stderr, 400)
        ));
    }
    let n: usize = c
        .stdout
        .trim()
        .split('\n')
        .next_back()
        .and_then(|s| s.trim().parse().ok())
        .unwrap_or(0);
    if n == 0 {
        return Err(
            "GSD agent conversion produced no .omp/agents (omp would report Unknown agent gsd-*)"
                .into(),
        );
    }
    Ok(n)
}

pub fn ensure_gsd(tier: &dyn SandboxTier) -> Result<serde_json::Value, String> {
    let host_work = host_work_dir(tier)?;
    let shared = tier.workspace_host_path().is_some();
    let cache = cache_dir();
    if let Some(hw) = &host_work {
        if cache.join(marker_rel()).exists() {
            copy_claude(&cache.join(".claude"), Path::new(hw))?;
            let n = convert_agents(tier, Some(Path::new(hw)))?;
            return Ok(
                serde_json::json!({"source": "cache", "cache": cache.to_string_lossy(), "ompAgents": n}),
            );
        }
    }
    let argv: Vec<String> = vec![
        "npx".into(),
        "-y".into(),
        format!("@opengsd/gsd-core@{GSD_CORE_VERSION}"),
        "--claude".into(),
        "--local".into(),
        "--no-legacy-cleanup".into(),
    ];
    let install = |tier: &dyn SandboxTier, cwd: Option<String>| -> Result<(), String> {
        // Egress policy can take a moment to settle on a fresh sandbox: retry a few times.
        let mut r = crate::util::ExecResult {
            code: Some(1),
            stdout: String::new(),
            stderr: String::new(),
        };
        let transient = regex::Regex::new(
            r"EPERM|ECONNRESET|ETIMEDOUT|EAI_AGAIN|rejected by your operating system",
        )
        .unwrap();
        for i in 0..4 {
            r = tier
                .exec(
                    &argv,
                    &ExecOptsTier {
                        cwd: cwd.clone(),
                        timeout_ms: Some(600_000),
                        input: Some(String::new()),
                        ..Default::default()
                    },
                )
                .map_err(|e| format!("{e}"))?;
            if r.code == Some(0) || !transient.is_match(&r.stderr) {
                break;
            }
            std::thread::sleep(Duration::from_millis(15_000 * (i + 1)));
        }
        if r.code != Some(0) {
            return Err(format!(
                "GSD-Core install failed in sandbox (exit {}): {}",
                r.code.map(|c| c.to_string()).unwrap_or_default(),
                tail(&r.stderr, 600)
            ));
        }
        Ok(())
    };
    let host_work_path = host_work.map(PathBuf::from);
    if host_work_path.is_none() {
        install(tier, None)?;
        let n = convert_agents(tier, None)?;
        return Ok(
            serde_json::json!({"source": "installed-in-sandbox", "cache": null, "ompAgents": n}),
        );
    }
    let hw = host_work_path.unwrap();
    std::fs::create_dir_all(&hw).map_err(|e| format!("{e}"))?;
    let stage = tempfile_dir(&hw, ".omp-gsd-install-")?;
    let staged_rel = stage.file_name().unwrap().to_string_lossy().into_owned();
    let workdir = tier.workdir().to_string();
    let result = (|| {
        install(tier, Some(format!("{workdir}/{staged_rel}")))?;
        if shared {
            refuse_linked_claude(&hw)?;
            let c = tier
                .exec(
                    &[
                        "sh".into(),
                        "-c".into(),
                        in_sandbox_copy(),
                        "sh".into(),
                        staged_rel.clone(),
                    ],
                    &ExecOptsTier {
                        cwd: Some(workdir.clone()),
                        timeout_ms: Some(60_000),
                        input: Some(String::new()),
                        ..Default::default()
                    },
                )
                .map_err(|e| format!("{e}"))?;
            if c.code != Some(0) {
                return Err(format!("GSD-Core install produced no {} or .claude is a symlink (in-sandbox copy exit {}): {}", marker_rel().display(), c.code.map(|x| x.to_string()).unwrap_or_default(), tail(&c.stderr, 600)));
            }
            let n = convert_agents(tier, Some(&hw))?;
            return Ok(
                serde_json::json!({"source": "installed-in-sandbox", "cache": null, "ompAgents": n}),
            );
        }
        if !stage.join(marker_rel()).exists() {
            return Err("GSD-Core install produced no .claude/commands/gsd-plan-phase.md".into());
        }
        let published = fill_cache(&stage.join(".claude"));
        copy_claude(&stage.join(".claude"), &hw)?;
        let n = convert_agents(tier, Some(&hw))?;
        Ok(serde_json::json!({
            "source": "installed-in-sandbox",
            "cache": if published || cache.join(marker_rel()).exists() { serde_json::json!(cache.to_string_lossy()) } else { serde_json::Value::Null },
            "ompAgents": n,
        }))
    })();
    let _ = std::fs::remove_dir_all(&stage);
    result
}

fn tempfile_dir(parent: &Path, prefix: &str) -> Result<PathBuf, String> {
    for _ in 0..100 {
        let p = parent.join(format!("{prefix}{}", config::random_hex(4)));
        match std::fs::create_dir(&p) {
            Ok(()) => return Ok(p),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(format!("{e}")),
        }
    }
    Err("could not create staging dir".into())
}

pub fn gsd_commands_on_host(tier: &dyn SandboxTier) -> Result<Option<usize>, String> {
    let work = host_work_dir(tier)?;
    match work {
        None => Ok(None),
        Some(w) => {
            let d = Path::new(&w).join(".claude").join("commands");
            if !d.exists() {
                return Ok(Some(0));
            }
            let mut n = 0;
            for e in std::fs::read_dir(&d).map_err(|e| format!("{e}"))? {
                let e = e.map_err(|e| format!("{e}"))?;
                if e.file_name().to_string_lossy().starts_with("gsd-") {
                    n += 1;
                }
            }
            Ok(Some(n))
        }
    }
}

/// First body line of every generated agent file: only files carrying it are ever rewritten.
pub const GENERATED_MARK: &str = "<!-- omp-sandbox: generated from .claude/agents; project edits belong in a file without this line -->";

/// omp skips .claude/agents (Claude frontmatter is not its task-agent contract), so the GSD workflows'
/// `gsd-phase-researcher` / `gsd-planner` / `gsd-executor` ... spawns fail with "Unknown agent". Re-emit each
/// GSD agent as a project-level .omp/agents/<name>.md with only name + description.
pub fn write_omp_agents(host_work: &Path) -> Result<usize, String> {
    let src = host_work.join(".claude").join("agents");
    let dst = host_work.join(".omp").join("agents");
    refuse_linked(
        &[src.clone(), host_work.join(".omp"), dst.clone()],
        "GSD agents",
    )?;
    if !src.exists() {
        return Ok(0);
    }
    std::fs::create_dir_all(&dst).map_err(|e| format!("{e}"))?;
    let name_re = regex::Regex::new(r"^gsd-[a-z0-9-]+\.md$").unwrap();
    let mut files: Vec<String> = std::fs::read_dir(&src)
        .map_err(|e| format!("{e}"))?
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|f| name_re.is_match(f))
        .collect();
    files.sort();
    let mut n = 0;
    for f in files {
        let out = dst.join(&f);
        if is_link(&src.join(&f)) || is_link(&out) {
            continue; // never read or write through a planted link
        }
        let text = std::fs::read_to_string(src.join(&f)).map_err(|e| format!("{e}"))?;
        let m = match parse_frontmatter(&text) {
            Some(m) => m,
            None => continue,
        };
        let field = |k: &str| -> String {
            let re = regex::Regex::new(&format!(r"(?m)^{k}:\s*(.*)$")).unwrap();
            let v = re
                .captures(&m.0)
                .map(|c| c[1].to_string())
                .unwrap_or_default();
            v.trim().trim_matches(|c| c == '"' || c == '\'').to_string()
        };
        let name = {
            let v = field("name");
            if v.is_empty() {
                f.trim_end_matches(".md").to_string()
            } else {
                v
            }
        };
        let description = field("description");
        if description.is_empty() {
            continue;
        }
        // A project's own .omp/agents file (no generated mark) is kept as is and still counts as available.
        if out.exists()
            && !std::fs::read_to_string(&out)
                .map(|t| t.contains(GENERATED_MARK))
                .unwrap_or(false)
        {
            n += 1;
            continue;
        }
        let body = format!(
            "---\nname: {}\ndescription: {}\nspawns: \"*\"\n---\n{}\n{}",
            serde_json::to_string(&name).unwrap(),
            serde_json::to_string(&description).unwrap(),
            GENERATED_MARK,
            m.1
        );
        std::fs::write(&out, body).map_err(|e| format!("{e}"))?;
        n += 1;
    }
    Ok(n)
}

fn parse_frontmatter(text: &str) -> Option<(String, String)> {
    let re = regex::Regex::new(r"(?s)^---\n(.*?)\n---\n?(.*)$").unwrap();
    re.captures(text)
        .map(|c| (c[1].to_string(), c[2].to_string()))
}

/// Same conversion as write_omp_agents, as a self-contained script run with cwd = the sandbox workdir.
pub const IN_SANDBOX_CONVERT: &str = r#"const fs=require("fs"),p=require("path");const src=".claude/agents",dst=".omp/agents";let n=0;const MARK="<!-- omp-sandbox: generated from .claude/agents; project edits belong in a file without this line -->";
if(fs.existsSync(src)){fs.mkdirSync(dst,{recursive:true});for(const f of fs.readdirSync(src).filter(x=>/^gsd-[a-z0-9-]+\.md$/.test(x))){
const t=fs.readFileSync(p.join(src,f),"utf8");const m=/^---\n([\s\S]*?)\n---\n?([\s\S]*)$/.exec(t);if(!m)continue;
const g=k=>((new RegExp("^"+k+":\\s*(.*)$","m").exec(m[1])||[])[1]||"").trim().replace(/^["']|["']$/g,"");
const name=g("name")||f.replace(/\.md$/,""),d=g("description");if(!d)continue;const out=p.join(dst,f);
if(fs.existsSync(out)&&!fs.readFileSync(out,"utf8").includes(MARK)){n++;continue;}
fs.writeFileSync(out,"---\nname: "+JSON.stringify(name)+"\ndescription: "+JSON.stringify(d)+"\nspawns: \"*\"\n---\n"+MARK+"\n"+m[2]);n++;}}
console.log(n)"#;

pub fn tail(s: &str, n: usize) -> String {
    let chars: Vec<char> = s.chars().collect();
    if chars.len() <= n {
        s.to_string()
    } else {
        chars[chars.len() - n..].iter().collect()
    }
}
