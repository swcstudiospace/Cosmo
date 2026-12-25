//! Paths and pinned versions. Everything lives under the repo's .state/ (gitignored).
//! Port of src/core/config.ts.
use std::path::{Path, PathBuf};

/// Package root (omp-sandbox/), i.e. two levels above crates/omp-sandbox-core's manifest dir.
/// Resolved at runtime from the core binary's location or OMP_SANDBOX_ROOT, falling back to cwd.
pub fn root() -> PathBuf {
    if let Ok(r) = std::env::var("OMP_SANDBOX_ROOT") {
        if !r.is_empty() {
            return PathBuf::from(r);
        }
    }
    // The binary lives in <root>/target/{debug,release}/; walk up looking for package.json's tree marker.
    let mut dir = std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(|p| p.to_path_buf()));
    for _ in 0..6 {
        match dir {
            Some(ref d) if d.join("sandbox").join("policy-podman.yaml").exists() => {
                return d.clone()
            }
            Some(ref d) => dir = d.parent().map(|p| p.to_path_buf()),
            None => break,
        }
    }
    // The TS core derived ROOT from its own source path, so it worked from any cwd. The Rust
    // equivalent is the compile-time manifest dir: a binary built from a tree (the normal case —
    // core_child locates it under that tree's target/) resolves that tree from any cwd and from
    // PATH, instead of silently falling back to whatever directory the caller happens to be in.
    let build_root = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("..");
    if build_root
        .join("sandbox")
        .join("policy-podman.yaml")
        .exists()
    {
        if let Ok(c) = build_root.canonicalize() {
            return c;
        }
    }
    std::env::current_dir().unwrap_or_else(|_| PathBuf::from("."))
}

pub fn state() -> PathBuf {
    match std::env::var("OMP_SANDBOX_STATE") {
        Ok(s) if !s.is_empty() => PathBuf::from(s),
        _ => root().join(".state"),
    }
}

pub fn home() -> PathBuf {
    std::env::var("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|_| PathBuf::from("/"))
}

pub struct Versions;
pub const OMP_VERSION: &str = "18.8.4";
pub const GSD_CORE_VERSION: &str = "1.18.0";
pub const AGENTOS_CORE_VERSION: &str = "0.4.3";
pub const OPENSHELL_VERSION: &str = "0.1.4";

pub fn versions_json() -> serde_json::Value {
    serde_json::json!({"omp": OMP_VERSION, "gsdCore": GSD_CORE_VERSION, "agentosCore": AGENTOS_CORE_VERSION, "openshell": OPENSHELL_VERSION})
}

pub fn node24_bin() -> PathBuf {
    match std::env::var("OMP_SANDBOX_NODE24") {
        Ok(s) if !s.is_empty() => PathBuf::from(s),
        _ => home().join("tools").join("node24").join("bin"),
    }
}

pub fn bun_install() -> PathBuf {
    match std::env::var("BUN_INSTALL") {
        Ok(s) if !s.is_empty() => PathBuf::from(s),
        _ => home().join(".bun"),
    }
}

/// First of `name` on PATH, so a toolchain installed outside ~/.bun is still found. Relative PATH entries are
/// skipped: the result becomes a symlink target inside a tier's private bin, where a relative path points elsewhere.
pub fn on_path(name: &str, path: Option<String>) -> Option<String> {
    let path = path.unwrap_or_else(|| std::env::var("PATH").unwrap_or_default());
    for d in path.split(':') {
        if !d.is_empty() && Path::new(d).is_absolute() && Path::new(d).join(name).exists() {
            return Some(Path::new(d).join(name).to_string_lossy().into_owned());
        }
    }
    None
}

/// An explicit setting wins; otherwise the first candidate that exists, else the first one (so errors name a real default).
pub fn pick_bin(explicit: Option<String>, candidates: Vec<Option<String>>) -> String {
    if let Some(e) = explicit {
        if !e.is_empty() {
            return resolve_path(&e);
        }
    }
    let real: Vec<String> = candidates.into_iter().flatten().collect();
    for c in &real {
        if Path::new(c).exists() {
            return c.clone();
        }
    }
    real.into_iter().next().unwrap_or_default()
}

fn resolve_path(p: &str) -> String {
    let path = Path::new(p);
    let abs = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir()
            .map(|c| c.join(path))
            .unwrap_or_else(|_| path.to_path_buf())
    };
    // Normalise "." / ".." lexically (std has no path normalise).
    let mut out = PathBuf::new();
    for comp in abs.components() {
        match comp {
            std::path::Component::CurDir => {}
            std::path::Component::ParentDir => {
                out.pop();
            }
            c => out.push(c.as_os_str()),
        }
    }
    out.to_string_lossy().into_owned()
}

