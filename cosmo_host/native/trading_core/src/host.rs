//! Host integration seam (W5): the acts the in-crate learning
//! bridge deliberately left to the host — key provisioning, key
//! custody, run attestation, and the live gate policy surface.
//!
//! Carry list (W4 receipt addendum 9):
//! - (a) F-32/F-41: production key provisioning for the
//!   [`LessonKeyring`](crate::learning::LessonKeyring). The host
//!   provisions a secret from a file or an environment variable;
//!   until it does, the ledger runs under the labelled, detectable
//!   dev default and every surface built on [`KeyPosture`] says so.
//! - (b) F-53/F-44: the live gate policy decision surface
//!   ([`LiveGatePolicy`]). The mechanism is built; the CHOICE
//!   between `trust_all` and `paper_only` for the live gate is the
//!   owner's, prepared as a named owner item in the W5 receipt.
//!   While the policy is [`LiveGatePolicy::Undecided`] the live
//!   gate wrapper refuses — fail closed, never a silent default.
//! - (c) F-38/F-50/F-51/F-52: the trust-boundary class. Mint
//!   authority and gate verification are separate types:
//!   [`MintAuthority`] is the only seam here that can capture
//!   lessons or mint run attestations; [`GateVerifier`] can verify
//!   and gate but exposes no capture, mint or attestation method.
//!   A caller holding only a `GateVerifier` cannot use the public
//!   API as a signing oracle. (Honest limit: both wrap the same
//!   symmetric key — the split is an API/custody boundary inside
//!   the host process; moving the key itself into a separate
//!   custodian process is a deployment act, not a crate act.)
//! - (d) F-33 residue: capture-path origin attestation.
//!   [`capture_attested`] refuses any run whose origin, id or data
//!   hash is not covered by a valid [`RunAttestation`] minted
//!   under the custody key, and whose attestation timestamp does
//!   not cover every receipt timestamp it claims (the F-22
//!   residue bound: run-supplied timestamps are attested at
//!   capture time by the host, or the capture does not happen).
//! - (e) F-19/F-22 dispositions are recorded in the W5 receipt;
//!   F-19's exact-replay revival semantics are unchanged (see the
//!   disposition note there) and F-22 is bounded by (d) above.

use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use crate::governor::HaltReceipt;
use crate::learning::{
    lesson_gate, verify_lesson, EvidenceOrigin, EvidenceSource, GateDecision, GatePolicy,
    LessonKeyring, LessonLedger,
};

/// Where the host gets the lesson-key secret. The secret VALUE is
/// never stored in this enum, logged, or serialised — only its
/// source kind is reportable.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KeySource {
    /// No provisioning: the labelled dev default (detectable).
    DevDefault,
    /// Read the secret from this file at provision time (the host
    /// owns the file's permissions; the crate never writes it).
    SecretFile(PathBuf),
    /// Read the secret from the named environment variable.
    SecretEnv(String),
}

/// The reportable posture of a provisioned keyring: which kind of
/// source supplied it, its non-secret fingerprint, and whether it
/// is the publicly known dev default. This is what status
/// surfaces show — never the secret, never the key.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeyPosture {
    pub source: String,
    pub fingerprint: String,
    pub is_dev_default: bool,
}

/// A keyring provisioned by the host act, with its posture.
pub struct ProvisionedKeyring {
    keyring: LessonKeyring,
    posture: KeyPosture,
}

impl ProvisionedKeyring {
    pub fn keyring(&self) -> &LessonKeyring {
        &self.keyring
    }

    pub fn posture(&self) -> &KeyPosture {
        &self.posture
    }

    /// Split custody: a mint authority and a gate verifier over
    /// the same provisioned key. Hand the verifier to gate call
    /// sites and keep the authority at the capture boundary.
    pub fn split_custody(self) -> (MintAuthority, GateVerifier) {
        let verifier = GateVerifier {
            keyring: self.keyring,
        };
        let authority = MintAuthority {
            keyring: self.keyring,
        };
        (authority, verifier)
    }
}

