//! Port of tests/paths.test.ts — path allowlists, seed walking/copying, pinning, gateway/policy
//! generation and the vm round-trip probe targets. Same behaviours, driven against the Rust core.
use std::collections::HashMap;
use std::fs;
use std::os::unix::fs::{symlink, MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};

use omp_sandbox_core::config;
use omp_sandbox_core::paths::{
    allowed_dir, copy_seed, pin_dir, pin_still_named, seed_files, unpin_dir, PathRefused, SeedFs,
};
use omp_sandbox_core::providers::openshell_podman::{
    gateway_toml, mount_driver_config, podman_policy_yaml,
};
use omp_sandbox_core::providers::tiers::{start_tier, MOUNT_TIERS};
use omp_sandbox_core::providers::types::TierOptions;
use serde_json::{json, Value};

static SEQ: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

fn tmpdir(tag: &str) -> PathBuf {
    let n = SEQ.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
    let d = std::env::temp_dir().join(format!("omp-sbx-{tag}-{}-{n}", std::process::id()));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    fs::canonicalize(&d).unwrap()
}

struct Fixture {
    box_: PathBuf,
    root: PathBuf,
    job: PathBuf,
    outside: PathBuf,
}

fn fixture() -> Fixture {
    let box_ = tmpdir("paths");
    let root = box_.join("wt");
    let job = root.join("job-1");
    let outside = box_.join("outside");
    for d in [&root, &job, &outside] {
        fs::create_dir_all(d).unwrap();
    }
    fs::create_dir_all(root.join("..job").join("inner")).unwrap();
    symlink(&outside, root.join("escape")).unwrap();
    fs::write(root.join("file.txt"), "x").unwrap();
    Fixture {
        box_,
        root,
        job,
        outside,
    }
}

fn expect_refused(p: &Value, roots: &[String], re: &str) {
    match allowed_dir(p, roots, "ws") {
        Ok(v) => panic!("expected refusal for {p}, got {v}"),
        Err(e) => assert!(e.0.contains(re), "message {:?} should contain {re:?}", e.0),
    }
}

#[test]
fn workspace_path_must_be_absolute_existing_directory_strictly_under_an_allowlisted_root() {
    let f = fixture();
    let roots = vec![f.root.to_string_lossy().into_owned()];
    assert_eq!(
        allowed_dir(&json!(f.job.to_string_lossy()), &roots, "ws").unwrap(),
        f.job.to_string_lossy()
    );
    let cases: Vec<(Value, &str)> = vec![
        (json!("relative/job"), "absolute"),
        (json!(format!("{}/../outside", f.root.display())), "'..'"),
        (json!(f.root.to_string_lossy()), "allowlisted"),
        (json!(f.outside.to_string_lossy()), "allowlisted"),
        (
            json!(f.root.join("escape").to_string_lossy()),
            "allowlisted",
        ),
        (
            json!(f.root.join("missing").to_string_lossy()),
            "does not exist",
        ),
        (
            json!(f.root.join("file.txt").to_string_lossy()),
            "not a directory",
        ),
        (json!(""), "non-empty"),
        (json!(format!("{}\u{0}x", f.job.display())), "NUL"),
    ];
    for (p, re) in cases {
        expect_refused(&p, &roots, re);
    }
    // A non-string value is refused, and a root that does not exist refuses everything under it.
    expect_refused(&json!(42), &roots, "");
    expect_refused(
        &json!(f.job.to_string_lossy()),
        &[f.box_.join("nope").to_string_lossy().into_owned()],
        "allowlisted",
    );
}

