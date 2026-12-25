//! Structured fields for the session-message row, alongside the human-readable tool trace.

use omnigent_protocol::display;
use omnigent_protocol::items::{FunctionCallData, ToolOutput};
use serde_json::{Map, Value};

use super::DetailSection;
use crate::macros::{lut, methods};

methods! {
    fn object(value: &Value) -> Option<&Map<String, Value>> {
        let map = value.as_object()?;
        (!display::is_hidden_object(map) && !map.get("type").and_then(Value::as_str).is_some_and(display::is_private_content_type)).then_some(map)
    }
    fn text(map: &Map<String, Value>, field: &str) -> Option<String> {
        let rendered = display::safe_display_str(map.get(field)?.as_str()?);
        (!rendered.trim().is_empty()).then_some(rendered)
    }
    fn section(id: &str, values: Map<String, Value>) -> Option<DetailSection> {
        (!values.is_empty()).then(|| DetailSection::new(id, "Session message", Value::Object(values).to_string(), true))
    }
    fn parse(text: &str) -> Option<Value> { (text.len() <= display::MAX_NESTED_JSON_BYTES).then(|| serde_json::from_str(text).ok()).flatten() }
    pub(super) fn message(call: &FunctionCallData) -> Option<DetailSection> {
        let name = call.name.strip_prefix("mcp__omnigent__").or_else(|| call.name.strip_prefix("omnigent__")).unwrap_or(&call.name);
        if !matches!(name, "sys_session_message" | "sys_session_create") { return None; }
        let input = parse(&call.arguments)?;
        let map = object(&input)?;
        let mut fields = Map::new();
        fields.insert("message".into(), text(map, "message")?.into());
        for key in ["placement", "session_id"] { if let Some(v) = text(map, key) { fields.insert(key.into(), v.into()); } }
        section("session-message-input", fields)
    }
    fn wrapped_text(value: &Value) -> Option<String> {
        if let Some(map) = object(value) { return (map.len() == 1).then(|| map.get("result")?.as_str().map(str::to_owned)).flatten(); }
        let mut out = String::new();
        for block in value.as_array()? {
            let block = object(block)?;
            if block.get("type")?.as_str()? == "text" {
                let part = block.get("text")?.as_str()?;
                if out.len() + part.len() > display::MAX_NESTED_JSON_BYTES { return None; }
                if !out.is_empty() { out.push_str("\n\n"); }
                out.push_str(part);
            }
        }
        (!out.is_empty()).then_some(out)
    }
    fn acknowledgement(map: &Map<String, Value>) -> Map<String, Value> {
        let mut fields = Map::new();
        for key in ["queued", "denied"] { if let Some(v) = map.get(key).and_then(Value::as_bool) { fields.insert(key.into(), v.into()); } }
        for key in ["delivery", "reason"] { if let Some(v) = text(map, key) { fields.insert(key.into(), v.into()); } }
        let unnamed = || "The tool reported an error.".to_owned();
        let error = lut! { map.get("error");
            Some(Value::String(_)) => text(map, "error");
            Some(Value::Object(e)) => Some(text(e, "message").unwrap_or_else(unnamed));
            Some(Value::Bool(true)) => Some(text(map, "message").unwrap_or_else(unnamed));
            _ if map.get("isError").and_then(Value::as_bool) == Some(true) => Some(map.get("content").and_then(wrapped_text).map_or_else(unnamed, |v| display::safe_display_str(&v)));
            _ => None;
        };
        if let Some(err) = error { fields.insert("error".into(), err.into()); }
        fields
    }
    pub(super) fn receipt(output: &ToolOutput) -> Option<DetailSection> {
        let parsed;
        let mut value = match output {
            ToolOutput::Structured(v) => v,
            ToolOutput::Text(t) => {
                if !["queued", "denied", "delivery", "conversation_id", "error", "isError"].iter().any(|f| t.contains(f)) { return None; }
                parsed = parse(t)?;
                &parsed
            }
        };
        let inner;
        if let Some(wrapped) = wrapped_text(value) { inner = parse(&wrapped)?; value = &inner; }
        let map = object(value)?;
        let mut fields = acknowledgement(map);
        if let Some(id) = text(map, "conversation_id") {
            fields.insert("conversation_id".into(), id.into());
            if let Some(init) = map.get("initial_message").and_then(object) { fields.insert("initial_message".into(), acknowledgement(init).into()); }
        }
        section("session-message-receipt", fields)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, eqs};
    use serde_json::json;

    #[test]
    fn message_input_and_acknowledgement_keep_only_safe_fields() {
        let args = json!({"session_id":"recipient","message":"line one\nsession_id: different","token":"private"}).to_string();
        let mut call: FunctionCallData = serde_json::from_value(
            json!({"name":"mcp__omnigent__sys_session_message","arguments": args}),
        )
        .unwrap();
        let got: Value = serde_json::from_str(&message(&call).unwrap().text).unwrap();
        call.name = "mcp__other__sys_session_message".into();
        let handle = json!({"conversation_id":"child","initial_message":{"queued":false,"token":"private"},"debug":"internal"});
        let want = json!({"conversation_id":"child","initial_message":{"queued":false}});
        for v in [
            handle.clone(),
            json!([{"type":"text","text":handle.to_string()}]),
            json!({"result":handle.to_string()}),
        ] {
            assert_eq!(
                serde_json::from_str::<Value>(
                    &receipt(&ToolOutput::Text(v.to_string())).unwrap().text
                )
                .unwrap(),
                want
            );
        }
        eqs! {
            got => json!({"session_id":"recipient","message":"line one\nsession_id: different"});
            acknowledgement(json!({"error":{"message":"unavailable"}}).as_object().unwrap()).get("error") => Some(&json!("unavailable"));
        }
        asserts! { message(&call).is_none(); receipt(&ToolOutput::Structured(json!({"queued":"false"}))).is_none(); receipt(&ToolOutput::Structured(json!({"queued":true,"hidden":true}))).is_none(); }
    }
}