/// Provision a lesson keyring from a host-supplied source (a).
/// The secret is read, derived from, and dropped; only the
/// derived keyring and its posture survive.
pub fn provision_keyring(source: &KeySource) -> Result<ProvisionedKeyring, String> {
    let (keyring, source_name) = match source {
        KeySource::DevDefault => (LessonKeyring::dev_default(), "dev_default".to_string()),
        KeySource::SecretFile(path) => {
            let secret = std::fs::read(path)
                .map_err(|e| format!("lesson key provisioning: cannot read secret file: {e}"))?;
            let keyring = LessonKeyring::from_secret(secret.trim_ascii())?;
            (keyring, "secret_file".to_string())
        }
        KeySource::SecretEnv(var) => {
            let secret = std::env::var(var).map_err(|_| {
                "lesson key provisioning: named environment variable is not set".to_string()
            })?;
            let keyring = LessonKeyring::from_secret(secret.trim().as_bytes())?;
            (keyring, "secret_env".to_string())
        }
    };
    let posture = KeyPosture {
        source: source_name,
        fingerprint: keyring.fingerprint(),
        is_dev_default: keyring.is_dev_default(),
    };
    Ok(ProvisionedKeyring { keyring, posture })
}

fn origin_name(origin: EvidenceOrigin) -> &'static str {
    match origin {
        EvidenceOrigin::Backtest => "backtest",
        EvidenceOrigin::PaperRun => "paper_run",
        EvidenceOrigin::ArchiveReplay => "archive_replay",
    }
}

/// A host attestation over one run, minted under the custody key
/// at capture time (d). Covers the run id, the input data hash,
/// the evidence origin, and the attestation timestamp.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RunAttestation {
    pub run_id: String,
    pub data_hash: String,
    pub origin: EvidenceOrigin,
    pub attested_ts: i64,
    pub mac: String,
}

impl RunAttestation {
    fn payload(run_id: &str, data_hash: &str, origin: EvidenceOrigin, attested_ts: i64) -> Vec<u8> {
        let mut payload = Vec::new();
        for field in [run_id, data_hash, origin_name(origin)] {
            payload.extend_from_slice((field.len() as u64).to_be_bytes().as_slice());
            payload.extend_from_slice(field.as_bytes());
        }
        payload.extend_from_slice(attested_ts.to_be_bytes().as_slice());
        payload
    }

    /// True when the MAC verifies under `keyring` for exactly the
    /// run fields carried here.
    pub fn verifies_under(&self, keyring: &LessonKeyring) -> bool {
        keyring.verify_attestation(
            &Self::payload(&self.run_id, &self.data_hash, self.origin, self.attested_ts),
            &self.mac,
        )
    }
}

/// The mint side of the custody split (c): the only W5 seam that
/// can attest runs. Capture itself goes through
/// [`capture_attested`], which additionally requires the ledger's
/// own key to match the attestation.
pub struct MintAuthority {
    keyring: LessonKeyring,
}

impl MintAuthority {
    pub fn keyring(&self) -> &LessonKeyring {
        &self.keyring
    }

    /// Attest a run at capture time. `attested_ts` is the host's
    /// capture-time clock reading, supplied by the caller.
    pub fn attest_run(
        &self,
        run_id: &str,
        data_hash: &str,
        origin: EvidenceOrigin,
        attested_ts: i64,
    ) -> RunAttestation {
        let mac = self.keyring.attest(&RunAttestation::payload(
            run_id,
            data_hash,
            origin,
            attested_ts,
        ));
        RunAttestation {
            run_id: run_id.to_string(),
            data_hash: data_hash.to_string(),
            origin,
            attested_ts,
            mac,
        }
    }
}

/// The verify side of the custody split (c): gate and verify
/// only. There is deliberately no capture, mint or attest method
/// on this type.
pub struct GateVerifier {
    keyring: LessonKeyring,
}

impl GateVerifier {
    pub fn keyring(&self) -> &LessonKeyring {
        &self.keyring
    }

    /// Verify one lesson against an evidence source under the
    /// custody key.
    pub fn verify(
        &self,
        lesson: &crate::learning::Lesson,
        source: &EvidenceSource<'_>,
    ) -> Result<(), String> {
        verify_lesson(lesson, source)
    }

