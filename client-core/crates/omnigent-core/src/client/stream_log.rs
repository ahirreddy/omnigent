//! Live execution-log ring buffer of raw JSON stream events per open session.

use std::collections::VecDeque;

use serde_json::Value;

use super::lock;

pub const MAX_EVENTS: usize = 500;
pub const MAX_BYTES: usize = 2 * 1024 * 1024;

client_records! {
    uniffi("StreamLogEvent") pub struct StreamLogEntry {
        index: u64, received_at_ms: u64, compact: String, pretty: String,
    }
}

#[derive(Debug, Default)]
pub(crate) struct StreamLog {
    entries: VecDeque<(u64, u64, String)>,
    next_index: u64,
    bytes: usize,
}

impl_fns! {
    StreamLog {
        fn push(&mut self, event: &Value, received_at_ms: u64) => {
            let compact = event.to_string();
            self.bytes += compact.len();
            self.entries.push_back((self.next_index, received_at_ms, compact));
            self.next_index += 1;
            while self.entries.len() > MAX_EVENTS || (self.bytes > MAX_BYTES && self.entries.len() > 1) {
                if let Some((_, _, dropped)) = self.entries.pop_front() { self.bytes -= dropped.len(); }
            }
        };
        fn entries(&self, after: Option<u64>) -> Vec<StreamLogEntry> => self.entries.iter()
            .filter(|(i, _, _)| after.is_none_or(|a| *i > a))
            .map(|(index, received_at_ms, compact)| StreamLogEntry {
                index: *index, received_at_ms: *received_at_ms,
                pretty: serde_json::from_str::<Value>(compact).and_then(|v| serde_json::to_string_pretty(&v)).unwrap_or_else(|_| compact.clone()),
                compact: compact.clone(),
            }).collect();
    }
}

client_methods! {
    pub fn record_stream_log(&self, session_id: &str, event: &Value, received_at_ms: u64) =>
        lock(&self.state).stream_logs.entry(session_id.to_owned()).or_default().push(event, received_at_ms);
    pub fn clear_stream_log(&self, session_id: &str) => { lock(&self.state).stream_logs.remove(session_id); };
    #[must_use]
    pub fn stream_log(&self, session_id: &str, after: Option<u64>) -> Vec<StreamLogEntry> =>
        lock(&self.state).stream_logs.get(session_id).map(|l| l.entries(after)).unwrap_or_default();
}

#[cfg(test)]
#[path = "stream_log_tests.rs"]
mod tests;
