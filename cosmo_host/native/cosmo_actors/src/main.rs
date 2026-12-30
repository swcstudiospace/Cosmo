//! `cosmo_actors serve` hosts the actors; `cosmo_actors port --endpoint <url>`
//! serves the host's requests from stdin until the host closes it.
//!
//! Both read the engine token from `RIVET_TOKEN`. Neither starts or downloads an
//! engine: that is a service of its own (deploy/rivet.sh).

#![forbid(unsafe_code)]

use std::error::Error;
use std::io;
use std::time::Duration;

use cosmo_actors::protocol::{client, failure, handle, read_frame, write_frame};
use cosmo_actors::state;

/// Longer than a cold actor start, shorter than the host's own wait.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(25);

const USAGE: &str = "usage: cosmo_actors serve | port --endpoint <url>";

#[derive(Debug, PartialEq, Eq)]
enum Mode {
    Serve,
    Port { endpoint: String },
}

fn parse(args: impl IntoIterator<Item = String>) -> Result<Mode, String> {
    let args: Vec<String> = args.into_iter().collect();
    match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        ["serve"] => Ok(Mode::Serve),
        ["port", "--endpoint", endpoint] if endpoint.starts_with("http") => Ok(Mode::Port {
            endpoint: endpoint.to_owned(),
        }),
        _ => Err(USAGE.to_owned()),
    }
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn Error>> {
    match parse(std::env::args().skip(1))? {
        Mode::Serve => state::registry().start().await?,
        Mode::Port { endpoint } => {
            let client = client(&endpoint);
            let (stdin, stdout) = (io::stdin(), io::stdout());
            let (mut input, mut output) = (stdin.lock(), stdout.lock());
            while let Some(frame) = read_frame(&mut input)? {
                let reply = tokio::time::timeout(REQUEST_TIMEOUT, handle(&client, &frame))
                    .await
                    .unwrap_or_else(|_| failure("the actor engine did not answer in time"));
                write_frame(&mut output, &reply)?;
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(line: &str) -> Vec<String> {
        line.split_whitespace().map(str::to_string).collect()
    }

    #[test]
    fn the_two_modes_parse() {
        assert_eq!(parse(args("serve")), Ok(Mode::Serve));
        assert_eq!(
            parse(args("port --endpoint http://127.0.0.1:6520")),
            Ok(Mode::Port {
                endpoint: "http://127.0.0.1:6520".to_owned()
            })
        );
        assert!(parse(args("port --endpoint file:///etc/passwd")).is_err());
        assert!(parse(args("")).is_err());
    }
}
