//! Server stream event wire decoding, unknown forward-compatibility, strict error guards,
//! fixture sweeps, and recorded SSE frame snapshots.

use serde_json::json;

use super::*;
use crate::elicitation::{ElicitationAction, ElicitationResolution};
use crate::items::ItemData;
use crate::test_support::{all_fixtures, fixture_lines};

fn decode(value: Value) -> ServerStreamEvent {
    let text = value.to_string();
    ServerStreamEvent::from_value(value).unwrap_or_else(|error| panic!("{text}: {error}"))
}

#[test]
fn known_union_dispatch_and_bounded_unknown_fallback() {
    let mut types = ServerStreamEvent::KNOWN_TYPES.to_vec();
    assert_eq!(types.len(), 60);
    types.sort_unstable();
    types.dedup();
    assert_eq!(types.len(), 60);

    for event_type in ServerStreamEvent::KNOWN_TYPES {
        if let Ok(event) = ServerStreamEvent::from_value(json!({"type": event_type})) {
            assert!(!event.is_unknown() && event.event_type() == *event_type);
        }
    }

    for phantom in ["response.started", "session.skills"] {
        assert!(decode(json!({"type": phantom, "conversation_id": "c"})).is_unknown());
    }

    let unknown = decode(json!({
        "type": "response.future_activity", "id": "future-event",
        "message": "Useful future activity",
        "payload": {"text": "visible ".repeat(20_000), "api_key": "PRIVATE_KEY", "encrypted_content": "PRIVATE_DATA"}
    }));
    let text = unknown.unknown_display_text().unwrap();
    assert!(
        text.contains("Useful future activity")
            && text.chars().count() < 50_000
            && !text.contains("PRIVATE_")
    );
    assert_eq!(
        serde_json::to_value(&unknown).unwrap()["id"],
        "future-event"
    );
    assert_eq!(
        decode(json!({"type": "session.model", "model": "m"})).unknown_display_text(),
        None
    );
}

#[test]
fn typed_events_sparse_fields_elicitations_and_todos() {
    let ServerStreamEvent::SessionCodexApprovalMode(mode) =
        decode(json!({"type": "session.codex_approval_mode", "approval_mode": "approve-for-me"}))
    else {
        panic!()
    };
    assert_eq!(mode.approval_mode, CodexApprovalMode::ApproveForMe);

    let ServerStreamEvent::SessionGoalUpdated(goal) = decode(json!({
        "type": "session.goal.updated", "conversation_id": "s", "source": "codex-native",
        "reported_at": 42, "goal": {"objective": "Review", "status": "paused"}
    })) else {
        panic!()
    };
    assert_eq!(goal.observation.goal.unwrap().status, "paused");
    assert!(ServerStreamEvent::from_value(json!({
        "type": "session.goal.updated", "conversation_id": "s", "source": "codex-native", "reported_at": 42
    })).is_err());

    let ServerStreamEvent::SessionBackgroundTasks(tasks) = decode(json!({
        "type": "session.background_tasks", "conversation_id": "c", "background_task_count": 1,
        "background_tasks": [{"id": "bg1", "command": "sleep 120"}]
    })) else {
        panic!()
    };
    assert_eq!(
        tasks.background_tasks[0].command.as_deref(),
        Some("sleep 120")
    );
    assert!(
        ServerStreamEvent::from_value(
            json!({"type": "session.background_tasks", "background_task_count": -1})
        )
        .is_err()
    );

    let ServerStreamEvent::SessionJournalAppended(appended) = decode(json!({
        "type": "session.journal.appended", "conversation_id": "c",
        "entry": {"id": "e1", "position": 2, "created_at": 1, "kind": "status", "content": {"status": "done"}}
    })) else {
        panic!()
    };
    assert_eq!(appended.entry.to_value()["content"]["status"], "done");

    let ServerStreamEvent::ElicitationResolved(res) = decode(json!({
        "type": "response.elicitation_resolved", "elicitation_id": "e1", "action": "accept"
    })) else {
        panic!()
    };
    assert_eq!(
        res.resolution(),
        ElicitationResolution::Answered(ElicitationAction::Accept)
    );

    let ServerStreamEvent::SessionInputConsumed(consumed) = decode(json!({
        "type": "session.input.consumed",
        "data": {"item_id": "i1", "type": "message", "cleared_pending_id": "p1",
                 "data": {"role": "user", "content": [{"type": "input_text", "text": "hi"}]}}
    })) else {
        panic!()
    };
    assert_eq!(consumed.data.item().unwrap().id, "i1");

    let ServerStreamEvent::SessionModel(absent) = decode(json!({"type": "session.model"})) else {
        panic!()
    };
    let ServerStreamEvent::SessionModel(nulled) =
        decode(json!({"type": "session.model", "model": null}))
    else {
        panic!()
    };
    assert_eq!((absent.model, nulled.model), (Field::Absent, Field::Null));

    let ServerStreamEvent::SessionTodos(todos) = decode(json!({"type": "session.todos", "todos": [
        {"content": "a", "status": "brand_new"},
        {"id": "toolu_1", "content": "b", "status": "pending"},
        {"id": "", "content": "c", "status": "completed"},
    ]})) else {
        panic!()
    };
    let keys: Vec<String> = todos.valid_todos().into_iter().map(|t| t.key).collect();
    assert_eq!(keys, ["toolu_1", "task-3"]);
}

