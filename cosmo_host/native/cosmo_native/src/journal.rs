//! Origin: wanda
//!
//! The frame codec of the session journal and the scan that recovers a journal after a crash.
//!
//! A journal is a run of frames `<<size::32, size_crc::32, crc::32, payload>>`, all integers big
//! endian: the payload's length, the CRC-32 (IEEE, as `:erlang.crc32/1`) of those four length bytes
//! and the CRC-32 of the payload. The length has its own checksum so that a damaged one is not
//! taken for a write that a crash cut short, which would drop all that follows.

use rustler::{Atom, Binary, Env, NewBinary, NifTaggedEnum};

/// The largest payload of one frame.
pub const MAX_FRAME: usize = 16 * 1024 * 1024;
const HEADER: usize = 12;

mod atoms {
    rustler::atoms! { too_large }
}

/// Whether the bytes behind the valid length may be cut off.
#[derive(Debug, PartialEq, Eq, NifTaggedEnum)]
pub enum Status {
    /// Nothing, or only the remains of a write that was cut short.
    Ok,
    /// The frame at this offset is damaged and is no torn write.
    Corrupt(u64),
}

/// What a scan found: where each payload lies, how many bytes the whole frames take, and why it
/// stopped there.
#[derive(Debug, PartialEq, Eq)]
pub struct Scan {
    pub frames: Vec<(usize, usize)>,
    pub valid: usize,
    pub status: Status,
}

/// The header of the frame that holds `payload`, unless it is over the cap.
pub fn header(payload: &[u8]) -> Option<[u8; HEADER]> {
    if payload.len() > MAX_FRAME {
        return None;
    }
    let size = (payload.len() as u32).to_be_bytes();
    let mut header = [0; HEADER];
    header[..4].copy_from_slice(&size);
    header[4..8].copy_from_slice(&crc32fast::hash(&size).to_be_bytes());
    header[8..].copy_from_slice(&crc32fast::hash(payload).to_be_bytes());
    Some(header)
}

/// What the start of a journal's remaining bytes holds.
enum Next {
    /// A whole frame with a payload of this length.
    Frame(usize),
    /// The remains of a write that was cut short.
    Torn,
    Corrupt,
}

fn next(bytes: &[u8]) -> Next {
    // Less than a header: the last write was cut.
    let Some((header, rest)) = bytes.split_first_chunk::<HEADER>() else {
        return Next::Torn;
    };
    let word = |at: usize| u32::from_be_bytes(std::array::from_fn(|i| header[at + i]));
    // Only the last frame can be one that a crash left half written, and a crash can leave a file
    // longer than what reached it, filled with zeros.
    let torn_if_zeros = |behind: &[u8]| {
        if behind.iter().all(|&byte| byte == 0) {
            Next::Torn
        } else {
            Next::Corrupt
        }
    };
    if crc32fast::hash(&header[..4]) != word(4) {
        return torn_if_zeros(rest);
    }
    let size = word(0) as usize;
    if size > MAX_FRAME {
        return Next::Corrupt;
    }
    // The length is sound and the payload is not all there: the last write was cut.
    let Some((payload, later)) = rest.split_at_checked(size) else {
        return Next::Torn;
    };
    if crc32fast::hash(payload) == word(8) {
        Next::Frame(size)
    } else {
        torn_if_zeros(later)
    }
}

/// Reads the frames from the start of `bytes`.
pub fn scan(bytes: &[u8]) -> Scan {
    let mut frames = Vec::new();
    let mut at = 0;
    let status = loop {
        if at == bytes.len() {
            break Status::Ok;
        }
        match next(&bytes[at..]) {
            Next::Frame(size) => {
                frames.push((at + HEADER, size));
                at += HEADER + size;
            }
            Next::Torn => break Status::Ok,
            Next::Corrupt => break Status::Corrupt(at as u64),
        }
    };
    Scan {
        frames,
        valid: at,
        status,
    }
}

/// Whether a whole, sound frame starts anywhere behind `at`. A reader asks this of a journal that
/// is being written: the one frame in flight has nothing behind it, damage in the middle does.
pub fn followed(bytes: &[u8], at: usize) -> bool {
    let intact = |tail: &[u8]| {
        let Some((header, rest)) = tail.split_first_chunk::<HEADER>() else {
            return false;
        };
        let word = |at: usize| u32::from_be_bytes(std::array::from_fn(|i| header[at + i]));
        let size = word(0) as usize;
        crc32fast::hash(&header[..4]) == word(4)
            && size <= MAX_FRAME
            && rest
                .get(..size)
                .is_some_and(|payload| crc32fast::hash(payload) == word(8))
    };
    (at.saturating_add(1)..bytes.len()).any(|start| intact(&bytes[start..]))
}

