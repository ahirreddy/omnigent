//! Test helpers for the SSE parser and realtime machines: fixture loaders and a fixed jitter.

use serde_json::Value;

use super::backoff::JitterSource;

#[derive(Debug, Clone, Copy)]
pub(crate) struct FixedJitter(pub(crate) u32);

impl JitterSource for FixedJitter {
    fn next_u32(&mut self) -> u32 {
        self.0
    }
}

pub(crate) fn fixture_text(relative: &str) -> String {
    crate::client::test_support::fixture_text(relative)
}

pub(crate) fn fixture_lines(relative: &str) -> Vec<Value> {
    fixture_text(relative)
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| serde_json::from_str(l).unwrap_or_else(|e| panic!("{relative}: {e}")))
        .collect()
}

#[derive(Debug, Clone)]
pub(crate) struct RecordedFrame {
    pub(crate) event: String,
    #[allow(dead_code, reason = "retained for debugging recorded SSE fixtures")]
    pub(crate) data: Value,
}

#[derive(Debug, Clone)]
pub(crate) struct RecordedStream {
    pub(crate) bytes: Vec<u8>,
    pub(crate) frames: Vec<RecordedFrame>,
}

pub(crate) fn recorded_sse_stream(name: &str) -> RecordedStream {
    let (mut bytes, mut frames) = (Vec::new(), Vec::new());
    for line in fixture_lines(&format!("sse/{name}")) {
        bytes.extend_from_slice(line["raw"].as_str().expect("raw text").as_bytes());
        bytes.extend_from_slice(b"\n\n");
        let event = line["event"].as_str().expect("event name").to_owned();
        frames.push(RecordedFrame {
            event,
            data: line["data"].clone(),
        });
    }
    RecordedStream { bytes, frames }
}

#[derive(Debug, Clone)]
pub(crate) enum WsLine {
    Send(Value),
    Recv(Value),
}

pub(crate) fn ws_transcript(name: &str) -> Vec<WsLine> {
    fixture_lines(&format!("sessions/{name}"))
        .into_iter()
        .map(|line| match line["direction"].as_str() {
            Some("send") => WsLine::Send(line["message"].clone()),
            Some("recv") => WsLine::Recv(line["message"].clone()),
            other => panic!("{name}: unexpected direction {other:?}"),
        })
        .collect()
}
