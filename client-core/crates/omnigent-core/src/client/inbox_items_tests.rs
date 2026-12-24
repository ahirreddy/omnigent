//! Agent-posted Inbox items and automation failures, in main's wire shapes.

use futures::executor::block_on;
use serde_json::{Value, json};

use super::super::SessionError;
use super::super::test_support::{Reply, RouteTransport, connected, path_of, query_value};
use super::{
    AgentInboxPage, AutomationFailurePage, InboxLinkTarget, InboxResolution, inbox_item_kind_label,
    inbox_item_preview, safe_web_link,
};

const ITEM_ID: &str = "0123456789abcdef0123456789abcdef";

fn item(overrides: &Value) -> Value {
    let mut item = json!({
        "id": ITEM_ID, "user_id": "ada", "source_session_id": "fedcba9876543210fedcba9876543210",
        "agent_id": "agent-1", "kind": "followup", "title": "Review flaky test", "body_md": "## Why\nFailed twice.",
        "status": "unread", "resolution": "none", "created_at": 1_731_900_000,
        "links": [
            {"type": "pr", "ref": "https://example.com/org/repo/pull/7", "label": "PR 7"},
            {"type": "session", "ref": "fedcba9876543210fedcba9876543210"},
            {"type": "url", "ref": "https://example.com/org/repo/pull/7"},
            {"type": "url", "ref": "javascript:alert(1)"},
            {"type": "url", "ref": "https://user:pw@example.com/"}
        ],
        "actions": [{"label": "Fix it", "prompt": "Fix the flaky test"}, {"label": 3, "prompt": "skip"}],
        "media": [
            {"type": "chart", "chart": {
                "version": 1, "type": "line", "title": "Failures", "unit": "%", "x": ["Mon", "Tue"],
                "series": [{"name": "rate", "values": [1, null], "emphasis": true}],
                "highlight": {"from": "Mon", "to": "Tue"}, "markers": [{"x": "Tue", "label": "deploy"}],
                "source": {"label": "CI", "href": "https://example.com/ci"}
            }},
            {"type": "chart", "chart": {"version": 2, "type": "line"}},
            {"type": "video", "url": "https://example.com/v"}
        ]
    });
    if let (Some(item), Some(overrides)) = (item.as_object_mut(), overrides.as_object()) {
        for (key, value) in overrides {
            item.insert(key.clone(), value.clone());
        }
    }
    item
}

#[test]
fn page_decodes_items_links_actions_and_validates_charts() {
    let page = AgentInboxPage::from_value(&json!({
        "data": [item(&json!({}))], "next_cursor": "1731900000:abc",
        "unread_count": 100, "unread_count_capped": true
    }))
    .unwrap();
    assert_eq!((page.unread_count, page.unread_count_capped), (100, true));
    let decoded = &page.items[0];
    assert!(decoded.is_unread() && decoded.is_open() && decoded.created_at == 1_731_900_000);
    let targets: Vec<_> = decoded.links.iter().map(|l| l.target.clone()).collect();
    assert_eq!(
        targets,
        [
            Some(InboxLinkTarget::Web(
                "https://example.com/org/repo/pull/7".into()
            )),
            Some(InboxLinkTarget::Session(
                "fedcba9876543210fedcba9876543210".into()
            ))
        ]
    );
    assert_eq!(decoded.links[0].title(), "PR 7");
    assert_eq!(decoded.links[1].title(), "Open session");
    assert_eq!(
        (decoded.actions.len(), decoded.actions[0].prompt.as_str()),
        (1, "Fix the flaky test")
    );
    assert_eq!(decoded.charts.len(), 1);
    let chart = &decoded.charts[0];
    assert!(!chart.is_bar && chart.unit.as_deref() == Some("%"));
    assert_eq!(chart.series[0].values, [Some(1.0), None]);
    assert_eq!(chart.highlight, Some(("Mon".into(), "Tue".into())));
    assert_eq!(
        chart.source,
        Some(("CI".into(), Some("https://example.com/ci".into())))
    );

    for bad_chart in [
        json!({"version": 1, "type": "pie", "title": "t", "x": ["a"], "series": [{"name": "s", "values": [1]}]}),
        json!({"version": 1, "type": "bar", "title": "t", "x": ["a"], "series": [{"name": "s", "values": [1, 2]}]}),
    ] {
        let p = AgentInboxPage::from_value(&json!({"data": [item(&json!({"media": [{"type": "chart", "chart": bad_chart}]}))], "next_cursor": null, "unread_count": 0, "unread_count_capped": false})).unwrap();
        assert_eq!(p.items[0].charts, []);
    }
    assert!(AgentInboxPage::from_value(&json!({"data": [{"id": 1}]})).is_err());
}

