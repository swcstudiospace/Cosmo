//! The image verifier. It knows no image by name: every check reads the definition manifest.
//! It mirrors the Rattle crate `cosmo_image` under `kernel/core/image`: a whole manifest does
//! not fit one frame, so an image is judged chunk by chunk (`CHUNK`) and the chunk digests are
//! judged as a list (`SEAL`). It keeps nothing between calls.

use std::borrow::Cow;
use std::fmt::Write as _;

use serde_json::value::RawValue;
use sha2::{Digest, Sha256};

use super::evidence::{bytes, number, object, pick, string, Reason, BAD_REQUEST};
use super::{distro_reply, is_digest, is_label, DistroFields};
use crate::json;

/// The most bytes of an image's name.
const MAX_NAME: usize = 128;
/// The most bytes of an entry's path.
const MAX_PATH: usize = 512;
/// The most entries in one chunk.
const MAX_ENTRIES: usize = 512;
/// The most chunks in one image.
const MAX_CHUNKS: usize = 4096;

/// One file of an image: its path, its size, and its digest as lowercase hex.
#[derive(Clone, Debug)]
pub struct Entry<'a> {
    pub path: Cow<'a, str>,
    /// The file's size.
    pub bytes: u32,
    pub sha256: Cow<'a, str>,
}

impl<'a> Entry<'a> {
    /// One entry of a definition manifest. `Ok(None)` is an entry that is not valid; a value
    /// that is not an object, or that repeats a key, is a bad request.
    fn read(value: &'a RawValue) -> Result<Option<Self>, Reason> {
        let members = object(value).ok_or(BAD_REQUEST)?;
        let [path, size, digest] =
            pick(&members, ["path", "bytes", "sha256"]).ok_or(BAD_REQUEST)?;
        Ok(Self::valid(path, size, digest))
    }

    /// The entry made of these values, if it is valid: a label-like path of at most 512 bytes,
    /// a size, and a digest of exactly 64 lowercase hex characters standing for 32 bytes.
    fn valid(
        path: Option<&'a RawValue>,
        size: Option<&'a RawValue>,
        digest: Option<&'a RawValue>,
    ) -> Option<Self> {
        let path = string(path?)?;
        if !is_label(&path, MAX_PATH) {
            return None;
        }
        let sha256 = string(digest?)?;
        if !is_digest(&sha256) {
            return None;
        }
        Some(Self {
            path,
            bytes: number(size)?,
            sha256,
        })
    }

    /// One measured entry. Its values are taken as presented: the path and the digest as
    /// strings, the size as a number. Anything else is a bad request.
    fn measured(value: &'a RawValue) -> Result<Self, Reason> {
        let members = object(value).ok_or(BAD_REQUEST)?;
        let [path, size, digest] =
            pick(&members, ["path", "bytes", "sha256"]).ok_or(BAD_REQUEST)?;
        Ok(Self {
            path: path.and_then(string).ok_or(BAD_REQUEST)?,
            bytes: number(size).ok_or(BAD_REQUEST)?,
            sha256: digest.and_then(string).ok_or(BAD_REQUEST)?,
        })
    }
}

/// A valid chunk of a definition manifest: the image's name and its entries, in strictly
/// increasing path order.
#[derive(Clone, Debug)]
pub struct Chunk<'a> {
    pub name: Cow<'a, str>,
    pub entries: Vec<Entry<'a>>,
}

impl<'a> Chunk<'a> {
    /// The request's definition chunk. `Ok(None)` is a chunk that is not valid: a bad name,
    /// too many entries, an entry that is not valid, or paths that are not in strictly
    /// increasing order. A value that is not an object, or that repeats a key, is a bad
    /// request.
    fn read(value: Option<&'a RawValue>) -> Result<Option<Self>, Reason> {
        let members = value.and_then(object).ok_or(BAD_REQUEST)?;
        let [name, entries] = pick(&members, ["name", "entries"]).ok_or(BAD_REQUEST)?;
        let Some(name) = name
            .and_then(string)
            .filter(|name| is_label(name, MAX_NAME))
        else {
            return Ok(None);
        };
        let Some(items) = entries.and_then(|entries| json::items(entries, MAX_ENTRIES)) else {
            return Ok(None);
        };
        if items.is_empty() {
            return Ok(None);
        }
        let mut out: Vec<Entry<'a>> = Vec::new();
        for item in items {
            let Some(entry) = Entry::read(item)? else {
                return Ok(None);
            };
            // Byte order is the presented order: a path that does not sort strictly after the
            // one before it makes the chunk invalid, as a duplicate path does.
            if out
                .last()
                .is_some_and(|previous| entry.path.as_bytes() <= previous.path.as_bytes())
            {
                return Ok(None);
            }
            out.push(entry);
        }
        Ok(Some(Self { name, entries: out }))
    }
}