pub fn omp_bin() -> String {
    pick_bin(
        std::env::var("OMP_SANDBOX_OMP").ok(),
        vec![
            Some(
                bun_install()
                    .join("bin")
                    .join("omp")
                    .to_string_lossy()
                    .into_owned(),
            ),
            on_path("omp", None),
        ],
    )
}

pub fn bun_exe() -> String {
    pick_bin(
        std::env::var("OMP_SANDBOX_BUN").ok(),
        vec![
            Some(
                bun_install()
                    .join("bin")
                    .join("bun")
                    .to_string_lossy()
                    .into_owned(),
            ),
            on_path("bun", None),
        ],
    )
}

/// Where a launcher really lives (links resolved), so the fallback tiers link and mount the file itself, not a host-only link.
pub fn real_bin(p: &str) -> String {
    std::fs::canonicalize(p)
        .map(|c| c.to_string_lossy().into_owned())
        .unwrap_or_else(|_| p.to_string())
}

/// The folder a sandbox must see read-only for `bin` to run: its outermost node_modules tree (a JS entry such as
/// omp's cli.js needs its dependencies), never the project above it, else the file's own folder.
pub fn toolchain_root(bin: &str) -> String {
    let real = real_bin(bin);
    if let Some(i) = real.find("/node_modules/") {
        return format!("{}/node_modules", &real[..i]);
    }
    Path::new(&real)
        .parent()
        .map(|p| p.to_string_lossy().into_owned())
        .unwrap_or_default()
}

pub fn sandbox_agent_bin() -> PathBuf {
    root()
        .join("node_modules")
        .join("@sandbox-agent")
        .join("cli-linux-x64")
        .join("bin")
        .join("sandbox-agent")
}

pub fn openshell_bin() -> String {
    std::env::var("OMP_SANDBOX_OPENSHELL").unwrap_or_else(|_| {
        home()
            .join(".local")
            .join("opt")
            .join("openshell")
            .join(OPENSHELL_VERSION)
            .join("bin")
            .join("openshell")
            .to_string_lossy()
            .into_owned()
    })
}

pub fn openshell_gateway_bin() -> PathBuf {
    Path::new(&openshell_bin())
        .parent()
        .map(|p| p.join("openshell-gateway"))
        .unwrap_or_default()
}

/// Loopback mTLS PKI generated by `openshell-gateway generate-certs` (CLI gateway "box-vm" -> 127.0.0.1:18081).
pub fn openshell_tls() -> PathBuf {
    match std::env::var("OMP_SANDBOX_OPENSHELL_TLS") {
        Ok(s) if !s.is_empty() => PathBuf::from(s),
        _ => home()
            .join(".local")
            .join("state")
            .join("openshell-vm")
            .join("tls"),
    }
}

pub fn openshell_gateway_port() -> u16 {
    std::env::var("OMP_SANDBOX_OPENSHELL_PORT")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(18081)
}

pub fn openshell_mount_gateway_port() -> u16 {
    std::env::var("OMP_SANDBOX_OPENSHELL_MOUNT_PORT")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(18082)
}

pub fn podman_image() -> String {
    std::env::var("OMP_SANDBOX_PODMAN_IMAGE").unwrap_or_else(|_| "localhost/omp-sandbox:0.1".into())
}

pub fn podman_bin() -> String {
    std::env::var("OMP_SANDBOX_PODMAN").unwrap_or_else(|_| "/usr/bin/podman".into())
}

pub fn node_bin() -> String {
    std::env::var("OMP_SANDBOX_NODE").unwrap_or_else(|_| "node".into())
}

/// Each plan login has its own plan/build pair: ChatGPT plans on Sol and builds on Luna; Z.ai plans on GLM-5.3 and builds on GLM-5.3-flash.
pub fn plan_models(plan: &str, stage: &str) -> Option<&'static str> {
    match (plan, stage) {
        ("chatgpt", "plan") => Some("openai-codex/gpt-6.1-sol"),
        ("chatgpt", "execute") => Some("openai-codex/gpt-6-luna"),
        ("zai", "plan") => Some("zai/glm-5.3"),
        ("zai", "execute") => Some("zai/glm-5.3-flash"),
        _ => None,
    }
}

pub const PLANS: [&str; 2] = ["chatgpt", "zai"];
pub const PLAN_PREFERENCE: [&str; 2] = ["chatgpt", "zai"];

