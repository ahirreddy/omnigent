//! Agent-posted Inbox items and automation failures, in main's wire shapes.

use super::super::test_support::prelude::*;
use super::{
    AgentInboxPage, AutomationFailurePage, InboxLinkTarget, InboxResolution, inbox_item_preview,
    safe_web_link,
};
use SessionError as E;
const ITEM_ID: &str = "0123456789abcdef0123456789abcdef";
const SESS_ID: &str = "fedcba9876543210fedcba9876543210";
const BASE_ITEM: &str = r###"{"id":"0123456789abcdef0123456789abcdef","user_id":"ada","source_session_id":"fedcba9876543210fedcba9876543210","agent_id":"agent-1","kind":"followup","title":"Review flaky test","body_md":"## Why\nFailed twice.","status":"unread","resolution":"none","created_at":1731900000,"links":[{"type":"pr","ref":"https://example.com/org/repo/pull/7","label":"PR 7"},{"type":"session","ref":"fedcba9876543210fedcba9876543210"},{"type":"url","ref":"javascript:alert(1)"},{"type":"url","ref":"https://user:pw@example.com/"}],"actions":[{"label":"Fix it","prompt":"Fix it"},{"label":3,"prompt":"skip"}],"media":[{"type":"chart","chart":{"version":1,"type":"line","title":"Failures","unit":"%","x":["Mon","Tue"],"series":[{"name":"rate","values":[1,null],"emphasis":true}],"highlight":{"from":"Mon","to":"Tue"},"source":{"label":"CI","href":"https://example.com/ci"}}},{"type":"chart","chart":{"version":2,"type":"line"}}]}"###;
fn item(extra: &str) -> Value {
    merge(json_str(BASE_ITEM), &json_str(extra))
}

#[test]
fn page_decoding_charts_previews_and_failures() {
    let page = AgentInboxPage::from_value(&json!({"data": [item("{}")], "next_cursor": "1731900000:abc", "unread_count": 100, "unread_count_capped": true})).unwrap();
    let d = &page.items[0];
    let targets: Vec<_> = d.links.iter().map(|l| l.target.clone()).collect();
    let bad_body = json!({"data": [item(r#"{"media":[{"type":"chart","chart":{"version":1,"type":"bar","title":"t","x":["a"],"series":[{"name":"s","values":[1,2]}]}}]}"#)], "next_cursor": null, "unread_count": 0, "unread_count_capped": false});
    let p = AutomationFailurePage::from_value(&json_str(r#"{"data":[{"task_id":"t1","task_name":"Nightly","run_id":"r1","scheduled_at":10,"finished_at":20,"error_code":"host_offline"},{"task_id":"t2","task_name":"Weekly","run_id":"r2","scheduled_at":30,"finished_at":null,"error_code":null}],"next_cursor":"5:t2"}"#)).unwrap();
    let c = core_ok(
        "/v1/scheduled-tasks/inbox",
        r#"{"data":[],"next_cursor":null}"#,
    );
    asserts! {
        page.unread_count == 100 && page.unread_count_capped && d.is_unread() && d.is_open();
        d.actions.len() == 1 && d.charts.len() == 1 && !d.charts[0].is_bar;
        AgentInboxPage::from_value(&json!({"data": [{"id": 1}]})).is_err();
        p.failures[0].reason() == "Host · The host was offline." && p.failures[0].at() == 20;
        p.failures[1].reason() == "Run failed." && p.failures[1].at() == 30;
    }
    eqs! {
        (targets, d.charts[0].series[0].values.clone(), AgentInboxPage::from_value(&bad_body).unwrap().items[0].charts.is_empty()) => (vec![Some(InboxLinkTarget::Web("https://example.com/org/repo/pull/7".into())), Some(InboxLinkTarget::Session(SESS_ID.into()))], vec![Some(1.0), None], true);
        (inbox_item_preview("\n\n## Heading\nbody").as_str(), inbox_item_preview(&"x".repeat(250)).chars().count(), safe_web_link(" https://example.com/a ").as_deref(), safe_web_link("https://user@example.com"), run(c.automation_failures(Some("5:t2"))).unwrap().failures.len()) => ("Heading", 200, Some("https://example.com/a"), None, 0);
    }
}

#[test]
fn list_mark_resolve_and_bulk_read_inbox_items() {
    let path = format!("/v1/inbox/items/{ITEM_ID}");
    let core = core_ok("/v1/inbox/items", json!({"data": [item("{}")], "next_cursor": null, "unread_count": 1, "unread_count_capped": false}).to_string());
    core.transport().ok(
        &path,
        item(r#"{"status":"read","unread_count":4,"unread_count_capped":false}"#).to_string(),
    );
    let listed = run(core.agent_inbox_items(Some("5:abc")))
        .unwrap()
        .items
        .len();
    let after = query_value(&core.transport().taken().pop().unwrap(), "after");
    let got = run(core.mark_agent_inbox_item(ITEM_ID, true)).unwrap();
    run(core.resolve_agent_inbox_item(ITEM_ID, InboxResolution::ActionTaken(0))).unwrap();
    run(core.resolve_agent_inbox_item(ITEM_ID, InboxResolution::NotNow)).unwrap();
    let bodies = Value::Array(core.transport().write_bodies());
    core.transport()
        .on("PATCH", &path, 404, r#"{"error":{"message":"missing"}}"#);
    let e404 = run(core.mark_agent_inbox_item(ITEM_ID, false));
    let c2 = core_queue_ok("POST", "/v1/inbox/items/mark-read", [
        r#"{"marked_ids":[],"next_cursor":"8:opaque","unread_count":17,"unread_count_capped":true}"#.to_owned(),
        format!(r#"{{"marked_ids":["{ITEM_ID}"],"next_cursor":null,"unread_count":16,"unread_count_capped":false}}"#),
        r#"{"marked_ids":[],"unread_count":0,"next_cursor":"stuck"}"#.to_owned(),
    ]);
    let acc = super::super::lock(&c2.state).scope_id().unwrap();
    let first = run(c2.mark_inbox_read_batch(&acc, None, None)).unwrap();
    let second =
        run(c2.mark_inbox_read_batch(&acc, Some(ITEM_ID), first.next_cursor.as_deref())).unwrap();
    let (e_other, e_stuck) = (
        run(c2.mark_inbox_read_batch("other", None, None)),
        run(c2.mark_inbox_read_batch(&acc, None, Some("stuck"))),
    );
    asserts! { got.item.status == "read" && got.unread_count == 4; first.unread_count == 17 && first.unread_count_capped; second.marked_ids == [ITEM_ID] && second.next_cursor.is_none(); }
    chk! { e404 => Err(E::Rejected { status: 404, .. }); e_other => Err(E::NotConnected); e_stuck => Err(E::DeliveryUncertain { .. }); }
    eqs! {
        (listed, after.as_deref(), bodies) => (1, Some("5:abc"), json!([{"status": "read"}, {"resolution": "action_taken", "resolution_action": 0}, {"resolution": "not_now"}]));
        Value::Array(c2.transport().write_bodies()) => json!([{}, {"agent_id": ITEM_ID, "after": "8:opaque"}]);
    }
}