/// The request's measured chunk: the entries it names, in the order it presents them. A
/// measured chunk is only read, never judged valid on its own: a value that is not an object,
/// an entry that is not an object, a repeated key, or a member of the wrong kind is a bad
/// request. Everything else is for `chunk` to name. The measured chunk is read under the
/// definition's entry bound: one naming more entries than a definition may hold is a bad
/// request, not a judgement.
fn measured<'a>(value: Option<&'a RawValue>) -> Result<Vec<Entry<'a>>, Reason> {
    let members = value.and_then(object).ok_or(BAD_REQUEST)?;
    let [entries] = pick(&members, ["entries"]).ok_or(BAD_REQUEST)?;
    let items = entries
        .and_then(|entries| json::items(entries, MAX_ENTRIES))
        .ok_or(BAD_REQUEST)?;
    items.into_iter().map(Entry::measured).collect()
}

/// A chunk's canonical form: per entry, in presented order, the path, one zero byte (a path is
/// label-like, so it never holds a zero), the size in four big-endian bytes, and the digest's
/// hex. Because the entries stand in strictly increasing path order, the presented order is
/// the canonical order.
fn canonical(entries: &[Entry<'_>]) -> Vec<u8> {
    let mut out = Vec::new();
    for entry in entries {
        out.extend_from_slice(entry.path.as_bytes());
        out.push(0);
        out.extend_from_slice(&entry.bytes.to_be_bytes());
        out.extend_from_slice(entry.sha256.as_bytes());
    }
    out
}

/// `CHUNK`: whether the measured chunk is the definition chunk, entry for entry. The checks
/// run in the design's fixed order: the descriptor, then at every position a missing or
/// misplaced entry, an extra entry, and only then, per entry, the length and the digest.
/// `Ok` is the chunk digest: SHA-256 over the definition chunk's canonical form.
///
/// # Errors
///
/// The first check that failed.
pub fn chunk(definition: Option<&Chunk<'_>>, measured: &[Entry<'_>]) -> Result<[u8; 32], Reason> {
    let definition = definition.ok_or("descriptor")?;
    for (at, entry) in definition.entries.iter().enumerate() {
        let got = measured.get(at).ok_or("missing")?;
        if got.path != entry.path {
            return Err("order");
        }
    }
    if measured.len() > definition.entries.len() {
        return Err("extra");
    }
    for (at, entry) in definition.entries.iter().enumerate() {
        let got = measured.get(at).ok_or("missing")?;
        if got.bytes != entry.bytes {
            return Err("length");
        }
        if got.sha256 != entry.sha256 {
            return Err("digest");
        }
    }
    Ok(Sha256::digest(canonical(&definition.entries)).into())
}

/// A chunk-digest list, packed as the raw digests it names, in order. A list that is not an
/// array of at most 4096 digests of exactly 64 lowercase hex characters each is a bad request.
fn chunk_list(value: Option<&RawValue>) -> Result<Vec<u8>, Reason> {
    let items = value
        .and_then(|value| json::items(value, MAX_CHUNKS))
        .ok_or(BAD_REQUEST)?;
    let mut out = Vec::new();
    for item in items {
        let raw = bytes(Some(item))?;
        if raw.len() != 32 {
            return Err(BAD_REQUEST);
        }
        out.extend_from_slice(&raw);
    }
    Ok(out)
}

/// `SEAL`: whether the measured chunk-digest list is the definition list: the count first,
/// then the digests. `Ok` is the image digest: SHA-256 over the concatenated chunk digests.
///
/// # Errors
///
/// The first check that failed.
pub fn seal(definition: &[u8], measured: &[u8]) -> Result<[u8; 32], Reason> {
    // An empty definition list seals nothing: a contentless image never verifies.
    if definition.is_empty() {
        return Err("descriptor");
    }
    if definition.len() != measured.len() {
        return Err("count");
    }
    if definition != measured {
        return Err("chunk_digest");
    }
    Ok(Sha256::digest(definition).into())
}

/// `bytes` in lowercase hex.
fn hex(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        // Writing to a string cannot fail.
        let _ = write!(out, "{byte:02x}");
    }
    out
}

/// Answers one event of the image machine.
pub(super) fn answer(event: &str, fields: &DistroFields<'_>) -> Result<String, Reason> {
    match event {
        "CHUNK" => {
            let definition = Chunk::read(fields.definition)?;
            let measured = measured(fields.measured)?;
            Ok(match chunk(definition.as_ref(), &measured) {
                Ok(digest) => distro_reply("verified", "ok", Some(&hex(&digest))),
                Err(reason) => distro_reply("failed", reason, None),
            })
        }
        "SEAL" => {
            // A list that cannot be read is a bad request, as a measured chunk that cannot be
            // read is: `seal` only ever judges lists that were read.
            let definition = chunk_list(fields.definition)?;
            let measured = chunk_list(fields.measured)?;
            Ok(match seal(&definition, &measured) {
                Ok(digest) => distro_reply("verified", "ok", Some(&hex(&digest))),
                Err(reason) => distro_reply("failed", reason, None),
            })
        }
        _ => Err("unknown event"),
    }
}
