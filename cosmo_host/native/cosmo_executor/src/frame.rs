// Origin: wanda

//! Frames: a 4-byte big-endian length and then one JSON object.

use std::io::{self, Read, Write};
use std::sync::Mutex;

use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use serde::{Serialize, Serializer};

use crate::cancel::lock;

/// Bounds one frame from the host: a write of the largest content as base64, and room for the rest
/// of its request.
pub(crate) const MAX_REQUEST_FRAME: usize = 8 << 20;

#[derive(Debug)]
pub(crate) enum FrameError {
    TooLarge,
    CutShort,
    Io(io::Error),
}

/// The next frame of at most `most` bytes, or `None` where the stream ends between frames.
pub(crate) fn read_frame(
    input: &mut impl Read,
    most: usize,
) -> Result<Option<Vec<u8>>, FrameError> {
    let mut header = [0u8; 4];
    let mut filled = 0;
    while filled < header.len() {
        match input.read(&mut header[filled..]) {
            Ok(0) if filled == 0 => return Ok(None),
            Ok(0) => return Err(FrameError::CutShort),
            Ok(n) => filled += n,
            Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
            Err(error) => return Err(FrameError::Io(error)),
        }
    }
    let length = u32::from_be_bytes(header) as usize;
    if length > most {
        return Err(FrameError::TooLarge);
    }
    let mut payload = vec![0; length];
    match input.read_exact(&mut payload) {
        Ok(()) => Ok(Some(payload)),
        Err(error) if error.kind() == io::ErrorKind::UnexpectedEof => Err(FrameError::CutShort),
        Err(error) => Err(FrameError::Io(error)),
    }
}

pub(crate) fn base64_data<S: Serializer>(data: &[u8], serializer: S) -> Result<S::Ok, S::Error> {
    serializer.serialize_str(&STANDARD.encode(data))
}

/// Writes whole frames from any thread. The first failure is kept, reported once and returned for
/// every frame after it.
pub(crate) struct FrameWriter {
    state: Mutex<(Box<dyn Write + Send>, bool)>,
    on_error: Box<dyn Fn() + Send + Sync>,
}

impl FrameWriter {
    pub(crate) fn new(
        output: Box<dyn Write + Send>,
        on_error: impl Fn() + Send + Sync + 'static,
    ) -> FrameWriter {
        FrameWriter {
            state: Mutex::new((output, false)),
            on_error: Box::new(on_error),
        }
    }

    pub(crate) fn send(&self, message: &impl Serialize) -> io::Result<()> {
        self.send_after(message, || ())
    }

    /// Calls `first` once the frame is the next to be written and before a byte of it is. It calls
    /// it too when the frame cannot be written.
    pub(crate) fn send_after(
        &self,
        message: &impl Serialize,
        first: impl FnOnce(),
    ) -> io::Result<()> {
        let mut frame = vec![0; 4];
        if let Err(error) = serde_json::to_writer(&mut frame, message) {
            first();
            return Err(error.into());
        }
        let length = (frame.len() - 4) as u32;
        frame[..4].copy_from_slice(&length.to_be_bytes());

        let mut state = lock(&self.state);
        first();
        let (output, failed) = &mut *state;
        if !*failed {
            match output.write_all(&frame).and_then(|()| output.flush()) {
                Ok(()) => return Ok(()),
                Err(_) => {
                    *failed = true;
                    (self.on_error)();
                }
            }
        }
        Err(io::ErrorKind::BrokenPipe.into())
    }
}

/// Who a request is from and what it asks for.
pub(crate) struct Envelope {
    pub(crate) id: String,
    pub(crate) op: String,
    /// False when a field's name is not spelled as the protocol spells names, in lower case.
    pub(crate) exact: bool,
}

/// Reads the envelope without parsing the frame: the values of the other fields are stepped over,
/// and the one parse of the frame, by the request's op, checks them. `None` unless the frame is one
/// object with nothing after it and an id that is a string.
pub(crate) fn envelope(frame: &[u8]) -> Option<Envelope> {
    let mut at = skip_space(frame, 0);
    if frame.get(at) != Some(&b'{') {
        return None;
    }
    at = skip_space(frame, at + 1);
    let mut exact = true;
    let (mut id, mut op): (&[u8], &[u8]) = (b"", b"");
    let mut more = frame.get(at).is_some_and(|byte| *byte != b'}');
    while more {
        if frame.get(at) != Some(&b'"') {
            return None;
        }
        let end = string_end(frame, at)?;
        let name = &frame[at + 1..end - 1];
        at = skip_space(frame, end);
        if frame.get(at) != Some(&b':') {
            return None;
        }
        at = skip_space(frame, at + 1);
        let end = value_end(frame, at)?;
        match name {
            b"id" => id = &frame[at..end],
            b"op" => op = &frame[at..end],
            _ => {}
        }
        exact &= name
            .iter()
            .all(|b| *b == b'_' || b.is_ascii_lowercase() || b.is_ascii_digit());
        at = skip_space(frame, end);
        more = frame.get(at) == Some(&b',');
        if more {
            at = skip_space(frame, at + 1);
        }
    }
    if frame.get(at) != Some(&b'}') || skip_space(frame, at + 1) != frame.len() {
        return None;
    }
    Some(Envelope {
        id: serde_json::from_slice(id).ok()?,
        // An op that is not a string is no op, which the request is told.
        op: serde_json::from_slice(op).unwrap_or_default(),
        exact,
    })
}

fn skip_space(frame: &[u8], mut at: usize) -> usize {
    while matches!(frame.get(at), Some(b' ' | b'\t' | b'\n' | b'\r')) {
        at += 1;
    }
    at
}

/// Where the string that starts at `frame[at]` ends, past its quote.
fn string_end(frame: &[u8], at: usize) -> Option<usize> {
    let mut next = at + 1;
    loop {
        match *frame.get(next)? {
            b'\\' => next += 2,
            b'"' => return Some(next + 1),
            _ => next += 1,
        }
    }
}

/// Where the value that starts at `frame[at]` ends.
fn value_end(frame: &[u8], at: usize) -> Option<usize> {
    let mut depth = 0usize;
    let mut next = at;
    while next < frame.len() {
        match frame[next] {
            b'"' => {
                let end = string_end(frame, next)?;
                if depth == 0 && next == at {
                    return Some(end);
                }
                next = end - 1;
            }
            b'{' | b'[' => depth += 1,
            byte @ (b'}' | b']' | b',' | b' ' | b'\t' | b'\n' | b'\r') => {
                if depth == 0 {
                    return (next != at).then_some(next);
                }
                if byte == b'}' || byte == b']' {
                    depth -= 1;
                    if depth == 0 {
                        return Some(next + 1);
                    }
                }
            }
            _ => {}
        }
        next += 1;
    }
    None
}
