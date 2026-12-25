//! Agent-posted Inbox items and automation failures, in main's wire shapes.

use serde_json::{Value, json};

use super::super::SessionError as E;
use super::super::test_support::{
    RouteTransport, connected, core_ok, json_str, merge, query_value, run,
};
use super::{
    AgentInboxPage, AutomationFailurePage, InboxLinkTarget, InboxResolution, inbox_item_preview,
    safe_web_link,
};

const ITEM_ID: &str = "0123456789abcdef0123456789abcdef";
const SESS_ID: &str = "fedcba9876543210fedcba9876543210";
const BASE_ITEM: &str = r###"{"id":"0123456789abcdef0123456789abcdef","user_id":"ada","source_session_id":"fedcba9876543210fedcba9876543210","agent_id":"agent-1","kind":"followup","title":"Review flaky test","body_md":"## Why\nFailed twice.","status":"unread","resolution":"none","created_at":1731900000,"links":[{"type":"pr","ref":"https://example.com/org/repo/pull/7","label":"PR 7"},{"type":"session","ref":"fedcba9876543210fedcba9876543210"},{"type":"url","ref":"javascript:alert(1)"},{"type":"url","ref":"https://user:pw@example.com/"}],"actions":[{"label":"Fix it","prompt":"Fix it"},{"label":3,"prompt":"skip"}],"media":[{"type":"chart","chart":{"version":1,"type":"line","title":"Failures","unit":"%","x":["Mon","Tue"],"series":[{"name":"rate","values":[1,null],"emphasis":true}],"highlight":{"from":"Mon","to":"Tue"},"source":{"label":"CI","href":"https://example.com/ci"}}},{"type":"chart","chart":{"version":2,"type":"line"}}]}"###;

fn item(extra: &str) -> Value {
    merge(json_str(BASE_ITEM), &json_str(extra))
}

