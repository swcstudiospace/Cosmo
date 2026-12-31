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
//!
//! Recorded design dispositions (PR #271 review, carried as programme
//! remainders and dispositioned 2026-12-31):
//!
//! - F-40 / F-43 — the anchor carrier is permissionless and the memo
//!   format unauthenticated, BY DESIGN. The SOON genesis has no SPL
//!   Memo, so the minimal carrier program emits the anchor bytes as
//!   log data and anyone may submit them. Authenticity is not claimed
//!   at submission; it is bound at verification, where `AnchorChecks`
//!   requires the carrying transaction to have been paid for by the
//!   expected witness payer (`anchor_tx_payer`, F-7), on the pinned
//!   genesis, at finalized confirmation, with the memo root equal to
//!   the locally computed anchor. A memo from any other payer is not
//!   this witness's anchor, whatever it contains.
//! - F-21 / F-42 — verification reads through a single RPC endpoint,
//!   and a malicious or compromised endpoint can fabricate a receipt
//!   that satisfies every check above. That is the recorded inherent
//!   limitation of the single-RPC trust core, accepted unfixed by
//!   design: the mitigations are the genesis pin (a fabricated chain
//!   identity fails), the payer binding, and finalized-only
//!   confirmation. Cross-endpoint corroboration would be a new trust
//!   model, not a fix to this one, and is not claimed here.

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
    // Overflow-safe form of `while k * 2 < n`: whenever k <= n (the
    // loop invariant), k < n - k is the same test and neither side can
    // overflow. With n near usize::MAX — reachable through a crafted
    // InclusionProof leaf_count fed to verify_inclusion — the naive
    // form panics in debug builds and spins forever in release
    // (PR #271 F-17).
    let mut k = 1;
    while k < n - k {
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

/// The longest audit path a genuine RFC 6962 inclusion proof can
/// carry: one sibling per tree level, and a tree of 2^64 leaves is
/// deeper than any ledger that can exist. A deserialized proof
/// claiming a longer path is crafted, not deep (PR #271 F-24).
pub const MAX_AUDIT_PATH_LEN: usize = 64;

/// Verify `proof` for `leaf` against `root`.
pub fn verify_inclusion(leaf: &[u8], proof: &InclusionProof, root: &[u8; 32]) -> bool {
    if proof.leaf_count == 0 || proof.leaf_index >= proof.leaf_count {
        return false;
    }
    // Bound the recursion before it starts: `verify_node` descends
    // one level per path element, so an unbounded path is an
    // unbounded stack (F-24).
    if proof.path.len() > MAX_AUDIT_PATH_LEN {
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
    // ASCII before any slicing: the checks and field parses below index
    // by byte offset, which is panic-safe only when every byte is a
    // char boundary. A multi-byte UTF-8 character anywhere in this
    // untrusted text (e.g. one spanning byte 16) must yield None,
    // never panic the parser (PR #271 F-1).
    if b.len() != 24 || !iso.is_ascii() {
        return None;
    }
    if b[4] != b'-' || b[7] != b'-' || b[10] != b'T' || b[13] != b':' || &iso[16..] != ":00.000Z" {
        return None;
    }
    // Fields are digits only: a signed value ("-1" in the hour field)
    // must not parse — it slipped past the range checks below and
    // overflowed the millisecond arithmetic (PR #271 F-9).
    let num = |a: usize, n: usize| -> Option<i64> {
        let s = &iso[a..a + n];
        if !s.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        s.parse().ok()
    };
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

/// Decode a base58 string that must name exactly 32 bytes (a hash, a
/// blockhash, a program id). Any other length is an error naming the
/// actual size — never a panic from a fixed-size slice copy against
/// untrusted RPC output (PR #271 F-4).
pub fn base58_decode_32(s: &str) -> Result<[u8; 32], String> {
    let bytes = base58_decode(s)?;
    if bytes.len() != 32 {
        return Err(format!(
            "base58 value decodes to {} bytes, expected exactly 32",
            bytes.len()
        ));
    }
    let mut out = [0u8; 32];
    out.copy_from_slice(&bytes);
    Ok(out)
}

// ---------------------------------------------------------------------------
// Chain identity: genesis pins, confirmation state, anchor payer
// ---------------------------------------------------------------------------

/// Genesis hash of Solana devnet, as anchored against in W6.
pub const DEVNET_GENESIS_HASH: &str = "EtWTRABZaYq6iMfeYKouRu166VU2xqa1wcaWoxPkrZBG";

/// Genesis hash of the estate's private SOON deployment on Texas
/// (W6-RECEIPT §S1 census, 2026-12-25).
pub const SOON_GENESIS_HASH: &str = "7n1t7w5w44YAJTWFqrGZmnw3mt4hFYYsEN4pXe5ncxPt";

/// Parse an RPC URL into (scheme, host, port), or `None` when the
/// shape is not `http(s)://[userinfo@]host[:port][...]`. The host is
/// read only after userinfo is stripped, so a lookalike URL
/// (`https://api.devnet.solana.com@evil.example`, a devnet-looking
/// subdomain, a port-prefixed host) cannot claim a known endpoint's
/// identity (PR #271 F-15). An authority containing a backslash is
/// rejected outright: curl treats `\` as an authority delimiter for
/// http(s), so `https://evil.example\@api.devnet.solana.com` would
/// earn the devnet pin here while curl dialed `evil.example` — a
/// backslash can never be allowed to smuggle a second authority past
/// this parser (PR #271 F-41). Default ports: 443 for https, 80 for
/// http.
fn rpc_scheme_host_port(rpc_url: &str) -> Option<(&str, &str, u16)> {
    let (scheme, rest) = rpc_url.split_once("://")?;
    if scheme != "http" && scheme != "https" {
        return None;
    }
    let authority = rest.split(['/', '?', '#']).next()?;
    if authority.contains('\\') {
        return None;
    }
    let hostport = authority.rsplit_once('@').map_or(authority, |(_, hp)| hp);
    let (host, port) = match hostport.split_once(':') {
        Some((h, p)) => {
            if p.is_empty() || !p.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            (h, p.parse().ok()?)
        }
        None => (hostport, if scheme == "https" { 443 } else { 80 }),
    };
    if host.is_empty() {
        return None;
    }
    Some((scheme, host, port))
}

/// The pinned genesis hash for a known RPC endpoint, or `None` for an
/// endpoint this build does not know. Verification must not trust
/// whatever chain a caller-supplied RPC happens to reach (PR #271
/// F-6): a known endpoint is always checked against its pin, and an
/// unknown one can be pinned explicitly by the caller. The endpoint
/// is identified by its parsed scheme, host and port — never by
/// substring matching (F-15) — and the devnet pin applies only to the
/// canonical endpoint shape, https on port 443: the same host over
/// plain http or on a side port is a different endpoint and earns no
/// pin (F-28).
pub fn expected_genesis_for_rpc(rpc_url: &str) -> Option<&'static str> {
    let (scheme, host, port) = rpc_scheme_host_port(rpc_url)?;
    if host == "api.devnet.solana.com" && scheme == "https" && port == 443 {
        Some(DEVNET_GENESIS_HASH)
    } else if (host == "127.0.0.1" || host == "localhost") && port == 8899 {
        Some(SOON_GENESIS_HASH)
    } else {
        None
    }
}

/// The origin of an RPC URL — scheme, host and port, nothing else.
/// Receipts echo this, never the caller's full URL: provider RPC URLs
/// commonly embed credentials in userinfo, path segments or query
/// parameters (PR #271 F-18).
pub fn rpc_origin(rpc_url: &str) -> String {
    match rpc_scheme_host_port(rpc_url) {
        Some((scheme, host, port)) => format!("{scheme}://{host}:{port}"),
        None => "[unparseable rpc url]".to_string(),
    }
}

/// True only when a `getSignatureStatuses` entry reports the
/// transaction **finalized**. `processed` / `confirmed` are not
/// enough: the anchor verifier reads the transaction back at
/// finalized commitment, so stopping at the first non-null status
/// raced that read and produced spurious verification failures
/// (PR #271 F-2).
pub fn confirmation_finalized(status: &serde_json::Value) -> bool {
    status["confirmationStatus"].as_str() == Some("finalized")
}

/// The on-chain error carried by a signature-status entry, if the
/// transaction failed.
pub fn confirmation_error(status: &serde_json::Value) -> Option<String> {
    let err = &status["err"];
    if err.is_null() {
        None
    } else {
        Some(err.to_string())
    }
}

/// The fee payer (first account key) of a transaction fetched with
/// `getTransaction` in `jsonParsed` encoding, or `None` when the
/// shape carries none. Anchor authenticity is bound to the payer
/// (PR #271 F-7): a well-formed memo alone proves nothing about who
/// anchored it, so verification requires the transaction that carries
/// the memo to have been paid for by the expected witness payer.
/// Handles both `jsonParsed` account-key objects (`{"pubkey": …}`)
/// and plain-string account keys.
pub fn anchor_tx_payer(tx: &serde_json::Value) -> Option<String> {
    let first = tx["transaction"]["message"]["accountKeys"]
        .as_array()?
        .first()?;
    match first {
        serde_json::Value::String(s) => Some(s.clone()),
        serde_json::Value::Object(map) => map.get("pubkey")?.as_str().map(str::to_string),
        _ => None,
    }
}

/// The five checks a fetched anchor transaction must pass before the
/// `witness_anchor` receipt may report `ok`. The composition lives in
/// the library (PR #271 F-43) so the verdict rule is testable without
/// network IO and cannot drift between callers: every check is
/// required, and no subset — however reassuring — is an anchor.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AnchorChecks {
    /// The on-chain memo equals the memo this run submitted.
    pub memo_matches: bool,
    /// The memo's root + leaf count equal the locally computed anchor.
    pub root_matches: bool,
    /// The inclusion proof verifies against the anchored root.
    pub proof_ok: bool,
    /// The carrying transaction was paid for by the expected witness
    /// payer (F-7) — the check that binds a permissionless carrier
    /// (F-40) to this witness.
    pub payer_matches: bool,
    /// The endpoint's genesis hash equals the pinned genesis.
    pub genesis_matches: bool,
}

impl AnchorChecks {
    /// True only when every check passed.
    pub fn all_pass(&self) -> bool {
        self.memo_matches
            && self.root_matches
            && self.proof_ok
            && self.payer_matches
            && self.genesis_matches
    }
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
    let program = base58_decode_32(MEMO_PROGRAM_ID)?;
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
    let program = base58_decode_32(MEMO_PROGRAM_ID)?;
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

    #[test]
    fn iso_to_ms_multibyte_input_is_none_not_a_panic() {
        // 24 bytes, but 'é' (U+00E9, two bytes) spans bytes 15–16, so
        // byte 16 is not a char boundary: slicing &iso[16..] panics
        // without the ASCII guard (PR #271 F-1).
        let iso = "2026-12-25T00:0\u{e9}0.000Z!";
        assert_eq!(iso.len(), 24);
        assert_eq!(iso_to_ms(iso), None);
        // The same text through the public memo parser.
        let memo = format!("substrate:v1:{iso}:{}:3", "ab".repeat(32));
        assert_eq!(parse_memo(&memo), None);
        // A multi-byte character in the tail fields is likewise None.
        let iso2 = "2026-12-25T00:00:00.00\u{e9}";
        assert_eq!(iso2.len(), 24);
        assert_eq!(iso_to_ms(iso2), None);
    }

    // -- Known-answer vectors (PR #271 F-3) -------------------------------
    //
    // The Merkle roots and audit paths below are the published RFC 6962
    // reference vectors (Trillian / Certificate Transparency test data) —
    // the same vectors the Substrate ledger seam pins in
    // packages/ledger/src/merkle.test.ts. Before being pinned here they
    // were reproduced byte-for-byte by an independent Python
    // implementation of RFC 6962 and by the seam's own merkleRoot /
    // merkleAuditPath (2026-12-25), so they test this module against
    // outside implementations, not against itself.

    fn unhex(h: &str) -> Vec<u8> {
        (0..h.len() / 2)
            .map(|i| u8::from_str_radix(&h[i * 2..i * 2 + 2], 16).unwrap())
            .collect()
    }

    fn kat_leaves() -> Vec<Vec<u8>> {
        // The reference leaf set, as hex in the published vectors.
        [
            "",
            "00",
            "10",
            "2021",
            "3031",
            "40414243",
            "5051525354555657",
            "606162636465666768696a6b6c6d6e6f",
        ]
        .iter()
        .map(|h| unhex(h))
        .collect()
    }

    #[test]
    fn merkle_roots_match_rfc6962_reference_vectors() {
        const ROOTS: [&str; 8] = [
            "6e340b9cffb37a989ca544e6bb780a2c78901d3fb33738768511a30617afa01d",
            "fac54203e7cc696cf0dfcb42c92a1d9dbaf70ad9e621f4bd8d98662f00e3c125",
            "aeb6bcfe274b70a14fb067a5e5578264db0fa9b51af5e0ba159158f329e06e77",
            "d37ee418976dd95753c1c73862b9398fa2a2cf9b4ff0fdfe8b30cd95209614b7",
            "4e3bbb1f7b478dcfe71fb631631519a3bca12c9aefca1612bfce4c13a86264d4",
            "76e67dadbcdf1e10e1b74ddc608abd2f98dfb16fbce75277b5232a127f2087ef",
            "ddb89be403809e325750d3d263cd78929c2942b7942a34b77e122c9594a74c8c",
            "5dc9da79a70659a9ad559cb701ded9a2ab9d823aad2f4960cfe370eff4604328",
        ];
        let leaves = kat_leaves();
        for (i, want) in ROOTS.iter().enumerate() {
            let root = merkle_root(&leaves[..i + 1]).unwrap();
            assert_eq!(hash_hex(&root).as_str(), *want, "root for n={}", i + 1);
        }
    }

    #[test]
    fn merkle_audit_paths_match_reference_vectors() {
        // (n, index) → audit path, leaf-level first. Generated by the
        // seam's merkleAuditPath and reproduced independently in Python.
        let cases: [(usize, usize, &[&str]); 4] = [
            (
                8,
                0,
                &[
                    "96a296d224f285c67bee93c30f8a309157f0daa35dc5b87e410b78630a09cfc7",
                    "5f083f0a1a33ca076a95279832580db3e0ef4584bdff1f54c8a360f50de3031e",
                    "6b47aaf29ee3c2af9af889bc1fb9254dabd31177f16232dd6aab035ca39bf6e4",
                ],
            ),
            (
                8,
                4,
                &[
                    "4271a26be0d8a84f0bd54c8c302e7cb3a3b5d1fa6780a40bcce2873477dab658",
                    "ca854ea128ed050b41b35ffc1b87b8eb2bde461e9e3b5596ece6b9d5975a0ae0",
                    "d37ee418976dd95753c1c73862b9398fa2a2cf9b4ff0fdfe8b30cd95209614b7",
                ],
            ),
            (
                8,
                7,
                &[
                    "b08693ec2e721597130641e8211e7eedccb4c26413963eee6c1e2ed16ffb1a5f",
                    "0ebc5d3437fbe2db158b9f126a1d118e308181031d0a949f8dededebc558ef6a",
                    "d37ee418976dd95753c1c73862b9398fa2a2cf9b4ff0fdfe8b30cd95209614b7",
                ],
            ),
            (
                3,
                2,
                &["fac54203e7cc696cf0dfcb42c92a1d9dbaf70ad9e621f4bd8d98662f00e3c125"],
            ),
        ];
        let leaves = kat_leaves();
        for (n, i, want_path) in cases {
            let ls = &leaves[..n];
            let proof = inclusion_proof(ls, i).unwrap();
            let got: Vec<String> = proof.path.iter().map(hash_hex).collect();
            let want: Vec<String> = want_path.iter().map(|s| s.to_string()).collect();
            assert_eq!(got, want, "audit path n={n} i={i}");
            let root = merkle_root(ls).unwrap();
            assert!(verify_inclusion(&ls[i], &proof, &root), "n={n} i={i}");
        }
    }

    #[test]
    fn merkle_root_over_hash_leaves_matches_seam_vectors() {
        // The ledger case: leaves are 32-byte event hashes. Values from
        // the seam's merkleRootHex / merkleRoot, reproduced in Python.
        let three: Vec<[u8; 32]> = [0x11u8, 0x22, 0x33].iter().map(|&b| [b; 32]).collect();
        assert_eq!(
            hash_hex(&merkle_root_of_hashes(&three).unwrap()),
            "9bee4401962e94b921336a7910a5a9718836ffcbc545dde0a3f34d858beb5752"
        );
        let five: Vec<[u8; 32]> = (0..5u8).map(|i| [i; 32]).collect();
        assert_eq!(
            hash_hex(&merkle_root_of_hashes(&five).unwrap()),
            "85e20cac1f02fda7bcdb2fc3f908568c57018c77815f1fa361acad13994f08bf"
        );
        let leaf_bytes: Vec<Vec<u8>> = five.iter().map(|h| h.to_vec()).collect();
        let proof = inclusion_proof(&leaf_bytes, 2).unwrap();
        let got: Vec<String> = proof.path.iter().map(hash_hex).collect();
        assert_eq!(
            got,
            [
                "acaa04663a8547a2f70c60cc18f9378796b13c4f9a08f70d6adae662365b30c6",
                "28fb81e496897e0ce886f08602392e9239b65c659041e5202163e58ad898f444",
                "1da033bf8927ed69376d91533748494f7f5e88c20603dede2afc9bfd43d46f17",
            ]
        );
    }

    #[test]
    fn base58_known_answer_vectors() {
        // Canonical base58 vectors (Bitcoin wiki test data) + Solana ids.
        assert_eq!(
            base58_encode(&[0u8; 32]),
            "11111111111111111111111111111111"
        );
        assert_eq!(
            base58_decode("11111111111111111111111111111111").unwrap(),
            vec![0u8; 32]
        );
        assert_eq!(base58_encode(b"hello world"), "StV1DL6CwTryKyV");
        let mut zero_hello = vec![0u8];
        zero_hello.extend_from_slice(b"hello world");
        assert_eq!(base58_encode(&zero_hello), "1StV1DL6CwTryKyV");
        assert_eq!(base58_encode(&[0x61]), "2g");
        assert_eq!(base58_encode(&[0x62, 0x62, 0x62]), "a3gV");
        assert_eq!(base58_encode(&[0x63, 0x63, 0x63]), "aPEr");
        assert_eq!(
            base58_encode(b"simply a long string"),
            "2cFupjhnEsSn59qHXstmK2ffpLv2"
        );
        let wiki = unhex("00eb15231dfceb60925886b67d065299925915aeb172c06647");
        assert_eq!(base58_encode(&wiki), "1NS17iag9jJgTHD1VXjvLCEnZuQ3rJDE9L");
        assert_eq!(
            base58_decode("1NS17iag9jJgTHD1VXjvLCEnZuQ3rJDE9L").unwrap(),
            wiki
        );
        // The SPL Memo program id decodes to these exact bytes.
        assert_eq!(
            hash_hex(&base58_decode_32(MEMO_PROGRAM_ID).unwrap()),
            "054a535a992921064d24e87160da387c7c35b5ddbc92bb81e41fa8404105448d"
        );
    }

    #[test]
    fn base58_decode_32_rejects_wrong_lengths() {
        // PR #271 F-4: a short decode is an error, never a panic.
        assert!(base58_decode_32("1111").is_err()); // 4 zero bytes
        assert!(base58_decode_32("").is_err()); // 0 bytes
        assert!(base58_decode_32("0").is_err()); // not in the alphabet
        assert_eq!(base58_decode_32(MEMO_PROGRAM_ID).unwrap().len(), 32);
    }

    #[test]
    fn genesis_pins_cover_the_known_endpoints() {
        // PR #271 F-6.
        assert_eq!(
            expected_genesis_for_rpc("https://api.devnet.solana.com"),
            Some(DEVNET_GENESIS_HASH)
        );
        assert_eq!(
            expected_genesis_for_rpc("http://127.0.0.1:8899"),
            Some(SOON_GENESIS_HASH)
        );
        assert_eq!(
            expected_genesis_for_rpc("https://api.mainnet-beta.solana.com"),
            None
        );
        // Both pins are real 32-byte hashes.
        assert!(base58_decode_32(DEVNET_GENESIS_HASH).is_ok());
        assert!(base58_decode_32(SOON_GENESIS_HASH).is_ok());
        // Lookalikes must not claim a pin (PR #271 F-15): the pin is
        // selected by the parsed host, never by substring.
        assert_eq!(
            expected_genesis_for_rpc("https://api.devnet.solana.com.evil.example"),
            None
        );
        assert_eq!(
            expected_genesis_for_rpc("https://api.devnet.solana.com@evil.example"),
            None
        );
        assert_eq!(
            expected_genesis_for_rpc("http://127.0.0.1:8899.evil.example"),
            None
        );
        assert_eq!(expected_genesis_for_rpc("http://127.0.0.1:8900"), None);
        // The genuine host behind userinfo still pins.
        assert_eq!(
            expected_genesis_for_rpc("https://user:pass@api.devnet.solana.com"),
            Some(DEVNET_GENESIS_HASH)
        );
        assert_eq!(
            expected_genesis_for_rpc("http://localhost:8899"),
            Some(SOON_GENESIS_HASH)
        );
        // The devnet pin binds the canonical endpoint shape only —
        // https on port 443 (PR #271 F-28). Plain http or a side
        // port on the same host is a different endpoint.
        assert_eq!(
            expected_genesis_for_rpc("https://api.devnet.solana.com:443"),
            Some(DEVNET_GENESIS_HASH)
        );
        assert_eq!(
            expected_genesis_for_rpc("http://api.devnet.solana.com"),
            None
        );
        assert_eq!(
            expected_genesis_for_rpc("https://api.devnet.solana.com:8443"),
            None
        );
    }

    #[test]
    fn genesis_pins_reject_backslash_authorities() {
        // PR #271 F-41: curl treats `\` as an authority delimiter for
        // http(s), but this parser historically ended the authority
        // only on `/ ? #` — so the smuggled URL below parsed as
        // userinfo on the devnet host (earning its pin) while curl
        // dialed `evil.example`. A backslash anywhere in the
        // authority now rejects the URL outright: no pin, and the
        // origin is unparseable, whatever the backslash's position.
        assert_eq!(
            expected_genesis_for_rpc("https://evil.example\\@api.devnet.solana.com"),
            None
        );
        // A doubled backslash smuggles the same way.
        assert_eq!(
            expected_genesis_for_rpc("https://evil.example\\\\@api.devnet.solana.com"),
            None
        );
        // Backslash in the userinfo position of an otherwise genuine
        // endpoint: curl would end the authority at the backslash and
        // dial `user` — never the devnet host.
        assert_eq!(
            expected_genesis_for_rpc("https://user\\@api.devnet.solana.com"),
            None
        );
        // Backslash after a genuine host, hiding a second authority.
        assert_eq!(
            expected_genesis_for_rpc("https://api.devnet.solana.com\\@evil.example"),
            None
        );
        // The SOON endpoint shape is rejected the same way.
        assert_eq!(expected_genesis_for_rpc("http://127.0.0.1\\:8899"), None);
        assert_eq!(
            rpc_origin("https://evil.example\\@api.devnet.solana.com"),
            "[unparseable rpc url]"
        );
        // A backslash in the path (after the authority) is not an
        // authority smuggle and does not change the endpoint's pin.
        assert_eq!(
            expected_genesis_for_rpc("https://api.devnet.solana.com/\\"),
            Some(DEVNET_GENESIS_HASH)
        );
    }

    #[test]
    fn rpc_origin_strips_credentials_paths_and_queries() {
        // PR #271 F-18.
        assert_eq!(
            rpc_origin("https://api.devnet.solana.com"),
            "https://api.devnet.solana.com:443"
        );
        assert_eq!(rpc_origin("http://127.0.0.1:8899"), "http://127.0.0.1:8899");
        assert_eq!(
            rpc_origin("https://user:secret@rpc.example.com/KEY123/?api-key=zzz"),
            "https://rpc.example.com:443"
        );
        assert_eq!(rpc_origin("not a url"), "[unparseable rpc url]");
    }

    #[test]
    fn iso_to_ms_rejects_signed_fields() {
        // "-1" in the hour field parsed as -1, slipped the range check
        // and overflowed the millisecond arithmetic (PR #271 F-9).
        assert_eq!(iso_to_ms("2026-12-25T-1:00:00.000Z"), None);
        let memo = format!(
            "substrate:v1:2026-12-25T-1:00:00.000Z:{}:3",
            "ab".repeat(32)
        );
        assert_eq!(parse_memo(&memo), None);
    }

    #[test]
    fn verify_inclusion_survives_crafted_huge_leaf_count() {
        // A deserialized proof can claim any leaf_count; split_point
        // must neither overflow nor spin on it (PR #271 F-17).
        let leaf = vec![1u8; 32];
        let root = [0u8; 32];
        for count in [usize::MAX, (1usize << 63) + 1, 1usize << 63] {
            let proof = InclusionProof {
                leaf_index: 0,
                leaf_count: count,
                path: vec![[9u8; 32]],
            };
            assert!(!verify_inclusion(&leaf, &proof, &root), "count={count}");
        }
    }

    #[test]
    fn verify_inclusion_rejects_overlong_audit_path() {
        // `verify_node` recurses once per path element; a crafted
        // proof with an enormous path is a stack-overflow attempt,
        // not a deep tree (PR #271 F-24). It must be refused up
        // front, and a path at the genuine maximum still verifies.
        let leaves: Vec<Vec<u8>> = (0..5u8).map(|i| vec![i; 32]).collect();
        let refs: Vec<&[u8]> = leaves.iter().map(Vec::as_slice).collect();
        let root = root_of(&refs);
        let good = inclusion_proof(&leaves, 2).unwrap();
        assert!(verify_inclusion(&leaves[2], &good, &root));
        assert!(good.path.len() <= MAX_AUDIT_PATH_LEN);
        let crafted = InclusionProof {
            leaf_index: 0,
            leaf_count: 5,
            path: vec![[9u8; 32]; 100_000],
        };
        assert!(!verify_inclusion(&leaves[0], &crafted, &root));
    }

    #[test]
    fn confirmation_requires_finalized() {
        // PR #271 F-2: processed/confirmed must not end the poll.
        let mk = |s: &str| serde_json::json!({"confirmationStatus": s, "err": null});
        assert!(!confirmation_finalized(&mk("processed")));
        assert!(!confirmation_finalized(&mk("confirmed")));
        assert!(confirmation_finalized(&mk("finalized")));
        assert!(!confirmation_finalized(&serde_json::json!({})));
        assert_eq!(confirmation_error(&mk("finalized")), None);
        let failed = serde_json::json!({
            "confirmationStatus": "finalized",
            "err": {"InstructionError": [0, "Custom"]}
        });
        assert!(confirmation_error(&failed).is_some());
    }

    #[test]
    fn anchor_tx_payer_reads_first_account_key() {
        // PR #271 F-7: jsonParsed object form and plain-string form.
        let parsed = serde_json::json!({"transaction": {"message": {"accountKeys": [
            {"pubkey": "Payer111", "signer": true, "writable": true},
            {"pubkey": "MemoSq4gqABAXKb96qnH8TysNcWxMyWCqXgDLGmfcHr", "signer": false, "writable": false},
        ]}}});
        assert_eq!(anchor_tx_payer(&parsed).as_deref(), Some("Payer111"));
        let plain =
            serde_json::json!({"transaction": {"message": {"accountKeys": ["Payer111", "Other"]}}});
        assert_eq!(anchor_tx_payer(&plain).as_deref(), Some("Payer111"));
        assert_eq!(anchor_tx_payer(&serde_json::json!({})), None);
        assert_eq!(
            anchor_tx_payer(&serde_json::json!({"transaction": {"message": {"accountKeys": []}}})),
            None
        );
    }

    #[test]
    fn anchor_checks_require_every_check() {
        // PR #271 F-40 / F-43 disposition (2026-12-31): the carrier is
        // permissionless by design, so the verdict composition is the
        // security surface — every check is required, and the payer
        // check in particular is what binds a memo anyone could have
        // submitted to this witness.
        let all = AnchorChecks {
            memo_matches: true,
            root_matches: true,
            proof_ok: true,
            payer_matches: true,
            genesis_matches: true,
        };
        assert!(all.all_pass());
        for fail in [
            AnchorChecks {
                memo_matches: false,
                ..all
            },
            AnchorChecks {
                root_matches: false,
                ..all
            },
            AnchorChecks {
                proof_ok: false,
                ..all
            },
            AnchorChecks {
                payer_matches: false,
                ..all
            },
            AnchorChecks {
                genesis_matches: false,
                ..all
            },
        ] {
            assert!(
                !fail.all_pass(),
                "single failed check must fail the verdict: {fail:?}"
            );
        }
    }
}
