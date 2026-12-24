//! Chain Witness Adapter (W6, build plan §4.9 / §8-S2): anchors
//! paper-ledger Merkle roots + lesson attestations to an SVM chain.
//!
//! The chain witnesses, it does not hold: the only bytes that ever go
//! on-chain are one SPL Memo instruction carrying
//! `substrate:v1:<hour-iso>:<root_hex>:<count>` — the exact wire format
//! of the incumbent Substrate `packages/ledger` seam, so proofs produced
//! here verify against the same rules there and vice versa. No market
//! payloads, no personal data, no keys on-chain.
//!
//! Merkle construction is RFC 6962, identical to the seam: leaf =
//! `SHA256(0x00 ‖ leaf)`, node = `SHA256(0x01 ‖ left ‖ right)`, split at
//! the largest power of two strictly below n (an odd last leaf is
//! promoted, never duplicated). Inclusion proofs are RFC 6962 audit
//! paths over the same split rule.
//!
//! This module is pure: it builds and signs transactions but performs
//! no network IO (crate law — network IO lives in binaries such as
//! `witness_anchor`, which shells out to `curl`, like `build_sample`).
//! Signing keys are throwaway devnet/testnet material supplied by the
//! caller as bytes; this module never stores, logs or prints them.

use sha2::{Digest, Sha256};

/// SPL Memo program (v2 id, the one `solana transfer --with-memo` and
/// the Substrate seam's readers accept).
pub const MEMO_PROGRAM_ID: &str = "MemoSq4gqABAXKb96qnH8TysNcWxMyWCqXgDLGmfcHr";

/// The anchor memo prefix (Substrate seam D-10, v1).
pub const MEMO_PREFIX: &str = "substrate:v1:";

const HOUR_MS: u64 = 3_600_000;

// ---------------------------------------------------------------------------
// Hashing + RFC 6962 Merkle tree
// ---------------------------------------------------------------------------

fn sha256(parts: &[&[u8]]) -> [u8; 32] {
    let mut h = Sha256::new();
    for p in parts {
        h.update(p);
    }
    h.finalize().into()
}

/// SHA-256 of arbitrary bytes, as a leaf candidate.
pub fn leaf_hash(bytes: &[u8]) -> [u8; 32] {
    sha256(&[bytes])
}

/// Lowercase hex of a 32-byte hash.
pub fn hash_hex(hash: &[u8; 32]) -> String {
    hash.iter().map(|b| format!("{b:02x}")).collect()
}

/// Parse exactly 64 lowercase hex chars into a hash.
pub fn hash_from_hex(s: &str) -> Result<[u8; 32], String> {
    if s.len() != 64
        || !s
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    {
        return Err(format!("hash is not 64 lowercase hex characters: {s:?}"));
    }
    let mut out = [0u8; 32];
    for i in 0..32 {
        out[i] = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16)
            .map_err(|e| format!("hash hex parse: {e}"))?;
    }
    Ok(out)
}

fn leaf_node(leaf: &[u8]) -> [u8; 32] {
    sha256(&[&[0x00], leaf])
}

fn inner_node(left: &[u8; 32], right: &[u8; 32]) -> [u8; 32] {
    sha256(&[&[0x01], left, right])
}

/// Largest power of two strictly below n (n >= 2).
fn split_point(n: usize) -> usize {
    let mut k = 1;
    while k * 2 < n {
        k *= 2;
    }
    k
}

fn root_of(leaves: &[&[u8]]) -> [u8; 32] {
    if leaves.len() == 1 {
        return leaf_node(leaves[0]);
    }
    let k = split_point(leaves.len());
    let left = root_of(&leaves[..k]);
    let right = root_of(&leaves[k..]);
    inner_node(&left, &right)
}

/// The RFC 6962 Merkle Tree Hash over `leaves`. Empty input is an
/// error: an empty batch is never anchored.
pub fn merkle_root(leaves: &[Vec<u8>]) -> Result<[u8; 32], String> {
    if leaves.is_empty() {
        return Err("merkle_root: empty input (an empty batch is never anchored)".to_string());
    }
    let refs: Vec<&[u8]> = leaves.iter().map(Vec::as_slice).collect();
    Ok(root_of(&refs))
}

/// Merkle root over 32-byte leaf hashes (the ledger/attestation case).
pub fn merkle_root_of_hashes(leaves: &[[u8; 32]]) -> Result<[u8; 32], String> {
    let owned: Vec<Vec<u8>> = leaves.iter().map(|h| h.to_vec()).collect();
    merkle_root(&owned)
}

