//! The host's port: one JSON request and one reply per `packet: 4` frame.

use std::io::{self, Read, Write};

use anyhow::Result;
use rivetkit::client::{Client, ClientConfig};
use rivetkit::TypedClientExt;
use serde::Deserialize;
use serde_json::{json, Value};

use crate::state::{
    check_key, check_scope, check_value, CosmoState, Delete, Get, List, Put, MAX_LIST, NAME,
};

/// Largest frame either way.
pub const MAX_FRAME: usize = 1_048_576;

#[derive(Debug, Deserialize, PartialEq, Eq)]
#[serde(tag = "op", rename_all = "lowercase", deny_unknown_fields)]
pub enum Request {
    Get {
        scope: String,
        key: String,
    },
    Put {
        scope: String,
        key: String,
        value: String,
    },
    Delete {
        scope: String,
        key: String,
    },
    List {
        scope: String,
        #[serde(default)]
        prefix: String,
        #[serde(default)]
        limit: Option<i64>,
    },
}

impl Request {
    pub fn scope(&self) -> &str {
        match self {
            Self::Get { scope, .. }
            | Self::Put { scope, .. }
            | Self::Delete { scope, .. }
            | Self::List { scope, .. } => scope,
        }
    }

    /// The same limits the actor applies, so a bad request never reaches it.
    pub fn check(&self) -> Result<()> {
        check_scope(self.scope())?;
        match self {
            Self::Get { key, .. } | Self::Delete { key, .. } => check_key(key),
            Self::Put { key, value, .. } => check_key(key).and_then(|()| check_value(value)),
            Self::List { .. } => Ok(()),
        }
    }
}

/// A client of the engine at `endpoint`. The token comes from `RIVET_TOKEN`.
pub fn client(endpoint: &str) -> Client {
    Client::new(ClientConfig::new(endpoint))
}

async fn run(client: &Client, request: Request) -> Result<Value> {
    request.check()?;
    let actor = client.get_or_create_typed_default::<CosmoState>(NAME, [request.scope()])?;
    Ok(match request {
        Request::Get { key, .. } => match actor.send(Get { key }).await? {
            Some(value) => json!({"found": true, "value": value}),
            None => json!({"found": false}),
        },
        Request::Put { key, value, .. } => {
            actor.send(Put { key, value }).await?;
            json!({"stored": true})
        }
        Request::Delete { key, .. } => json!({"deleted": actor.send(Delete { key }).await?}),
        Request::List { prefix, limit, .. } => {
            let limit = limit.unwrap_or(MAX_LIST);
            json!({"keys": actor.send(List { prefix, limit }).await?})
        }
    })
}

/// Carry out one request frame.
pub async fn handle(client: &Client, frame: &[u8]) -> Value {
    let request = match serde_json::from_slice::<Request>(frame) {
        Ok(request) => request,
        Err(error) => return failure(format!("bad request: {error}")),
    };
    match run(client, request).await {
        Ok(mut result) => {
            result["ok"] = Value::Bool(true);
            result
        }
        Err(error) => failure(error),
    }
}

/// The reply for a request that could not be carried out.
pub fn failure(reason: impl ToString) -> Value {
    json!({"ok": false, "error": reason.to_string()})
}

pub fn read_frame(input: &mut impl Read) -> io::Result<Option<Vec<u8>>> {
    let mut header = [0u8; 4];
    match input.read_exact(&mut header) {
        Ok(()) => {}
        Err(error) if error.kind() == io::ErrorKind::UnexpectedEof => return Ok(None),
        Err(error) => return Err(error),
    }
    let length = u32::from_be_bytes(header) as usize;
    if length > MAX_FRAME {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "frame too large",
        ));
    }
    let mut body = vec![0u8; length];
    input.read_exact(&mut body)?;
    Ok(Some(body))
}

pub fn write_frame(output: &mut impl Write, reply: &Value) -> io::Result<()> {
    let mut body = serde_json::to_vec(reply)?;
    if body.len() > MAX_FRAME {
        body = serde_json::to_vec(&failure("reply is larger than the frame limit"))?;
    }
    let length = u32::try_from(body.len())
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "frame too large"))?;
    output.write_all(&length.to_be_bytes())?;
    output.write_all(&body)?;
    output.flush()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frames_round_trip() {
        let mut buffer = Vec::new();
        write_frame(&mut buffer, &json!({"ok": true})).unwrap();
        let mut input = buffer.as_slice();
        assert_eq!(
            read_frame(&mut input).unwrap().unwrap(),
            br#"{"ok":true}"#.to_vec()
        );
        assert_eq!(read_frame(&mut input).unwrap(), None);
    }

    #[test]
    fn an_oversized_header_is_refused() {
        let header = u32::try_from(MAX_FRAME + 1).unwrap().to_be_bytes();
        assert!(read_frame(&mut header.as_slice()).is_err());
    }

    #[test]
    fn requests_are_parsed_and_checked() {
        let request: Request =
            serde_json::from_str(r#"{"op":"put","scope":"bot","key":"k","value":"v"}"#).unwrap();
        assert!(request.check().is_ok());
        assert!(serde_json::from_str::<Request>(r#"{"op":"drop","scope":"bot"}"#).is_err());
        let request: Request =
            serde_json::from_str(r#"{"op":"get","scope":"a/b","key":"k"}"#).unwrap();
        assert!(request.check().is_err());
    }
}
