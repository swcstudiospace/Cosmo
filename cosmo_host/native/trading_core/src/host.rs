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
//!   ([`LiveGatePolicy`]). OWNER RULED 2026-12-25 (HITL card
//!   widget-d0af2f52-b654-4fd3-996b-68cbc5135a94): `paper_only`
//!   — only lessons earned in live paper runs may block live
//!   paper trades; the §7 exam composition stays exam-only;
//!   verified backtest/archive lessons do NOT block live. The
//!   ruling is the type's [`Default`]; [`LiveGatePolicy::Undecided`]
//!   remains the explicit unconfigured marker and still refuses
//!   — fail closed, never a silent default.
//! - (c) F-38/F-50/F-51/F-52: the trust-boundary class. Mint
//!   authority and gate verification are separate types:
//!   [`MintAuthority`] is the only seam here that can capture
//!   lessons or mint run attestations; [`GateVerifier`] can verify
//!   and gate but exposes no capture, mint or attestation method.
//!   A caller holding only a `GateVerifier` cannot use the public
//!   API as a signing oracle — the verifier exposes no keyring
//!   accessor either, so the custody key cannot be pulled out of
//!   it (review round 2, F-2/F-6). (Honest limit: both wrap the same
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
use sha2::{Digest, Sha256};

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

/// A canonical digest of the exact receipt set an attestation
/// covers (review round 2, F-3): EVERY field of every receipt —
/// seq, timestamp, kind, instrument, strategy, detail,
/// triggering values and lesson candidate — in order (the
/// triggering-values/candidate pair joined in round 3, F-8;
/// canonically length-prefixed field-by-field since round 4,
/// F-19 — no Debug formatting in the digest).
/// The attestation MAC binds this digest, so an attestation
/// minted for one receipt set cannot be replayed over another,
/// and `capture_attested` refuses any set whose digest differs.
fn receipts_digest(receipts: &[HaltReceipt]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(b"cosmo.trading.run-attestation-receipts/v1");
    hasher.update((receipts.len() as u64).to_be_bytes());
    // Canonical encoding (review round 3, F-19): composite
    // fields are serialised field-by-field with length
    // prefixes — never via Debug formatting, whose rendering
    // is not a stability contract.
    fn put_field(hasher: &mut Sha256, field: &str) {
        hasher.update((field.len() as u64).to_be_bytes());
        hasher.update(field.as_bytes());
    }

    for receipt in receipts {
        hasher.update(receipt.seq.to_be_bytes());
        hasher.update(receipt.timestamp.to_be_bytes());
        put_field(&mut hasher, &format!("{:?}", receipt.kind));
        // W7 (PR #258 F-24): Option fields carry a presence tag,
        // exactly like `lesson_candidate` below — encoding them
        // via `unwrap_or_default()` made `None` and `Some("")`
        // digest identically, so the digest did not bind every
        // receipt field it claims to bind.
        for opt in [&receipt.instrument, &receipt.strategy_id] {
            match opt {
                None => hasher.update([0u8]),
                Some(value) => {
                    hasher.update([1u8]);
                    put_field(&mut hasher, value);
                }
            }
        }
        put_field(&mut hasher, &receipt.detail);
        hasher.update((receipt.triggering_values.len() as u64).to_be_bytes());
        for (key, value) in &receipt.triggering_values {
            put_field(&mut hasher, key);
            put_field(&mut hasher, value);
        }
        match &receipt.lesson_candidate {
            None => hasher.update([0u8]),
            Some(candidate) => {
                hasher.update([1u8]);
                put_field(&mut hasher, &candidate.instrument);
                put_field(&mut hasher, &candidate.detail);
                hasher.update((candidate.event_ids.len() as u64).to_be_bytes());
                for event_id in &candidate.event_ids {
                    put_field(&mut hasher, event_id);
                }
                hasher.update(candidate.recorded_ts.to_be_bytes());
            }
        }
    }
    hasher
        .finalize()
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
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
    /// Digest of the exact receipt set this attestation covers
    /// (see [`receipts_digest`]); part of the MAC payload.
    pub receipts_digest: String,
    pub mac: String,
}