/// An RFC 6962 inclusion proof (audit path) for one leaf.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct InclusionProof {
    pub leaf_index: usize,
    pub leaf_count: usize,
    /// Sibling node hashes, leaf-level first.
    pub path: Vec<[u8; 32]>,
}

fn proof_of(leaves: &[&[u8]], index: usize, out: &mut Vec<[u8; 32]>) {
    if leaves.len() == 1 {
        return;
    }
    let k = split_point(leaves.len());
    if index < k {
        proof_of(&leaves[..k], index, out);
        out.push(root_of(&leaves[k..]));
    } else {
        proof_of(&leaves[k..], index - k, out);
        out.push(root_of(&leaves[..k]));
    }
}

/// Generate the inclusion proof for `index` in `leaves`.
pub fn inclusion_proof(leaves: &[Vec<u8>], index: usize) -> Result<InclusionProof, String> {
    if leaves.is_empty() {
        return Err("inclusion_proof: empty input".to_string());
    }
    if index >= leaves.len() {
        return Err(format!(
            "inclusion_proof: index {index} out of range for {} leaves",
            leaves.len()
        ));
    }
    let refs: Vec<&[u8]> = leaves.iter().map(Vec::as_slice).collect();
    let mut path = Vec::new();
    proof_of(&refs, index, &mut path);
    Ok(InclusionProof {
        leaf_index: index,
        leaf_count: leaves.len(),
        path,
    })
}

fn verify_node(leaf: &[u8], index: usize, count: usize, path: &[[u8; 32]]) -> Option<[u8; 32]> {
    if count == 1 {
        return if path.is_empty() {
            Some(leaf_node(leaf))
        } else {
            None
        };
    }
    let (sibling, rest) = path.split_last()?;
    let k = split_point(count);
    if index < k {
        let left = verify_node(leaf, index, k, rest)?;
        Some(inner_node(&left, sibling))
    } else {
        let right = verify_node(leaf, index - k, count - k, rest)?;
        Some(inner_node(sibling, &right))
    }
}

/// Verify `proof` for `leaf` against `root`.
pub fn verify_inclusion(leaf: &[u8], proof: &InclusionProof, root: &[u8; 32]) -> bool {
    if proof.leaf_count == 0 || proof.leaf_index >= proof.leaf_count {
        return false;
    }
    match verify_node(leaf, proof.leaf_index, proof.leaf_count, &proof.path) {
        Some(computed) => &computed == root,
        None => false,
    }
}

// ---------------------------------------------------------------------------
// Anchor memo (Substrate seam D-10 v1 format)
// ---------------------------------------------------------------------------

/// Format a unix-epoch millisecond instant as `YYYY-MM-DDTHH:00:00.000Z`.
/// Only whole UTC hours are representable; anything else is an error.
pub fn hour_iso(period_start_ms: u64) -> Result<String, String> {
    if !period_start_ms.is_multiple_of(HOUR_MS) {
        return Err(format!(
            "hour_iso: {period_start_ms} is not a whole UTC hour"
        ));
    }
    let total_seconds = period_start_ms / 1000;
    let days = (total_seconds / 86_400) as i64;
    let secs_of_day = total_seconds % 86_400;
    let hour = secs_of_day / 3600;
    // Civil-from-days algorithm (Howard Hinnant), public domain formula.
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = if month <= 2 { y + 1 } else { y };
    Ok(format!(
        "{year:04}-{month:02}-{day:02}T{hour:02}:00:00.000Z"
    ))
}

/// One anchor: the batch root plus the memo that carries it on-chain.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Anchor {
    pub period_start_ms: u64,
    pub root: [u8; 32],
    pub count: usize,
}

impl Anchor {
    /// Build an anchor over leaf hashes for the hour containing `now_ms`.
    pub fn over(leaves: &[[u8; 32]], now_ms: u64) -> Result<Anchor, String> {
        if leaves.is_empty() {
            return Err("Anchor::over: empty batch is never anchored".to_string());
        }
        Ok(Anchor {
            period_start_ms: now_ms - (now_ms % HOUR_MS),
            root: merkle_root_of_hashes(leaves)?,
            count: leaves.len(),
        })
    }

    /// The on-chain memo text: `substrate:v1:<hour-iso>:<root_hex>:<count>`.
    pub fn memo(&self) -> Result<String, String> {
        Ok(format!(
            "{}{}:{}:{}",
            MEMO_PREFIX,
            hour_iso(self.period_start_ms)?,
            hash_hex(&self.root),
            self.count
        ))
    }
}