#[test]
fn page_decoding_charts_previews_and_failures() {
    let raw = json!({"data":[item("{}")],"next_cursor":"1731900000:abc","unread_count":100,"unread_count_capped":true});
    let page = AgentInboxPage::from_value(&raw).unwrap();
    let d = &page.items[0];
    assert!(page.unread_count == 100 && page.unread_count_capped && d.is_unread() && d.is_open());
    let targets: Vec<_> = d.links.iter().map(|l| l.target.clone()).collect();
    let web = InboxLinkTarget::Web("https://example.com/org/repo/pull/7".into());
    assert_eq!(
        targets,
        [Some(web), Some(InboxLinkTarget::Session(SESS_ID.into()))]
    );
    assert!(d.actions.len() == 1 && d.charts.len() == 1 && !d.charts[0].is_bar);
    assert_eq!(d.charts[0].series[0].values, [Some(1.0), None]);
    let bad_ch = r#"{"media":[{"type":"chart","chart":{"version":1,"type":"bar","title":"t","x":["a"],"series":[{"name":"s","values":[1,2]}]}}]}"#;
    let body = json!({"data":[item(bad_ch)],"next_cursor":null,"unread_count":0,"unread_count_capped":false});
    assert_eq!(
        AgentInboxPage::from_value(&body).unwrap().items[0].charts,
        []
    );
    assert!(AgentInboxPage::from_value(&json_str(r#"{"data":[{"id":1}]}"#)).is_err());
    assert_eq!(inbox_item_preview("\n\n## Heading\nbody"), "Heading");
    assert_eq!(inbox_item_preview(&"x".repeat(250)).chars().count(), 200);
    assert_eq!(
        safe_web_link(" https://example.com/a ").as_deref(),
        Some("https://example.com/a")
    );
    assert_eq!(safe_web_link("https://user@example.com"), None);
    let raw = r#"{"data":[{"task_id":"t1","task_name":"Nightly","run_id":"r1","scheduled_at":10,"finished_at":20,"error_code":"host_offline"},{"task_id":"t2","task_name":"Weekly","run_id":"r2","scheduled_at":30,"finished_at":null,"error_code":null}],"next_cursor":"5:t2"}"#;
    let p = AutomationFailurePage::from_value(&json_str(raw)).unwrap();
    assert!(p.failures[0].reason() == "Host · The host was offline." && p.failures[0].at() == 20);
    assert!(p.failures[1].reason() == "Run failed." && p.failures[1].at() == 30);
    let c = core_ok(
        "/v1/scheduled-tasks/inbox",
        r#"{"data":[],"next_cursor":null}"#,
    );
    assert_eq!(
        run(c.automation_failures(Some("5:t2")))
            .unwrap()
            .failures
            .len(),
        0
    );
}

#[test]
fn list_mark_resolve_and_bulk_read_inbox_items() {
    let path = format!("/v1/inbox/items/{ITEM_ID}");
    let list = json!({"data":[item("{}")],"next_cursor":null,"unread_count":1,"unread_count_capped":false});
    let upd = item(r#"{"status":"read","unread_count":4,"unread_count_capped":false}"#);
    let t = RouteTransport::local();
    t.ok("/v1/inbox/items", list.to_string())
        .ok(&path, upd.to_string());
    let core = connected(t);
    assert_eq!(
        run(core.agent_inbox_items(Some("5:abc")))
            .unwrap()
            .items
            .len(),
        1
    );
    let req = core.transport().taken().pop().unwrap();
    assert_eq!(query_value(&req, "after").as_deref(), Some("5:abc"));
    let got = run(core.mark_agent_inbox_item(ITEM_ID, true)).unwrap();
    assert!(got.item.status == "read" && got.unread_count == 4);
    run(core.resolve_agent_inbox_item(ITEM_ID, InboxResolution::ActionTaken(0))).unwrap();
    run(core.resolve_agent_inbox_item(ITEM_ID, InboxResolution::NotNow)).unwrap();
    let want = r#"[{"status":"read"},{"resolution":"action_taken","resolution_action":0},{"resolution":"not_now"}]"#;
    assert_eq!(
        Value::Array(core.transport().write_bodies()),
        json_str(want)
    );
    core.transport()
        .on("PATCH", &path, 404, r#"{"error":{"message":"missing"}}"#);
    assert!(matches!(
        run(core.mark_agent_inbox_item(ITEM_ID, false)),
        Err(E::Rejected { status: 404, .. })
    ));

    let core = connected(RouteTransport::local());
    let acc = super::super::lock(&core.state).scope_id().unwrap();
    core.transport().queue_ok("POST", "/v1/inbox/items/mark-read", [
        r#"{"marked_ids":[],"next_cursor":"8:opaque","unread_count":17,"unread_count_capped":true}"#.to_owned(),
        format!(r#"{{"marked_ids":["{ITEM_ID}"],"next_cursor":null,"unread_count":16,"unread_count_capped":false}}"#),
        r#"{"marked_ids":[],"unread_count":0,"next_cursor":"stuck"}"#.to_owned(),
    ]);
    let first = run(core.mark_inbox_read_batch(&acc, None, None)).unwrap();
    assert!(first.unread_count == 17 && first.unread_count_capped);
    let second =
        run(core.mark_inbox_read_batch(&acc, Some(ITEM_ID), first.next_cursor.as_deref())).unwrap();
    assert!(second.marked_ids == [ITEM_ID] && second.next_cursor.is_none());
    let want = format!(r#"[{{}},{{"agent_id":"{ITEM_ID}","after":"8:opaque"}}]"#);
    assert_eq!(
        Value::Array(core.transport().write_bodies()),
        json_str(&want)
    );
    assert!(matches!(
        run(core.mark_inbox_read_batch("other", None, None)),
        Err(E::NotConnected)
    ));
    assert!(matches!(
        run(core.mark_inbox_read_batch(&acc, None, Some("stuck"))),
        Err(E::DeliveryUncertain { .. })
    ));
}