#[test]
fn list_mark_and_resolve_inbox_items() {
    let core = connected(RouteTransport::local());
    let path = format!("/v1/inbox/items/{ITEM_ID}");
    let mut answer = item(&json!({"status": "read"}));
    answer["unread_count"] = json!(4);
    answer["unread_count_capped"] = json!(false);
    core.transport()
        .ok("/v1/inbox/items", json!({"data": [item(&json!({}))], "next_cursor": null, "unread_count": 1, "unread_count_capped": false}).to_string())
        .ok(&path, answer.to_string());

    assert_eq!(
        block_on(core.agent_inbox_items(Some("5:abc")))
            .unwrap()
            .items
            .len(),
        1
    );
    let req = core.transport().taken().pop().unwrap();
    assert_eq!(
        (
            path_of(&req).as_str(),
            query_value(&req, "limit").as_deref(),
            query_value(&req, "after").as_deref()
        ),
        ("/v1/inbox/items", Some("50"), Some("5:abc"))
    );
    let statuses: Vec<_> = url::Url::parse(&req.url)
        .unwrap()
        .query_pairs()
        .filter(|(k, _)| k == "status")
        .map(|(_, v)| v.into_owned())
        .collect();
    assert_eq!(statuses, ["unread", "read"]);

    let update = block_on(core.mark_agent_inbox_item(ITEM_ID, true)).unwrap();
    assert_eq!(
        (update.item.status.as_str(), update.unread_count),
        ("read", 4)
    );
    block_on(core.resolve_agent_inbox_item(ITEM_ID, InboxResolution::ActionTaken(0))).unwrap();
    block_on(core.resolve_agent_inbox_item(ITEM_ID, InboxResolution::NotNow)).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"status": "read"}),
            json!({"resolution": "action_taken", "resolution_action": 0}),
            json!({"resolution": "not_now"})
        ]
    );
    core.transport().respond(
        Some("PATCH"),
        &path,
        None,
        Reply::json(404, r#"{"error":{"code":"not_found","message":"missing"}}"#),
    );
    assert!(matches!(
        block_on(core.mark_agent_inbox_item(ITEM_ID, false)),
        Err(SessionError::Rejected { status: 404, .. })
    ));
    assert_eq!(InboxResolution::DISMISS_REASONS.len(), 5);
}

#[test]
fn previews_labels_safe_links_and_automation_failures() {
    assert_eq!(inbox_item_preview("\n\n## Heading\nbody"), "Heading");
    assert_eq!(inbox_item_preview("> quoted"), "quoted");
    assert_eq!(inbox_item_preview("12. step"), "step");
    let cut = inbox_item_preview(&"x".repeat(250));
    assert_eq!(cut.chars().count(), 200);
    assert!(cut.ends_with('\u{2026}'));
    assert_eq!(
        (
            inbox_item_kind_label("followup"),
            inbox_item_kind_label("reminder"),
            inbox_item_kind_label("new")
        ),
        ("Suggested follow-up", "Reminder", "For your information")
    );
    assert_eq!(
        safe_web_link(" https://example.com/a ").as_deref(),
        Some("https://example.com/a")
    );
    assert!(
        safe_web_link("ftp://example.com").is_none()
            && safe_web_link("https://user@example.com").is_none()
    );

    let page = AutomationFailurePage::from_value(&json!({
        "data": [
            {"task_id": "t1", "task_name": "Nightly", "run_id": "r1", "scheduled_at": 10, "finished_at": 20, "error_code": "host_offline"},
            {"task_id": "t2", "task_name": "Weekly", "run_id": "r2", "scheduled_at": 30, "finished_at": null, "error_code": null}
        ],
        "next_cursor": "5:t2"
    }))
    .unwrap();
    assert_eq!(
        page.failures[0].reason(),
        "Host \u{00B7} The host was offline."
    );
    assert_eq!(page.failures[1].reason(), "Run failed.");
    assert_eq!((page.failures[0].at(), page.failures[1].at()), (20, 30));

    let core = connected(RouteTransport::local());
    core.transport().ok(
        "/v1/scheduled-tasks/inbox",
        r#"{"data":[],"next_cursor":null}"#,
    );
    assert_eq!(
        block_on(core.automation_failures(Some("5:t2")))
            .unwrap()
            .failures,
        []
    );
    let req = core.transport().taken().pop().unwrap();
    assert_eq!(
        (
            query_value(&req, "limit").as_deref(),
            query_value(&req, "after").as_deref()
        ),
        (Some("50"), Some("5:t2"))
    );
}

#[test]
fn bulk_read_is_account_bound_and_rejects_unreadable_receipts() {
    let core = connected(RouteTransport::local());
    let account = super::super::lock(&core.state).scope_id().unwrap();
    let path = "/v1/inbox/items/mark-read";
    core.transport().enqueue("POST", path, vec![
        Reply::json(200, r#"{"marked_ids":[],"next_cursor":"8:opaque","unread_count":17,"unread_count_capped":true}"#),
        Reply::json(200, json!({"marked_ids": [ITEM_ID], "next_cursor": null, "unread_count": 16, "unread_count_capped": false}).to_string()),
        Reply::json(200, r#"{"marked_ids":[],"unread_count":0,"next_cursor":"stuck"}"#),
        Reply::json(200, r#"{"unread_count":0,"next_cursor":null}"#),
    ]);
    let first = block_on(core.mark_inbox_read_batch(&account, None, None)).unwrap();
    assert_eq!(
        (
            first.marked_ids.len(),
            first.unread_count,
            first.unread_count_capped
        ),
        (0, 17, true)
    );
    let second =
        block_on(core.mark_inbox_read_batch(&account, Some(ITEM_ID), first.next_cursor.as_deref()))
            .unwrap();
    assert_eq!(second.marked_ids, [ITEM_ID]);
    assert!(second.next_cursor.is_none());
    assert_eq!(
        core.transport().write_bodies(),
        [json!({}), json!({"agent_id": ITEM_ID, "after": "8:opaque"})]
    );
    assert!(matches!(
        block_on(core.mark_inbox_read_batch("other-account", None, None)),
        Err(SessionError::NotConnected)
    ));
    assert!(block_on(core.mark_inbox_read_batch(&account, Some("bad"), None)).is_err());
    for _ in 0..2 {
        assert!(matches!(
            block_on(core.mark_inbox_read_batch(&account, None, Some("stuck"))),
            Err(SessionError::DeliveryUncertain { .. })
        ));
    }
}
