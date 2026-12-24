//! Agent-posted Inbox items and automation failures, in main's wire shapes.

use serde_json::{Value, json};

use super::super::SessionError as E;
use super::super::test_support::{
    RouteTransport, connected, core_ok, json_str, merge, path_of, query_value, run,
};
use super::{
    AgentInboxPage, AutomationFailurePage, InboxLinkTarget, InboxResolution, inbox_item_kind_label,
    inbox_item_preview, safe_web_link,
};

const ITEM_ID: &str = "0123456789abcdef0123456789abcdef";
const SESS_ID: &str = "fedcba9876543210fedcba9876543210";
const BASE_ITEM: &str = r###"{"id":"0123456789abcdef0123456789abcdef","user_id":"ada","source_session_id":"fedcba9876543210fedcba9876543210","agent_id":"agent-1","kind":"followup","title":"Review flaky test","body_md":"## Why\nFailed twice.","status":"unread","resolution":"none","created_at":1731900000,"links":[{"type":"pr","ref":"https://example.com/org/repo/pull/7","label":"PR 7"},{"type":"session","ref":"fedcba9876543210fedcba9876543210"},{"type":"url","ref":"https://example.com/org/repo/pull/7"},{"type":"url","ref":"javascript:alert(1)"},{"type":"url","ref":"https://user:pw@example.com/"}],"actions":[{"label":"Fix it","prompt":"Fix the flaky test"},{"label":3,"prompt":"skip"}],"media":[{"type":"chart","chart":{"version":1,"type":"line","title":"Failures","unit":"%","x":["Mon","Tue"],"series":[{"name":"rate","values":[1,null],"emphasis":true}],"highlight":{"from":"Mon","to":"Tue"},"markers":[{"x":"Tue","label":"deploy"}],"source":{"label":"CI","href":"https://example.com/ci"}}},{"type":"chart","chart":{"version":2,"type":"line"}},{"type":"video","url":"https://example.com/v"}]}"###;

fn item(extra: &str) -> Value {
    merge(json_str(BASE_ITEM), &json_str(extra))
}