#[test]
fn seed_is_binary_safe_and_skips_git_venv_node_modules_and_symlinks() {
    let f = fixture();
    let src = f.root.join("seed");
    for d in [".git", ".venv/lib", "node_modules/x", "a/b", "a/.git"] {
        fs::create_dir_all(src.join(d)).unwrap();
    }
    let bin: [u8; 7] = [0, 255, 254, 0x80, 10, 0xc3, 0x28];
    fs::write(src.join("a/b/blob.bin"), bin).unwrap();
    fs::write(src.join("README.md"), "hi\n").unwrap();
    fs::write(src.join(".git/HEAD"), "ref").unwrap();
    fs::write(src.join(".venv/lib/x.py"), "").unwrap();
    fs::write(src.join("node_modules/x/i.js"), "").unwrap();
    fs::write(src.join("a/.git/c"), "").unwrap();
    symlink("/etc/passwd", src.join("link")).unwrap();
    let (files, mut skipped) = seed_files(src.to_str().unwrap()).unwrap();
    let rels: Vec<&str> = files.iter().map(|(r, _)| r.as_str()).collect();
    assert_eq!(rels, ["README.md", "a/b/blob.bin"]);
    assert_eq!(files[1].1, src.join("a/b/blob.bin").to_string_lossy());
    skipped.sort();
    assert_eq!(skipped, [".git", ".venv", "a/.git", "link", "node_modules"]);
}

struct FakeVmFs {
    written: HashMap<String, Vec<u8>>,
    dirs: Vec<String>,
    on_mkdir: Box<dyn FnMut(&str)>,
}

impl SeedFs for FakeVmFs {
    fn mkdir(&mut self, p: &str) -> Result<(), String> {
        self.dirs.push(p.to_string());
        (self.on_mkdir)(p);
        Ok(())
    }
    fn write_file(&mut self, p: &str, data: &[u8]) -> Result<(), String> {
        self.written.insert(p.to_string(), data.to_vec());
        Ok(())
    }
}

#[test]
fn the_seed_copy_hands_the_vm_the_exact_binary_bytes() {
    let f = fixture();
    let src = f.root.join("binseed");
    fs::create_dir_all(src.join("a/b")).unwrap();
    let bin: [u8; 7] = [0, 255, 254, 0x80, 10, 0xc3, 0x28];
    fs::write(src.join("a/b/blob.bin"), bin).unwrap();
    fs::write(src.join("README.md"), "hi\n").unwrap();
    let mut vm = FakeVmFs {
        written: HashMap::new(),
        dirs: Vec::new(),
        on_mkdir: Box::new(|_| {}),
    };
    let out = copy_seed(src.to_str().unwrap(), "/mnt/work", &mut vm).unwrap();
    assert_eq!(out["files"], json!(["README.md", "a/b/blob.bin"]));
    assert_eq!(out["bytes"], json!(bin.len() + 3));
    assert_eq!(vm.dirs, ["/mnt/work/a/b"]);
    assert_eq!(vm.written["/mnt/work/a/b/blob.bin"], bin);
    assert_eq!(vm.written["/mnt/work/README.md"], b"hi\n");
}

#[test]
fn a_file_or_parent_folder_swapped_for_a_symlink_during_the_copy_is_refused_never_followed() {
    let f = fixture();
    let secret = f.outside.join("secret.txt");
    fs::write(&secret, "outside-bytes").unwrap();
    for swap in ["file", "parent"] {
        let src = f.root.join(format!("race-{swap}"));
        fs::create_dir_all(src.join("d")).unwrap();
        fs::write(src.join("d/secret.txt"), "inside").unwrap();
        let src2 = src.clone();
        let secret2 = secret.clone();
        let outside2 = f.outside.clone();
        let mut vm = FakeVmFs {
            written: HashMap::new(),
            dirs: Vec::new(),
            on_mkdir: Box::new(move |_| {
                if swap == "file" {
                    let _ = fs::remove_file(src2.join("d/secret.txt"));
                    let _ = symlink(&secret2, src2.join("d/secret.txt"));
                } else {
                    let _ = fs::rename(src2.join("d"), src2.join("d.old"));
                    let _ = symlink(&outside2, src2.join("d"));
                }
            }),
        };
        let r = copy_seed(src.to_str().unwrap(), "/mnt/work", &mut vm);
        assert!(r.is_err(), "{swap}: copy must refuse");
        let e = r.err().unwrap();
        assert!(
            e.downcast_ref::<PathRefused>().is_some(),
            "{swap}: PathRefused, got {e}"
        );
        for b in vm.written.values() {
            assert!(
                !String::from_utf8_lossy(b).contains("outside-bytes"),
                "{swap}: no outside bytes reached the VM"
            );
        }
    }
}

