//! The image verifier and rollout gate as a port process: a framed JSON request in, a framed
//! JSON reply out.

use std::io;
use std::process::ExitCode;

use cosmo_kernel::frame::{read_frame_within, write_frame, Incoming};
use cosmo_kernel::kernel_port::FRAME_TOO_LARGE;
use cosmo_kernel::verify::{distro_handle, MAX_FRAME};

/// The input ended inside a frame, or could not be read.
const EXIT_TRUNCATED: u8 = 2;
const EXIT_TOO_LARGE: u8 = 3;
const EXIT_OUTPUT: u8 = 5;

fn main() -> ExitCode {
    let mut input = io::stdin().lock();
    let mut output = io::stdout().lock();
    let mut payload = Vec::new();
    loop {
        match read_frame_within(&mut input, &mut payload, MAX_FRAME) {
            Incoming::Payload => {}
            Incoming::Done => return ExitCode::SUCCESS,
            Incoming::Truncated => return ExitCode::from(EXIT_TRUNCATED),
            Incoming::TooLarge => {
                // The rest of the stream cannot be trusted.
                let _ = write_frame(&mut output, FRAME_TOO_LARGE);
                return ExitCode::from(EXIT_TOO_LARGE);
            }
        }
        if write_frame(&mut output, &distro_handle(&payload)).is_err() {
            return ExitCode::from(EXIT_OUTPUT);
        }
    }
}
