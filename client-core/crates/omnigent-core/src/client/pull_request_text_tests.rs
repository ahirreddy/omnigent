//! A PR's commit activity, capabilities, accounts, text edits, attachments, and base remotes.

use super::TimelineEventKind::{Commit, ForcePush};
use super::{PullRequestCapabilities, PullRequestInfo};
use crate::client::pull_request_edits::{
    MERGE_AS_UNSUPPORTED, MergeMethod, PullRequestAttachment, attachment_problem,
};
use crate::client::test_support::prelude::*;
use SessionError::{DeliveryUncertain, InvalidInput, Rejected};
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
    let mut pref = with_timeline();
    pref["auth"]["selected_account"] = json!("bot");
    let core = core_local();
    core.transport()
        .queue_ok(
            "POST",
            &format!("{INFO}/details"),
            [
                r#"{"title":"New","body":"Body"}"#,
                r#"{"title":"New","body":" "}"#,
            ],
        )
        .on_ok("POST", &format!("{INFO}/preferences"), pref.to_string())
        .on_ok(
            "POST",
            &format!("{INFO}/attachments"),
            r#"{"url":"https://example.test/a.png","name":"a.png","content_type":"image/png"}"#,
        );
    let t1 = run(core.update_pull_request_details("conv_a", PR, Some(" New "), None)).unwrap();
    let t2 = run(core.update_pull_request_details("conv_a", PR, None, Some(""))).unwrap();
    let bad = run(core.update_pull_request_details("conv_a", PR, Some(" "), None));
    let acct = run(core.set_pull_request_account("conv_a", Some(PR), "bot")).unwrap();
    let att = PullRequestAttachment {
        url: "https://example.test/i".into(),
        name: "i.png".into(),
        content_type: "image/png".into(),
    };
    let up = run(core.upload_pull_request_attachment(
        "conv_a",
        PR,
        "shot \"1\".png",
        "image/png",
        b"PNG",
        "Bound",
    ))
    .unwrap();
    let req = core.transport().writes().pop().unwrap();
    let raw = String::from_utf8(req.body.as_ref().unwrap().clone()).unwrap();
    asserts! {
        pr.timeline_events.len() == 2 && pr.timeline_events[0].kind == Commit;
        pr.timeline_events[1].kind == ForcePush { previous_sha: Some("2222222bbbb".into()) } && got.capabilities.merge_as_account && !got.capabilities.line_counts;
        t1.title == "New" && t1.body.as_deref() == Some("Body");
        attachment_problem("a.pdf", "application/pdf", 1).is_some();
        raw.contains("filename=\"shot _1_.png\"") && raw.ends_with("--Bound--\r\n");
    }
    chk! { bad => Err(InvalidInput { .. }); }
    eqs! {
        (got.selected_account.as_deref(), info(&legacy).capabilities, t2.body, acct.selected_account.as_deref()) => (Some("ann"), want_caps, None, Some("bot"));
        (att.markdown("Screen [shot].png").as_str(), up.url.as_str(), header(&req, "Content-Type")) => ("![Screen shot](https://example.test/i)", "https://example.test/a.png", Some("multipart/form-data; boundary=Bound"));
    }
}

#[test]
fn merge_as_and_base_remote_map_errors_confirmation_and_capabilities() {
    let core = core_queue(
        "POST",
        &format!("{INFO}/merge-as"),
        [
            (200, "{}"),
            (404, r#"{"detail":"Not Found"}"#),
            (400, r#"{"detail":"unknown fs write op: github_merge_as"}"#),
            (422, r#"{"detail":"bot can't merge"}"#),
        ],
    );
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
    let before = json_str(
        r#"{"available":true,"provider":"github","capabilities":{"base_remote_selection":true},"workspace_base_remotes":[{"name":"origin","repository":"example/fork","selected":false},{"name":"upstream","repository":"example/app","selected":true}]}"#,
    );
    let mut after = before.clone();
    after["workspace_base_remotes"][0]["selected"] = Value::Bool(true);
    let conflict = after.to_string();
    after["workspace_base_remotes"][1]["selected"] = Value::Bool(false);
    let c2 = core_ok(INFO, before.to_string());
    c2.transport().queue_ok(
        "POST",
        &format!("{INFO}/preferences"),
        [before.to_string(), conflict, after.to_string()],
    );
    let set = |r, repo| run(c2.set_pull_request_base_remote("conv_a", r, repo));
    let inv = set("origin", "example/other");
    set("upstream", "example/app").unwrap();
    let noop_writes = c2.transport().writes().len();
    let (u1, u2, ok) = (
        set("origin", "example/fork"),
        set("origin", "example/fork"),
        set("origin", "example/fork").unwrap(),
    );
    let (mut owner_only, mut cap_off) = (before.clone(), before);
    (
        owner_only["owner_only_changes"],
        cap_off["capabilities"]["base_remote_selection"],
    ) = (json!(true), json!(false));
    asserts! { ok.base_remotes[0].selected; info(&owner_only).base_remotes.is_empty() && info(&cap_off).base_remotes.is_empty(); }
    chk! { inv => Err(InvalidInput { .. }); u1 => Err(DeliveryUncertain { .. }); u2 => Err(DeliveryUncertain { .. }); }
    eqs! {
        (body_json(&core.transport().writes()[0]), noop_writes) => (json!({"pr_url": PR, "merge_method": "squash", "expected_head": "abc", "account": "bot"}), 0);
    }
}