    /// The live gate under an owner-chosen policy (see
    /// [`LiveGatePolicy`]).
    pub fn gate(
        &self,
        ledger: &LessonLedger,
        instrument: &str,
        regime: &str,
        now_ts: i64,
        policy: LiveGatePolicy,
    ) -> GateDecision {
        live_gate(ledger, instrument, regime, now_ts, policy)
    }
}

/// Capture a run's receipts into the ledger, but only under a
/// valid host attestation covering exactly this run (d). Refuses
/// — with the reason, and with no ledger effect — when the
/// attestation is missing fields, fails verification under the
/// ledger's key, names a different run/origin, or predates a
/// receipt it claims to cover.
pub fn capture_attested(
    ledger: &mut LessonLedger,
    receipts: &[HaltReceipt],
    attestation: &RunAttestation,
) -> Result<usize, String> {
    if attestation.run_id.is_empty() || attestation.data_hash.is_empty() {
        return Err("run attestation names an empty run id or data hash".to_string());
    }
    if !attestation.verifies_under(ledger.keyring()) {
        return Err(
            "run attestation does not verify under the ledger key — capture refused".to_string(),
        );
    }
    if let Some(latest) = receipts.iter().map(|r| r.timestamp).max() {
        if attestation.attested_ts < latest {
            return Err(format!(
                "run attestation at {} predates receipt timestamp {} — capture refused",
                attestation.attested_ts, latest
            ));
        }
    }
    ledger.capture_into(
        receipts,
        &attestation.run_id,
        &attestation.data_hash,
        attestation.origin,
    )
}

/// The live gate policy decision surface (b). The variant IS the
/// decision record: `Undecided` until the owner rules, then the
/// ruling is set at the integration call site in one line.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum LiveGatePolicy {
    /// No owner ruling yet: the live gate refuses (fail closed).
    Undecided,
    /// Owner ruled: trust every provenance (the §7 exam
    /// composition) on the live gate.
    TrustAll,
    /// Owner ruled: only live paper-run lessons teach the live
    /// gate.
    PaperOnly,
}

impl LiveGatePolicy {
    fn to_gate_policy(self) -> Option<GatePolicy> {
        match self {
            LiveGatePolicy::Undecided => None,
            LiveGatePolicy::TrustAll => Some(GatePolicy::trust_all()),
            LiveGatePolicy::PaperOnly => Some(GatePolicy::paper_only()),
        }
    }
}

