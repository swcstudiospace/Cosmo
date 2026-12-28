//! The turn core as a port process: it reads a frame, asks the protocol what to answer and writes
//! that. Its exit status says why it stopped.

use std::io;
use std::process::ExitCode;

use cosmo_kernel::frame::{read_frame, write_frame, Incoming};
use cosmo_kernel::protocol::{Answer, Reason, Session};

/// The input ended inside a frame, or could not be read.
const EXIT_TRUNCATED: u8 = 2;
const EXIT_TOO_LARGE: u8 = 3;
const EXIT_PROTOCOL: u8 = 4;
const EXIT_OUTPUT: u8 = 5;

fn main() -> ExitCode {
    let mut input = io::stdin().lock();
    let mut output = io::stdout().lock();
    let mut session = Session::new();
    let mut payload = Vec::new();
    loop {
        match read_frame(&mut input, &mut payload) {
            Incoming::Payload => {}
            // The host closed the pipe between frames.
            Incoming::Done => return ExitCode::SUCCESS,
            Incoming::Truncated => return ExitCode::from(EXIT_TRUNCATED),
            Incoming::TooLarge => {
                // The process ends either way, so a failed write changes nothing.
                let _ = write_frame(&mut output, &session.error("", Reason::FrameTooLarge));
                return ExitCode::from(EXIT_TOO_LARGE);
            }
        }
        let sent = match session.handle(&payload) {
            Answer::Echo => write_frame(&mut output, &payload),
            Answer::Reply(frames) => frames
                .iter()
                .try_for_each(|frame| write_frame(&mut output, frame)),
            Answer::Fatal(frame) => {
                let _ = write_frame(&mut output, &frame);
                return ExitCode::from(EXIT_PROTOCOL);
            }
            Answer::TooLarge(frame) => {
                let _ = write_frame(&mut output, &frame);
                return ExitCode::from(EXIT_TOO_LARGE);
            }
        };
        if sent.is_err() {
            return ExitCode::from(EXIT_OUTPUT);
        }
    }
}
