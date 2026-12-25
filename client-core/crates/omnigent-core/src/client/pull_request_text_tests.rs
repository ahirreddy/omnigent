//! A PR's commit activity, capabilities, accounts, text edits, attachments, and base remotes.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use serde_json::Value;

use super::TimelineEventKind::{Commit, ForcePush};
use super::{PullRequestCapabilities, PullRequestInfo};
use crate::client::SessionError::{DeliveryUncertain, InvalidInput, Rejected};
use crate::client::pull_request_edits::{
    MERGE_AS_UNSUPPORTED, MergeMethod, PullRequestAttachment, attachment_problem,
};
use crate::client::test_support::{RouteTransport, body_json, connected, header, json_str, run};

const INFO: &str = "/v1/sessions/conv_a/resources/github";
const PR: &str = "https://github.com/o/r/pull/7";

fn info(body: &Value) -> PullRequestInfo {
    PullRequestInfo::from_value(body).unwrap()
}
fn with_timeline() -> Value {
    json_str(
        r#"{"available":true,"repo":{"name_with_owner":"o/r"},"auth":{"authenticated":true},"pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","head_sha":"def","base_sha":"abc","timeline_events":[{"id":"c1","kind":"commit","author":"ann","message":"Add","sha":"1111111aaaa"},{"id":"f1","kind":"force_push","previous_sha":"2222222bbbb"},{"id":"x1","kind":"renamed"}],"timeline_partial":true}}"#,
    )
}

