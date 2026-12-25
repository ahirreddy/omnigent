use omnigent_protocol::{ConversationItem, FromWire, SessionListItem, SessionSnapshot};
use serde_json::{Value, json};

use super::*;
use crate::reconcile::{ConversationSync, HistoryItems, HistoryPaging, history_rows};
use crate::reducer::{ActivityKind, TurnStatus};
use crate::sessions::saved_summaries;

fn fixture(path: &str) -> Value {
    let full = format!("{}/../../fixtures/{path}", env!("CARGO_MANIFEST_DIR"));
    serde_json::from_str(&std::fs::read_to_string(&full).unwrap()).unwrap()
}
fn snap(raw: &str) -> SessionSnapshot {
    SessionSnapshot::from_json(raw.as_bytes()).unwrap()
}
fn idle() -> SessionSnapshot {
    snap(r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"title":"Plans"}"#)
}
fn msg(id: &str, text: &str) -> ConversationItem {
    let s = format!(r#"{{"id":"{id}","type":"message","role":"assistant","content":"{text}"}}"#);
    ConversationItem::from_json(s.as_bytes()).unwrap()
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
    let Some(s) = sync.published() else {
        return String::new();
    };
    s.rows
        .iter()
        .map(|r| r.id.as_str())
        .collect::<Vec<_>>()
        .join(" ")
}
fn item(raw: &str) -> ConversationItem {
    ConversationItem::from_json(raw.as_bytes()).unwrap()
}
fn rt_conv(conv: &SavedConversation) -> SavedConversation {
    decode_conversation(&encode_conversation(conv).unwrap(), &conv.session.id).unwrap()
}
fn fixture_items() -> Vec<ConversationItem> {
    let dir = format!("{}/../../fixtures/items", env!("CARGO_MANIFEST_DIR"));
    let mut items = Vec::new();
    for entry in std::fs::read_dir(&dir).unwrap() {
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
    let s = fixture("sessions/recorded-session-get-no-items.json")["response"].clone();
    let orig = SavedConversation {
        saved_at_ms: 1_800_000_000_000,
        session: SessionSnapshot::from_value(s).unwrap(),
        older: items,
        newest: vec![msg("msg_last", "Last")],
        older_cursor: Some("cursor_1".into()),
    };
    assert_eq!(rt_conv(&orig), orig);
    let data = fixture("sessions/recorded-sessions-list.json")["response"]["data"].clone();
    let rows: Vec<_> = data
        .as_array()
        .unwrap()
        .iter()
        .map(|r| SessionListItem::from_value(r.clone()).unwrap())
        .collect();
    let p = ProjectSummary {
        id: Some("prj_1".into()),
        name: "Alpha".into(),
        icon: Some("🚀".into()),
        muted: true,
    };
    let projects = Some(SavedProjects {
        projects: vec![p],
        sort: ProjectSortMode::Manual,
    });
    let mut list = SavedSessionList {
        saved_at_ms: 3,
        rows: rows.clone(),
        projects,
        viewer_id: Some("viewer@example.com".into()),
    };
    let dec = decode_list(&encode_list(&list).unwrap()).unwrap();
    assert_eq!(dec, list);
    assert_eq!(saved_summaries(&dec.rows).unwrap().len(), rows.len());
    let raw = br#"{"id":"new_1","status":"idle","created_at":1,"title":"New"}"#;
    list.upsert(&[SessionListItem::from_json(raw).unwrap()]);
    assert!(list.remove(&["new_1".into()]) && !list.remove(&["new_1".into()]));
}

#[test]
fn corruption_scope_and_eviction() {
    let good = encode_conversation(&saved(&[], &["msg_1"], None)).unwrap();
    for (bytes, want) in [
        (&good[..good.len() / 2], "Eof error at line 1"),
        (
            &br#"{"version":99,"saved_at_ms":1}"#[..],
            "format version 99",
        ),
    ] {
        let err = decode_conversation(bytes, "conv_a").unwrap_err();
        assert!(matches!(err, CacheError::Corrupt { .. }) && err.to_string().contains(want));
    }
    let wrong = decode_conversation(&good, "conv_b")
        .unwrap_err()
        .to_string();
    assert!(wrong.contains("another session"));
    let mut val: Value = serde_json::from_slice(&good).unwrap();
    val["newest"][0]["created_at"] = json!("words-the-user-wrote");
    let raw = serde_json::to_vec(&val).unwrap();
    let err = decode_conversation(&raw, "conv_a").unwrap_err().to_string();
    assert!(err.contains("newest[0]") && !err.contains("the-user-wrote"));
    let scope = CacheScope::new("127.0.0.1:6767", "local").unwrap();
    assert_eq!(
        scope,
        CacheScope::new("http://127.0.0.1:6767/", "local").unwrap()
    );
    let path = scope.conversation_path("conv_secret_id");
    assert!(!path.contains("127.0.0.1") && !path.contains("conv_"));
    let enc_a = encode_last_account(scope.account_key(), 5).unwrap();
    assert_eq!(decode_last_account(&enc_a).unwrap(), scope.account_key());
    assert!(decode_last_account(&encode_last_account("../escape", 5).unwrap()).is_err());
    let api = "https://omnigent.example.com/api";
    assert_eq!(
        decode_endpoint(&encode_endpoint(api, 5).unwrap()).unwrap(),
        api
    );
    let f = |t, keep| CachedFile {
        bytes: 40,
        last_used_ms: t,
        keep,
    };
    let files = [f(300, false), f(100, false), f(200, false), f(50, true)];
    assert_eq!(
        (evictions(&files, 80), evictions(&files, 0)),
        (vec![1, 2], vec![1, 2, 0])
    );
    let older: Vec<String> = (0..MAX_SAVED_ITEMS)
        .map(|i| format!("old_{i:05}"))
        .collect();
    let refs: Vec<&str> = older.iter().map(String::as_str).collect();
    let hist = HistoryItems {
        older: msgs(&refs),
        newest: msgs(&["new_1", "new_2"]),
        cursor: Some("old_00000".into()),
    };
    let cap = SavedConversation::new(1, idle(), hist, &[msg("new_2", "u"), msg("new_3", "s")]);
    assert_eq!(
        (cap.items().count(), cap.older_cursor.as_deref()),
        (MAX_SAVED_ITEMS, Some("old_00003"))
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
    assert!(bytes.len() <= lim && orig.ends_with(&kept));
    assert_eq!(restored.older_cursor.as_deref(), Some(kept[0].id.as_str()));
}

#[test]
fn restore_hydration_decisions_and_failed_inputs() {
    let mut init = saved(&["msg_1", "msg_2"], &["msg_3", "msg_4"], Some("msg_1"));
    init.session =
        snap(r#"{"id":"conv_a","status":"running","created_at":1,"permission_level":4}"#);
    let mut sync = ConversationSync::new("conv_a");
    sync.restore_saved(&init).unwrap();
    assert_eq!(ids_of(&sync), "msg_1 msg_2 msg_3 msg_4");
    assert_eq!(sync.published().unwrap().header.status, TurnStatus::Idle);
    assert_eq!(
        sync.history_paging(),
        HistoryPaging {
            has_older: true,
            is_loading: false
        }
    );
    let req = sync.open_stream();
    let page = [msg("msg_4", "edited"), msg("msg_5", "msg_5")];
    sync.finish_hydration_page(&req, &idle(), &page, Some("msg_4"))
        .unwrap();
    assert_eq!(ids_of(&sync), "msg_1 msg_2 msg_3 msg_4 msg_5");
    assert_eq!(sync.begin_older_history().unwrap().cursor, "msg_1");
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
    assert_eq!(ids_of(&ds), "q:answer q q-result");
    let rows = ds.published().unwrap().rows.clone();
    assert_eq!(
        rows[0].activity.as_ref().unwrap().kind,
        ActivityKind::AnsweredDecision
    );
    let mut reopened = ConversationSync::new("conv_a");
    let sc = SavedConversation::new(9, idle(), ds.history_items(), &[]);
    reopened.restore_saved(&rt_conv(&sc)).unwrap();
    assert_eq!(reopened.published().unwrap().rows, rows);
    let p_call = item(
        r#"{"id":"p","type":"function_call","call_id":"p","response_id":"r","name":"ExitPlanMode","arguments":"{\"plan\":\"Ship\"}"}"#,
    );
    let p_res = item(
        r#"{"id":"p-result","type":"function_call_output","call_id":"p","response_id":"r","output":"User has approved your plan."}"#,
    );
    let plan = history_rows(&[p_call, p_res]).unwrap();
    assert!(plan.iter().any(|r| {
        r.activity
            .as_ref()
            .is_some_and(|a| a.title == "Plan approved")
    }));
    let failed = snap(
        r#"{"id":"conv_a","created_at":10,"status":"idle","failed_inputs":[{"pending_id":"unconfirmed","content":"same"},{"pending_id":"still","content":"same"}]}"#,
    );
    let mut fs = ConversationSync::new("conv_a");
    let first = fs.open_stream();
    let newest = [msg("committed", "same")];
    fs.finish_hydration_page(&first, &failed, &newest, Some("committed"))
        .unwrap();
    let inflight = fs.request_hydration().unwrap();
    let ev: Value = serde_json::from_str(
        r#"{"type":"session.input.consumed","data":{"type":"message","item_id":"confirmed","cleared_pending_id":"unconfirmed","data":{"role":"user","content":"same"}}}"#,
    ).unwrap();
    fs.handle_event(ev).unwrap();
    fs.finish_hydration_page(&inflight, &failed, &newest, Some("committed"))
        .unwrap();
    assert_eq!(ids_of(&fs), "committed confirmed still");
}
