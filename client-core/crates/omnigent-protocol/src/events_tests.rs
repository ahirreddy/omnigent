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
fn unknown_live_events_have_bounded_inspectable_safe_fallback() {
    let event = decode(json!({
        "type": "response.future_activity", "id": "future-event",
        "message": "Useful future activity",
        "payload": {
            "text": "visible fixture text ".repeat(20_000),
            "api_key": "PRIVATE_CREDENTIAL",
            "encrypted_content": "PRIVATE_HIDDEN_DATA"
        }
    }));
    assert!(event.is_unknown());
    assert_eq!(event.event_type(), "response.future_activity");
    let text = event.unknown_display_text().unwrap();
    assert!(text.contains("Useful future activity"), "{text}");
    assert!(text.chars().count() < 50_000);
    assert!(!text.contains("PRIVATE_"), "{text}");
}

#[test]
fn the_union_has_every_server_event_type_once() {
    let mut types = ServerStreamEvent::KNOWN_TYPES.to_vec();
    assert_eq!(types.len(), 60);
    types.sort_unstable();
    types.dedup();
    assert_eq!(types.len(), 60);
}

#[test]
fn native_goal_events_require_an_explicit_objective_or_clear() {
    for source in ["claude-native", "codex-native"] {
        let report = json!({
            "type": "session.goal.updated", "conversation_id": "session", "source": source,
            "reported_at": 42, "goal": {"objective": "Finish the review", "status": "paused"}
        });
        let ServerStreamEvent::SessionGoalUpdated(active) = decode(report.clone()) else {
            panic!("expected a native goal observation");
        };
        assert_eq!(active.observation.source, source);
        assert_eq!(active.observation.goal.unwrap().status, "paused");
        let mut clear = report;
        clear["goal"] = Value::Null;
        let ServerStreamEvent::SessionGoalUpdated(cleared) = decode(clear.clone()) else {
            panic!("expected a native goal clear");
        };
        assert!(cleared.observation.goal.is_none());
        clear.as_object_mut().unwrap().remove("goal");
        assert!(ServerStreamEvent::from_value(clear).is_err());
    }
}

#[test]
fn every_known_type_dispatches_to_its_own_variant() {
    for event_type in ServerStreamEvent::KNOWN_TYPES {
        let Ok(event) = ServerStreamEvent::from_value(json!({"type": event_type})) else {
            continue;
        };
        assert!(!event.is_unknown(), "{event_type}");
        assert_eq!(event.event_type(), *event_type);
    }
}

// Divergence D2: types NativeLab does not handle still decode to typed variants.
#[test]
fn types_missing_from_native_lab_decode_typed() {
    let cases = [
        json!({"type": "session.title", "conversation_id": "c", "title": "Renamed"}),
        json!({"type": "session.permission_mode", "conversation_id": "c", "permission_mode": "plan"}),
        json!({"type": "session.codex_approval_mode", "conversation_id": "c",
               "approval_mode": "full-access"}),
        json!({"type": "session.btw_sidechat", "conversation_id": "c", "question": "Q", "answer": "A"}),
        json!({"type": "ui.open_file", "path": "/workspace/a.txt"}),
        json!({"type": "turn.started", "session_id": "c"}),
        json!({"type": "turn.completed", "session_id": "c"}),
        json!({"type": "turn.failed", "session_id": "c", "error": {"message": "x"}}),
        json!({"type": "turn.cancelled", "session_id": "c"}),
    ];
    for case in cases {
        let event = decode(case.clone());
        assert!(!event.is_unknown(), "{case}");
    }
    let ServerStreamEvent::SessionCodexApprovalMode(mode) =
        decode(json!({"type": "session.codex_approval_mode", "approval_mode": "approve-for-me"}))
    else {
        panic!()
    };
    assert_eq!(mode.approval_mode, CodexApprovalMode::ApproveForMe);
    let ServerStreamEvent::SessionBtwSidechat(sidechat) =
        decode(json!({"type": "session.btw_sidechat", "question": "Q", "answer": "A"}))
    else {
        panic!()
    };
    assert!(!sidechat.truncated);
}

