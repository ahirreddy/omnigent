//! A PR's timeline events, capabilities, accounts, and base remotes decoding.

use super::TimelineEventKind::{Commit, ForcePush};
use super::{PullRequestCapabilities, PullRequestInfo};
use crate::client::test_support::prelude::*;

fn info(body: &Value) -> PullRequestInfo {
    PullRequestInfo::from_value(body).unwrap()
}

fn with_timeline() -> Value {
    json_str(
        r#"{"available":true,"repo":{"name_with_owner":"o/r"},"auth":{"authenticated":true},"pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","head_sha":"def","base_sha":"abc","timeline_events":[{"id":"c1","kind":"commit","author":"ann","message":"Add","sha":"1111111aaaa"},{"id":"f1","kind":"force_push","previous_sha":"2222222bbbb"},{"id":"x1","kind":"renamed"}],"timeline_partial":true}}"#,
    )
}

#[test]
fn timeline_capabilities_accounts_and_base_remotes() {
    let mut body = with_timeline();
    body["capabilities"] = json_str(
        r#"{"details_editing":true,"attachment_uploads":true,"review_threads":true,"line_counts":false,"merge_as_account":true}"#,
    );
    body["auth"] = json_str(
        r#"{"authenticated":true,"selected_account":"ann","accounts":[{"login":"ann","active":false},{"login":"bot","active":true}]}"#,
    );
    let got = info(&body);
    let pr = got.pull_request.unwrap();
    let mut legacy = with_timeline();
    (legacy["auth"], legacy["selected_account"]) = (Value::Null, json!("old"));
    let want_caps = PullRequestCapabilities {
        line_counts: true,
        linked_pr_diff: true,
        account_switching: true,
        base_remote_selection: true,
        ..PullRequestCapabilities::default()
    };
    let remotes = json_str(
        r#"{"available":true,"provider":"github","capabilities":{"base_remote_selection":true},"workspace_base_remotes":[{"name":"origin","repository":"example/fork","selected":false},{"name":"upstream","repository":"example/app","selected":true}]}"#,
    );
    let (mut owner_only, mut cap_off) = (remotes.clone(), remotes.clone());
    (
        owner_only["owner_only_changes"],
        cap_off["capabilities"]["base_remote_selection"],
    ) = (json!(true), json!(false));
    asserts! {
        pr.timeline_events.len() == 2 && pr.timeline_events[0].kind == Commit;
        pr.timeline_events[1].kind == ForcePush { previous_sha: Some("2222222bbbb".into()) } && got.capabilities.merge_as_account && !got.capabilities.line_counts;
        info(&remotes).base_remotes[1].selected;
        info(&owner_only).base_remotes.is_empty() && info(&cap_off).base_remotes.is_empty();
    }
    eqs! {
        (got.selected_account.as_deref(), info(&legacy).capabilities) => (Some("ann"), want_caps);
    }
}
