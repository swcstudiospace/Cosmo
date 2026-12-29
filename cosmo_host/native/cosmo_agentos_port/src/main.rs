//! `cosmo_agentos_port --shared <dir> --sidecar <binary> [--software <file.aospkg>]...`
//!
//! Boots one VM and serves requests from stdin until the host closes it. The
//! sidecar binary and every software package are local files fetched at release
//! time: nothing is downloaded while serving.

#![forbid(unsafe_code)]

use std::error::Error;
use std::io;
use std::path::PathBuf;

use agentos_client::software_registry::SoftwareSource;
use agentos_client::PackageSource;
use cosmo_agentos_port::protocol::{failure, handle, read_frame, write_frame};
use cosmo_agentos_port::{boot, vm_config};

#[derive(Debug, PartialEq, Eq)]
struct Args {
    shared: PathBuf,
    sidecar: String,
    software: Vec<String>,
}

fn parse(args: impl IntoIterator<Item = String>) -> Result<Args, String> {
    let (mut shared, mut sidecar, mut software) = (None, None, Vec::new());
    let mut args = args.into_iter();
    while let Some(flag) = args.next() {
        let value = args.next().ok_or_else(|| format!("{flag} needs a value"))?;
        match flag.as_str() {
            "--shared" => shared = Some(PathBuf::from(value)),
            "--sidecar" => sidecar = Some(value),
            "--software" => software.push(value),
            _ => return Err(format!("unknown flag {flag}")),
        }
    }
    let shared = shared.ok_or("--shared is required")?;
    if !shared.is_absolute() {
        return Err("--shared must be an absolute path".to_string());
    }
    Ok(Args {
        shared,
        sidecar: sidecar.ok_or("--sidecar is required")?,
        software,
    })
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn Error>> {
    let args = parse(std::env::args().skip(1))?;
    let software = args
        .software
        .into_iter()
        .map(|path| {
            SoftwareSource::Package(PackageSource::Path {
                path,
                expected_digest: None,
            })
        })
        .collect();
    let mut config = vm_config(&args.shared, software);
    config.sidecar_binary_path = Some(args.sidecar);

    // A VM that cannot boot still answers each request, so the host gets the
    // reason instead of a closed port.
    let vm = boot(config).await;
    let (stdin, stdout) = (io::stdin(), io::stdout());
    let (mut input, mut output) = (stdin.lock(), stdout.lock());
    while let Some(frame) = read_frame(&mut input)? {
        let reply = match &vm {
            Ok(vm) => handle(vm, &frame).await,
            Err(error) => failure(format!("agentOS did not boot: {error}")),
        };
        write_frame(&mut output, &reply)?;
    }
    if let Ok(vm) = vm {
        vm.shutdown().await?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::parse;

    fn args(line: &str) -> Vec<String> {
        line.split_whitespace().map(str::to_string).collect()
    }

    #[test]
    fn shared_and_sidecar_are_required() {
        let parsed = parse(args("--shared /a --sidecar /b --software /c --software /d")).unwrap();
        assert_eq!(parsed.software, ["/c", "/d"]);
        for bad in [
            "--shared /a",
            "--sidecar /b",
            "--shared a --sidecar /b",
            "--shared /a --sidecar",
            "--nope x",
        ] {
            assert!(parse(args(bad)).is_err(), "{bad}");
        }
    }
}
