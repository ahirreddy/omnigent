//! Live conversation reducer: folds history pages and stream events into presentable state.

mod activity;
mod children;
mod events;
mod failed_inputs;
mod live;
mod markers;
mod merge;
mod ops;
mod presentation;
mod reasoning_preview;
mod session_delivery;
mod state;

#[cfg(test)]
#[allow(
    clippy::redundant_pub_crate,
    reason = "test helpers are shared with the reconcile tests"
)]
pub(crate) mod tests;

use crate::macros::{choose, fmt, methods, pub_enums};
use crate::realtime::StreamEvent;
pub use activity::{ProjectionError, drop_handback_results, interrupted_reply, project_item};
pub use live::{BrowserActionRequest, Effects, LiveReducer, Outcome};
use omnigent_protocol::{DecodeError, FromWire, ServerStreamEvent};
pub use ops::{ChangeSet, RowOp, RowOpError, apply_row_ops, diff_rows};
pub use presentation::{
    EventSection, capitalized, display_text, effort_label, fingerprint, model_label, sections,
};
use serde_json::{Map, Value};
pub use state::{
    Activity, ActivityKind, Attachment, AttachmentKind, ChangedFile, ChangedFiles,
    ConversationSnapshot, Decision, DetailSection, EVENT_PREFIX, LIVE_PREFIX, MAX_RECORDS,
    QuickAnswer, ReportedValue, Row, RowRole, SessionEventState, SessionHeader, SessionSettings,
    TurnStatus, WorkspaceFileAccess,
};

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum ReducerError {
        #[error("could not decode stream event: {0}")] Decode(#[from] DecodeError),
        #[error("could not present committed item: {0}")] Projection(#[from] ProjectionError)
    }
}

const TASK_STATUS_ALIAS: &str = ".TaskStatus.";

fn string<'a>(fields: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    fields.get(key).and_then(Value::as_str)
}

methods! {
    #[must_use] pub fn canonical_event_type(event_type: &str) -> String => "The canonical type of a wire event type: `response.TaskStatus.COMPLETED` becomes `response.completed` and the retired `response.started` becomes `response.in_progress` (wire-contract divergence D3)." {
        if event_type.contains(TASK_STATUS_ALIAS) { return fmt! { "response.{}", event_type.rsplit('.').next().unwrap_or_default().to_lowercase() }; }
        choose! { event_type == "response.started" => "response.in_progress".to_owned(); event_type.to_owned() }
    }
    fn complete_item(fields: &mut Map<String, Value>) {
        let event_response = string(fields, "response_id").map(str::to_owned);
        let Some(Value::Object(item)) = fields.get_mut("item") else { return; };
        if string(item, "type") == Some("message") {
            let nested_role = item.get("data").and_then(Value::as_object).is_some_and(|d| d.contains_key("role"));
            if !item.contains_key("role") && !nested_role {
                let target = match item.get_mut("data") { Some(Value::Object(d)) => d, _ => item };
                target.insert("role".to_owned(), Value::String("assistant".to_owned()));
            }
        }
        if let Some(resp) = event_response && !item.contains_key("response_id") { item.insert("response_id".to_owned(), Value::String(resp)); }
    }
    pub fn decode_event(value: Value, session_id: &str) -> Result<Option<ServerStreamEvent>, DecodeError> => "Decodes one stream event payload (the SSE `data:` JSON) for the conversation `session_id`.\n# Errors\nThe payload is not an object, has no `type`, or is a known type with a broken shape (for example a negative `context_tokens` or a fractional chunk `index`)." {
        let Value::Object(mut fields) = value else { return Err(DecodeError::NotAnObject { context: "event".to_owned() }); };
        let Some(raw_type) = string(&fields, "type").filter(|t| !t.is_empty()) else {
            return Err(DecodeError::MissingField { context: "event".to_owned(), field: "type".to_owned() });
        };
        let event_type = canonical_event_type(raw_type);
        if string(&fields, "conversation_id").or_else(|| string(&fields, "session_id")).is_some_and(|s| s != session_id) { return Ok(None); }
        if event_type == "response.output_item.done" { complete_item(&mut fields); }
        fields.insert("type".to_owned(), Value::String(event_type));
        ServerStreamEvent::from_value(Value::Object(fields)).map(Some)
    }
}

impl LiveReducer {
    methods! {
        pub fn apply_value(&mut self, value: Value) -> Result<Outcome, ReducerError> => "Decodes and applies one stream event payload (the SSE `data:` JSON).\n# Errors\nAs [`decode_event`] and [`LiveReducer::apply`]." {
            let Some(event) = decode_event(value, self.snapshot().id())? else { return Ok(Outcome::default()); };
            self.apply(&event)
        }
        pub fn apply_stream_event(&mut self, event: &StreamEvent) -> Result<Outcome, ReducerError> => "Decodes and applies one event from the session stream machine.\n# Errors\nAs [`LiveReducer::apply_value`]." {
            self.apply_value(Value::Object(event.data.clone()))
        }
    }
}
