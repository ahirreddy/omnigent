//! Pull-request polling intervals and offline retry backoff.

use serde_json::{Value, json};

use super::PullRequestInfo;
use super::polling::{
    PULL_REQUEST_LIST_POLL_MS, PULL_REQUEST_POLL_MS, PULL_REQUEST_TRACKING_POLL_MS,
    PullRequestPolling, host_offline_retry_delay_ms, linked_poll_ms,
};
use crate::client::pull_requests::PullRequestStatus;

const FAST: Option<u64> = Some(PULL_REQUEST_POLL_MS);
const LIST: Option<u64> = Some(PULL_REQUEST_LIST_POLL_MS);
type LinkedCase<'a> = (&'a [Option<&'a str>], Option<&'a str>, Option<u64>);

fn ready() -> Value {
    json!({
        "object": "session.github.info", "available": true, "gh_available": true,
        "authenticated": true, "branch": "feature", "repo": {"name_with_owner": "o/r"},
        "base_ref": "main",
        "pr": {"number": 1, "title": "t", "state": "OPEN", "url": "u", "is_draft": false,
               "author": null, "base_ref": "main", "head_ref": "feature",
               "checks": {"passing": 2, "failing": 0, "pending": 0, "total": 2, "runs": []}}
    })
}

fn with(mut body: Value, edit: impl FnOnce(&mut Value)) -> Value {
    edit(&mut body);
    body
}

fn polling(body: &Value) -> PullRequestPolling {
    PullRequestInfo::from_value(body).unwrap().polling
}

#[test]
fn panel_and_list_polling_follow_setup_checks_auth_and_tracking() {
    assert_eq!(
        (
            PullRequestPolling::WITHOUT_INFO.list_ms,
            PullRequestPolling::WITHOUT_INFO.panel_ms
        ),
        (LIST, FAST)
    );
    assert_eq!(
        (polling(&ready()).list_ms, polling(&ready()).panel_ms),
        (LIST, None)
    );
    assert_eq!(PullRequestInfo::not_found("x").polling.panel_ms, FAST);

    let settled = polling(&with(ready(), |b| b["pr"]["state"] = json!("MERGED")));
    assert_eq!((settled.list_ms, settled.panel_ms), (None, None));

    let fast_cases: [fn(&mut Value); 5] = [
        |b| b["available"] = json!(false),
        |b| b["pr"] = Value::Null,
        |b| b["pr"]["checks"] = json!({"passing": 0, "failing": 0, "pending": 1, "total": 1}),
        |b| b["pr"]["checks"] = json!({"passing": 0, "failing": 0, "pending": 0, "total": 0}),
        |b| {
            b["pr"]["state"] = json!("MERGED");
            b["warnings"] = json!(["Lookup failed."]);
        },
    ];
    for edit in fast_cases {
        assert_eq!(polling(&with(ready(), edit)).panel_ms, FAST);
    }

    let auth = |authenticated: bool, cli: bool| {
        polling(&with(ready(), |b| {
            b["auth"] = json!({"authenticated": authenticated, "hint": null,
                "cli": {"name": "forge", "available": cli}, "accounts": null, "selected_account": null});
        }))
        .panel_ms
    };
    assert_eq!((auth(false, true), auth(true, false)), (FAST, None));
    assert_eq!(
        polling(&with(ready(), |b| b["discovery_warnings"] = json!(["down"]))).panel_ms,
        None
    );
    assert_eq!(
        polling(&with(ready(), |b| b["pr"]["timeline_partial"] = json!(true))).panel_ms,
        None
    );
    let tracking = with(ready(), |b| {
        b["tracking_available"] = json!(true);
        b["pr"]["state"] = json!("MERGED");
    });
    assert_eq!(
        polling(&tracking).panel_ms,
        Some(PULL_REQUEST_TRACKING_POLL_MS)
    );
}

#[test]
fn linked_prs_and_offline_retry_backoff() {
    let cases: [LinkedCase<'_>; 3] = [
        (&[Some("OPEN")], Some("CLOSED"), None),
        (&[Some("MERGED"), Some("OPEN")], None, LIST),
        (&[None], None, LIST),
    ];
    for (states, selected, expected) in cases {
        let rows: Vec<Value> = states
            .iter()
            .enumerate()
            .map(|(i, state)| json!({"url": format!("pr-{i}"), "host": "github.com", "repository": "org/repo", "number": i + 1, "relationship": "attached", "state": state}))
            .collect();
        let body = with(ready(), |b| {
            b["prs"] = Value::Array(rows);
            b["pr"] = selected.map_or(Value::Null, |state| json!({"number": 1, "title": "t", "state": state, "url": "pr-0", "checks": {"passing": 0, "failing": 0, "pending": 0, "total": 0}}));
        });
        assert_eq!(polling(&body).linked_ms, expected);
    }
    assert_eq!(linked_poll_ms([PullRequestStatus::Merged]), None);
    assert_eq!(
        linked_poll_ms([PullRequestStatus::Closed, PullRequestStatus::Draft]),
        LIST
    );
    assert_eq!(
        (0..6).map(host_offline_retry_delay_ms).collect::<Vec<_>>(),
        [
            Some(1_000),
            Some(2_000),
            Some(4_000),
            Some(8_000),
            Some(15_000),
            Some(15_000)
        ]
    );
    assert_eq!(
        (
            host_offline_retry_delay_ms(12),
            host_offline_retry_delay_ms(13)
        ),
        (Some(15_000), None)
    );
}