#[test]
fn page_decodes_items_links_actions_and_validates_charts() {
    let raw = json!({"data":[item("{}")],"next_cursor":"1731900000:abc","unread_count":100,"unread_count_capped":true});
    let page = AgentInboxPage::from_value(&raw).unwrap();
    let d = &page.items[0];
    assert!(page.unread_count == 100 && page.unread_count_capped && d.is_unread() && d.is_open());
    assert_eq!(d.created_at, 1_731_900_000);
    let targets: Vec<_> = d.links.iter().map(|l| l.target.clone()).collect();
    let web = InboxLinkTarget::Web("https://example.com/org/repo/pull/7".into());
    assert_eq!(
        targets,
        [Some(web), Some(InboxLinkTarget::Session(SESS_ID.into()))]
    );
    assert!(d.links[0].title() == "PR 7" && d.links[1].title() == "Open session");
    assert!(d.actions.len() == 1 && d.actions[0].prompt == "Fix the flaky test");
    let ch = &d.charts[0];
    assert!(d.charts.len() == 1 && !ch.is_bar && ch.unit.as_deref() == Some("%"));
    assert_eq!(ch.series[0].values, [Some(1.0), None]);
    assert_eq!(ch.highlight, Some(("Mon".into(), "Tue".into())));
    let ci = Some(("CI".into(), Some("https://example.com/ci".into())));
    assert_eq!(ch.source, ci);
    let bad = [
        r#"{"version":1,"type":"pie","title":"t","x":["a"],"series":[{"name":"s","values":[1]}]}"#,
        r#"{"version":1,"type":"bar","title":"t","x":["a"],"series":[{"name":"s","values":[1,2]}]}"#,
    ];
    for bc in bad {
        let extra = format!(r#"{{"media":[{{"type":"chart","chart":{bc}}}]}}"#);
        let body = json!({"data":[item(&extra)],"next_cursor":null,"unread_count":0,"unread_count_capped":false});
        assert_eq!(
            AgentInboxPage::from_value(&body).unwrap().items[0].charts,
            []
        );
    }
    assert!(AgentInboxPage::from_value(&json_str(r#"{"data":[{"id":1}]}"#)).is_err());
}

#[test]
fn list_mark_resolve_and_bulk_read_inbox_items() {
    let path = format!("/v1/inbox/items/{ITEM_ID}");
    let list = json!({"data":[item("{}")],"next_cursor":null,"unread_count":1,"unread_count_capped":false});
    let upd = item(r#"{"status":"read","unread_count":4,"unread_count_capped":false}"#);
    let transport = RouteTransport::local();
    transport
        .ok("/v1/inbox/items", list.to_string())
        .ok(&path, upd.to_string());
    let core = connected(transport);
    assert_eq!(
        run(core.agent_inbox_items(Some("5:abc")))
            .unwrap()
            .items
            .len(),
        1
    );
    let req = core.transport().taken().pop().unwrap();
    assert!(
        path_of(&req) == "/v1/inbox/items" && query_value(&req, "limit").as_deref() == Some("50")
    );
    assert_eq!(query_value(&req, "after").as_deref(), Some("5:abc"));
    let url = url::Url::parse(&req.url).unwrap();
    let st: Vec<_> = url
        .query_pairs()
        .filter_map(|(k, v)| (k == "status").then_some(v))
        .collect();
    assert_eq!(st, ["unread", "read"]);
    let upd = run(core.mark_agent_inbox_item(ITEM_ID, true)).unwrap();
    assert!(upd.item.status == "read" && upd.unread_count == 4);
    run(core.resolve_agent_inbox_item(ITEM_ID, InboxResolution::ActionTaken(0))).unwrap();
    run(core.resolve_agent_inbox_item(ITEM_ID, InboxResolution::NotNow)).unwrap();
    let want = r#"[{"status":"read"},{"resolution":"action_taken","resolution_action":0},{"resolution":"not_now"}]"#;
    assert_eq!(
        Value::Array(core.transport().write_bodies()),
        json_str(want)
    );
    let nf = r#"{"error":{"code":"not_found","message":"missing"}}"#;
    core.transport().on("PATCH", &path, 404, nf);
    let res = run(core.mark_agent_inbox_item(ITEM_ID, false));
    assert!(matches!(res, Err(E::Rejected { status: 404, .. })));
    assert_eq!(InboxResolution::DISMISS_REASONS.len(), 5);
    let core = connected(RouteTransport::local());
    let acc = super::super::lock(&core.state).scope_id().unwrap();
    let replies = [
        r#"{"marked_ids":[],"next_cursor":"8:opaque","unread_count":17,"unread_count_capped":true}"#.to_owned(),
        format!(r#"{{"marked_ids":["{ITEM_ID}"],"next_cursor":null,"unread_count":16,"unread_count_capped":false}}"#),
        r#"{"marked_ids":[],"unread_count":0,"next_cursor":"stuck"}"#.to_owned(),
        r#"{"unread_count":0,"next_cursor":null}"#.to_owned(),
    ];
    core.transport()
        .queue_ok("POST", "/v1/inbox/items/mark-read", replies);
    let batch = |a, ag, cur| run(core.mark_inbox_read_batch(a, ag, cur));
    let first = batch(&acc, None, None).unwrap();
    assert_eq!(first.marked_ids.len(), 0);
    assert!(first.unread_count == 17 && first.unread_count_capped);
    let second = batch(&acc, Some(ITEM_ID), first.next_cursor.as_deref()).unwrap();
    assert!(second.marked_ids == [ITEM_ID] && second.next_cursor.is_none());
    let want = format!(r#"[{{}},{{"agent_id":"{ITEM_ID}","after":"8:opaque"}}]"#);
    assert_eq!(
        Value::Array(core.transport().write_bodies()),
        json_str(&want)
    );
    let other = batch("other-account", None, None);
    assert!(matches!(other, Err(E::NotConnected)) && batch(&acc, Some("bad"), None).is_err());
    for _ in 0..2 {
        let retry = batch(&acc, None, Some("stuck"));
        assert!(matches!(retry, Err(E::DeliveryUncertain { .. })));
    }
}

#[test]
fn previews_labels_safe_links_and_automation_failures() {
    let cases = [
        ("\n\n## Heading\nbody", "Heading"),
        ("> quoted", "quoted"),
        ("12. step", "step"),
    ];
    for (raw, want) in cases {
        assert_eq!(inbox_item_preview(raw), want);
    }
    let cut = inbox_item_preview(&"x".repeat(250));
    assert!(cut.chars().count() == 200 && cut.ends_with('\u{2026}'));
    let lbls = ["followup", "reminder", "new"].map(inbox_item_kind_label);
    assert_eq!(
        lbls,
        ["Suggested follow-up", "Reminder", "For your information"]
    );
    let link = safe_web_link(" https://example.com/a ");
    assert_eq!(link.as_deref(), Some("https://example.com/a"));
    assert_eq!(safe_web_link("ftp://example.com"), None);
    assert_eq!(safe_web_link("https://user@example.com"), None);
    let raw = r#"{"data":[{"task_id":"t1","task_name":"Nightly","run_id":"r1","scheduled_at":10,"finished_at":20,"error_code":"host_offline"},{"task_id":"t2","task_name":"Weekly","run_id":"r2","scheduled_at":30,"finished_at":null,"error_code":null}],"next_cursor":"5:t2"}"#;
    let p = AutomationFailurePage::from_value(&json_str(raw)).unwrap();
    assert_eq!(p.failures[0].reason(), "Host · The host was offline.");
    assert!(
        p.failures[1].reason() == "Run failed."
            && p.failures[0].at() == 20
            && p.failures[1].at() == 30
    );
    let c = core_ok(
        "/v1/scheduled-tasks/inbox",
        r#"{"data":[],"next_cursor":null}"#,
    );
    assert_eq!(
        run(c.automation_failures(Some("5:t2"))).unwrap().failures,
        []
    );
    let req = c.transport().taken().pop().unwrap();
    assert_eq!(query_value(&req, "limit").as_deref(), Some("50"));
    assert_eq!(query_value(&req, "after").as_deref(), Some("5:t2"));
}
