//! Cosmo's agentOS side machine: one VM over a persistent shared folder.
//!
//! The shared folder is a host directory mounted at [`SHARED_MOUNT`], so files
//! outlive the VM. Everything outside it is the VM's own throwaway filesystem.
//! An agentOS VM is V8 and WebAssembly inside one host process; it is not the
//! only wall around hostile code.

#![forbid(unsafe_code)]

mod path;
pub mod protocol;

use std::path::Path;

use agentos_client::config::{
    AgentOsConfig, AgentOsLimits, FsPermissions, MountConfig, MountPlugin, PatternPermissions,
    PermissionMode, Permissions, ResourceLimits,
};
use agentos_client::software_registry::SoftwareSource;
use agentos_client::{AgentOs, ClientError};

pub use path::{guest_path, PathError};

/// Where the shared folder appears inside the VM.
pub const SHARED_MOUNT: &str = "/shared";

const MAX_PROCESSES: u64 = 64;
const MAX_OPEN_FDS: u64 = 256;

/// The VM configuration: no network, no host functions, and no host path other
/// than `shared`.
pub fn vm_config(shared: &Path, software: Vec<SoftwareSource>) -> AgentOsConfig {
    let allow = || Some(PatternPermissions::Mode(PermissionMode::Allow));
    let deny = || Some(PatternPermissions::Mode(PermissionMode::Deny));
    AgentOsConfig {
        mounts: vec![MountConfig::Native {
            path: SHARED_MOUNT.to_string(),
            plugin: MountPlugin {
                id: "host_dir".to_string(),
                config: Some(serde_json::json!({
                    "hostPath": shared.to_string_lossy(),
                    "readOnly": false,
                })),
            },
            guest_source: Some("host_dir".to_string()),
            guest_fstype: Some("host_dir".to_string()),
            read_only: false,
        }],
        software_sources: software,
        permissions: Some(Permissions {
            fs: Some(FsPermissions::Mode(PermissionMode::Allow)),
            network: deny(),
            child_process: allow(),
            process: allow(),
            env: allow(),
            host_function: deny(),
        }),
        limits: Some(AgentOsLimits {
            resources: Some(ResourceLimits {
                max_processes: Some(MAX_PROCESSES),
                max_open_fds: Some(MAX_OPEN_FDS),
                ..Default::default()
            }),
            ..Default::default()
        }),
        ..Default::default()
    }
}

/// Boot a VM from a configuration.
pub async fn boot(config: AgentOsConfig) -> Result<AgentOs, ClientError> {
    AgentOs::create(config).await
}
