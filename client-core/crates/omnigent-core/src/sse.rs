//! Byte-level server-sent events parser.

use crate::macros::{pub_enums, pub_structs};
use thiserror::Error;

/// Default cap on one line, in bytes, excluding the line terminator. It matches `NativeLab`.
pub const DEFAULT_MAX_LINE_BYTES: usize = 4 * 1024 * 1024;

/// Default cap on one event: the bytes of all its non-comment lines. It matches `NativeLab`.
pub const DEFAULT_MAX_EVENT_BYTES: usize = 4 * 1024 * 1024;

/// The `data` payload the server sends to close the stream on purpose.
pub const DONE_SENTINEL: &str = "[DONE]";

const BOM: [u8; 3] = [0xEF, 0xBB, 0xBF];

/// Size caps that protect the client from an unbounded line or event.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SseLimits {
    /// Maximum bytes in one line, excluding its terminator.
    pub max_line_bytes: usize,
    /// Maximum bytes across the field lines of one event, excluding terminators and comments.
    pub max_event_bytes: usize,
}

impl Default for SseLimits {
    fn default() -> Self {
        Self {
            max_line_bytes: DEFAULT_MAX_LINE_BYTES,
            max_event_bytes: DEFAULT_MAX_EVENT_BYTES,
        }
    }
}

pub_structs! {
    /// One dispatched server-sent event.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct SseEvent {
        pub event: Option<String> => "The `event:` field, or `None` when it was absent or empty.",
        pub data: String => "The `data:` lines joined with `\\n`.",
        pub id: Option<String> => "The last `id:` value seen on this stream, if any. The Omnigent server sends none.",
    }
}

impl SseEvent {
    /// Whether this is the server's intentional-close sentinel, `data: [DONE]`.
    #[must_use]
    pub fn is_done(&self) -> bool {
        self.data.trim() == DONE_SENTINEL
    }
}

pub_enums! {
    /// Why the byte stream cannot be parsed further.
    #[derive(Debug, Clone, PartialEq, Eq, Error)]
    pub enum SseError {
        #[error("server-sent event line {line} exceeds {limit} bytes")] LineTooLong {
            line: u64 => "The 1-based line number.",
            limit: usize => "The configured cap.",
        } => "A line grew past [`SseLimits::max_line_bytes`] before its terminator arrived.",
        #[error("server-sent event ending at line {line} exceeds {limit} bytes")] EventTooLarge {
            line: u64 => "The 1-based line number of the line that crossed the cap.",
            limit: usize => "The configured cap.",
        } => "An event's field lines grew past [`SseLimits::max_event_bytes`] before it dispatched.",
        #[error("server-sent event line {line} is not valid UTF-8 (valid up to byte {valid_up_to})")] InvalidUtf8 {
            line: u64 => "The 1-based line number.",
            valid_up_to: usize => "Bytes of the line that were valid before the bad sequence.",
        } => "A complete line was not valid UTF-8.",
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum BomState {
    Matching(usize),
    Done,
}

/// Incremental parser from SSE body bytes to [`SseEvent`]s. Create one per connection.
#[derive(Debug, Clone)]
pub struct SseParser {
    limits: SseLimits,
    bom: BomState,
    line: Vec<u8>,
    after_cr: bool,
    line_number: u64,
    event_type: Option<String>,
    data: String,
    event_bytes: usize,
    last_event_id: Option<String>,
    failed: Option<SseError>,
}

impl Default for SseParser {
    fn default() -> Self {
        Self::new()
    }
}

impl SseParser {
    /// A parser with the [`SseLimits::default`] caps.
    #[must_use]
    pub fn new() -> Self {
        Self::with_limits(SseLimits::default())
    }

    /// A parser with explicit caps.
    #[must_use]
    pub const fn with_limits(limits: SseLimits) -> Self {
        Self {
            limits,
            bom: BomState::Matching(0),
            line: Vec::new(),
            after_cr: false,
            line_number: 0,
            event_type: None,
            data: String::new(),
            event_bytes: 0,
            last_event_id: None,
            failed: None,
        }
    }