/// Parse an anchor memo back into its fields. Strict: anything that is
/// not exactly the v1 shape (whole-hour ISO, 64-hex root, count >= 1,
/// ISO round-trips) returns `None`, mirroring the seam's parser.
pub fn parse_memo(text: &str) -> Option<Anchor> {
    let rest = text.strip_prefix(MEMO_PREFIX)?;
    // ISO contains colons; split off count and root from the right.
    let (rest, count_s) = rest.rsplit_once(':')?;
    let (iso, root_s) = rest.rsplit_once(':')?;
    let root = hash_from_hex(root_s).ok()?;
    let count: usize = count_s.parse().ok()?;
    if count < 1 || count_s != count.to_string() {
        return None;
    }
    let period_start_ms = iso_to_ms(iso)?;
    // Round-trip: the ISO must be exactly the canonical hour form.
    if hour_iso(period_start_ms).ok()? != iso {
        return None;
    }
    Some(Anchor {
        period_start_ms,
        root,
        count,
    })
}

fn iso_to_ms(iso: &str) -> Option<u64> {
    let b = iso.as_bytes();
    if b.len() != 24
        || b[4] != b'-'
        || b[7] != b'-'
        || b[10] != b'T'
        || b[13] != b':'
        || &iso[16..] != ":00.000Z"
    {
        return None;
    }
    let num = |a: usize, n: usize| -> Option<i64> { iso[a..a + n].parse().ok() };
    let year = num(0, 4)?;
    let month = num(5, 2)?;
    let day = num(8, 2)?;
    let hour = num(11, 2)?;
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) || hour > 23 {
        return None;
    }
    // Days-from-civil (Hinnant), inverse of the conversion in hour_iso.
    let y = if month <= 2 { year - 1 } else { year };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = if month > 2 { month - 3 } else { month + 9 };
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + doe - 719_468;
    if days < 0 {
        return None;
    }
    Some((days as u64) * 86_400_000 + (hour as u64) * HOUR_MS)
}

// ---------------------------------------------------------------------------
// Base58 (Bitcoin alphabet, as used by Solana)
// ---------------------------------------------------------------------------

const B58_ALPHABET: &[u8; 58] = b"123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";

pub fn base58_encode(data: &[u8]) -> String {
    let zeros = data.iter().take_while(|&&b| b == 0).count();
    let mut digits: Vec<u8> = Vec::new();
    for &byte in &data[zeros..] {
        let mut carry = byte as u32;
        for d in digits.iter_mut() {
            carry += (*d as u32) << 8;
            *d = (carry % 58) as u8;
            carry /= 58;
        }
        while carry > 0 {
            digits.push((carry % 58) as u8);
            carry /= 58;
        }
    }
    let mut s: String = std::iter::repeat_n('1', zeros).collect();
    s.extend(
        digits
            .iter()
            .rev()
            .map(|&d| B58_ALPHABET[d as usize] as char),
    );
    s
}

pub fn base58_decode(s: &str) -> Result<Vec<u8>, String> {
    let zeros = s.bytes().take_while(|&b| b == b'1').count();
    let mut bytes: Vec<u8> = Vec::new();
    for c in s[zeros..].bytes() {
        let val = B58_ALPHABET
            .iter()
            .position(|&a| a == c)
            .ok_or_else(|| format!("base58: invalid character {:?}", c as char))?
            as u32;
        let mut carry = val;
        for b in bytes.iter_mut() {
            carry += (*b as u32) * 58;
            *b = (carry & 0xff) as u8;
            carry >>= 8;
        }
        while carry > 0 {
            bytes.push((carry & 0xff) as u8);
            carry >>= 8;
        }
    }
    let mut out: Vec<u8> = std::iter::repeat_n(0u8, zeros).collect();
    out.extend(bytes.iter().rev());
    Ok(out)
}

// ---------------------------------------------------------------------------
// Legacy transaction building + signing (memo-only anchor transaction)
// ---------------------------------------------------------------------------

fn shortvec(out: &mut Vec<u8>, mut n: usize) {
    loop {
        let mut b = (n & 0x7f) as u8;
        n >>= 7;
        if n > 0 {
            b |= 0x80;
        }
        out.push(b);
        if n == 0 {
            break;
        }
    }
}

/// A witness signer: an ed25519 keypair for a throwaway devnet/testnet
/// account. The secret never leaves the caller's process.
pub struct WitnessSigner {
    signing_key: ed25519_dalek::SigningKey,
}

impl WitnessSigner {
    /// From a 32-byte seed.
    pub fn from_seed(seed: &[u8; 32]) -> Self {
        WitnessSigner {
            signing_key: ed25519_dalek::SigningKey::from_bytes(seed),
        }
    }