#[test]
fn timeline_capabilities_details_and_attachments() {
    let mut body = with_timeline();
    let caps = r#"{"details_editing":true,"attachment_uploads":true,"review_threads":true,"line_counts":false,"merge_as_account":true}"#;
    let auth = r#"{"authenticated":true,"selected_account":"ann","accounts":[{"login":"ann","active":false},{"login":"bot","active":true}]}"#;
    body["capabilities"] = json_str(caps);
    body["auth"] = json_str(auth);
    let got = info(&body);
    let pr = got.pull_request.unwrap();
    let fp = ForcePush {
        previous_sha: Some("2222222bbbb".into()),
    };
    assert!(pr.timeline_events.len() == 2 && pr.timeline_events[0].kind == Commit);
    assert!(
        pr.timeline_events[1].kind == fp
            && got.capabilities.merge_as_account
            && !got.capabilities.line_counts
    );
    assert_eq!(got.selected_account.as_deref(), Some("ann"));
    let mut legacy = with_timeline();
    (legacy["auth"], legacy["selected_account"]) = (Value::Null, json_str(r#""old""#));
    let want = PullRequestCapabilities {
        line_counts: true,
        linked_pr_diff: true,
        account_switching: true,
        base_remote_selection: true,
        ..PullRequestCapabilities::default()
    };
    assert_eq!(info(&legacy).capabilities, want);

    let mut pref = with_timeline();
    pref["auth"]["selected_account"] = json_str(r#""bot""#);
    let core = connected(RouteTransport::local());
    let api = core.transport();
    api.queue_ok(
        "POST",
        &format!("{INFO}/details"),
        [
            r#"{"title":"New","body":"Body"}"#,
            r#"{"title":"New","body":" "}"#,
        ],
    );
    api.on_ok("POST", &format!("{INFO}/preferences"), pref.to_string());
    api.on_ok(
        "POST",
        &format!("{INFO}/attachments"),
        r#"{"url":"https://example.test/a.png","name":"a.png","content_type":"image/png"}"#,
    );
    let text = run(core.update_pull_request_details("conv_a", PR, Some(" New "), None)).unwrap();
    assert!(text.title == "New" && text.body.as_deref() == Some("Body"));
    assert_eq!(
        run(core.update_pull_request_details("conv_a", PR, None, Some("")))
            .unwrap()
            .body,
        None
    );
    assert!(matches!(
        run(core.update_pull_request_details("conv_a", PR, Some(" "), None)),
        Err(InvalidInput { .. })
    ));
    let acct = run(core.set_pull_request_account("conv_a", Some(PR), "bot")).unwrap();
    assert_eq!(acct.selected_account.as_deref(), Some("bot"));
    assert!(attachment_problem("a.pdf", "application/pdf", 1).is_some());
    let att = PullRequestAttachment {
        url: "https://example.test/i".into(),
        name: "i.png".into(),
        content_type: "image/png".into(),
    };
    assert_eq!(
        att.markdown("Screen [shot].png"),
        "![Screen shot](https://example.test/i)"
    );
    let up = core.upload_pull_request_attachment(
        "conv_a",
        PR,
        "shot \"1\".png",
        "image/png",
        b"PNG",
        "Bound",
    );
    assert_eq!(run(up).unwrap().url, "https://example.test/a.png");
    let req = api.writes().pop().unwrap();
    assert_eq!(
        header(&req, "Content-Type"),
        Some("multipart/form-data; boundary=Bound")
    );
    let raw = String::from_utf8(req.body.unwrap()).unwrap();
    assert!(raw.contains("filename=\"shot _1_.png\"") && raw.ends_with("--Bound--\r\n"));
}

#[test]
fn merge_as_and_base_remote_map_errors_confirmation_and_capabilities() {
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let q = [
        (200, "{}"),
        (404, r#"{"detail":"Not Found"}"#),
        (400, r#"{"detail":"unknown fs write op: github_merge_as"}"#),
        (422, r#"{"detail":"bot can't merge"}"#),
    ];
    api.queue("POST", &format!("{INFO}/merge-as"), q);
    let merge =
        || run(core.merge_pull_request_as("conv_a", PR, MergeMethod::Squash, "abc", Some("bot")));
    merge().unwrap();
    for want in [
        MERGE_AS_UNSUPPORTED,
        MERGE_AS_UNSUPPORTED,
        "bot can't merge",
    ] {
        assert!(matches!(merge(), Err(Rejected { message, .. }) if message == want));
    }
    let m_raw = format!(
        r#"{{"pr_url":"{PR}","merge_method":"squash","expected_head":"abc","account":"bot"}}"#
    );
    assert_eq!(body_json(&api.writes()[0]), json_str(&m_raw));
    let before = json_str(
        r#"{"available":true,"provider":"github","capabilities":{"base_remote_selection":true},"workspace_base_remotes":[{"name":"origin","repository":"example/fork","selected":false},{"name":"upstream","repository":"example/app","selected":true}]}"#,
    );
    let mut after = before.clone();
    after["workspace_base_remotes"][0]["selected"] = Value::Bool(true);
    let conflict = after.to_string();
    after["workspace_base_remotes"][1]["selected"] = Value::Bool(false);
    let core = connected(RouteTransport::local());
    let api = core.transport();
    api.ok(INFO, before.to_string());
    api.queue_ok(
        "POST",
        &format!("{INFO}/preferences"),
        [before.to_string(), conflict, after.to_string()],
    );
    let set = |r, repo| run(core.set_pull_request_base_remote("conv_a", r, repo));
    assert!(matches!(
        set("origin", "example/other"),
        Err(InvalidInput { .. })
    ));
    set("upstream", "example/app").unwrap();
    assert_eq!(api.writes().len(), 0);
    assert!(matches!(
        set("origin", "example/fork"),
        Err(DeliveryUncertain { .. })
    ));
    assert!(matches!(
        set("origin", "example/fork"),
        Err(DeliveryUncertain { .. })
    ));
    assert!(set("origin", "example/fork").unwrap().base_remotes[0].selected);
    let mut owner_only = before.clone();
    owner_only["owner_only_changes"] = Value::Bool(true);
    let mut cap_off = before;
    cap_off["capabilities"]["base_remote_selection"] = Value::Bool(false);
    assert!(info(&owner_only).base_remotes.is_empty() && info(&cap_off).base_remotes.is_empty());
}
