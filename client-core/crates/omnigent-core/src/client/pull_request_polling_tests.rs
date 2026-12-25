//! Pull-request polling intervals and offline retry backoff.

use serde_json::{Value, json};

use super::PullRequestInfo;
use super::polling::{
    PULL_REQUEST_LIST_POLL_MS, PULL_REQUEST_POLL_MS, PULL_REQUEST_TRACKING_POLL_MS,
    PullRequestPolling, host_offline_retry_delay_ms, linked_poll_ms,
};
use crate::client::pull_requests::PullRequestStatus as S;
use crate::client::test_support::json_str;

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
    assert_eq!(
        (base.list_ms, base.panel_ms, st.list_ms, st.panel_ms),
        (LIST, None, None, None)
    );
    assert_eq!(PullRequestInfo::not_found("x").polling.panel_ms, FAST);
    for d in [
        r#"{"available":false}"#,
        r#"{"pr":{"checks":{"pending":1,"total":1}}}"#,
        r#"{"pr":{"state":"MERGED"},"warnings":["x"]}"#,
    ] {
        assert_eq!(poll(d).panel_ms, FAST);
    }
    assert_eq!(poll(r#"{"discovery_warnings":["down"]}"#).panel_ms, None);
    assert_eq!(
        poll(r#"{"tracking_available":true,"pr":{"state":"MERGED"}}"#).panel_ms,
        Some(PULL_REQUEST_TRACKING_POLL_MS)
    );
    let mut body = json_str(READY);
    body["prs"] = json!([{"url":"pr-0","host":"github.com","repository":"o/r","number":1,"relationship":"attached","state":"OPEN"}]);
    body["pr"] = Value::Null;
    assert_eq!(
        PullRequestInfo::from_value(&body)
            .unwrap()
            .polling
            .linked_ms,
        LIST
    );
    assert!(linked_poll_ms([S::Merged]).is_none() && linked_poll_ms([S::Closed, S::Draft]) == LIST);
    let r = host_offline_retry_delay_ms;
    assert_eq!(
        (0..6).map(r).collect::<Vec<_>>(),
        [1_000, 2_000, 4_000, 8_000, 15_000, 15_000].map(Some)
    );
    assert_eq!((r(12), r(13)), (Some(15_000), None));
}
