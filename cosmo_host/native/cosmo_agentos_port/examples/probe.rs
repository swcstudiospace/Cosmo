//! AOS-1: prove the agentOS sidecar on this machine.
//!
//! `cargo run --example probe -- <empty-shared-folder>`

use std::error::Error;
use std::path::PathBuf;
use std::time::Instant;

use agentos_client::software_registry::SoftwareSource;
use agentos_client::ExecOptions;
use cosmo_agentos_port::{boot, vm_config, SHARED_MOUNT};

/// Resident memory of every running `agentos-sidecar`, in MiB.
fn sidecar_rss_mib() -> u64 {
    let Ok(entries) = std::fs::read_dir("/proc") else {
        return 0;
    };
    entries
        .flatten()
        .filter_map(|entry| std::fs::read_to_string(entry.path().join("status")).ok())
        .filter(|status| status.starts_with("Name:\tagentos-sidecar"))
        .filter_map(|status| {
            status
                .lines()
                .find_map(|line| line.strip_prefix("VmRSS:"))?
                .split_whitespace()
                .next()?
                .parse::<u64>()
                .ok()
        })
        .sum::<u64>()
        / 1024
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn Error>> {
    let shared = PathBuf::from(
        std::env::args()
            .nth(1)
            .ok_or("usage: probe <shared-folder>")?,
    );
    let guest = format!("{SHARED_MOUNT}/from-vm.txt");

    let started = Instant::now();
    let vm = boot(vm_config(&shared, Vec::new())).await?;
    println!(
        "boot: ok in {:?}, sidecar {} MiB",
        started.elapsed(),
        sidecar_rss_mib()
    );

    vm.write_file(&guest, "written in the VM").await?;
    let on_host = std::fs::read_to_string(shared.join("from-vm.txt"))?;
    println!("vm write -> host read: {on_host:?}");

    std::fs::write(shared.join("from-host.txt"), "written on the host")?;
    let in_vm = vm
        .read_file(&format!("{SHARED_MOUNT}/from-host.txt"))
        .await?;
    println!(
        "host write -> vm read: {:?}",
        String::from_utf8_lossy(&in_vm)
    );

    println!(
        "readdir {SHARED_MOUNT}: {:?}",
        vm.readdir(SHARED_MOUNT).await?
    );
    println!(
        "read outside the mount (/etc/shadow on the host must not appear): {}",
        vm.read_file("/etc/shadow").await.map_or_else(
            |error| format!("refused: {error}"),
            |bytes| format!("{} bytes of the VM's own file", bytes.len())
        )
    );
    vm.shutdown().await?;

    let started = Instant::now();
    let vm = boot(vm_config(&shared, Vec::new())).await?;
    let again = vm.read_file(&guest).await?;
    println!(
        "after restart ({:?}): {:?}",
        started.elapsed(),
        String::from_utf8_lossy(&again)
    );
    vm.shutdown().await?;

    let started = Instant::now();
    let coreutils = SoftwareSource::Registry {
        name: "coreutils".to_string(),
        version: None,
    };
    match boot(vm_config(&shared, vec![coreutils])).await {
        Ok(vm) => {
            println!("boot with coreutils: ok in {:?}", started.elapsed());
            let line =
                format!("echo from exec > {SHARED_MOUNT}/exec.txt && cat {SHARED_MOUNT}/exec.txt");
            match vm.exec_process(&line, ExecOptions::default()).await {
                Ok(run) => println!(
                    "exec: exit {} stdout {:?} stderr {:?}, sidecar {} MiB",
                    run.exit_code,
                    run.stdout,
                    run.stderr,
                    sidecar_rss_mib()
                ),
                Err(error) => println!("exec: failed: {error}"),
            }
            vm.shutdown().await?;
        }
        Err(error) => println!("boot with coreutils: failed: {error}"),
    }
    Ok(())
}
