//! Mock attestation. There is no TEE hardware on this box (no SEV/TDX/SGX/Nitro), so every document
//! says kind=mock and every receipt carries attestation="mock". The real path (Anda + IC-TEE on AWS
//! Nitro, OpenShell on a confidential VM) is a seam in the Rust wrapper's `tee` feature, not built here.
//! Port of src/core/attest.ts.
use sha2::{Digest, Sha256};

use crate::config::{aedt, random_hex, versions_json};

pub fn mock_attestation(tier: &str, extra: serde_json::Value) -> serde_json::Value {
    let mut measured = serde_json::json!({"tier": tier, "versions": versions_json()});
    if let (Some(m), Some(e)) = (measured.as_object_mut(), extra.as_object()) {
        for (k, v) in e {
            m.insert(k.clone(), v.clone());
        }
    }
    let measured_str = serde_json::to_string(&measured).unwrap();
    let mut h = Sha256::new();
    h.update(measured_str.as_bytes());
    let measurement = format!(
        "sha256:{}",
        h.finalize()
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>()
    );
    serde_json::json!({
        "attestation": "mock", "kind": "mock", "hardware": false, "tier": tier,
        "measurement": measurement,
        "nonce": random_hex(16), "issuedAt": aedt(),
        "warning": "NOT hardware-attested: local mock. Real dTEE needs IC-TEE (AWS Nitro) or a confidential VM."
    })
}
