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
    let extra = SessionListItem::from_json(
        br#"{"id":"new_1","status":"idle","created_at":1,"title":"New"}"#,
    )
    .unwrap();
    list.upsert(&[extra]);
    assert_eq!(list.rows.len(), rows.len() + 1);
    assert!(list.remove(&["new_1".into()]) && !list.remove(&["new_1".into()]));
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated table-driven test")]
fn corruption_scope_and_eviction() {
    let good = encode_conversation(&saved(&[], &["msg_1"], None)).unwrap();
    for (bytes, want) in [
        (&good[..good.len() / 2], "Eof error at line 1"),
        (&b"[]"[..], "not a JSON object"),
        (
            &br#"{"version":99,"saved_at_ms":1}"#[..],
            "format version 99",
        ),
        (&br#"{"saved_at_ms":1}"#[..], "no format version"),
    ] {
        let err = decode_conversation(bytes, "conv_a").unwrap_err();
        assert!(matches!(err, CacheError::Corrupt { .. }) && err.to_string().contains(want));
    }
    assert!(
        decode_conversation(&good, "conv_b")
            .unwrap_err()
            .to_string()
            .contains("another session")
    );
    let mut val: Value = serde_json::from_slice(&good).unwrap();
    val["newest"][0]["created_at"] = json!("words-the-user-wrote");
    let err = decode_conversation(&serde_json::to_vec(&val).unwrap(), "conv_a")
        .unwrap_err()
        .to_string();
    assert!(err.contains("newest[0]") && !err.contains("the-user-wrote"));

    let scope = CacheScope::new("127.0.0.1:6767", "local").unwrap();
    assert_eq!(
        scope,
        CacheScope::new("http://127.0.0.1:6767/", "local").unwrap()
    );
    assert_ne!(
        CacheScope::new("http://127.0.0.1:6767", "ada")
            .unwrap()
            .account_key(),
        scope.account_key()
    );
    for p in [
        scope.conversation_path("conv_secret_id"),
        scope.list_path(),
        last_account_path(scope.server_key()),
        endpoint_path(scope.server_key()),
    ] {
        assert!(!p.contains("127.0.0.1") && !p.contains("local") && !p.contains("conv_"));
    }
    assert!(CacheScope::new("not a url at all ::", "local").is_none());
    assert_eq!(
        decode_last_account(&encode_last_account(scope.account_key(), 5).unwrap()).unwrap(),
        scope.account_key()
    );
    assert!(decode_last_account(&encode_last_account("../escape", 5).unwrap()).is_err());
    let api = "https://omnigent.example.com/api";
    assert_eq!(
        decode_endpoint(&encode_endpoint(api, 5).unwrap()).unwrap(),
        api
    );
    assert!(decode_endpoint(&encode_endpoint("", 5).unwrap()).is_err());

    let f = |t, keep| CachedFile {
        bytes: 40,
        last_used_ms: t,
        keep,
    };
    let files = [f(300, false), f(100, false), f(200, false), f(50, true)];
    assert_eq!(
        (
            evictions(&files, 160),
            evictions(&files, 80),
            evictions(&files, 0)
        ),
        (vec![], vec![1, 2], vec![1, 2, 0])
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
    let cap = SavedConversation::new(
        1,
        idle(),
        hist,
        &[msg("new_2", "updated"), msg("new_3", "streamed")],
    );
    assert_eq!(
        (cap.items().count(), cap.older_cursor.as_deref()),
        (MAX_SAVED_ITEMS, Some("old_00003"))
    );
    assert_eq!(cap.newest.last().unwrap().id, "new_3");

    let prior = saved(
        &["old_1", "old_2", "old_3"],
        &["msg_1", "msg_2"],
        Some("old_1"),
    );
    let lim = encode_conversation(&prior).unwrap().len() - 20;
    let bytes = encode_conversation_with_limit(&prior, lim).unwrap();
    assert!(bytes.len() <= lim);
    let restored = decode_conversation(&bytes, "conv_a").unwrap();
    let (kept, orig): (Vec<_>, Vec<_>) = (restored.items().collect(), prior.items().collect());
    assert!(!kept.is_empty() && orig.ends_with(&kept));
    assert_eq!(restored.older_cursor.as_deref(), Some(kept[0].id.as_str()));
}

#[test]
fn restore_hydration_and_decisions() {
    let mut init = saved(&["msg_1", "msg_2"], &["msg_3", "msg_4"], Some("msg_1"));
    init.session = snap(
        r#"{"id":"conv_a","status":"running","created_at":1,"permission_level":4,"title":"Plans"}"#,
    );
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
    let noop = sync.restore_saved(&init).unwrap().changes;
    assert_eq!((noop.rows, noop.header), (vec![], None));

    let req = sync.open_stream();
    let page = [msg("msg_4", "edited"), msg("msg_5", "msg_5")];
    sync.finish_hydration_page(&req, &idle(), &page, Some("msg_4"))
        .unwrap();
    assert_eq!(ids_of(&sync), "msg_1 msg_2 msg_3 msg_4 msg_5");
    assert_eq!(sync.published().unwrap().rows[3].text, "edited");
    assert_eq!(sync.begin_older_history().unwrap().cursor, "msg_1");

    let mut disj = ConversationSync::new("conv_a");
    disj.restore_saved(&saved(&["msg_1"], &["msg_2"], Some("msg_1")))
        .unwrap();
    let req = disj.open_stream();
    disj.finish_hydration_page(&req, &idle(), &msgs(&["msg_8", "msg_9"]), Some("msg_8"))
        .unwrap();
    assert_eq!(ids_of(&disj), "msg_8 msg_9");

    let q_call = item(
        r#"{"id":"q","type":"function_call","call_id":"q","response_id":"r","name":"AskUserQuestion","arguments":"{\"questions\":[{\"question\":\"Which library?\"}]}"}"#,
    );
    let q_res = item(
        r#"{"id":"q-result","type":"function_call_output","call_id":"q","response_id":"r","output":"Replies: \"Which library?\"=\"Use A\"."}"#,
    );
    let mut sync = ConversationSync::new("conv_a");
    let req = sync.open_stream();
    sync.finish_hydration_page(&req, &idle(), &[q_res], Some("q-result"))
        .unwrap();
    let older = sync.begin_older_history().unwrap();
    sync.finish_older_history(&older, &[q_call], None).unwrap();
    assert_eq!(ids_of(&sync), "q:answer q q-result");
    let rows = sync.published().unwrap().rows.clone();
    assert_eq!(
        rows[0].activity.as_ref().unwrap().kind,
        ActivityKind::AnsweredDecision
    );
    let mut reopened = ConversationSync::new("conv_a");
    reopened
        .restore_saved(&rt_conv(&SavedConversation::new(
            9,
            idle(),
            sync.history_items(),
            &[],
        )))
        .unwrap();
    assert_eq!(reopened.published().unwrap().rows, rows);
    let p_call = item(
        r#"{"id":"p","type":"function_call","call_id":"p","response_id":"r","name":"ExitPlanMode","arguments":"{\"plan\":\"Ship it\"}"}"#,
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
}

#[test]
fn failed_startup_inputs_round_trip() {
    let failed = snap(
        r#"{"id":"conv_a","created_at":10,"status":"idle","failed_inputs":[{"pending_id":"unconfirmed","content":"same text"},{"pending_id":"still_waiting","content":"same text"}]}"#,
    );
    let mut sync = ConversationSync::new("conv_a");
    let first = sync.open_stream();
    let newest = [msg("committed_id", "same text")];
    sync.finish_hydration_page(&first, &failed, &newest, Some("committed_id"))
        .unwrap();
    assert_eq!(ids_of(&sync), "committed_id unconfirmed still_waiting");
    let inflight = sync.request_hydration().unwrap();
    let ev: Value = serde_json::from_str(r#"{"type":"session.input.consumed","data":{"type":"message","item_id":"confirmed","cleared_pending_id":"unconfirmed","data":{"role":"user","content":"same text"}}}"#).unwrap();
    sync.handle_event(ev).unwrap();
    sync.finish_hydration_page(&inflight, &failed, &newest, Some("committed_id"))
        .unwrap();
    let page = sync.begin_older_history().unwrap();
    sync.finish_older_history(&page, &[msg("early", "early")], None)
        .unwrap();
    assert_eq!(ids_of(&sync), "early committed_id confirmed still_waiting");
    let mut reopened = ConversationSync::new("conv_a");
    reopened
        .restore_saved(&rt_conv(&sync.saved_conversation(0, failed, &[])))
        .unwrap();
    assert_eq!(ids_of(&reopened), ids_of(&sync));
}