    /// Feeds the next body chunk and appends every event it completes to `out`, in order.
    /// # Errors
    /// Returns an [`SseError`] when a cap is exceeded or a line is not UTF-8.
    pub fn push(&mut self, chunk: &[u8], out: &mut Vec<SseEvent>) -> Result<(), SseError> {
        if let Some(error) = &self.failed {
            return Err(error.clone());
        }
        let result = self.feed(chunk, out);
        if let Err(error) = &result {
            self.failed = Some(error.clone());
        }
        result
    }

    /// Whether bytes of an incomplete line or an undispatched event are buffered.
    #[must_use]
    pub const fn has_partial_event(&self) -> bool {
        !self.line.is_empty()
            || !self.data.is_empty()
            || self.event_type.is_some()
            || matches!(self.bom, BomState::Matching(matched) if matched > 0)
    }

    fn feed(&mut self, chunk: &[u8], out: &mut Vec<SseEvent>) -> Result<(), SseError> {
        let mut bytes = self.skip_bom(chunk)?;
        while let Some((&first, rest)) = bytes.split_first() {
            if self.after_cr {
                self.after_cr = false;
                if first == b'\n' {
                    bytes = rest;
                    continue;
                }
            }
            let Some((content, terminator, rest)) = split_line(bytes) else {
                self.append(bytes)?;
                break;
            };
            self.append(content)?;
            self.after_cr = terminator == b'\r';
            bytes = rest;
            self.end_line(out)?;
        }
        Ok(())
    }

    fn skip_bom<'a>(&mut self, chunk: &'a [u8]) -> Result<&'a [u8], SseError> {
        let mut bytes = chunk;
        while let BomState::Matching(matched) = self.bom {
            let Some((&byte, rest)) = bytes.split_first() else {
                break;
            };
            if BOM.get(matched) == Some(&byte) {
                bytes = rest;
                self.bom = if matched + 1 == BOM.len() {
                    BomState::Done
                } else {
                    BomState::Matching(matched + 1)
                };
            } else {
                self.bom = BomState::Done;
                self.append(BOM.get(..matched).unwrap_or_default())?;
            }
        }
        Ok(bytes)
    }

    fn append(&mut self, content: &[u8]) -> Result<(), SseError> {
        if self.line.len().saturating_add(content.len()) > self.limits.max_line_bytes {
            return Err(SseError::LineTooLong {
                line: self.line_number + 1,
                limit: self.limits.max_line_bytes,
            });
        }
        self.line.extend_from_slice(content);
        Ok(())
    }

    fn end_line(&mut self, out: &mut Vec<SseEvent>) -> Result<(), SseError> {
        self.line_number += 1;
        let bytes = std::mem::take(&mut self.line);
        let line = String::from_utf8(bytes).map_err(|error| SseError::InvalidUtf8 {
            line: self.line_number,
            valid_up_to: error.utf8_error().valid_up_to(),
        })?;
        if line.is_empty() {
            self.dispatch(out);
            return Ok(());
        }
        if line.starts_with(':') {
            return Ok(());
        }
        self.event_bytes = self.event_bytes.saturating_add(line.len());
        if self.event_bytes > self.limits.max_event_bytes {
            return Err(SseError::EventTooLarge {
                line: self.line_number,
                limit: self.limits.max_event_bytes,
            });
        }
        let (field, value) = match line.split_once(':') {
            Some((field, value)) => (field, value.strip_prefix(' ').unwrap_or(value)),
            None => (line.as_str(), ""),
        };
        match field {
            "event" => self.event_type = Some(value.to_owned()),
            "data" => {
                self.data.push_str(value);
                self.data.push('\n');
            }
            // The spec ignores an id containing NUL rather than failing the stream.
            "id" if !value.contains('\0') => self.last_event_id = Some(value.to_owned()),
            _ => {}
        }
        Ok(())
    }

    fn dispatch(&mut self, out: &mut Vec<SseEvent>) {
        let event_type = self.event_type.take();
        self.event_bytes = 0;
        if self.data.is_empty() {
            return;
        }
        let mut data = std::mem::take(&mut self.data);
        data.pop();
        out.push(SseEvent {
            event: event_type.filter(|name| !name.is_empty()),
            data,
            id: self.last_event_id.clone(),
        });
    }
}