// The events a codex-native session and the journal send between turns
// (`SessionBackgroundTasksEvent`, `SessionJournalAppendedEvent` in `omnigent/server/schemas.py`).
#[test]
fn background_tasks_and_journal_entries_decode_typed() {
    let ServerStreamEvent::SessionBackgroundTasks(tasks) = decode(json!({
        "type": "session.background_tasks", "conversation_id": "conv_abc123",
        "background_task_count": 1,
        "background_tasks": [{"id": "bg1", "type": "shell", "status": "running",
                              "description": "Wait for CI", "command": "sleep 120"}]
    })) else {
        panic!()
    };
    assert_eq!(tasks.conversation_id.as_deref(), Some("conv_abc123"));
    assert_eq!(tasks.background_task_count, 1);
    assert_eq!(
        tasks.background_tasks[0].command.as_deref(),
        Some("sleep 120")
    );
    let ServerStreamEvent::SessionBackgroundTasks(cleared) = decode(json!({
        "type": "session.background_tasks", "conversation_id": "c",
        "background_task_count": 0, "background_tasks": null
    })) else {
        panic!()
    };
    assert_eq!(cleared.background_task_count, 0);
    assert_eq!(cleared.background_tasks, Vec::<BackgroundTaskInfo>::new());
    for broken in [
        json!({"type": "session.background_tasks", "conversation_id": "c"}),
        json!({"type": "session.background_tasks", "background_task_count": -1}),
        json!({"type": "session.background_tasks", "background_task_count": 1.5}),
    ] {
        assert!(
            ServerStreamEvent::from_value(broken.clone()).is_err(),
            "{broken}"
        );
    }
    let ServerStreamEvent::SessionJournalAppended(appended) = decode(json!({
        "type": "session.journal.appended", "conversation_id": "c",
        "entry": {"id": "0f3c2a9d8e7b6a5f4e3d2c1b0a998877", "position": 2, "created_at": 1_795_080_600,
                  "scheduled_task_run_id": null, "step": "propose",
                  "author": {"kind": "agent"}, "kind": "status",
                  "content": {"status": "done", "text": "PR merged"}, "workflow_id": null}
    })) else {
        panic!()
    };
    assert_eq!(appended.entry.position, 2);
    assert_eq!(appended.entry.kind.as_deref(), Some("status"));
    // The whole entry is kept for the Tasks tab.
    let whole = appended.entry.to_value();
    assert_eq!(whole["content"]["text"], "PR merged");
    assert_eq!(whole["step"], "propose");
    assert_eq!(whole["id"], "0f3c2a9d8e7b6a5f4e3d2c1b0a998877");
    assert!(
        ServerStreamEvent::from_value(json!({"type": "session.journal.appended", "entry": {}}))
            .is_err()
    );
}

// Divergence D3: NativeLab-only types are not in the server union.
#[test]
fn phantom_native_lab_types_decode_as_unknown() {
    for event_type in ["response.started", "session.skills"] {
        let event = decode(json!({"type": event_type, "conversation_id": "c"}));
        assert!(event.is_unknown(), "{event_type}");
    }
}

#[test]
fn a_pending_decision_is_typed_or_an_error_never_unknown() {
    let ServerStreamEvent::ElicitationRequest(request) = decode(json!({
        "type": "response.elicitation_request", "elicitation_id": "e1",
        "method": "elicitation/create",
        "params": {"message": "Approve?", "requestedSchema": {"type": "object"}}
    })) else {
        panic!()
    };
    assert_eq!(request.elicitation_id, "e1");
    for broken in [
        json!({"type": "response.elicitation_request", "elicitation_id": "e1"}),
        json!({"type": "response.elicitation_request", "elicitation_id": "", "params": {}}),
        json!({"type": "response.elicitation_request", "params": {}}),
        json!({"type": "response.elicitation_request", "elicitation_id": "e1", "params": []}),
    ] {
        assert!(
            ServerStreamEvent::from_value(broken.clone()).is_err(),
            "{broken}"
        );
    }
    let ServerStreamEvent::ElicitationResolved(resolved) = decode(json!({
        "type": "response.elicitation_resolved", "elicitation_id": "e1", "action": "accept"
    })) else {
        panic!()
    };
    assert_eq!(
        resolved.resolution(),
        ElicitationResolution::Answered(ElicitationAction::Accept)
    );
}

