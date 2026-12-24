//! Pull-request polling intervals and offline retry backoff.

use serde_json::{Value, json};

use super::PullRequestInfo;
use super::polling::{
    PULL_REQUEST_LIST_POLL_MS, PULL_REQUEST_POLL_MS, PULL_REQUEST_TRACKING_POLL_MS,
    PullRequestPolling, host_offline_retry_delay_ms, linked_poll_ms,
};
use crate::client::pull_requests::PullRequestStatus as S;
use crate::client::test_support::json_str;

type LinkedCase<'a> = (&'a [Option<&'a str>], Option<&'a str>, Option<u64>);

const FAST: Option<u64> = Some(PULL_REQUEST_POLL_MS);
const LIST: Option<u64> = Some(PULL_REQUEST_LIST_POLL_MS);
const READY: &str = r#"{"object":"session.github.info","available":true,"gh_available":true,"authenticated":true,"branch":"feature","repo":{"name_with_owner":"o/r"},"base_ref":"main","pr":{"number":1,"title":"t","state":"OPEN","url":"u","is_draft":false,"author":null,"base_ref":"main","head_ref":"feature","checks":{"passing":2,"failing":0,"pending":0,"total":2,"runs":[]}}}"#;

fn patch(dst: &mut Value, src: Value) {
    if let (Some(a), Value::Object(b)) = (dst.as_object_mut(), src) {
        for (k, v) in b {
            if let Some(slot) = a.get_mut(&k)
                && v.is_object()
            {
                patch(slot, v);
            } else {
                a.insert(k, v);
            }
        }
    }
}
fn poll(delta: &str) -> PullRequestPolling {
    let mut body = json_str(READY);
    patch(&mut body, json_str(delta));
    PullRequestInfo::from_value(&body).unwrap().polling
}

#[test]
fn panel_list_linked_polling_and_offline_retry_backoff() {
    let ni = PullRequestPolling::WITHOUT_INFO;
    let (base, st) = (poll("{}"), poll(r#"{"pr":{"state":"MERGED"}}"#));
    assert_eq!((ni.list_ms, ni.panel_ms), (LIST, FAST));
    assert_eq!((base.list_ms, base.panel_ms), (LIST, None));
    let nf = PullRequestInfo::not_found("x").polling.panel_ms;
    assert!(nf == FAST && (st.list_ms, st.panel_ms) == (None, None));
    let fast = [
        r#"{"available":false}"#,
        r#"{"pr":null}"#,
        r#"{"pr":{"checks":{"passing":0,"failing":0,"pending":1,"total":1}}}"#,
        r#"{"pr":{"checks":{"passing":0,"failing":0,"pending":0,"total":0}}}"#,
        r#"{"pr":{"state":"MERGED"},"warnings":["Lookup failed."]}"#,
        r#"{"auth":{"authenticated":false,"hint":null,"cli":{"name":"forge","available":true},"accounts":null,"selected_account":null}}"#,
    ];
    for d in fast {
        assert_eq!(poll(d).panel_ms, FAST);
    }
    let idle = [
        r#"{"auth":{"authenticated":true,"hint":null,"cli":{"name":"forge","available":false},"accounts":null,"selected_account":null}}"#,
        r#"{"discovery_warnings":["down"]}"#,
        r#"{"pr":{"timeline_partial":true}}"#,
    ];
    for d in idle {
        assert_eq!(poll(d).panel_ms, None);
    }
    let track = r#"{"tracking_available":true,"pr":{"state":"MERGED"}}"#;
    assert_eq!(poll(track).panel_ms, Some(PULL_REQUEST_TRACKING_POLL_MS));
    let linked: [LinkedCase<'_>; 3] = [
        (&[Some("OPEN")], Some("CLOSED"), None),
        (&[Some("MERGED"), Some("OPEN")], None, LIST),
        (&[None], None, LIST),
    ];
    for (states, selected, want) in linked {
        let mut body = json_str(READY);
        let rows = states.iter().enumerate().map(|(i, s)| json!({"url": format!("pr-{i}"), "host": "github.com", "repository": "org/repo", "number": i + 1, "relationship": "attached", "state": s}));
        body["prs"] = Value::Array(rows.collect());
        body["pr"] = selected.map_or(Value::Null, |s| json!({"number": 1, "title": "t", "state": s, "url": "pr-0", "checks": {"passing": 0, "failing": 0, "pending": 0, "total": 0}}));
        let p = PullRequestInfo::from_value(&body).unwrap().polling;
        assert_eq!(p.linked_ms, want);
    }
    assert!(linked_poll_ms([S::Merged]).is_none() && linked_poll_ms([S::Closed, S::Draft]) == LIST);
    let r = host_offline_retry_delay_ms;
    let delays: Vec<_> = (0..6).map(r).collect();
    let want = [1_000, 2_000, 4_000, 8_000, 15_000, 15_000].map(Some);
    assert_eq!(delays, want);
    assert_eq!((r(12), r(13)), (Some(15_000), None));
}