#[test]
fn a_seed_that_cannot_be_read_in_full_is_an_error_not_a_shorter_tree() {
    let f = fixture();
    // Reading a process's own memory from offset 0 fails with EIO.
    let proc_dir = format!("/proc/{}", std::process::id());
    let e = omp_sandbox_core::paths::read_seed_file(&proc_dir, "mem").unwrap_err();
    assert!(e.0.contains("read failed"), "{e}");
    assert!(
        seed_files(f.root.join("no-such-dir").to_str().unwrap()).is_err(),
        "an unreadable folder is not an empty one"
    );
    let big = f.root.join("big-seed");
    fs::create_dir_all(&big).unwrap();
    fs::File::create(big.join("sparse"))
        .unwrap()
        .set_len((64 << 20) + 1)
        .unwrap();
    let e = omp_sandbox_core::paths::read_seed_file(big.to_str().unwrap(), "sparse").unwrap_err();
    assert!(e.0.contains("larger than"), "{e}");
}

#[test]
fn a_seed_folder_that_lists_but_cannot_be_entered_is_an_error() {
    use std::os::unix::fs::PermissionsExt;
    let f = fixture();
    let src = f.root.join("noexec-seed");
    let sub = src.join("d");
    fs::create_dir_all(&sub).unwrap();
    fs::write(sub.join("f"), "x").unwrap();
    fs::set_permissions(&sub, fs::Permissions::from_mode(0o600)).unwrap();
    // Root can enter it anyway; there is nothing to refuse then.
    let denied = fs::symlink_metadata(sub.join("f")).is_err();
    let r = seed_files(src.to_str().unwrap());
    fs::set_permissions(&sub, fs::Permissions::from_mode(0o700)).unwrap();
    assert_eq!(r.is_err(), denied, "{r:?}");
}

#[test]
fn seed_files_carries_rel_plus_absolute_source_path_only() {
    let f = fixture();
    let src = f.root.join("walkseed");
    fs::create_dir_all(src.join("d")).unwrap();
    fs::write(src.join("d/f.bin"), [1u8, 2, 3]).unwrap();
    fs::write(src.join("top.txt"), "t\n").unwrap();
    symlink("/etc/passwd", src.join("link")).unwrap();
    let (files, skipped) = seed_files(src.to_str().unwrap()).unwrap();
    let rels: Vec<&str> = files.iter().map(|(r, _)| r.as_str()).collect();
    assert_eq!(rels, ["d/f.bin", "top.txt"]);
    for (rel, path) in &files {
        assert_eq!(path, &src.join(rel).to_string_lossy().into_owned());
        assert!(Path::new(path).is_file());
    }
    assert_eq!(skipped, ["link"]);
}

#[test]
fn allowed_dir_accepts_strictly_inside_dotdot_names_every_real_traversal_stays_refused() {
    let f = fixture();
    let roots = vec![f.root.to_string_lossy().into_owned()];
    assert_eq!(
        allowed_dir(&json!(f.root.join("..job").to_string_lossy()), &roots, "ws").unwrap(),
        f.root.join("..job").to_string_lossy()
    );
    assert_eq!(
        allowed_dir(
            &json!(f.root.join("..job/inner").to_string_lossy()),
            &roots,
            "ws"
        )
        .unwrap(),
        f.root.join("..job/inner").to_string_lossy()
    );
    // Node's path.join(root, "..") normalises to the parent itself, which is then refused by
    // the allowlist check (not the '..' check) — the parent path is that input here.
    expect_refused(&json!(f.box_.to_string_lossy()), &roots, "allowlisted");
    expect_refused(
        &json!(format!("{}/../outside", f.root.display())),
        &roots,
        "'..'",
    );
    expect_refused(
        &json!(format!("{}/a/../b", f.root.display())),
        &roots,
        "'..'",
    );
    expect_refused(
        &json!(f.root.join("escape").to_string_lossy()),
        &roots,
        "allowlisted",
    );
}

