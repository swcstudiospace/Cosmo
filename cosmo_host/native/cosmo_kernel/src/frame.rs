//! Framing of the port protocols: a 4-byte big-endian length, then that many bytes.

use std::io::{self, ErrorKind, Read, Write};

/// The largest payload of a frame, either way.
pub const MAX_FRAME: usize = 1_048_576;

/// What the next read of the input gave.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Incoming {
    /// The buffer holds one payload.
    Payload,
    /// The input ended between frames.
    Done,
    /// The input ended inside a frame, or could not be read.
    Truncated,
    /// The announced length is over the limit; the rest of the stream cannot be trusted.
    TooLarge,
}

enum Filled {
    Full,
    Empty,
    Short,
}

fn fill(input: &mut impl Read, buffer: &mut [u8]) -> Filled {
    let mut filled = 0;
    while filled < buffer.len() {
        let Some(rest) = buffer.get_mut(filled..) else {
            return Filled::Short;
        };
        match input.read(rest) {
            Ok(0) if filled == 0 => return Filled::Empty,
            Ok(0) => return Filled::Short,
            Ok(count) => filled += count,
            Err(error) if error.kind() == ErrorKind::Interrupted => {}
            Err(_) => return Filled::Short,
        }
    }
    Filled::Full
}

/// Reads one frame's payload of at most [`MAX_FRAME`] bytes into `payload`, reusing its
/// allocation.
pub fn read_frame(input: &mut impl Read, payload: &mut Vec<u8>) -> Incoming {
    read_frame_within(input, payload, MAX_FRAME)
}

/// Reads one frame's payload of at most `limit` bytes into `payload`, reusing its allocation.
pub fn read_frame_within(input: &mut impl Read, payload: &mut Vec<u8>, limit: usize) -> Incoming {
    let mut prefix = [0u8; 4];
    match fill(input, &mut prefix) {
        Filled::Full => {}
        Filled::Empty => return Incoming::Done,
        Filled::Short => return Incoming::Truncated,
    }
    let length = match usize::try_from(u32::from_be_bytes(prefix)) {
        Ok(length) if length <= limit => length,
        _ => return Incoming::TooLarge,
    };
    payload.clear();
    payload.resize(length, 0);
    match fill(input, payload) {
        Filled::Full => Incoming::Payload,
        // An empty payload is filled without reading, so any end here is inside the frame.
        Filled::Empty | Filled::Short => Incoming::Truncated,
    }
}

/// Writes one frame and flushes it.
///
/// # Errors
///
/// Fails when the frame is too long for its prefix or the output cannot be written.
pub fn write_frame(output: &mut impl Write, frame: &[u8]) -> io::Result<()> {
    let length =
        u32::try_from(frame.len()).map_err(|_| io::Error::from(ErrorKind::InvalidInput))?;
    output.write_all(&length.to_be_bytes())?;
    output.write_all(frame)?;
    output.flush()
}
