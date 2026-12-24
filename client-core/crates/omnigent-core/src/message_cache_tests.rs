use omnigent_protocol::{ConversationItem, FromWire, SessionListItem, SessionSnapshot};
use serde_json::{Value, json};

use super::*;
use crate::reconcile::{ConversationSync, HistoryItems, HistoryPaging, history_rows};
use crate::reducer::TurnStatus;
use crate::sessions::saved_summaries;

fn fixture(path: &str) -> Value {
    let full = format!("{}/../../fixtures/{path}", env!("CARGO_MANIFEST_DIR"));
    let text = std::fs::read_to_string(&full).unwrap_or_else(|error| panic!("{full}: {error}"));
    serde_json::from_str(&text).unwrap()
}

fn session(json_text: &str) -> SessionSnapshot {
    SessionSnapshot::from_json(json_text.as_bytes()).unwrap()
}

fn idle_session() -> SessionSnapshot {
    session(
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"title":"Plans"}"#,
    )
}

fn message(id: &str, text: &str) -> ConversationItem {
    ConversationItem::from_json(
        format!(r#"{{"id":"{id}","type":"message","role":"assistant","content":"{text}"}}"#)
            .as_bytes(),
    )
    .unwrap()
}

fn messages(ids: &[&str]) -> Vec<ConversationItem> {
    ids.iter().map(|id| message(id, id)).collect()
}

fn saved(older: &[&str], newest: &[&str], cursor: Option<&str>) -> SavedConversation {
    SavedConversation {
        saved_at_ms: 7,
        session: idle_session(),
        older: messages(older),
        newest: messages(newest),
        older_cursor: cursor.map(str::to_owned),
    }
}

fn row_ids(sync: &ConversationSync) -> Vec<String> {
    sync.published()
        .map(|snapshot| snapshot.rows.iter().map(|row| row.id.clone()).collect())
        .unwrap_or_default()
}

fn tool_call(id: &str, name: &str, arguments: &Value) -> ConversationItem {
    ConversationItem::from_value(json!({
        "id": id, "type": "function_call", "call_id": id, "response_id": "response",
        "name": name, "arguments": arguments.to_string()
    }))
    .unwrap()
}

fn tool_result(id: &str, output: &str) -> ConversationItem {
    ConversationItem::from_value(json!({
        "id": format!("{id}-result"), "type": "function_call_output", "call_id": id,
        "response_id": "response", "output": output
    }))
    .unwrap()
}

fn fixture_items() -> Vec<(String, ConversationItem)> {
    let directory = format!("{}/../../fixtures/items", env!("CARGO_MANIFEST_DIR"));
    let mut items = Vec::new();
    for entry in std::fs::read_dir(&directory).unwrap() {
        let path = entry.unwrap().path();
        let name = path.file_name().unwrap().to_string_lossy().into_owned();
        let Ok(value) = serde_json::from_str::<Value>(&std::fs::read_to_string(&path).unwrap())
        else {
            continue;
        };
        let values = match value {
            Value::Array(values) => values,
            Value::Object(mut fields) => match fields.remove("data") {
                Some(Value::Array(values)) => values,
                _ => continue,
            },
            _ => continue,
        };
        for value in values {
            if let Ok(item) = ConversationItem::from_value(value) {
                items.push((name.clone(), item));
            }
        }
    }
    items
}

#[test]
fn fixture_items_and_session_round_trip() {
    let items = fixture_items();
    assert!(items.len() > 50, "{} items", items.len());
    let snapshot = SessionSnapshot::from_value(
        fixture("sessions/recorded-session-get-no-items.json")["response"].clone(),
    )
    .unwrap();
    let id = snapshot.id.clone();
    let original = SavedConversation {
        saved_at_ms: 1_800_000_000_000,
        session: snapshot,
        older: items.iter().map(|(_, item)| item.clone()).collect(),
        newest: vec![message("msg_last", "Last")],
        older_cursor: Some("cursor_1".to_owned()),
    };
    let decoded = decode_conversation(&encode_conversation(&original).unwrap(), &id).unwrap();
    assert_eq!(decoded, original);
}

#[test]
fn saved_session_list_round_trips_upserts_and_removes() {
    let rows: Vec<SessionListItem> =
        fixture("sessions/recorded-sessions-list.json")["response"]["data"]
            .as_array()
            .unwrap()
            .iter()
            .map(|row| SessionListItem::from_value(row.clone()).unwrap())
            .collect();
    let mut list = SavedSessionList {
        saved_at_ms: 3,
        rows: rows.clone(),
        projects: Some(SavedProjects {
            projects: vec![ProjectSummary {
                id: Some("prj_1".into()),
                name: "Alpha".into(),
                icon: Some("🚀".into()),
                muted: true,
            }],
            sort: ProjectSortMode::Manual,
        }),
        viewer_id: Some("viewer@example.com".into()),
    };
    let decoded = decode_list(&encode_list(&list).unwrap()).unwrap();
    assert_eq!(decoded, list);
    let summaries = saved_summaries(&decoded.rows).unwrap();
    assert_eq!(summaries.len(), rows.len());

    let extra = SessionListItem::from_json(
        br#"{"id":"new_1","status":"idle","created_at":1,"title":"New"}"#,
    )
    .unwrap();
    list.upsert(&[extra]);
    assert_eq!(list.rows.len(), rows.len() + 1);
    assert!(list.remove(&["new_1".to_owned()]));
    assert!(!list.remove(&["new_1".to_owned()]));
}

#[test]
fn damaged_files_report_location_without_leaking_content() {
    let good = encode_conversation(&saved(&[], &["msg_1"], None)).unwrap();
    let truncated = good.get(..good.len() / 2).unwrap();
    for (bytes, expected) in [
        (truncated.to_vec(), "Eof error at line 1"),
        (b"[]".to_vec(), "not a JSON object"),
        (
            br#"{"version":99,"saved_at_ms":1}"#.to_vec(),
            "format version 99",
        ),
        (br#"{"saved_at_ms":1}"#.to_vec(), "no format version"),
    ] {
        let error = decode_conversation(&bytes, "conv_a").unwrap_err();
        assert!(matches!(error, CacheError::Corrupt { .. }), "{error:?}");
        assert!(error.to_string().contains(expected), "{error}");
    }
    assert!(
        decode_conversation(&good, "conv_b")
            .unwrap_err()
            .to_string()
            .contains("another session")
    );
    let mut value: Value = serde_json::from_slice(&good).unwrap();
    value["newest"][0]["created_at"] = json!("words-the-user-wrote");
    let text = decode_conversation(&serde_json::to_vec(&value).unwrap(), "conv_a")
        .unwrap_err()
        .to_string();
    assert!(text.contains("newest[0]") && !text.contains("the-user-wrote"));
}

#[test]
fn cache_scope_hashes_paths_and_round_trips_metadata() {
    let typed = CacheScope::new("127.0.0.1:6767", "local").unwrap();
    let canonical = CacheScope::new("http://127.0.0.1:6767/", "local").unwrap();
    assert_eq!(typed, canonical);
    assert_ne!(
        CacheScope::new("http://127.0.0.1:6767", "ada")
            .unwrap()
            .account_key(),
        typed.account_key()
    );
    let path = typed.conversation_path("conv_secret_id");
    for text in [
        &path,
        &typed.list_path(),
        &last_account_path(typed.server_key()),
        &endpoint_path(typed.server_key()),
    ] {
        assert!(!text.contains("127.0.0.1") && !text.contains("local") && !text.contains("conv_"));
    }
    assert!(CacheScope::new("not a url at all ::", "local").is_none());
    assert_eq!(
        decode_last_account(&encode_last_account(typed.account_key(), 5).unwrap()).unwrap(),
        typed.account_key()
    );
    assert!(decode_last_account(&encode_last_account("../escape", 5).unwrap()).is_err());
    let api = "https://omnigent.example.com/api";
    assert_eq!(
        decode_endpoint(&encode_endpoint(api, 5).unwrap()).unwrap(),
        api
    );
    assert!(decode_endpoint(&encode_endpoint("", 5).unwrap()).is_err());
}

#[test]
fn eviction_lru_cap_byte_limit_and_stream_merge() {
    let files = [
        CachedFile {
            bytes: 40,
            last_used_ms: 300,
            keep: false,
        },
        CachedFile {
            bytes: 40,
            last_used_ms: 100,
            keep: false,
        },
        CachedFile {
            bytes: 40,
            last_used_ms: 200,
            keep: false,
        },
        CachedFile {
            bytes: 40,
            last_used_ms: 50,
            keep: true,
        },
    ];
    assert_eq!(evictions(&files, 160), Vec::<usize>::new());
    assert_eq!(evictions(&files, 80), [1, 2]);
    assert_eq!(evictions(&files, 0), [1, 2, 0]);

    let older: Vec<String> = (0..MAX_SAVED_ITEMS)
        .map(|i| format!("old_{i:05}"))
        .collect();
    let older_refs: Vec<&str> = older.iter().map(String::as_str).collect();
    let capped = SavedConversation::new(
        1,
        idle_session(),
        HistoryItems {
            older: messages(&older_refs),
            newest: messages(&["new_1", "new_2"]),
            cursor: Some("old_00000".to_owned()),
        },
        &[message("new_2", "updated"), message("new_3", "streamed")],
    );
    assert_eq!(capped.items().count(), MAX_SAVED_ITEMS);
    assert_eq!(capped.older_cursor.as_deref(), Some("old_00003"));
    assert_eq!(capped.newest.last().unwrap().id, "new_3");

    let prior = saved(
        &["old_1", "old_2", "old_3"],
        &["msg_1", "msg_2"],
        Some("old_1"),
    );
    let limit = encode_conversation(&prior).unwrap().len() - 20;
    let bytes = encode_conversation_with_limit(&prior, limit).unwrap();
    assert!(bytes.len() <= limit);
    let restored = decode_conversation(&bytes, "conv_a").unwrap();
    let kept: Vec<_> = restored.items().collect();
    let original: Vec<_> = prior.items().collect();
    assert!(!kept.is_empty() && original.ends_with(&kept));
    assert_eq!(restored.older_cursor.as_deref(), Some(kept[0].id.as_str()));
}

#[test]
fn restore_saved_joins_matching_hydration_and_drops_disjoint() {
    let mut initial = saved(&["msg_1", "msg_2"], &["msg_3", "msg_4"], Some("msg_1"));
    initial.session = session(
        r#"{"id":"conv_a","status":"running","created_at":1,"permission_level":4,"title":"Plans"}"#,
    );
    let mut sync = ConversationSync::new("conv_a");
    sync.restore_saved(&initial).unwrap();
    assert_eq!(row_ids(&sync), ["msg_1", "msg_2", "msg_3", "msg_4"]);
    assert_eq!(sync.published().unwrap().header.status, TurnStatus::Idle);
    assert_eq!(
        sync.history_paging(),
        HistoryPaging {
            has_older: true,
            is_loading: false
        }
    );
    // Second restore or wrong session is a no-op.
    assert!(sync.restore_saved(&initial).unwrap().changes.is_empty());

    let request = sync.open_stream();
    let page = [message("msg_4", "edited"), message("msg_5", "msg_5")];
    sync.finish_hydration_page(&request, &idle_session(), &page, Some("msg_4"))
        .unwrap();
    assert_eq!(
        row_ids(&sync),
        ["msg_1", "msg_2", "msg_3", "msg_4", "msg_5"]
    );
    assert_eq!(sync.published().unwrap().rows[3].text, "edited");
    assert_eq!(sync.begin_older_history().unwrap().cursor, "msg_1");

    // Disjoint hydration drops prior saved rows.
    let mut disjoint = ConversationSync::new("conv_a");
    disjoint
        .restore_saved(&saved(&["msg_1"], &["msg_2"], Some("msg_1")))
        .unwrap();
    let req = disjoint.open_stream();
    disjoint
        .finish_hydration_page(
            &req,
            &idle_session(),
            &messages(&["msg_8", "msg_9"]),
            Some("msg_8"),
        )
        .unwrap();
    assert_eq!(row_ids(&disjoint), ["msg_8", "msg_9"]);
}

#[test]
fn older_paging_and_answered_decisions_survive_cache_rehydration() {
    let calls = [tool_call(
        "q",
        "AskUserQuestion",
        &json!({"questions":[{"question":"Which library?"}]}),
    )];
    let results = [tool_result("q", "Replies: \"Which library?\"=\"Use A\".")];
    let mut sync = ConversationSync::new("conv_a");
    let request = sync.open_stream();
    sync.finish_hydration_page(&request, &idle_session(), &results, Some("q-result"))
        .unwrap();
    let older = sync.begin_older_history().unwrap();
    sync.finish_older_history(&older, &calls, None).unwrap();
    assert_eq!(row_ids(&sync), ["q:answer", "q", "q-result"]);
    let snapshot = sync.published().unwrap();
    assert_eq!(
        snapshot.rows[0].activity.as_ref().unwrap().kind,
        crate::reducer::ActivityKind::AnsweredDecision
    );
    let cached = SavedConversation::new(9, idle_session(), sync.history_items(), &[]);
    let restored = decode_conversation(&encode_conversation(&cached).unwrap(), "conv_a").unwrap();
    let mut reopened = ConversationSync::new("conv_a");
    reopened.restore_saved(&restored).unwrap();
    assert_eq!(reopened.published().unwrap().rows, snapshot.rows);

    let plan_rows = history_rows(&[
        tool_call("p", "ExitPlanMode", &json!({"plan":"Ship it"})),
        tool_result("p", "User has approved your plan."),
    ])
    .unwrap();
    assert!(plan_rows.iter().any(|row| {
        row.activity
            .as_ref()
            .is_some_and(|a| a.title == "Plan approved")
    }));
}

#[test]
fn failed_startup_messages_and_late_receipt_round_trip_through_cache() {
    let snapshot = SessionSnapshot::from_value(json!({
        "id":"conv_a","created_at":10,"status":"idle","failed_inputs":[
            {"pending_id":"unconfirmed","content":"same text"},
            {"pending_id":"still_waiting","content":"same text"}
        ]
    }))
    .unwrap();
    let mut sync = ConversationSync::new("conv_a");
    let first = sync.open_stream();
    let newest = [message("committed_id", "same text")];
    sync.finish_hydration_page(&first, &snapshot, &newest, Some("committed_id"))
        .unwrap();
    assert_eq!(
        row_ids(&sync),
        ["committed_id", "unconfirmed", "still_waiting"]
    );

    let in_flight = sync.request_hydration().unwrap();
    sync.handle_event(json!({
        "type":"session.input.consumed","data":{"type":"message","item_id":"confirmed",
        "cleared_pending_id":"unconfirmed","data":{"role":"user","content":"same text"}}
    }))
    .unwrap();
    sync.finish_hydration_page(&in_flight, &snapshot, &newest, Some("committed_id"))
        .unwrap();
    let page = sync.begin_older_history().unwrap();
    sync.finish_older_history(&page, &[message("early", "early")], None)
        .unwrap();
    assert_eq!(
        row_ids(&sync),
        ["early", "committed_id", "confirmed", "still_waiting"]
    );

    let saved = sync.saved_conversation(0, snapshot, &[]);
    let restored = decode_conversation(&encode_conversation(&saved).unwrap(), "conv_a").unwrap();
    let mut reopened = ConversationSync::new("conv_a");
    reopened.restore_saved(&restored).unwrap();
    assert_eq!(row_ids(&reopened), row_ids(&sync));
}
