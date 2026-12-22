//! R3 stream framing — server-sent event decoding (port matrix PA-6).
//!
//! Direct port of prime-agent `pa-ai`'s `utils_inner/sse.rs`: an
//! incremental decoder over text chunks handling `\n`, `\r\n` and
//! `\r` line breaks, comment lines, `event:`/`data:` fields,
//! multi-line data, and blank-line/EOF flush — including the subtle
//! rule that a chunk-final `\r` is held until the next chunk decides
//! whether it was half of a CRLF (a false blank line there dispatches
//! an event early and splits one response into two).

/// One decoded server-sent event (pa-ai `ServerSentEvent`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerSentEvent {
    pub event: Option<String>,
    pub data: String,
    pub raw: Vec<String>,
}

#[derive(Debug, Default)]
struct DecoderState {
    event: Option<String>,
    data: Vec<String>,
    raw: Vec<String>,
}

impl DecoderState {
    fn flush(&mut self) -> Option<ServerSentEvent> {
        if self.event.is_none() && self.data.is_empty() {
            return None;
        }
        Some(ServerSentEvent {
            event: self.event.take(),
            data: std::mem::take(&mut self.data).join("\n"),
            raw: std::mem::take(&mut self.raw),
        })
    }

    fn decode_line(&mut self, line: &str) -> Option<ServerSentEvent> {
        if line.is_empty() {
            return self.flush();
        }
        self.raw.push(line.to_string());
        if line.starts_with(':') {
            return None;
        }
        let (field_name, value) = match line.find(':') {
            Some(index) => {
                let name = &line[..index];
                let mut value = &line[index + 1..];
                if let Some(stripped) = value.strip_prefix(' ') {
                    value = stripped;
                }
                (name, value)
            }
            None => (line, ""),
        };
        if field_name == "event" {
            self.event = Some(value.to_string());
        } else if field_name == "data" {
            self.data.push(value.to_string());
        }
        None
    }
}

/// Incremental SSE decoder over text chunks (pa-ai `SseDecoder`).
#[derive(Debug, Default)]
pub struct SseDecoder {
    state: DecoderState,
    buffer: String,
}

impl SseDecoder {
    pub fn new() -> SseDecoder {
        SseDecoder::default()
    }

    /// Feed a chunk of decoded text; returns complete events in order.
    pub fn push_text(&mut self, text: &str) -> Vec<ServerSentEvent> {
        // The retained tail is one partial line, already scanned:
        // resume at the new chunk, one byte early when the tail ends
        // in a held `\r` that this chunk's first byte may complete.
        let mut index = self.buffer.len();
        if self.buffer.ends_with('\r') {
            index -= 1;
        }
        self.buffer.push_str(text);
        let mut events = Vec::new();
        let mut line_start = 0;
        let bytes = self.buffer.as_bytes();
        while index < bytes.len() {
            let break_len = match bytes[index] {
                b'\r' if bytes.get(index + 1) == Some(&b'\n') => 2,
                // A chunk-final `\r` may be the first half of a CRLF
                // the next chunk completes; ending the line here would
                // make that `\n` a false blank line.
                b'\r' if bytes.get(index + 1).is_none() => break,
                b'\r' | b'\n' => 1,
                _ => {
                    index += 1;
                    continue;
                }
            };
            if let Some(event) = self.state.decode_line(&self.buffer[line_start..index]) {
                events.push(event);
            }
            index += break_len;
            line_start = index;
        }
        self.buffer.drain(..line_start);
        events
    }

    /// Signal end of stream; flushes the final line and trailing event.
    pub fn finish(&mut self) -> Vec<ServerSentEvent> {
        let mut events = Vec::new();
        if !self.buffer.is_empty() {
            let mut line = std::mem::take(&mut self.buffer);
            if line.ends_with('\r') {
                line.pop();
            }
            if let Some(event) = self.state.decode_line(&line) {
                events.push(event);
            }
        }
        if let Some(event) = self.state.flush() {
            events.push(event);
        }
        events
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_crlf_split_across_chunks_is_one_line_ending_not_two() {
        let mut decoder = SseDecoder::new();
        assert!(decoder.push_text("data: a\r").is_empty());
        let events = decoder.push_text("\ndata: b\r\n\r\n");
        let extra = decoder.finish();
        let data: Vec<&str> = events
            .iter()
            .chain(extra.iter())
            .map(|event| event.data.as_str())
            .collect();
        assert_eq!(data, ["a\nb"]);
    }

    #[test]
    fn preserves_fragmented_line_breaks_and_raw_lines() {
        let mut decoder = SseDecoder::new();
        assert!(decoder.push_text("data: first\r").is_empty());
        assert!(decoder.push_text("\n").is_empty());
        assert_eq!(
            decoder.push_text("\n"),
            vec![ServerSentEvent {
                event: None,
                data: "first".into(),
                raw: vec!["data: first".into()],
            }]
        );
        assert_eq!(
            decoder.push_text("event: update\rdata: next\n\n"),
            vec![ServerSentEvent {
                event: Some("update".into()),
                data: "next".into(),
                raw: vec!["event: update".into(), "data: next".into()],
            }]
        );
        assert!(decoder.push_text("data: final").is_empty());
        assert_eq!(
            decoder.finish(),
            vec![ServerSentEvent {
                event: None,
                data: "final".into(),
                raw: vec!["data: final".into()],
            }]
        );

        let mut decoder = SseDecoder::new();
        let events =
            decoder.push_text("data: line1\r\ndata: line2\r\n\r\n: keep-alive\ndata: x\nid: 3\n\n");
        let data: Vec<&str> = events.iter().map(|event| event.data.as_str()).collect();
        assert_eq!(data, ["line1\nline2", "x"]);
    }

    #[test]
    fn flushes_trailing_event_at_eof() {
        let mut decoder = SseDecoder::new();
        decoder.push_text("data: partial");
        let events = decoder.finish();
        assert_eq!(events.len(), 1);
        assert_eq!(events[0].data, "partial");

        let mut decoder = SseDecoder::new();
        decoder.push_text("data: a\r");
        assert_eq!(decoder.finish()[0].data, "a");
    }
}
