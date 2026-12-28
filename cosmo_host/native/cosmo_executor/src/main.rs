// Origin: wanda

//! cosmo-executor runs a session's tool calls in one work tree. It speaks executor protocol
//! version 1 on its standard input and output and writes what went wrong to standard error. In a
//! guest machine it is also the process that holds the guest up.

use std::fs::File;
use std::io;
use std::os::fd::AsFd;
use std::process::ExitCode;
use std::thread;

use cosmo_executor::guest::{self, Signals};
use cosmo_executor::{ServeError, Server};

const TOKEN_NAME: &str = "COSMO_EXECUTOR_TOKEN";

#[derive(Default)]
struct Flags {
    root: String,
    hold: bool,
    sole: bool,
    wipe: bool,
    end: bool,
    token_frame: bool,
}

/// The flags, each with one dash or two, or `None` for a command line that cannot be read.
fn parse(mut args: impl Iterator<Item = std::ffi::OsString>) -> Option<(Flags, usize)> {
    let mut flags = Flags::default();
    let mut given = 0;
    while let Some(argument) = args.next() {
        let argument = argument.into_string().ok()?;
        let name = argument.strip_prefix('-')?;
        let name = name.strip_prefix('-').unwrap_or(name);
        given += 1;
        match name {
            "root" => flags.root = args.next()?.into_string().ok()?,
            "hold" => flags.hold = true,
            "sole" => flags.sole = true,
            "wipe" => flags.wipe = true,
            "end" => flags.end = true,
            "token-frame" => flags.token_frame = true,
            _ => flags.root = name.strip_prefix("root=")?.to_string(),
        }
    }
    Some((flags, given))
}

fn usage() -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidInput,
        format!(
            "usage: {TOKEN_NAME}=... cosmo-executor [--sole] [--token-frame] --root DIR\n       \
             cosmo-executor --sole (--end | --wipe --root DIR)\n       cosmo-executor --hold"
        ),
    )
}

fn run() -> Result<(), Box<dyn std::error::Error>> {
    let (flags, given) = parse(std::env::args_os().skip(1)).ok_or_else(usage)?;
    if flags.hold {
        if given != 1 {
            return Err(usage().into());
        }
        return Ok(guest::hold()?);
    }
    if (flags.root.is_empty() && !flags.end)
        || ((flags.wipe || flags.end) && !flags.sole)
        || (flags.wipe && flags.end)
    {
        return Err(usage().into());
    }
    if flags.sole {
        guest::sole()?;
    }
    if flags.end {
        return Ok(guest::end()?);
    }
    if flags.wipe {
        return Ok(guest::wipe(&flags.root)?);
    }

    // Unbuffered, so that reading the token takes nothing that follows it.
    let mut input = File::from(io::stdin().as_fd().try_clone_to_owned()?);
    let output = File::from(io::stdout().as_fd().try_clone_to_owned()?);
    let token = if flags.token_frame {
        guest::read_token(&mut input)?
    } else {
        std::env::var(TOKEN_NAME).unwrap_or_default()
    };

    // SIGPIPE is ignored from the start: a write to a host that is gone fails instead of ending the
    // process before its commands are killed, and the commands get the signal's default back.
    let mut signals = Signals::catch(&[libc::SIGINT, libc::SIGTERM, libc::SIGHUP], false)?;
    let server = Server::new(&flags.root, token)?;
    let stopper = server.stopper();
    thread::Builder::new().spawn(move || loop {
        match signals.wait() {
            Ok(false) => {}
            Ok(true) => return stopper.stop(),
            Err(error) => return eprintln!("cosmo-executor: signals are not seen: {error}"),
        }
    })?;

    match server.serve(input, output) {
        Ok(()) | Err(ServeError::Stopped) => Ok(()),
        Err(error) => Err(error.into()),
    }
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("cosmo-executor: {error}");
            ExitCode::FAILURE
        }
    }
}
