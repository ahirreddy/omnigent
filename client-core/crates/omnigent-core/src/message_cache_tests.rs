#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;
use crate::reconcile::{ConversationSync, HistoryItems, HistoryPaging, history_rows};
use crate::reducer::{ActivityKind, TurnStatus};
use crate::sessions::saved_summaries;
use crate::testing::{asserts, eqs, for_cases};
use omnigent_protocol::{ConversationItem, FromWire, SessionListItem, SessionSnapshot};
use serde_json::{Value, json};
fn fixture(path: &str) -> Value {
    serde_json::from_str(
        &std::fs::read_to_string(format!(
            "{}/../../fixtures/{path}",
            env!("CARGO_MANIFEST_DIR")
        ))
        .unwrap(),
    )
    .unwrap()
}
fn snap(raw: &str) -> SessionSnapshot {
    SessionSnapshot::from_json(raw.as_bytes()).unwrap()
}
fn idle() -> SessionSnapshot {
    snap(r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"title":"Plans"}"#)
}
fn msg(id: &str, text: &str) -> ConversationItem {
    ConversationItem::from_json(
        format!(r#"{{"id":"{id}","type":"message","role":"assistant","content":"{text}"}}"#)
            .as_bytes(),
    )
    .unwrap()
}
fn msgs(ids: &[&str]) -> Vec<ConversationItem> {
    ids.iter().map(|id| msg(id, id)).collect()
}
fn saved(older: &[&str], newest: &[&str], cursor: Option<&str>) -> SavedConversation {
    SavedConversation {
        saved_at_ms: 7,
        session: idle(),
        older: msgs(older),
        newest: msgs(newest),
        older_cursor: cursor.map(str::to_owned),
    }
}
fn ids_of(sync: &ConversationSync) -> String {
    sync.published().map_or_else(String::new, |s| {
        s.rows
            .iter()
            .map(|r| r.id.as_str())
            .collect::<Vec<_>>()
            .join(" ")
    })
}
fn item(raw: &str) -> ConversationItem {
    ConversationItem::from_json(raw.as_bytes()).unwrap()
}
fn rt_conv(conv: &SavedConversation) -> SavedConversation {
    decode_conversation(&encode_conversation(conv).unwrap(), &conv.session.id).unwrap()
}
fn fixture_items() -> Vec<ConversationItem> {
    let mut items = Vec::new();
    for entry in std::fs::read_dir(format!(
        "{}/../../fixtures/items",
        env!("CARGO_MANIFEST_DIR")
    ))
    .unwrap()
    {
        let Ok(raw) = std::fs::read_to_string(entry.unwrap().path()) else {
            continue;
        };
        let Ok(v) = serde_json::from_str::<Value>(&raw) else {
            continue;
        };
        let arr = match v {
            Value::Array(a) => a,
            Value::Object(mut m) => match m.remove("data") {
                Some(Value::Array(a)) => a,
                _ => continue,
            },
            _ => continue,
        };
        items.extend(
            arr.into_iter()
                .filter_map(|v| ConversationItem::from_value(v).ok()),
        );
    }
    items
}

#[test]
fn fixtures_and_list_round_trip() {
    let items = fixture_items();
    assert!(items.len() > 50, "{} items", items.len());
    let orig = SavedConversation {
        saved_at_ms: 1_800_000_000_000,
        session: SessionSnapshot::from_value(
            fixture("sessions/recorded-session-get-no-items.json")["response"].clone(),
        )
        .unwrap(),
        older: items,
        newest: vec![msg("msg_last", "Last")],
        older_cursor: Some("cursor_1".into()),
    };
    let rows: Vec<_> = fixture("sessions/recorded-sessions-list.json")["response"]["data"]
        .as_array()
        .unwrap()
        .iter()
        .map(|r| SessionListItem::from_value(r.clone()).unwrap())
        .collect();
    let projects = Some(SavedProjects {
        projects: vec![ProjectSummary {
            id: Some("prj_1".into()),
            name: "Alpha".into(),
            icon: Some("🚀".into()),
            muted: true,
        }],
        sort: ProjectSortMode::Manual,
    });
    let mut list = SavedSessionList {
        saved_at_ms: 3,
        rows: rows.clone(),
        projects,
        viewer_id: Some("viewer@example.com".into()),
    };
    let dec = decode_list(&encode_list(&list).unwrap()).unwrap();
    eqs! { rt_conv(&orig) => orig; dec => list; saved_summaries(&dec.rows).unwrap().len() => rows.len(); }
    list.upsert(&[SessionListItem::from_json(
        br#"{"id":"new_1","status":"idle","created_at":1,"title":"New"}"#,
    )
    .unwrap()]);
    asserts! { list.remove(&["new_1".into()]); !list.remove(&["new_1".into()]); }
}

#[test]
fn corruption_scope_and_eviction() {
    let good = encode_conversation(&saved(&[], &["msg_1"], None)).unwrap();
    for_cases! { (bytes, want) in {
        (&good[..good.len() / 2], "Eof error at line 1");
        (&br#"{"version":99,"saved_at_ms":1}"#[..], "format version 99");
    } {
        let err = decode_conversation(bytes, "conv_a").unwrap_err();
        assert!(matches!(err, CacheError::Corrupt { .. }) && err.to_string().contains(want));
    }}
    let mut val: Value = serde_json::from_slice(&good).unwrap();
    val["newest"][0]["created_at"] = json!("words-the-user-wrote");
    let err = decode_conversation(&serde_json::to_vec(&val).unwrap(), "conv_a")
        .unwrap_err()
        .to_string();
    let scope = CacheScope::new("127.0.0.1:6767", "local").unwrap();
    let path = scope.conversation_path("conv_secret_id");
    let api = "https://omnigent.example.com/api";
    let f = |t, keep| CachedFile {
        bytes: 40,
        last_used_ms: t,
        keep,
    };
    let files = [f(300, false), f(100, false), f(200, false), f(50, true)];
    let older: Vec<String> = (0..MAX_SAVED_ITEMS)
        .map(|i| format!("old_{i:05}"))
        .collect();
    let refs: Vec<&str> = older.iter().map(String::as_str).collect();
    let cap = SavedConversation::new(
        1,
        idle(),
        HistoryItems {
            older: msgs(&refs),
            newest: msgs(&["new_1", "new_2"]),
            cursor: Some("old_00000".into()),
        },
        &[msg("new_2", "u"), msg("new_3", "s")],
    );
    let prior = saved(
        &["old_1", "old_2", "old_3"],
        &["msg_1", "msg_2"],
        Some("old_1"),
    );
    let lim = encode_conversation(&prior).unwrap().len() - 20;
    let bytes = encode_conversation_with_limit(&prior, lim).unwrap();
    let restored = decode_conversation(&bytes, "conv_a").unwrap();
    let (kept, orig): (Vec<_>, Vec<_>) = (restored.items().collect(), prior.items().collect());
    asserts! {
        decode_conversation(&good, "conv_b").unwrap_err().to_string().contains("another session");
        err.contains("newest[0]"); !err.contains("the-user-wrote"); !path.contains("127.0.0.1"); !path.contains("conv_");
        decode_last_account(&encode_last_account("../escape", 5).unwrap()).is_err(); bytes.len() <= lim; orig.ends_with(&kept);
    }
    eqs! {
        scope => CacheScope::new("http://127.0.0.1:6767/", "local").unwrap();
        (decode_last_account(&encode_last_account(scope.account_key(), 5).unwrap()).unwrap().as_str(), decode_endpoint(&encode_endpoint(api, 5).unwrap()).unwrap().as_str()) => (scope.account_key(), api);
        (evictions(&files, 80), evictions(&files, 0)) => (vec![1, 2], vec![1, 2, 0]);
        (cap.items().count(), cap.older_cursor.as_deref(), restored.older_cursor.as_deref()) => (MAX_SAVED_ITEMS, Some("old_00003"), Some(kept[0].id.as_str()));
    }
}

#[test]
fn restore_hydration_decisions_and_failed_inputs() {
    let mut init = saved(&["msg_1", "msg_2"], &["msg_3", "msg_4"], Some("msg_1"));
    init.session =
        snap(r#"{"id":"conv_a","status":"running","created_at":1,"permission_level":4}"#);
    let mut sync = ConversationSync::new("conv_a");
    sync.restore_saved(&init).unwrap();
    let (ids1, st1, pg1) = (
        ids_of(&sync),
        sync.published().unwrap().header.status,
        sync.history_paging(),
    );
    let req = sync.open_stream();
    sync.finish_hydration_page(
        &req,
        &idle(),
        &[msg("msg_4", "edited"), msg("msg_5", "msg_5")],
        Some("msg_4"),
    )
    .unwrap();
    let q_call = item(
        r#"{"id":"q","type":"function_call","call_id":"q","response_id":"r","name":"AskUserQuestion","arguments":"{\"questions\":[{\"question\":\"Which?\"}]}"}"#,
    );
    let q_res = item(
        r#"{"id":"q-result","type":"function_call_output","call_id":"q","response_id":"r","output":"Replies: \"Which?\"=\"Use A\"."}"#,
    );
    let mut ds = ConversationSync::new("conv_a");
    let r = ds.open_stream();
    ds.finish_hydration_page(&r, &idle(), &[q_res], Some("q-result"))
        .unwrap();
    let older = ds.begin_older_history().unwrap();
    ds.finish_older_history(&older, &[q_call], None).unwrap();
    let rows = ds.published().unwrap().rows.clone();
    let mut reopened = ConversationSync::new("conv_a");
    reopened
        .restore_saved(&rt_conv(&SavedConversation::new(
            9,
            idle(),
            ds.history_items(),
            &[],
        )))
        .unwrap();
    let plan = history_rows(&[
        item(r#"{"id":"p","type":"function_call","call_id":"p","response_id":"r","name":"ExitPlanMode","arguments":"{\"plan\":\"Ship\"}"}"#),
        item(r#"{"id":"p-result","type":"function_call_output","call_id":"p","response_id":"r","output":"User has approved your plan."}"#),
    ]).unwrap();
    let failed = snap(
        r#"{"id":"conv_a","created_at":10,"status":"idle","failed_inputs":[{"pending_id":"unconfirmed","content":"same"},{"pending_id":"still","content":"same"}]}"#,
    );
    let mut fs = ConversationSync::new("conv_a");
    let first = fs.open_stream();
    let newest = [msg("committed", "same")];
    fs.finish_hydration_page(&first, &failed, &newest, Some("committed"))
        .unwrap();
    let inflight = fs.request_hydration().unwrap();
    fs.handle_event(serde_json::from_str(r#"{"type":"session.input.consumed","data":{"type":"message","item_id":"confirmed","cleared_pending_id":"unconfirmed","data":{"role":"user","content":"same"}}}"#).unwrap()).unwrap();
    fs.finish_hydration_page(&inflight, &failed, &newest, Some("committed"))
        .unwrap();
    assert!(plan.iter().any(|r| {
        r.activity
            .as_ref()
            .is_some_and(|a| a.title == "Plan approved")
    }));
    eqs! {
        (ids1.as_str(), st1, pg1) => ("msg_1 msg_2 msg_3 msg_4", TurnStatus::Idle, HistoryPaging { has_older: true, is_loading: false });
        (ids_of(&sync).as_str(), sync.begin_older_history().unwrap().cursor.as_str()) => ("msg_1 msg_2 msg_3 msg_4 msg_5", "msg_1");
        (ids_of(&ds).as_str(), rows[0].activity.as_ref().unwrap().kind, reopened.published().unwrap().rows.as_slice(), ids_of(&fs).as_str()) => ("q:answer q q-result", ActivityKind::AnsweredDecision, rows.as_slice(), "committed confirmed still");
    }
}