/// The header to write before `payload`.
#[rustler::nif(schedule = "DirtyCpu")]
fn journal_header<'a>(env: Env<'a>, payload: Binary<'a>) -> Result<Binary<'a>, Atom> {
    let bytes = header(payload.as_slice()).ok_or_else(atoms::too_large)?;
    let mut out = NewBinary::new(env, bytes.len());
    out.as_mut_slice().copy_from_slice(&bytes);
    Ok(out.into())
}

/// `{payloads, valid_length, :ok | {:corrupt, offset}}`. The payloads are parts of `bytes`, not
/// copies.
#[rustler::nif(schedule = "DirtyCpu")]
fn journal_scan<'a>(bytes: Binary<'a>) -> (Vec<Binary<'a>>, u64, Status) {
    let found = scan(bytes.as_slice());
    let payloads = found
        .frames
        .iter()
        .filter_map(|&(start, size)| bytes.make_subbinary(start, size).ok())
        .collect();
    (payloads, found.valid as u64, found.status)
}

/// `followed/2`: whether an intact frame starts behind the offset `at`.
#[rustler::nif(schedule = "DirtyCpu")]
fn journal_followed(bytes: Binary<'_>, at: u64) -> bool {
    followed(bytes.as_slice(), at as usize)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(payload: &[u8]) -> Vec<u8> {
        let mut out = header(payload).unwrap().to_vec();
        out.extend_from_slice(payload);
        out
    }

    fn journal() -> (Vec<u8>, usize, usize) {
        let (a, b, c) = (
            frame(b"[{\"seq\":1}]"),
            frame(b"[{\"seq\":2}]"),
            frame(b"[3]"),
        );
        let (second, third) = (a.len(), a.len() + b.len());
        ([a, b, c].concat(), second, third)
    }

    #[test]
    fn whole_frames_are_read_in_order() {
        let (bytes, second, third) = journal();
        let found = scan(&bytes);
        assert_eq!(found.status, Status::Ok);
        assert_eq!(found.valid, bytes.len());
        assert_eq!(
            found.frames,
            [
                (HEADER, second - HEADER),
                (second + HEADER, third - second - HEADER),
                (third + HEADER, 3)
            ]
        );
    }

    #[test]
    fn a_torn_tail_ends_the_valid_length() {
        let (bytes, _, third) = journal();
        // Every cut of the last frame, and zeros after it.
        for cut in third..bytes.len() {
            let found = scan(&bytes[..cut]);
            assert_eq!(
                (found.status, found.valid),
                (Status::Ok, third),
                "cut {cut}"
            );
        }
        for zeros in [1, 5, 11, 12, 4096] {
            let mut padded = bytes.clone();
            padded.resize(bytes.len() + zeros, 0);
            let found = scan(&padded);
            assert_eq!((found.status, found.valid), (Status::Ok, bytes.len()));
        }
        // A last frame of full length whose bytes did not all arrive.
        let mut damaged = bytes.clone();
        *damaged.last_mut().unwrap() ^= 1;
        let found = scan(&damaged);
        assert_eq!((found.status, found.valid), (Status::Ok, third));
    }

    #[test]
    fn damage_before_an_intact_frame_is_corrupt() {
        let (bytes, second, third) = journal();
        // The length (shorter, longer within the file, past the end, over the cap), either
        // checksum and a payload byte.
        for (offset, bit) in [
            (second + 3, 0x01),
            (second + 3, 0x40),
            (second + 1, 0x80),
            (second + 3, (third - second - HEADER) as u8),
            (second, 0x80),
            (second + 4, 1),
            (second + 8, 1),
            (second + HEADER, 1),
        ] {
            let mut damaged = bytes.clone();
            damaged[offset] ^= bit;
            let found = scan(&damaged);
            assert_eq!(
                (found.status, found.valid),
                (Status::Corrupt(second as u64), second),
                "byte {offset} bit {bit:#x}"
            );
        }
    }

    #[test]
    fn only_damage_is_followed_by_an_intact_frame() {
        let (mut bytes, second, third) = journal();
        assert!(followed(&bytes, second));
        assert!(!followed(&bytes, third));
        // A frame in flight whose header has not arrived.
        bytes[third..third + HEADER].fill(0);
        assert!(!followed(&bytes, third));
        assert!(followed(&bytes, 0));
    }

    #[test]
    fn a_frame_over_the_cap_is_refused() {
        assert_eq!(header(&vec![b'a'; MAX_FRAME + 1]), None);
        assert!(header(&vec![b'a'; MAX_FRAME]).is_some());

        // A sound length over the cap is damage, though the payload is not all there.
        let mut bytes = frame(b"[1]");
        let valid = bytes.len();
        let size = (MAX_FRAME as u32 + 1).to_be_bytes();
        bytes.extend_from_slice(&size);
        bytes.extend_from_slice(&crc32fast::hash(&size).to_be_bytes());
        bytes.extend_from_slice(&[0; 4]);
        let found = scan(&bytes);
        assert_eq!(
            (found.status, found.valid),
            (Status::Corrupt(valid as u64), valid)
        );
    }
}