#[test]
fn malformed_events_and_broken_items_fail_decode() {
    for bad in [
        json!("session.status"),
        json!({"type": ""}),
        json!({"type": "session.status"}),
        json!({"type": "response.output_text.delta", "delta": "x", "index": 1.5}),
        json!({"type": "session.reasoning_effort", "reasoning_effort": 42}),
        json!({"type": "session.usage", "context_tokens": "bad"}),
        json!({"type": "response.elicitation_request", "elicitation_id": "", "params": {}}),
        json!({"type": "response.output_item.done", "item": {"id": "m", "type": "message", "content": "no role"}}),
    ] {
        assert!(ServerStreamEvent::from_value(bad.clone()).is_err(), "{bad}");
    }
    assert!(matches!(
        ServerStreamEvent::from_json(b"data: [DONE]"),
        Err(DecodeError::Syntax { .. })
    ));

    let ServerStreamEvent::OutputItemDone(done) = decode(json!({
        "type": "response.output_item.done", "item": {"id": "x", "type": "future_item"}
    })) else {
        panic!()
    };
    assert!(matches!(done.item.data, ItemData::Unknown { .. }));
}

#[test]
fn every_fixture_event_decodes_except_deliberately_invalid_values() {
    let mut rejected = Vec::new();
    let mut unknown = Vec::new();
    let mut decoded = 0;
    for (path, values) in all_fixtures() {
        if path.contains("EventGallery--") || path.starts_with("manifest/") {
            continue;
        }
        let mut stack = values;
        while let Some(value) = stack.pop() {
            match value {
                Value::Object(fields) => {
                    if fields
                        .get("type")
                        .and_then(Value::as_str)
                        .is_some_and(|t| t.contains('.'))
                    {
                        let obj = Value::Object(fields);
                        match ServerStreamEvent::from_value(obj.clone()) {
                            Ok(ev) if ev.is_unknown() => unknown.push(ev.event_type().to_owned()),
                            Ok(ev) => {
                                assert_eq!(
                                    decode(serde_json::to_value(&ev).unwrap()),
                                    ev,
                                    "{path}"
                                );
                                decoded += 1;
                            }
                            Err(err) => rejected.push(format!("{path}: {obj} ({err})")),
                        }
                    } else {
                        stack.extend(fields.into_values());
                    }
                }
                Value::Array(items) => stack.extend(items),
                _ => {}
            }
        }
    }
    unknown.sort();
    unknown.dedup();
    assert_eq!(unknown, ["session.skills"]);
    for needle in [
        r#""context_tokens":"bad""#,
        r#""context_tokens":-1"#,
        r#""reasoning_effort":42"#,
        r#""index":0.5"#,
    ] {
        assert!(
            rejected.iter().any(|r| r.contains(needle)),
            "{needle}: {rejected:#?}"
        );
    }
    assert_eq!(rejected.len(), 4);
    assert!(decoded > 250, "{decoded}");
}

#[test]
fn recorded_stream_frames_snapshot() {
    for name in [
        "recorded-turn-text-tool-completion",
        "recorded-reconnect-last-event-id-turn2",
    ] {
        let events: Vec<ServerStreamEvent> = fixture_lines(&format!("sse/{name}.jsonl"))
            .into_iter()
            .map(|frame| {
                let event = decode(frame["data"].clone());
                assert_eq!(frame["event"].as_str(), Some(event.event_type()));
                assert!(!event.is_unknown());
                event
            })
            .collect();
        insta::assert_json_snapshot!(name, events);
    }
}