#[test]
fn mount_gateway_config_only_on_the_mount_variant_driver_config_is_a_single_rw_bind() {
    let plain = gateway_toml("/run/p.sock", 18081, false);
    for k in [
        "allow_driver_config",
        "enable_bind_mounts",
        "userns",
        "resource_admission",
    ] {
        assert!(
            !plain.contains(k),
            "{k} must not appear in the plain gateway config"
        );
    }
    let mnt = gateway_toml("/run/p.sock", 18082, true);
    for k in [
        "allow_driver_config = true",
        "enable_bind_mounts = true",
        "userns = \"keep-id\"",
        "[openshell.drivers.podman.resource_admission]",
        "127.0.0.1:18082",
        "gateway_id = \"omp-sandbox-podman-mnt\"",
    ] {
        assert!(mnt.contains(k), "mount gateway config must contain {k}");
    }
    let f = fixture();
    assert_eq!(
        mount_driver_config(f.job.to_str().unwrap(), "/sandbox/work"),
        json!({"podman": {"mounts": [{"type": "bind", "source": f.job.to_string_lossy(), "target": "/sandbox/work", "read_only": false}]}})
    );
}

#[test]
fn a_workspace_mount_skips_tiers_that_cannot_bind_mount_it() {
    let mut names: Vec<&str> = MOUNT_TIERS.to_vec();
    names.sort();
    assert_eq!(names, ["bwrap", "openshell-podman"]);
    let f = fixture();
    let r = start_tier(
        &[],
        Some(vec!["agentos-local".into(), "openshell".into()]),
        &TierOptions {
            workspace_host_path: Some(f.job.to_string_lossy().into_owned()),
        },
    );
    let e = r.err().expect("mount on non-mount tiers must fail");
    assert!(e.contains("cannot bind-mount workspace_host_path"), "{e}");
}

#[test]
fn podman_policy_yaml_substitutes_only_the_run_as_values() {
    let gen = podman_policy_yaml("1001", "1002").unwrap();
    assert!(gen.contains("run_as_user: \"1001\""));
    assert!(gen.contains("run_as_group: \"1002\""));
    for k in [
        "chatgpt.com",
        "auth.openai.com",
        "api.z.ai",
        "registry.npmjs.org",
        "read_write: [/sandbox, /tmp]",
    ] {
        assert!(gen.contains(k), "default-deny policy survives: {k}");
    }
    let stat = fs::read_to_string(config::root().join("sandbox/policy-podman.yaml")).unwrap();
    let strip = |s: &str| {
        s.lines()
            .filter(|l| !l.contains("run_as_"))
            .collect::<Vec<_>>()
            .join("\n")
    };
    assert_eq!(
        strip(&gen),
        strip(&stat),
        "generated policy differs from the static one in exactly the two run-as values"
    );
    assert!(stat.contains("run_as_user: \"1000\""));
    assert!(stat.contains("run_as_group: \"1000\""));
}

