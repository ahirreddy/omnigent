//! Server stream event wire decoding, unknown forward-compatibility, strict error guards,
//! fixture sweeps, and recorded SSE frame snapshots.

use serde_json::json;

use super::*;
use crate::Field;
use crate::elicitation::{ElicitationAction, ElicitationResolution};
use crate::items::ItemData;
use crate::test_support::{all_fixtures, fixture_lines, parse_json};

macro_rules! chk {
    ($e:expr => $p:pat if $g:expr) => {
        assert!(matches!($e, $p if $g));
    };
}

fn decode(value: Value) -> ServerStreamEvent {
    let text = value.to_string();
    ServerStreamEvent::from_value(value).unwrap_or_else(|e| panic!("{text}: {e}"))
}
fn decode_str(raw: &str) -> ServerStreamEvent {
    decode(parse_json(raw))
}

#[test]
fn known_union_dispatch_sparse_fields_and_bounded_unknown_fallback() {
    use ServerStreamEvent as E;
    let mut types = E::KNOWN_TYPES.to_vec();
    types.sort_unstable();
    types.dedup();
    assert!(E::KNOWN_TYPES.len() == 60 && types.len() == 60);
    for ev_ty in E::KNOWN_TYPES {
        if let Ok(ev) = E::from_value(json!({"type": ev_ty})) {
            assert!(!ev.is_unknown() && ev.event_type() == *ev_ty);
        }
    }
    for phantom in ["response.started", "session.skills"] {
        let raw = format!(r#"{{"type":"{phantom}","conversation_id":"c"}}"#);
        assert!(decode_str(&raw).is_unknown());
    }
    let unk = decode(json!({
        "type": "response.future_activity", "id": "future-event", "message": "Useful future activity",
        "payload": {"text": "visible ".repeat(20_000), "api_key": "PRIVATE_KEY", "encrypted_content": "PRIVATE_DATA"}
    }));
    let t = unk.unknown_display_text().unwrap();
    assert!(t.contains("Useful future activity") && t.chars().count() < 50_000);
    assert!(!t.contains("PRIVATE_"));
    assert_eq!(serde_json::to_value(&unk).unwrap()["id"], "future-event");
    let known = decode_str(r#"{"type":"session.model","model":"m"}"#);
    assert_eq!(known.unknown_display_text(), None);
    chk!(decode_str(r#"{"type":"session.model"}"#) => E::SessionModel(a) if a.model == Field::Absent);
    chk!(decode_str(r#"{"type":"session.model","model":null}"#) => E::SessionModel(n) if n.model == Field::Null);
}

#[test]
fn typed_events_elicitations_and_todos() {
    use ServerStreamEvent as E;
    let ev = |ty: &str, body: &str| decode_str(&format!(r#"{{"type":"{ty}",{body}}}"#));
    chk!(ev("session.codex_approval_mode", r#""approval_mode":"approve-for-me""#) => E::SessionCodexApprovalMode(m) if m.approval_mode == CodexApprovalMode::ApproveForMe);
    chk!(ev("session.goal.updated", r#""conversation_id":"s","source":"codex-native","reported_at":42,"goal":{"objective":"Review","status":"paused"}"#) => E::SessionGoalUpdated(g) if g.observation.goal.as_ref().unwrap().status == "paused");
    chk!(ev("session.background_tasks", r#""conversation_id":"c","background_task_count":1,"background_tasks":[{"id":"bg1","command":"sleep 120"}]"#) => E::SessionBackgroundTasks(bg) if bg.background_tasks[0].command.as_deref() == Some("sleep 120"));
    chk!(ev("session.journal.appended", r#""conversation_id":"c","entry":{"id":"e1","position":2,"created_at":1,"kind":"status","content":{"status":"done"}}"#) => E::SessionJournalAppended(jr) if jr.entry.to_value()["content"]["status"] == "done");
    chk!(ev("response.elicitation_resolved", r#""elicitation_id":"e1","action":"accept""#) => E::ElicitationResolved(el) if el.resolution() == ElicitationResolution::Answered(ElicitationAction::Accept));
    chk!(ev("session.input.consumed", r#""data":{"item_id":"i1","type":"message","cleared_pending_id":"p1","data":{"role":"user","content":[{"type":"input_text","text":"hi"}]}}"#) => E::SessionInputConsumed(inp) if inp.data.item().unwrap().id == "i1");
    let E::SessionTodos(todos) = ev(
        "session.todos",
        r#""todos":[{"content":"a","status":"brand_new"},{"id":"toolu_1","content":"b","status":"pending"},{"id":"","content":"c","status":"completed"}]"#,
    ) else {
        panic!()
    };
    let keys: Vec<String> = todos.valid_todos().into_iter().map(|t| t.key).collect();
    assert_eq!(keys, ["toolu_1", "task-3"]);
}

#[test]
fn malformed_events_and_broken_items_fail_decode() {
    use ServerStreamEvent as E;
    for raw in [
        r#""session.status""#,
        r#"{"type":""}"#,
        r#"{"type":"session.status"}"#,
        r#"{"type":"response.output_text.delta","delta":"x","index":1.5}"#,
        r#"{"type":"session.reasoning_effort","reasoning_effort":42}"#,
        r#"{"type":"session.usage","context_tokens":"bad"}"#,
        r#"{"type":"response.elicitation_request","elicitation_id":"","params":{}}"#,
        r#"{"type":"response.output_item.done","item":{"id":"m","type":"message","content":"no role"}}"#,
        r#"{"type":"session.goal.updated","conversation_id":"s","source":"codex-native","reported_at":42}"#,
        r#"{"type":"session.background_tasks","background_task_count":-1}"#,
    ] {
        assert!(E::from_value(parse_json(raw)).is_err(), "{raw}");
    }
    let syn = E::from_json(b"data: [DONE]");
    assert!(matches!(syn, Err(DecodeError::Syntax { .. })));
    let raw = r#"{"type":"response.output_item.done","item":{"id":"x","type":"future_item"}}"#;
    chk!(decode_str(raw) => E::OutputItemDone(d) if matches!(d.item.data, ItemData::Unknown { .. }));
}

#[test]
fn every_fixture_event_decodes_and_recorded_stream_frames_snapshot() {
    let (mut rejected, mut unknown, mut decoded) = (Vec::new(), Vec::new(), 0);
    for (path, mut stack) in all_fixtures() {
        if path.contains("EventGallery--") || path.starts_with("manifest/") {
            continue;
        }
        while let Some(value) = stack.pop() {
            match value {
                Value::Object(fields) => {
                    let is_ev = fields
                        .get("type")
                        .and_then(Value::as_str)
                        .is_some_and(|t| t.contains('.'));
                    if is_ev {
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
    for needle in
        r#""context_tokens":"bad" "context_tokens":-1 "reasoning_effort":42 "index":0.5"#.split(' ')
    {
        assert!(rejected.iter().any(|r| r.contains(needle)), "{needle}");
    }
    assert!(rejected.len() == 4 && decoded > 250, "{decoded}");
    let one = |frame: Value| {
        let ev = decode(frame["data"].clone());
        assert!(frame["event"].as_str() == Some(ev.event_type()) && !ev.is_unknown());
        ev
    };
    for name in [
        "recorded-turn-text-tool-completion",
        "recorded-reconnect-last-event-id-turn2",
    ] {
        let lines = fixture_lines(&format!("sse/{name}.jsonl"));
        let events: Vec<_> = lines.into_iter().map(one).collect();
        insta::assert_json_snapshot!(name, events);
    }
}