#[test]
fn nested_and_flat_payloads_expose_the_same_ids() {
    let ServerStreamEvent::SessionInterrupted(nested) = decode(json!({
        "type": "session.interrupted", "data": {"requested_at": 5, "response_id": "r1"}
    })) else {
        panic!()
    };
    let ServerStreamEvent::SessionInterrupted(flat) =
        decode(json!({"type": "session.interrupted", "response_id": "r1"}))
    else {
        panic!()
    };
    assert_eq!(nested.response_id(), Some("r1"));
    assert_eq!(flat.response_id(), Some("r1"));
    let ServerStreamEvent::ResponseCompleted(completed) =
        decode(json!({"type": "response.completed", "response_id": "r1"}))
    else {
        panic!()
    };
    assert_eq!(completed.response_id(), Some("r1"));
}

#[test]
fn consumed_input_rebuilds_its_item() {
    let ServerStreamEvent::SessionInputConsumed(consumed) = decode(json!({
        "type": "session.input.consumed",
        "data": {"item_id": "i1", "type": "message", "created_by": "alice@example.test",
                 "cleared_pending_id": "p1",
                 "data": {"role": "user", "content": [{"type": "input_text", "text": "hi"}]}}
    })) else {
        panic!()
    };
    assert_eq!(consumed.data.cleared_pending_id.as_deref(), Some("p1"));
    let item = consumed.data.item().unwrap();
    assert_eq!(item.id, "i1");
    assert_eq!(item.created_by.as_deref(), Some("alice@example.test"));
    let ItemData::Message(message) = &item.data else {
        panic!("{item:?}")
    };
    assert_eq!(message.visible_text(), "hi");
}

#[test]
fn output_item_done_with_a_broken_item_is_an_error() {
    let broken = json!({"type": "response.output_item.done",
                        "item": {"id": "m", "type": "message", "content": "no role"}});
    assert!(ServerStreamEvent::from_value(broken).is_err());
    let unknown_item = decode(json!({"type": "response.output_item.done",
                                     "item": {"id": "x", "type": "future_item"}}));
    let ServerStreamEvent::OutputItemDone(done) = unknown_item else {
        panic!()
    };
    assert!(matches!(done.item.data, ItemData::Unknown { .. }));
}

#[test]
fn sparse_fields_distinguish_null_from_missing() {
    let model = |value: Value| match decode(value) {
        ServerStreamEvent::SessionModel(event) => event.model,
        other => panic!("{other:?}"),
    };
    assert_eq!(model(json!({"type": "session.model"})), Field::Absent);
    assert_eq!(
        model(json!({"type": "session.model", "model": null})),
        Field::Null
    );
    assert_eq!(
        model(json!({"type": "session.model", "model": "unknown-raw-model"})),
        Field::Present("unknown-raw-model".to_owned())
    );
    let ServerStreamEvent::SessionStatus(status) = decode(json!({
        "type": "session.status", "status": "idle", "background_task_count": 0
    })) else {
        panic!()
    };
    assert_eq!(status.background_task_count, Field::Present(0));
}

#[test]
fn malformed_frames_are_errors() {
    for value in [
        json!("session.status"),
        json!({"conversation_id": "c"}),
        json!({"type": ""}),
        json!({"type": 7}),
        json!({"type": "session.status"}),
        json!({"type": "response.output_text.delta"}),
        json!({"type": "response.output_text.delta", "delta": "x", "index": 1.5}),
        json!({"type": "response.output_text.delta", "delta": "x", "index": -1}),
        json!({"type": "session.reasoning_effort", "reasoning_effort": 42}),
        json!({"type": "session.usage", "context_tokens": "bad"}),
    ] {
        assert!(
            ServerStreamEvent::from_value(value.clone()).is_err(),
            "{value}"
        );
    }
    assert!(matches!(
        ServerStreamEvent::from_json(b"data: [DONE]"),
        Err(DecodeError::Syntax { .. })
    ));
}