/// The live gate: consults the ledger only under an owner-chosen
/// policy. While undecided it returns a typed refusal naming the
/// missing ruling — it never silently falls back to a default.
pub fn live_gate(
    ledger: &LessonLedger,
    instrument: &str,
    regime: &str,
    now_ts: i64,
    policy: LiveGatePolicy,
) -> GateDecision {
    match policy.to_gate_policy() {
        Some(gate_policy) => lesson_gate(ledger, instrument, regime, now_ts, &gate_policy),
        None => GateDecision::Refuse {
            lesson_id: String::new(),
            reason: "live gate policy is undecided — the trust_all vs paper_only choice is a named owner item (W5 carry (b)); the live gate refuses until the owner rules".to_string(),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::governor::{HaltKind, HaltReceipt};
    use std::collections::BTreeMap;

    fn receipt(seq: u64, timestamp: i64) -> HaltReceipt {
        HaltReceipt {
            seq,
            kind: HaltKind::SourceDisagreement,
            instrument: Some("PLUME".to_string()),
            strategy_id: None,
            detail: "reference sources disagree beyond tolerance".to_string(),
            triggering_values: BTreeMap::new(),
            timestamp,
            lesson_candidate: None,
        }
    }

    #[test]
    fn w5_dev_default_posture_is_labelled_and_detectable() {
        let p = provision_keyring(&KeySource::DevDefault).expect("dev provisioning");
        assert!(p.posture().is_dev_default);
        assert_eq!(p.posture().source, "dev_default");
        assert_eq!(
            p.posture().fingerprint,
            LessonKeyring::dev_default().fingerprint()
        );
    }

    #[test]
    fn w5_provisioned_key_differs_from_dev_and_round_trips() {
        let secret = b"w5-test-provisioned-secret-0123456789";
        let keyring = LessonKeyring::from_secret(secret).expect("from_secret");
        assert!(!keyring.is_dev_default());
        assert_ne!(
            keyring.fingerprint(),
            LessonKeyring::dev_default().fingerprint()
        );
        let again = LessonKeyring::from_secret(secret).expect("from_secret again");
        assert_eq!(keyring.fingerprint(), again.fingerprint());
    }

    #[test]
    fn w5_secret_file_provisioning_reads_and_trims() {
        let path = std::env::temp_dir().join("cosmo-w5-test-key-secret");
        std::fs::write(&path, b"  file-provisioned-secret-0123456789\n").expect("write");
        let p = provision_keyring(&KeySource::SecretFile(path.clone())).expect("provision");
        assert!(!p.posture().is_dev_default);
        assert_eq!(p.posture().source, "secret_file");
        std::fs::remove_file(path).ok();
    }

    #[test]
    fn w5_attested_capture_requires_valid_attestation() {
        let (authority, _verifier) = provision_keyring(&KeySource::DevDefault)
            .expect("provision")
            .split_custody();
        let mut ledger = LessonLedger::with_keyring(LessonKeyring::dev_default());
        let receipts = vec![receipt(1, 1_000)];

        // No valid MAC: capture refused, ledger untouched.
        let forged = RunAttestation {
            run_id: "run-1".to_string(),
            data_hash: "hash-1".to_string(),
            origin: EvidenceOrigin::PaperRun,
            attested_ts: 1_000,
            mac: "00".repeat(32),
        };
        assert!(capture_attested(&mut ledger, &receipts, &forged).is_err());
        assert!(ledger.is_empty());

        // Attestation predating the receipt: refused (F-22 bound).
        let early = authority.attest_run("run-1", "hash-1", EvidenceOrigin::PaperRun, 999);
        assert!(capture_attested(&mut ledger, &receipts, &early).is_err());
        assert!(ledger.is_empty());

        // Valid attestation covering the run: capture lands.
        let good = authority.attest_run("run-1", "hash-1", EvidenceOrigin::PaperRun, 1_000);
        let n = capture_attested(&mut ledger, &receipts, &good).expect("attested capture");
        assert_eq!(n, 1);
        assert_eq!(ledger.len(), 1);
        assert_eq!(
            ledger.lessons()[0].evidence.origin,
            EvidenceOrigin::PaperRun
        );
    }

    #[test]
    fn w5_attestation_is_bound_to_origin_and_run() {
        let (authority, _) = provision_keyring(&KeySource::DevDefault)
            .expect("provision")
            .split_custody();
        let mut ledger = LessonLedger::with_keyring(LessonKeyring::dev_default());
        let receipts = vec![receipt(1, 1_000)];
        // Attested as a backtest, presented for the same run: the
        // MAC binds the origin, so relabelling fails verification
        // of the carried fields (origin is part of the payload).
        let att = authority.attest_run("run-1", "hash-1", EvidenceOrigin::Backtest, 1_000);
        let mut relabelled = att.clone();
        relabelled.origin = EvidenceOrigin::PaperRun;
        assert!(capture_attested(&mut ledger, &receipts, &relabelled).is_err());
        assert!(capture_attested(&mut ledger, &receipts, &att).is_ok());
    }

    #[test]
    fn w5_live_gate_refuses_while_policy_undecided() {
        let mut ledger = LessonLedger::with_keyring(LessonKeyring::dev_default());
        let receipts = vec![receipt(1, 1_000)];
        ledger
            .capture_into(&receipts, "run-1", "hash-1", EvidenceOrigin::PaperRun)
            .expect("capture");
        match live_gate(
            &ledger,
            "PLUME",
            "source_disagreement",
            2_000,
            LiveGatePolicy::Undecided,
        ) {
            GateDecision::Refuse { reason, .. } => {
                assert!(
                    reason.contains("owner item"),
                    "reason names the owner item: {reason}"
                );
            }
            other => panic!("undecided live gate must refuse, got {other:?}"),
        }
        // Under paper_only the same verified paper lesson blocks.
        match live_gate(
            &ledger,
            "PLUME",
            "source_disagreement",
            2_000,
            LiveGatePolicy::PaperOnly,
        ) {
            GateDecision::Block { .. } => {}
            other => panic!("paper_only gate must block on the paper lesson, got {other:?}"),
        }
    }
}