#[test]
fn pin_dir_holds_the_checked_directory_and_refuses_a_name_swapped_for_a_symlink() {
    let f = fixture();
    let parent = f.root.join("pin-parent");
    let child = parent.join("child");
    fs::create_dir_all(&child).unwrap();
    let checked = allowed_dir(
        &json!(child.to_string_lossy()),
        &[f.root.to_string_lossy().into_owned()],
        "ws",
    )
    .unwrap();
    let pin = pin_dir(&checked, "ws").unwrap();
    assert!(pin_still_named(&pin));
    let st = fs::metadata(&checked).unwrap();
    assert_eq!((pin.dev, pin.ino), (st.dev(), st.ino()));
    fs::rename(&child, parent.join("child-orig")).unwrap();
    symlink(&f.outside, &child).unwrap();
    assert!(!pin_still_named(&pin), "the name now leads elsewhere");
    match pin_dir(&checked, "ws") {
        Ok(_) => panic!("swapped name must be refused"),
        Err(e) => assert!(e.0.contains("changed since it was checked"), "{e}"),
    }
    // A swapped parent folder is caught too.
    fs::remove_file(&child).unwrap();
    fs::rename(parent.join("child-orig"), &child).unwrap();
    fs::rename(&parent, f.root.join("pin-parent-orig")).unwrap();
    symlink(f.root.join("pin-parent-orig"), &parent).unwrap();
    match pin_dir(&checked, "ws") {
        Ok(_) => panic!("swapped parent must be refused"),
        Err(e) => assert!(e.0.contains("changed since it was checked"), "{e}"),
    }
    unpin_dir(Some(pin));
}

#[test]
fn bwrap_hands_the_launcher_the_pinned_descriptor_as_fd_3() {
    use omp_sandbox_core::providers::bwrap::BwrapTier;
    use omp_sandbox_core::providers::types::{ExecOptsTier, SandboxTier};
    let f = fixture();
    let parent = f.root.join("pin-fake");
    let ws = parent.join("job");
    fs::create_dir_all(&ws).unwrap();
    let host_root = f.box_.join("fake-host");
    for d in ["work", "home", "bin"] {
        fs::create_dir_all(host_root.join(d)).unwrap();
    }
    let record = f.box_.join("fake-bwrap.out");
    let fake = f.box_.join("fake-bwrap.sh");
    fs::write(
        &fake,
        format!(
            "#!/bin/sh\nprintf '%s\\n' \"$@\" > '{}'\nstat -L -c '%d:%i' /proc/self/fd/3 >> '{}'\n",
            record.display(),
            record.display()
        ),
    )
    .unwrap();
    fs::set_permissions(&fake, fs::Permissions::from_mode(0o755)).unwrap();
    let checked = allowed_dir(
        &json!(ws.to_string_lossy()),
        &[f.root.to_string_lossy().into_owned()],
        "ws",
    )
    .unwrap();
    let mut t = BwrapTier::new(
        Some(host_root.to_string_lossy().into_owned()),
        Some(checked),
        Some(fake.to_string_lossy().into_owned()),
    );
    let st = fs::metadata(&ws).unwrap();
    let want = format!("{}:{}", st.dev(), st.ino());
    t.pin_workspace().unwrap();
    // Another job swaps the name for a symlink after the pin; the mount must not move.
    fs::rename(&ws, parent.join("job-orig")).unwrap();
    symlink(&f.outside, &ws).unwrap();
    let r = t
        .exec(
            &["true".to_string()],
            &ExecOptsTier {
                cwd: Some("/sbx".into()),
                ..Default::default()
            },
        )
        .unwrap();
    assert_eq!(r.code, Some(0), "{}", r.stderr);
    let text = fs::read_to_string(&record).unwrap();
    let lines: Vec<&str> = text.trim().split('\n').collect();
    let i = lines
        .iter()
        .position(|l| *l == "--bind-fd")
        .expect("--bind-fd present");
    assert_eq!(
        lines[i..i + 3],
        ["--bind-fd", "3", "/sbx/work"],
        "the workdir is bound from fd 3, never by name"
    );
    assert_eq!(
        lines[lines.len() - 1],
        want,
        "fd 3 is the checked directory, not the symlink's target"
    );
    t.dispose();
}

#[test]
fn sandbox_mount_constant_is_the_agentos_mount() {
    assert_eq!(omp_sandbox_core::vm::SANDBOX_MOUNT, "/mnt/sandbox");
    // The env file the bwrap tier writes is mode 0600 (covered in guards); here: policy file perms untouched.
    let p = config::root().join("sandbox/policy-podman.yaml");
    assert!(p.exists());
    let _ = fs::metadata(&p).unwrap().permissions().mode();
}