pub fn stage_models(stage: &str) -> Option<(&'static str, &'static str)> {
    match stage {
        "plan" => Some(("openai-codex/gpt-6.1-sol", "zai/glm-5.3")),
        "execute" => Some(("openai-codex/gpt-6-luna", "zai/glm-5.3-flash")),
        _ => None,
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct StageRoute {
    pub plan: String,
    pub primary: String,
    pub fallback: Option<String>,
    pub fallback_plan: Option<String>,
}

/// Primary and fallback model for one job. `plan` picks the primary plan login for this job (Z.ai can be the primary,
/// not only the fallback); later plans in PLAN_PREFERENCE are the fallback, so a Z.ai-primary job has none.
pub fn stage_route(stage: &str, plan: Option<&str>) -> Result<StageRoute, String> {
    if stage_models(stage).is_none() {
        return Err(format!(
            "unknown stage {}; expected plan|execute",
            serde_json::to_string(stage).unwrap()
        ));
    }
    let first = plan.unwrap_or(PLAN_PREFERENCE[0]);
    if !PLANS.contains(&first) {
        return Err(format!(
            "unknown plan {}; expected one of {}",
            serde_json::to_string(&plan).unwrap(),
            PLANS.join("|")
        ));
    }
    let idx = PLAN_PREFERENCE.iter().position(|p| *p == first).unwrap();
    let next = PLAN_PREFERENCE.get(idx + 1).copied();
    Ok(StageRoute {
        plan: first.to_string(),
        primary: plan_models(first, stage).unwrap().to_string(),
        fallback: next.map(|n| plan_models(n, stage).unwrap().to_string()),
        fallback_plan: next.map(|n| n.to_string()),
    })
}

pub const MAGIC: &str = "orchestrate workflowz ultrathink";

/// "YYYY-MM-DDTHH:MM:SS AEDT" in Australia/Sydney (the TS original appends the literal " AEDT"
/// after a sv-SE formatted Sydney time; that includes during AEST months — parity kept).
pub fn aedt() -> String {
    aedt_at(std::time::SystemTime::now())
}

pub fn aedt_at(t: std::time::SystemTime) -> String {
    let secs = t
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    let offset = sydney_offset_seconds(secs);
    let local = secs + offset;
    let (y, mo, d, h, mi, s) = civil_from_unix(local);
    format!("{y:04}-{mo:02}-{d:02}T{h:02}:{mi:02}:{s:02} AEDT")
}

/// Australia/Sydney offset: UTC+11 from the first Sunday of October 02:00 AEST to the first
/// Sunday of April 03:00 AEDT, else UTC+10.
fn sydney_offset_seconds(utc_secs: i64) -> i64 {
    let (y, _, _, _, _, _) = civil_from_unix(utc_secs);
    // DST window that starts in October of year y-1 may still cover Jan..Apr of year y.
    for start_year in [y - 1, y] {
        let start = first_sunday(start_year, 10) * 86400 + 2 * 3600 - 10 * 3600; // 02:00 AEST = UTC prev day 16:00
        let end_year = start_year + 1;
        let end = first_sunday(end_year, 4) * 86400 + 3 * 3600 - 11 * 3600; // 03:00 AEDT
        if utc_secs >= start && utc_secs < end {
            return 11 * 3600;
        }
    }
    10 * 3600
}

/// Day-of-epoch (days since 1970-01-01) of the first Sunday of the given month.
fn first_sunday(year: i64, month: i64) -> i64 {
    let days = days_from_civil(year, month, 1);
    // 1970-01-01 was a Thursday; weekday 0=Sunday.
    let wd = (days + 4).rem_euclid(7);
    days + (7 - wd) % 7
}

pub fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146097 + doe - 719468
}

pub fn civil_from_unix(secs: i64) -> (i64, i64, i64, i64, i64, i64) {
    let days = secs.div_euclid(86400);
    let rem = secs.rem_euclid(86400);
    let z = days + 719468;
    let era = if z >= 0 { z } else { z - 146096 } / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    (y, m, d, rem / 3600, (rem % 3600) / 60, rem % 60)
}

pub fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// JS Number#toString(36) for the millisecond values rid uses (integer part only matters here).
pub fn base36(n: u64) -> String {
    if n == 0 {
        return "0".into();
    }
    let mut v = n;
    let mut s = String::new();
    while v > 0 {
        let d = (v % 36) as u8;
        s.push(if d < 10 {
            (b'0' + d) as char
        } else {
            (b'a' + d - 10) as char
        });
        v /= 36;
    }
    s.chars().rev().collect()
}

pub fn random_hex(bytes: usize) -> String {
    let mut buf = vec![0u8; bytes];
    // /dev/urandom: no extra dependency for the few random ids/tokens this crate mints.
    // Fail closed: this helper mints sandbox-agent tokens, lock nonces and ids, so a urandom
    // failure must never silently degrade to predictable all-zero values (the TS original used
    // crypto.randomBytes, which throws). A panic here is a loud, closed failure.
    use std::io::Read;
    let mut f = std::fs::File::open("/dev/urandom")
        .expect("random_hex: /dev/urandom unavailable - refusing to mint predictable tokens");
    f.read_exact(&mut buf)
        .expect("random_hex: /dev/urandom read failed - refusing to mint predictable tokens");
    buf.iter().map(|b| format!("{b:02x}")).collect()
}