    /// From solana-keygen file bytes: the JSON array is decoded by the
    /// caller; here we accept the raw 64-byte (secret‖public) or 32-byte
    /// seed forms.
    pub fn from_keypair_bytes(bytes: &[u8]) -> Result<Self, String> {
        match bytes.len() {
            32 => {
                let mut seed = [0u8; 32];
                seed.copy_from_slice(bytes);
                Ok(Self::from_seed(&seed))
            }
            64 => {
                let mut seed = [0u8; 32];
                seed.copy_from_slice(&bytes[..32]);
                let signer = Self::from_seed(&seed);
                if signer.pubkey_bytes() != bytes[32..] {
                    return Err("keypair bytes: public half does not match secret seed".into());
                }
                Ok(signer)
            }
            n => Err(format!("keypair bytes: expected 32 or 64 bytes, got {n}")),
        }
    }

    pub fn pubkey_bytes(&self) -> [u8; 32] {
        self.signing_key.verifying_key().to_bytes()
    }

    pub fn pubkey(&self) -> String {
        base58_encode(&self.pubkey_bytes())
    }

    fn sign(&self, message: &[u8]) -> [u8; 64] {
        use ed25519_dalek::Signer;
        self.signing_key.sign(message).to_bytes()
    }
}

/// Build the unsigned legacy message for a memo-only anchor transaction:
/// payer (signer, writable) + anchor program (readonly), one instruction
/// whose data is exactly the memo bytes. The anchor program is the SPL
/// Memo program wherever it exists (Solana devnet); on the private SOON
/// genesis, which ships no Memo program, it is the deployed
/// `cosmo_witness_log` program, which records the same bytes as
/// instruction data + `sol_log_data`.
pub fn build_anchor_message(
    payer: &[u8; 32],
    recent_blockhash: &[u8; 32],
    memo: &str,
) -> Result<Vec<u8>, String> {
    let memo_program = base58_decode(MEMO_PROGRAM_ID)?;
    let mut program = [0u8; 32];
    program.copy_from_slice(&memo_program);
    build_anchor_message_for_program(payer, recent_blockhash, memo, &program)
}

/// [`build_anchor_message`] with an explicit anchor program id.
pub fn build_anchor_message_for_program(
    payer: &[u8; 32],
    recent_blockhash: &[u8; 32],
    memo: &str,
    anchor_program: &[u8; 32],
) -> Result<Vec<u8>, String> {
    let mut msg = Vec::new();
    // Header: 1 required signature, 0 readonly signed, 1 readonly unsigned.
    msg.extend_from_slice(&[1, 0, 1]);
    shortvec(&mut msg, 2);
    msg.extend_from_slice(payer);
    msg.extend_from_slice(anchor_program);
    msg.extend_from_slice(recent_blockhash);
    shortvec(&mut msg, 1);
    msg.push(1); // program_id_index
    shortvec(&mut msg, 0); // no instruction accounts
    let data = memo.as_bytes();
    shortvec(&mut msg, data.len());
    msg.extend_from_slice(data);
    Ok(msg)
}

/// Build + sign the full wire transaction (base64-ready bytes) and its
/// signature (base58, the chain's transaction id).
pub fn build_signed_anchor_tx(
    signer: &WitnessSigner,
    recent_blockhash: &[u8; 32],
    memo: &str,
) -> Result<(Vec<u8>, String), String> {
    let memo_program = base58_decode(MEMO_PROGRAM_ID)?;
    let mut program = [0u8; 32];
    program.copy_from_slice(&memo_program);
    build_signed_anchor_tx_for_program(signer, recent_blockhash, memo, &program)
}

/// [`build_signed_anchor_tx`] with an explicit anchor program id.
pub fn build_signed_anchor_tx_for_program(
    signer: &WitnessSigner,
    recent_blockhash: &[u8; 32],
    memo: &str,
    anchor_program: &[u8; 32],
) -> Result<(Vec<u8>, String), String> {
    let message = build_anchor_message_for_program(
        &signer.pubkey_bytes(),
        recent_blockhash,
        memo,
        anchor_program,
    )?;
    let signature = signer.sign(&message);
    let mut tx = Vec::new();
    shortvec(&mut tx, 1);
    tx.extend_from_slice(&signature);
    tx.extend_from_slice(&message);
    Ok((tx, base58_encode(&signature)))
}

// ---------------------------------------------------------------------------
// Witness batches over the paper ledger
// ---------------------------------------------------------------------------

