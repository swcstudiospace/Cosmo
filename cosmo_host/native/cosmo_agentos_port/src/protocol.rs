//! One JSON request per frame, one JSON reply per request. A frame is a
//! four-byte big-endian length followed by that many bytes, as Erlang's
//! `packet: 4` port option reads and writes it.

use std::io::{self, Read, Write};
use std::time::Duration;

use agentos_client::fs::{MkdirOptions, RemoveOptions};
use agentos_client::{AgentOs, ExecOptions};
use base64::engine::general_purpose::STANDARD as BASE64;
use base64::Engine as _;
use serde::Deserialize;
use serde_json::{json, Value};

use crate::guest_path;

/// Largest request or reply frame.
pub const MAX_FRAME: usize = 4 * 1024 * 1024;
/// Largest file content moved by one `read` or `write`.
pub const MAX_CONTENT: usize = 1024 * 1024;
const MAX_ENTRIES: usize = 1000;
const MAX_OUTPUT: usize = 256 * 1024;
const DEFAULT_EXEC_MS: u64 = 30_000;
const MAX_EXEC_MS: u64 = 120_000;

#[derive(Debug, Deserialize, PartialEq, Eq)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub enum Request {
    List {
        #[serde(default)]
        path: String,
    },
    Stat {
        path: String,
    },
    Read {
        path: String,
    },
    Write {
        path: String,
        content: String,
        #[serde(default)]
        encoding: Encoding,
    },
    Move {
        from: String,
        to: String,
    },
    Remove {
        path: String,
        #[serde(default)]
        recursive: bool,
    },
    Exec {
        command: String,
        #[serde(default)]
        timeout_ms: Option<u64>,
    },
}

#[derive(Debug, Default, Clone, Copy, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Encoding {
    #[default]
    Utf8,
    Base64,
}

/// Read one frame. `None` means the host closed the port.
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
    let mut body = vec![0; length];
    input.read_exact(&mut body)?;
    Ok(Some(body))
}

/// Write one frame and flush it.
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

/// The reply for a request that could not be carried out.
pub fn failure(reason: impl ToString) -> Value {
    json!({"ok": false, "error": reason.to_string()})
}

/// Carry out one request frame against the VM.
pub async fn handle(vm: &AgentOs, frame: &[u8]) -> Value {
    let request = match serde_json::from_slice::<Request>(frame) {
        Ok(request) => request,
        Err(error) => return failure(format!("bad request: {error}")),
    };
    match run(vm, request).await {
        Ok(mut result) => {
            result["ok"] = Value::Bool(true);
            result
        }
        Err(reason) => failure(reason),
    }
}

/// `{:#}` keeps the whole cause chain of the client's errors.
fn fail(error: impl std::fmt::Display) -> String {
    format!("{error:#}")
}