fn split_line(bytes: &[u8]) -> Option<(&[u8], u8, &[u8])> {
    let end = bytes.iter().position(|&b| b == b'\n' || b == b'\r')?;
    let (content, terminated) = bytes.split_at_checked(end)?;
    let (&terminator, rest) = terminated.split_first()?;
    Some((content, terminator, rest))
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;

    use super::*;
    use crate::realtime::test_support::recorded_sse_stream;

    fn run<'a>(
        p: &mut SseParser,
        chunks: impl IntoIterator<Item = &'a [u8]>,
    ) -> (Vec<SseEvent>, Option<SseError>) {
        let mut events = Vec::new();
        for chunk in chunks {
            if let Err(err) = p.push(chunk, &mut events) {
                return (events, Some(err));
            }
        }
        (events, None)
    }

    #[test]
    fn framing_bom_limits_poisoning_and_recorded_stream() {
        let raw = "\u{FEFF}event: test\r\ndata: héllo 🌎\r\n\r\ndata: [DONE]\n\n";
        let (bytewise, err) = run(&mut SseParser::default(), raw.as_bytes().chunks(1));
        assert_eq!(
            (err, bytewise.len(), bytewise[0].data.as_str()),
            (None, 2, "héllo 🌎")
        );
        assert!(bytewise[1].is_done());

        let (mut p, mut out) = (SseParser::new(), Vec::new());
        let inv = SseError::InvalidUtf8 {
            line: 3,
            valid_up_to: 6,
        };
        assert_eq!(
            p.push(b"data: ok\n\ndata: \xFF\xFE\n", &mut out),
            Err(inv.clone())
        );
        assert_eq!(p.push(b"data: later\n\n", &mut out), Err(inv));

        let mut ll = SseParser::with_limits(SseLimits {
            max_line_bytes: 8,
            max_event_bytes: 12,
        });
        assert_eq!(
            ll.push(b"data: 123", &mut out),
            Err(SseError::LineTooLong { line: 1, limit: 8 })
        );
        let mut el = SseParser::with_limits(SseLimits {
            max_line_bytes: 100,
            max_event_bytes: 12,
        });
        assert!(matches!(
            el.push(b"data: 12345\ndata: 6\n", &mut out),
            Err(SseError::EventTooLarge { .. })
        ));

        let rec = recorded_sse_stream("recorded-turn-text-tool-completion.jsonl");
        let (events, rerr) = run(&mut SseParser::new(), [rec.bytes.as_slice()]);
        assert_eq!((rerr, events.len()), (None, 19));
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(64))]

        #[test]
        fn chunking_never_changes_events_or_errors(
            bytes in prop::collection::vec(prop::sample::select(vec![b'd', b'a', b't', b'e', b':', b' ', b'\n', b'\r', b'x', 0xEF, 0xBB, 0xBF, 0xFF]), 0..128),
            cuts in prop::collection::vec(any::<usize>(), 0..16),
        ) {
            let lim = SseLimits { max_line_bytes: 24, max_event_bytes: 40 };
            let whole = run(&mut SseParser::with_limits(lim), [bytes.as_slice()]);
            let mut pts: Vec<usize> = cuts.iter().map(|c| c % (bytes.len() + 1)).collect();
            pts.extend([0, bytes.len()]);
            pts.sort_unstable();
            pts.dedup();
            let chunks: Vec<_> = pts.windows(2).map(|p| &bytes[p[0]..p[1]]).collect();
            prop_assert_eq!(run(&mut SseParser::with_limits(lim), chunks), whole);
        }
    }
}