/// Stream events in every fixture: objects whose `type` contains a dot.
fn fixture_events() -> Vec<(String, Value)> {
    let mut events = Vec::new();
    for (path, values) in all_fixtures() {
        if path.contains("EventGallery--") || path.starts_with("manifest/") {
            continue;
        }
        let mut stack = values;
        while let Some(value) = stack.pop() {
            match value {
                Value::Object(fields) => {
                    let is_event = fields
                        .get("type")
                        .and_then(Value::as_str)
                        .is_some_and(|event_type| event_type.contains('.'));
                    if is_event {
                        events.push((path.clone(), Value::Object(fields)));
                    } else {
                        stack.extend(fields.into_iter().map(|(_, value)| value));
                    }
                }
                Value::Array(values) => stack.extend(values),
                _ => {}
            }
        }
    }
    events
}

#[test]
fn every_fixture_event_decodes_except_deliberately_invalid_values() {
    let mut rejected = Vec::new();
    let mut unknown = Vec::new();
    let mut decoded = 0;
    for (path, value) in fixture_events() {
        match ServerStreamEvent::from_value(value.clone()) {
            Ok(event) if event.is_unknown() => unknown.push(event.event_type().to_owned()),
            Ok(event) => {
                let round_trip = serde_json::to_value(&event).unwrap();
                assert_eq!(decode(round_trip), event, "{path}");
                decoded += 1;
            }
            Err(error) => rejected.push(format!("{path}: {value} ({error})")),
        }
    }
    unknown.sort();
    unknown.dedup();
    assert_eq!(unknown, ["session.skills"]);
    // NativeLab feeds these values to prove the reducer ignores them. They are invalid on the wire
    // (a negative or non-numeric count, a fractional index, a non-string effort), so decoding
    // rejects them with a typed error and the consumer decides what to do.
    let expected_rejections = [
        r#""context_tokens":"bad""#,
        r#""context_tokens":-1"#,
        r#""reasoning_effort":42"#,
        r#""index":0.5"#,
    ];
    assert_eq!(rejected.len(), expected_rejections.len(), "{rejected:#?}");
    for needle in expected_rejections {
        assert!(
            rejected.iter().any(|rejection| rejection.contains(needle)),
            "{needle} not rejected: {rejected:#?}"
        );
    }
    assert!(decoded > 250, "{decoded}");
}

#[test]
fn recorded_stream_frames_snapshot() {
    for name in [
        "recorded-turn-text-tool-completion",
        "recorded-reconnect-last-event-id-turn2",
    ] {
        let frames = fixture_lines(&format!("sse/{name}.jsonl"));
        let events: Vec<ServerStreamEvent> = frames
            .into_iter()
            .map(|frame| {
                let data = frame["data"].clone();
                let event = decode(data);
                assert_eq!(frame["event"].as_str(), Some(event.event_type()));
                assert!(!event.is_unknown());
                event
            })
            .collect();
        insta::assert_json_snapshot!(name, events);
    }
}

#[test]
fn todos_with_an_unknown_status_are_skipped() {
    let event = decode(json!({"type": "session.todos", "todos": [
        {"content": "a", "status": "pending"},
        {"content": "b", "status": "brand_new"},
    ]}));
    let ServerStreamEvent::SessionTodos(todos) = &event else {
        panic!("{event:?}");
    };
    assert_eq!(todos.valid_todos().len(), 1);
}

// The server keys a task's markers by its id, else `task-<n>` by its place (`todo_transitions`).
#[test]
fn todos_are_keyed_as_their_task_markers_name_them() {
    let event = decode(json!({"type": "session.todos", "todos": [
        {"content": "a", "status": "brand_new"},
        {"id": "toolu_1", "content": "b", "status": "pending"},
        {"id": "", "content": "c", "status": "completed"},
    ]}));
    let ServerStreamEvent::SessionTodos(todos) = &event else {
        panic!("{event:?}");
    };
    let keys: Vec<String> = todos
        .valid_todos()
        .into_iter()
        .map(|todo| todo.key)
        .collect();
    assert_eq!(keys, ["toolu_1", "task-3"]);
}

#[test]
fn only_an_unknown_event_has_a_fallback_and_it_serialises_as_sent() {
    let unknown = decode(json!({"type": "brand_new", "x": 1}));
    assert_eq!(serde_json::to_value(&unknown).unwrap()["x"], 1);
    let known = decode(json!({"type": "session.model", "model": "m"}));
    assert_eq!(known.unknown_display_text(), None);
}