async fn run(vm: &AgentOs, request: Request) -> Result<Value, String> {
    let bad_path = |error: crate::PathError| error.to_string();
    // The shared folder itself is never a target for a change.
    let target = |path: &str| {
        if path.is_empty() {
            Err("path must name something inside the shared folder".to_string())
        } else {
            guest_path(path).map_err(bad_path)
        }
    };
    match request {
        Request::List { path } => {
            let dir = guest_path(&path).map_err(bad_path)?;
            let mut entries = vm.read_dir_with_types(&dir).await.map_err(fail)?;
            entries.sort_by(|a, b| a.name.cmp(&b.name));
            let truncated = entries.len() > MAX_ENTRIES;
            let entries: Vec<Value> = entries
                .into_iter()
                .filter(|entry| entry.name != "." && entry.name != "..")
                .take(MAX_ENTRIES)
                .map(|entry| {
                    let kind = if entry.is_symbolic_link {
                        "symlink"
                    } else if entry.is_directory {
                        "directory"
                    } else {
                        "file"
                    };
                    json!({"name": entry.name, "type": kind})
                })
                .collect();
            Ok(json!({"entries": entries, "truncated": truncated}))
        }
        Request::Stat { path } => {
            let stat = vm
                .stat(&guest_path(&path).map_err(bad_path)?)
                .await
                .map_err(fail)?;
            Ok(json!({
                "size": stat.size,
                "directory": stat.is_directory,
                "symlink": stat.is_symbolic_link,
                "modified_ms": stat.mtime_ms,
            }))
        }
        Request::Read { path } => {
            let file = target(&path)?;
            let size = vm.stat(&file).await.map_err(fail)?.size;
            let bytes = vm
                .read_file_range(&file, 0, MAX_CONTENT as u64)
                .await
                .map_err(fail)?;
            let truncated = size > bytes.len() as u64;
            let (content, encoding) = encode_content(bytes);
            Ok(json!({
                "content": content,
                "encoding": encoding,
                "size": size,
                "truncated": truncated,
            }))
        }
        Request::Write {
            path,
            content,
            encoding,
        } => {
            let file = target(&path)?;
            let bytes = decode_content(content, encoding)?;
            if let Some((parent, _)) = file.rsplit_once('/') {
                vm.mkdir(parent, MkdirOptions { recursive: true })
                    .await
                    .map_err(fail)?;
            }
            let written = bytes.len();
            vm.write_file(&file, bytes).await.map_err(fail)?;
            Ok(json!({"bytes": written}))
        }
        Request::Move { from, to } => {
            vm.move_path(&target(&from)?, &target(&to)?)
                .await
                .map_err(fail)?;
            Ok(json!({}))
        }
        Request::Remove { path, recursive } => {
            vm.remove(&target(&path)?, RemoveOptions { recursive })
                .await
                .map_err(fail)?;
            Ok(json!({}))
        }
        Request::Exec {
            command,
            timeout_ms,
        } => {
            let timeout =
                Duration::from_millis(timeout_ms.unwrap_or(DEFAULT_EXEC_MS).clamp(1, MAX_EXEC_MS));
            let options = ExecOptions {
                cwd: Some(crate::SHARED_MOUNT.to_string()),
                timeout: Some(timeout.as_millis() as f64),
                max_captured_output_bytes: Some(MAX_OUTPUT),
                ..Default::default()
            };
            let run = vm.exec_process(&command, options).await.map_err(fail)?;
            Ok(json!({
                "exit_code": run.exit_code,
                "stdout": run.stdout,
                "stderr": run.stderr,
            }))
        }
    }
}

fn encode_content(bytes: Vec<u8>) -> (String, &'static str) {
    match String::from_utf8(bytes) {
        Ok(text) => (text, "utf8"),
        Err(error) => (BASE64.encode(error.as_bytes()), "base64"),
    }
}

fn decode_content(content: String, encoding: Encoding) -> Result<Vec<u8>, String> {
    let bytes = match encoding {
        Encoding::Utf8 => content.into_bytes(),
        Encoding::Base64 => BASE64
            .decode(content)
            .map_err(|error| format!("content is not valid base64: {error}"))?,
    };
    if bytes.len() > MAX_CONTENT {
        return Err(format!("content is larger than {MAX_CONTENT} bytes"));
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frames_round_trip_and_the_end_is_clean() {
        let mut wire = Vec::new();
        write_frame(&mut wire, &json!({"ok": true})).unwrap();
        let mut input = wire.as_slice();
        let body = read_frame(&mut input).unwrap().unwrap();
        assert_eq!(serde_json::from_slice::<Value>(&body).unwrap()["ok"], true);
        assert!(read_frame(&mut input).unwrap().is_none());
    }

    #[test]
    fn oversized_and_cut_frames_are_errors() {
        let huge = (MAX_FRAME as u32 + 1).to_be_bytes();
        assert!(read_frame(&mut huge.as_slice()).is_err());
        let cut = [0, 0, 0, 9, b'{'];
        assert!(read_frame(&mut cut.as_slice()).is_err());
    }

    #[test]
    fn unknown_operations_and_fields_are_refused() {
        assert!(serde_json::from_str::<Request>(r#"{"op":"format"}"#).is_err());
        assert!(serde_json::from_str::<Request>(r#"{"op":"read","path":"a","x":1}"#).is_err());
        assert_eq!(
            serde_json::from_str::<Request>(r#"{"op":"list"}"#).unwrap(),
            Request::List {
                path: String::new()
            }
        );
    }

    #[test]
    fn content_is_binary_safe_and_bounded() {
        assert_eq!(encode_content(b"hi".to_vec()), ("hi".to_string(), "utf8"));
        assert_eq!(encode_content(vec![0xff, 0x00]).1, "base64");
        assert_eq!(
            decode_content("/wA=".to_string(), Encoding::Base64).unwrap(),
            vec![0xff, 0x00]
        );
        assert!(decode_content("!".to_string(), Encoding::Base64).is_err());
        assert!(decode_content("a".repeat(MAX_CONTENT + 1), Encoding::Utf8).is_err());
    }
}