/// Leaf hashes for a paper ledger: SHA-256 over each entry's canonical
/// JSON serialisation, in ledger sequence order.
pub fn ledger_leaf_hashes(ledger: &crate::ledger::Ledger) -> Result<Vec<[u8; 32]>, String> {
    let mut out = Vec::with_capacity(ledger.entries().len());
    for entry in ledger.entries() {
        let bytes = serde_json::to_vec(entry).map_err(|e| format!("ledger entry encode: {e}"))?;
        out.push(leaf_hash(&bytes));
    }
    Ok(out)
}

/// Leaf hash for a lesson attestation: SHA-256 over its canonical JSON.
pub fn attestation_leaf_hash(attestation_json: &[u8]) -> [u8; 32] {
    leaf_hash(attestation_json)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn leaves(n: usize) -> Vec<Vec<u8>> {
        (0..n).map(|i| vec![i as u8; 32]).collect()
    }

    #[test]
    fn merkle_single_leaf_is_leaf_hash() {
        // RFC 6962: MTH({d}) = SHA256(0x00 ‖ d).
        let d = vec![7u8; 32];
        let root = merkle_root(std::slice::from_ref(&d)).unwrap();
        assert_eq!(root, leaf_node(&d));
    }

    #[test]
    fn merkle_empty_is_an_error() {
        assert!(merkle_root(&[]).is_err());
    }

    #[test]
    fn inclusion_proofs_verify_for_many_sizes() {
        for n in 1..=17usize {
            let ls = leaves(n);
            let root = merkle_root(&ls).unwrap();
            for i in 0..n {
                let proof = inclusion_proof(&ls, i).unwrap();
                assert!(
                    verify_inclusion(&ls[i], &proof, &root),
                    "n={n} i={i} must verify"
                );
                // A tampered leaf must not verify.
                let mut bad = ls[i].clone();
                bad[0] ^= 1;
                assert!(!verify_inclusion(&bad, &proof, &root), "n={n} i={i} tamper");
            }
        }
    }

    #[test]
    fn hour_iso_known_instants() {
        assert_eq!(hour_iso(0).unwrap(), "1970-01-01T00:00:00.000Z");
        // 2026-12-25T00:00:00Z = 1766620800000 ms.
        assert_eq!(
            hour_iso(1_798_156_800_000).unwrap(),
            "2026-12-25T00:00:00.000Z"
        );
        assert!(hour_iso(1_766_620_800_001).is_err());
    }

    #[test]
    fn memo_round_trips_and_rejects_nonconforming() {
        let leaves: Vec<[u8; 32]> = (0..3).map(|i| leaf_hash(&[i])).collect();
        let anchor = Anchor::over(&leaves, 1_798_156_800_000 + 1234).unwrap();
        let memo = anchor.memo().unwrap();
        assert!(memo.starts_with("substrate:v1:2026-12-25T00:00:00.000Z:"));
        assert_eq!(parse_memo(&memo), Some(anchor));
        assert_eq!(parse_memo("substrate:v1:not-a-date:abc:3"), None);
        assert_eq!(parse_memo("hello"), None);
    }

    #[test]
    fn base58_round_trips() {
        for data in [&[0u8; 32][..], &[255u8; 32][..], &b"hello world"[..]] {
            assert_eq!(base58_decode(&base58_encode(data)).unwrap(), data);
        }
        // The memo program id decodes to 32 bytes.
        assert_eq!(base58_decode(MEMO_PROGRAM_ID).unwrap().len(), 32);
    }

    #[test]
    fn signed_tx_has_verifiable_signature_and_memo_payload() {
        use ed25519_dalek::Verifier;
        let signer = WitnessSigner::from_seed(&[9u8; 32]);
        let memo = "substrate:v1:2026-12-25T00:00:00.000Z:".to_string() + &"ab".repeat(32) + ":3";
        let (tx, sig) = build_signed_anchor_tx(&signer, &[3u8; 32], &memo).unwrap();
        // Wire shape: shortvec(1) ‖ 64-byte sig ‖ message.
        assert_eq!(tx[0], 1);
        let sig_bytes = base58_decode(&sig).unwrap();
        assert_eq!(&tx[1..65], sig_bytes.as_slice());
        let vk = ed25519_dalek::VerifyingKey::from_bytes(&signer.pubkey_bytes()).unwrap();
        let signature =
            ed25519_dalek::Signature::from_bytes(<&[u8; 64]>::try_from(&tx[1..65]).unwrap());
        assert!(vk.verify(&tx[65..], &signature).is_ok());
        // The memo bytes are the instruction payload, at the tail.
        assert!(tx.ends_with(memo.as_bytes()));
    }
}