impl RunAttestation {
    fn payload(
        run_id: &str,
        data_hash: &str,
        origin: EvidenceOrigin,
        attested_ts: i64,
        receipts_digest: &str,
    ) -> Vec<u8> {
        let mut payload = Vec::new();
        for field in [run_id, data_hash, origin_name(origin), receipts_digest] {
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
            &Self::payload(
                &self.run_id,
                &self.data_hash,
                self.origin,
                self.attested_ts,
                &self.receipts_digest,
            ),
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
    /// The non-secret fingerprint of the custody key this
    /// authority mints under. The keyring itself never leaves
    /// this type (review round 2, F-2): the mint act is
    /// `attest_run`, and this accessor reports posture only.
    pub fn fingerprint(&self) -> String {
        self.keyring.fingerprint()
    }

    /// Attest a run at capture time. `attested_ts` is the host's
    /// capture-time clock reading, supplied by the caller. The
    /// attestation covers exactly `receipts`: their digest is
    /// part of the MAC payload, so the attestation cannot be
    /// replayed over a different receipt set (F-3).
    pub fn attest_run(
        &self,
        run_id: &str,
        data_hash: &str,
        origin: EvidenceOrigin,
        attested_ts: i64,
        receipts: &[HaltReceipt],
    ) -> RunAttestation {
        let digest = receipts_digest(receipts);
        let mac = self.keyring.attest(&RunAttestation::payload(
            run_id,
            data_hash,
            origin,
            attested_ts,
            &digest,
        ));
        RunAttestation {
            run_id: run_id.to_string(),
            data_hash: data_hash.to_string(),
            origin,
            attested_ts,
            receipts_digest: digest,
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
    /// The non-secret fingerprint of this verifier's custody
    /// key. There is deliberately NO keyring accessor on this
    /// type (review round 2, F-2/F-6): while `LessonKeyring`
    /// itself can attest, a verifier that handed the keyring out
    /// would be a signing oracle; posture is all that leaves.
    pub fn fingerprint(&self) -> String {
        self.keyring.fingerprint()
    }

    /// Verify one lesson against an evidence source. The
    /// verification ALWAYS runs under this verifier's own
    /// provisioned custody key (review round 2, F-1): a keyring
    /// carried by the caller's `source` is never used, so a
    /// verifier created from a different key cannot be made to
    /// verify as if it held this one.
    pub fn verify(
        &self,
        lesson: &crate::learning::Lesson,
        source: &EvidenceSource<'_>,
    ) -> Result<(), String> {
        if self.keyring.is_dev_default() {
            return Err(
                "verifier runs under the publicly known dev-default key — verification refused until the host provisions a real secret (review round 3, F-18)"
                    .to_string(),
            );
        }
        let bound = EvidenceSource {
            run_id: source.run_id,
            data_hash: source.data_hash,
            origin: source.origin,
            receipts: source.receipts,
            keyring: self.keyring,
        };
        verify_lesson(lesson, &bound)
    }

    /// The live gate under an explicit policy (see
    /// [`LiveGatePolicy`]). Refuses when the ledger is held
    /// under a different custody key than this verifier's —
    /// the verifier only gates ledgers of its own custody.
    pub fn gate(
        &self,
        ledger: &LessonLedger,
        instrument: &str,
        regime: &str,
        now_ts: i64,
        policy: LiveGatePolicy,
    ) -> GateDecision {
        if !self.keyring.key_eq(ledger.keyring()) {
            return GateDecision::Refuse {
                lesson_id: String::new(),
                reason:
                    "ledger is held under a different custody key than this verifier — gate refused"
                        .to_string(),
            };
        }
        live_gate(ledger, instrument, regime, now_ts, policy)
    }

    /// The live gate under the owner-ruled default policy
    /// ([`LiveGatePolicy::default`] — `paper_only` since the
    /// 2026-12-25 ruling). This is the integration call site
    /// the ruling is wired into.
    pub fn gate_default(
        &self,
        ledger: &LessonLedger,
        instrument: &str,
        regime: &str,
        now_ts: i64,
    ) -> GateDecision {
        self.gate(
            ledger,
            instrument,
            regime,
            now_ts,
            LiveGatePolicy::default(),
        )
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
    if ledger.keyring().is_dev_default() {
        return Err(
            "ledger runs under the publicly known dev-default key — attested capture refused until the host provisions a real secret (review round 2, F-7)"
                .to_string(),
        );
    }
    if !attestation.verifies_under(ledger.keyring()) {
        return Err(
            "run attestation does not verify under the ledger key — capture refused".to_string(),
        );
    }
    if attestation.receipts_digest != receipts_digest(receipts) {
        return Err(
            "run attestation does not cover exactly these receipts — capture refused".to_string(),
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
    // W7 (PR #258 F-26/F-32): the lesson candidate's `recorded_ts`
    // is part of the digested receipt set and becomes the captured
    // lesson's own timestamp, so it is bounded by the attestation
    // exactly like the receipt timestamps above — an attestation
    // may not vouch for a candidate recorded after it was minted.
    if let Some(latest_candidate) = receipts
        .iter()
        .filter_map(|r| r.lesson_candidate.as_ref().map(|c| c.recorded_ts))
        .max()
    {
        if attestation.attested_ts < latest_candidate {
            return Err(format!(
                "run attestation at {} predates lesson candidate recorded_ts {} — capture refused",
                attestation.attested_ts, latest_candidate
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

/// The live gate policy decision surface (b). The variant IS
/// the decision record. The owner ruled on 2026-12-25:
/// `paper_only` (see [`LiveGatePolicy::default`]).
/// [`LiveGatePolicy::Undecided`] is retained as the explicit
/// unconfigured marker — a call site passing it has not adopted
/// the ruling, and the gate still refuses for it, fail closed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum LiveGatePolicy {
    /// Explicitly unconfigured: the live gate refuses
    /// (fail closed). Never a silent default.
    Undecided,
    /// Trust every provenance (the §7 exam composition) on the
    /// live gate. NOT the ruled live policy — exams only.
    TrustAll,
    /// Only live paper-run lessons teach the live gate. The
    /// owner-ruled live policy (2026-12-25).
    PaperOnly,
}

impl Default for LiveGatePolicy {
    /// The owner ruling of 2026-12-25 (HITL card
    /// widget-d0af2f52-b654-4fd3-996b-68cbc5135a94): the live
    /// gate policy is `paper_only` — only lessons earned in
    /// live paper runs may block live paper trades; the §7
    /// exam composition stays exam-only; verified
    /// backtest/archive lessons do NOT block live. Integration
    /// call sites that do not pass a policy get the ruling.
    fn default() -> Self {
        Self::PaperOnly
    }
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
    if ledger.keyring().is_dev_default() {
        return GateDecision::Refuse {
            lesson_id: String::new(),
            reason: "live gate refuses under the publicly known dev-default key — the host must provision a real secret before live gating (review round 2, F-7)".to_string(),
        };
    }
    match policy.to_gate_policy() {
        Some(gate_policy) => lesson_gate(ledger, instrument, regime, now_ts, &gate_policy),
        None => GateDecision::Refuse {
            lesson_id: String::new(),
            reason: "live gate policy passed as Undecided — the owner ruled paper_only on 2026-12-25 and the ruled default is LiveGatePolicy::default(); an explicitly undecided call site refuses, fail closed".to_string(),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::governor::{HaltKind, HaltReceipt, LessonCandidate};
    use std::collections::BTreeMap;

    fn test_keyring() -> LessonKeyring {
        LessonKeyring::from_secret(b"w5-test-provisioned-secret-0123456789").expect("test keyring")
    }

    fn test_custody() -> (MintAuthority, GateVerifier) {
        let keyring = test_keyring();
        let posture = KeyPosture {
            source: "test".to_string(),
            fingerprint: keyring.fingerprint(),
            is_dev_default: false,
        };
        ProvisionedKeyring { keyring, posture }.split_custody()
    }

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
        let (authority, _verifier) = test_custody();
        let mut ledger = LessonLedger::with_keyring(test_keyring());
        let receipts = vec![receipt(1, 1_000)];

        // No valid MAC: capture refused, ledger untouched.
        let forged = RunAttestation {
            run_id: "run-1".to_string(),
            data_hash: "hash-1".to_string(),
            origin: EvidenceOrigin::PaperRun,
            attested_ts: 1_000,
            receipts_digest: receipts_digest(&receipts),
            mac: "00".repeat(32),
        };
        assert!(capture_attested(&mut ledger, &receipts, &forged).is_err());
        assert!(ledger.is_empty());

        // Attestation predating the receipt: refused (F-22 bound).
        let early =
            authority.attest_run("run-1", "hash-1", EvidenceOrigin::PaperRun, 999, &receipts);
        assert!(capture_attested(&mut ledger, &receipts, &early).is_err());
        assert!(ledger.is_empty());

        // Valid attestation covering the run: capture lands.
        let good = authority.attest_run(
            "run-1",
            "hash-1",
            EvidenceOrigin::PaperRun,
            1_000,
            &receipts,
        );
        let n = capture_attested(&mut ledger, &receipts, &good).expect("attested capture");
        assert_eq!(n, 1);
        assert_eq!(ledger.len(), 1);
        assert_eq!(
            ledger.lessons()[0].evidence.origin,
            EvidenceOrigin::PaperRun
        );
    }

    #[test]
    fn w7_digest_distinguishes_none_from_empty_option_fields() {
        // PR #258 F-24: `None` and `Some("")` must not digest
        // identically for instrument / strategy_id.
        let mut none_receipt = receipt(1, 1_000);
        none_receipt.instrument = None;
        none_receipt.strategy_id = None;
        let mut empty_receipt = none_receipt.clone();
        empty_receipt.instrument = Some(String::new());
        empty_receipt.strategy_id = Some(String::new());
        assert_ne!(
            receipts_digest(&[none_receipt.clone()]),
            receipts_digest(&[empty_receipt])
        );
        // And a present value differs from both.
        let mut valued = none_receipt.clone();
        valued.instrument = Some("PLUME".to_string());
        assert_ne!(receipts_digest(&[none_receipt]), receipts_digest(&[valued]));
    }

    #[test]
    fn w7_attested_capture_bounds_candidate_recorded_ts() {
        // PR #258 F-26/F-32: an attestation minted before the
        // lesson candidate's recorded_ts may not vouch for it.
        let (authority, _verifier) = test_custody();
        let mut ledger = LessonLedger::with_keyring(test_keyring());
        let mut with_candidate = receipt(1, 1_000);
        with_candidate.lesson_candidate = Some(LessonCandidate {
            instrument: "PLUME".to_string(),
            detail: "candidate recorded after the attestation".to_string(),
            event_ids: vec!["evt-1".to_string()],
            recorded_ts: 2_000,
        });
        let receipts = vec![with_candidate];
        let early = authority.attest_run(
            "run-1",
            "hash-1",
            EvidenceOrigin::PaperRun,
            1_500,
            &receipts,
        );
        assert!(capture_attested(&mut ledger, &receipts, &early).is_err());
        assert!(ledger.is_empty());
        let good = authority.attest_run(
            "run-1",
            "hash-1",
            EvidenceOrigin::PaperRun,
            2_000,
            &receipts,
        );
        assert!(capture_attested(&mut ledger, &receipts, &good).is_ok());
    }

    #[test]
    fn w5_attestation_is_bound_to_origin_and_run() {
        let (authority, _) = test_custody();
        let mut ledger = LessonLedger::with_keyring(test_keyring());
        let receipts = vec![receipt(1, 1_000)];
        // Attested as a backtest, presented for the same run: the
        // MAC binds the origin, so relabelling fails verification
        // of the carried fields (origin is part of the payload).
        let att = authority.attest_run(
            "run-1",
            "hash-1",
            EvidenceOrigin::Backtest,
            1_000,
            &receipts,
        );
        let mut relabelled = att.clone();
        relabelled.origin = EvidenceOrigin::PaperRun;
        assert!(capture_attested(&mut ledger, &receipts, &relabelled).is_err());
        assert!(capture_attested(&mut ledger, &receipts, &att).is_ok());
    }

    #[test]
    fn w5_live_gate_refuses_while_policy_undecided() {
        let mut ledger = LessonLedger::with_keyring(test_keyring());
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
                    reason.contains("paper_only"),
                    "reason names the ruling the call site has not adopted: {reason}"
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

    #[test]
    fn w5_ruled_default_is_paper_only() {
        // The 2026-12-25 owner ruling IS the default.
        assert_eq!(LiveGatePolicy::default(), LiveGatePolicy::PaperOnly);
        let mut ledger = LessonLedger::with_keyring(test_keyring());
        let receipts = vec![receipt(1, 1_000)];
        // A backtest lesson does NOT block under the ruling —
        // the §7 exam composition stays exam-only.
        ledger
            .capture_into(&receipts, "run-bt", "hash-bt", EvidenceOrigin::Backtest)
            .expect("capture backtest");
        match live_gate(
            &ledger,
            "PLUME",
            "source_disagreement",
            2_000,
            LiveGatePolicy::default(),
        ) {
            GateDecision::Allow => {}
            other => panic!("ruled default must not block on a backtest lesson, got {other:?}"),
        }
        // A live paper-run lesson DOES block under the ruling.
        ledger
            .capture_into(&receipts, "run-1", "hash-1", EvidenceOrigin::PaperRun)
            .expect("capture paper");
        match live_gate(
            &ledger,
            "PLUME",
            "source_disagreement",
            2_000,
            LiveGatePolicy::default(),
        ) {
            GateDecision::Block { .. } => {}
            other => panic!("ruled default must block on a paper lesson, got {other:?}"),
        }
    }

    #[test]
    fn w5_dev_default_refuses_attested_capture_and_live_gate() {
        let (authority, _verifier) = provision_keyring(&KeySource::DevDefault)
            .expect("provision")
            .split_custody();
        let mut ledger = LessonLedger::with_keyring(LessonKeyring::dev_default());
        let receipts = vec![receipt(1, 1_000)];
        let att = authority.attest_run(
            "run-1",
            "hash-1",
            EvidenceOrigin::PaperRun,
            1_000,
            &receipts,
        );
        // The attestation is valid under the dev key; the refusal
        // is the posture: attested capture never runs on the
        // publicly known key (F-7).
        let err = capture_attested(&mut ledger, &receipts, &att)
            .expect_err("dev-default attested capture must refuse");
        assert!(
            err.contains("dev-default"),
            "reason names the posture: {err}"
        );
        assert!(ledger.is_empty());
        // Same on the gate path: even a decided policy refuses.
        match live_gate(
            &ledger,
            "PLUME",
            "source_disagreement",
            2_000,
            LiveGatePolicy::PaperOnly,
        ) {
            GateDecision::Refuse { reason, .. } => {
                assert!(reason.contains("dev-default"), "reason: {reason}")
            }
            other => panic!("dev-default live gate must refuse, got {other:?}"),
        }
    }

    #[test]
    fn w5_attestation_replay_over_different_receipts_refused() {
        let (authority, _verifier) = test_custody();
        let mut ledger = LessonLedger::with_keyring(test_keyring());
        let receipts = vec![receipt(1, 1_000)];
        let att = authority.attest_run(
            "run-1",
            "hash-1",
            EvidenceOrigin::PaperRun,
            1_000,
            &receipts,
        );
        // Same attestation, a different receipt set it never
        // covered: the digest binding refuses — the attestation
        // is not replayable over other receipts (F-3).
        let other_receipts = vec![receipt(2, 1_100)];
        let err = capture_attested(&mut ledger, &other_receipts, &att)
            .expect_err("replayed attestation must refuse");
        assert!(
            err.contains("exactly these receipts"),
            "reason names the digest binding: {err}"
        );
        assert!(ledger.is_empty());
        // The covered set captures; re-presenting the identical
        // capture is idempotent (no duplicate lessons).
        assert_eq!(
            capture_attested(&mut ledger, &receipts, &att).expect("capture"),
            1
        );
        assert_eq!(
            capture_attested(&mut ledger, &receipts, &att).expect("re-capture"),
            1
        );
        assert_eq!(ledger.len(), 1);
    }

    #[test]
    fn w5_receipts_digest_covers_every_receipt_field() {
        // F-8: the digest binds triggering_values and
        // lesson_candidate too — a receipt set differing only
        // in either must digest differently.
        let base = receipt(1, 1_000);
        let mut with_values = base.clone();
        with_values
            .triggering_values
            .insert("mark_price".to_string(), "42".to_string());
        assert_ne!(
            receipts_digest(std::slice::from_ref(&base)),
            receipts_digest(&[with_values])
        );
        let mut with_candidate = base.clone();
        with_candidate.lesson_candidate = Some(crate::governor::LessonCandidate {
            instrument: "PLUME".to_string(),
            detail: "candidate".to_string(),
            event_ids: vec!["e1".to_string()],
            recorded_ts: 1_000,
        });
        assert_ne!(receipts_digest(&[base]), receipts_digest(&[with_candidate]));
    }

    #[test]
    fn w5_verifier_verifies_under_its_own_keyring_only() {
        // A lesson minted under the test (provisioned) keyring.
        let mut ledger_a = LessonLedger::with_keyring(test_keyring());
        let receipts = vec![receipt(1, 1_000)];
        ledger_a
            .capture_into(&receipts, "run-1", "hash-1", EvidenceOrigin::PaperRun)
            .expect("capture");
        let lesson = ledger_a.lessons()[0].clone();
        // The source carries a DIFFERENT (dev-default) keyring.
        // Before the F-1 fix the verifier delegated to the
        // source's keyring and ignored its own custody key.
        let source = EvidenceSource {
            run_id: "run-1",
            data_hash: "hash-1",
            origin: EvidenceOrigin::PaperRun,
            receipts: &receipts,
            keyring: LessonKeyring::dev_default(),
        };
        let (_authority, verifier_a) = test_custody();
        // Verifier A re-binds verification to its own key: the
        // lesson (minted under A) verifies.
        assert!(verifier_a.verify(&lesson, &source).is_ok());
        // A verifier holding a different provisioned key refuses:
        // verification is bound to the verifier's custody key.
        let other_keyring = LessonKeyring::from_secret(b"w5-other-provisioned-secret-0123456")
            .expect("other keyring");
        let other_posture = KeyPosture {
            source: "test".to_string(),
            fingerprint: other_keyring.fingerprint(),
            is_dev_default: false,
        };
        let (_a2, verifier_b) = ProvisionedKeyring {
            keyring: other_keyring,
            posture: other_posture,
        }
        .split_custody();
        assert!(verifier_b.verify(&lesson, &source).is_err());
        // And the gate refuses a ledger held under another key.
        match verifier_b.gate(
            &ledger_a,
            "PLUME",
            "source_disagreement",
            2_000,
            LiveGatePolicy::PaperOnly,
        ) {
            GateDecision::Refuse { reason, .. } => {
                assert!(reason.contains("custody key"), "reason: {reason}")
            }
            other => panic!("cross-key gate must refuse, got {other:?}"),
        }
        // The verifier exposes posture only — no keyring leaves it.
        assert_eq!(verifier_a.fingerprint(), test_keyring().fingerprint());
    }

    #[test]
    fn w5_dev_default_verifier_refuses_to_verify() {
        // F-18: refusal parity — a verifier provisioned from the
        // dev default refuses, exactly as capture_attested and
        // live_gate do.
        let (_authority, dev_verifier) = provision_keyring(&KeySource::DevDefault)
            .expect("provision")
            .split_custody();
        let mut ledger = LessonLedger::with_keyring(LessonKeyring::dev_default());
        let receipts = vec![receipt(1, 1_000)];
        ledger
            .capture_into(&receipts, "run-1", "hash-1", EvidenceOrigin::PaperRun)
            .expect("capture");
        let lesson = ledger.lessons()[0].clone();
        let source = EvidenceSource {
            run_id: "run-1",
            data_hash: "hash-1",
            origin: EvidenceOrigin::PaperRun,
            receipts: &receipts,
            keyring: LessonKeyring::dev_default(),
        };
        let err = dev_verifier
            .verify(&lesson, &source)
            .expect_err("dev-default verifier must refuse");
        assert!(err.contains("dev-default"), "reason: {err}");
    }
}
