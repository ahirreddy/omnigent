//! A PR's commit activity, capabilities, accounts, text edits, attachments, and base remotes.

use futures::executor::block_on;
use serde_json::{Value, json};

use super::{PullRequestCapabilities, PullRequestInfo, TimelineEventKind};
use crate::client::SessionError;
use crate::client::pull_request_edits::{
    MERGE_AS_UNSUPPORTED, MergeMethod, PullRequestAttachment, attachment_problem,
};
use crate::client::test_support::{Reply, RouteTransport, body_json, connected, header};

const INFO: &str = "/v1/sessions/conv_a/resources/github";
const PR: &str = "https://github.com/o/r/pull/7";

fn info(body: &Value) -> PullRequestInfo {
    PullRequestInfo::from_value(body).unwrap()
}

fn with_timeline() -> Value {
    json!({
        "available": true, "repo": {"name_with_owner": "o/r"}, "auth": {"authenticated": true},
        "pr": {
            "number": 7, "title": "Fix", "state": "OPEN", "url": PR, "head_sha": "def", "base_sha": "abc",
            "timeline_events": [
                {"id": "c1", "kind": "commit", "author": "ann", "message": "Add sidebar", "sha": "1111111aaaa"},
                {"id": "f1", "kind": "force_push", "previous_sha": "2222222bbbb"},
                {"id": "x1", "kind": "renamed"}
            ], "timeline_partial": true
        }
    })
}

#[test]
fn decodes_timeline_capabilities_and_accounts_with_legacy_defaults() {
    let mut body = with_timeline();
    body["capabilities"] = json!({"details_editing": true, "attachment_uploads": true, "review_threads": true,
        "review_thread_replies": true, "review_thread_creation": false, "commit_history": true,
        "line_counts": false, "linked_pr_diff": true, "account_switching": false, "base_remote_selection": false, "merge_as_account": true});
    body["auth"] = json!({"authenticated": true, "selected_account": "ann",
        "accounts": [{"login": "ann", "active": false}, {"login": "bot", "active": true}]});
    body["provider_display"] = json!({"display_name": "GitLab", "request_name": "merge request"});

    let decoded = info(&body);
    let pr = decoded.pull_request.unwrap();
    assert_eq!(
        (
            pr.base_sha.as_deref(),
            pr.timeline_partial,
            pr.timeline_events.len()
        ),
        (Some("abc"), true, 2)
    );
    assert_eq!(pr.timeline_events[0].kind, TimelineEventKind::Commit);
    assert_eq!(
        pr.timeline_events[1].kind,
        TimelineEventKind::ForcePush {
            previous_sha: Some("2222222bbbb".to_owned())
        }
    );
    assert!(
        decoded.capabilities.details_editing
            && decoded.capabilities.merge_as_account
            && !decoded.capabilities.line_counts
    );
    assert_eq!(
        (
            decoded.selected_account.as_deref(),
            decoded.request_name.as_deref()
        ),
        (Some("ann"), Some("merge request"))
    );
    assert_eq!(
        decoded
            .accounts
            .iter()
            .map(|a| a.login.as_str())
            .collect::<Vec<_>>(),
        ["ann", "bot"]
    );

    let mut legacy = with_timeline();
    legacy["auth"] = Value::Null;
    legacy["accounts"] = json!([{"login": "old", "active": true}]);
    legacy["selected_account"] = json!("old");
    let decoded = info(&legacy);
    assert_eq!(decoded.selected_account.as_deref(), Some("old"));
    assert_eq!(
        decoded.capabilities,
        PullRequestCapabilities {
            line_counts: true,
            linked_pr_diff: true,
            account_switching: true,
            base_remote_selection: true,
            ..PullRequestCapabilities::default()
        }
    );
}

#[test]
fn editing_details_and_account_preferences_send_expected_bodies() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "POST",
        &format!("{INFO}/details"),
        vec![
            Reply::json(200, r#"{"title":"New","body":"Body"}"#),
            Reply::json(200, r#"{"title":"New","body":" "}"#),
        ],
    );
    let mut pref = with_timeline();
    pref["auth"]["selected_account"] = json!("bot");
    transport.respond(
        Some("POST"),
        &format!("{INFO}/preferences"),
        None,
        Reply::json(200, pref.to_string()),
    );
    let core = connected(transport);

    let text =
        block_on(core.update_pull_request_details("conv_a", PR, Some(" New "), None)).unwrap();
    assert_eq!(
        (text.title.as_str(), text.body.as_deref()),
        ("New", Some("Body"))
    );
    assert_eq!(
        block_on(core.update_pull_request_details("conv_a", PR, None, Some("")))
            .unwrap()
            .body,
        None
    );
    for (title, body) in [(Some("  "), None), (None, None)] {
        assert!(matches!(
            block_on(core.update_pull_request_details("conv_a", PR, title, body)),
            Err(SessionError::InvalidInput { .. })
        ));
    }
    assert_eq!(
        block_on(core.set_pull_request_account("conv_a", Some(PR), "bot"))
            .unwrap()
            .selected_account
            .as_deref(),
        Some("bot")
    );
    block_on(core.set_pull_request_account("conv_a", None, "")).unwrap();
    let bodies: Vec<Value> = core.transport().writes().iter().map(body_json).collect();
    assert_eq!(
        bodies,
        [
            json!({"pr_url": PR, "title": "New"}),
            json!({"pr_url": PR, "body": ""}),
            json!({"account": "bot", "pr_url": PR}),
            json!({"account": ""})
        ]
    );
}

#[test]
fn attachments_validate_embed_and_upload_as_multipart() {
    assert!(attachment_problem("a.pdf", "application/pdf", 1).is_some());
    assert!(attachment_problem("", "image/png", 10 * 1024 * 1024 + 1).is_some());
    assert!(attachment_problem("clip.mov", "video/quicktime", 70 * 1024 * 1024).is_none());
    let image = PullRequestAttachment {
        url: "https://example.test/i".to_owned(),
        name: "i.png".to_owned(),
        content_type: "image/png".to_owned(),
    };
    assert_eq!(
        image.markdown("Screen [shot].png"),
        "![Screen shot](https://example.test/i)"
    );
    assert_eq!(
        PullRequestAttachment {
            content_type: "video/mp4".to_owned(),
            ..image
        }
        .markdown("clip.mp4"),
        "https://example.test/i"
    );

    let transport = RouteTransport::local();
    transport.respond(
        Some("POST"),
        &format!("{INFO}/attachments"),
        None,
        Reply::json(
            200,
            r#"{"url":"https://example.test/a.png","name":"a.png","content_type":"image/png"}"#,
        ),
    );
    let core = connected(transport);
    let uploaded = block_on(core.upload_pull_request_attachment(
        "conv_a",
        PR,
        "shot \"1\".png",
        "image/png",
        b"PNGDATA",
        "Bound",
    ))
    .unwrap();
    assert_eq!(uploaded.url, "https://example.test/a.png");
    let writes = core.transport().writes();
    let req = &writes[0];
    assert_eq!(
        header(req, "Content-Type"),
        Some("multipart/form-data; boundary=Bound")
    );
    let body = String::from_utf8(req.body.clone().unwrap()).unwrap();
    assert!(
        body.contains("name=\"pr_url\"")
            && body.contains("filename=\"shot _1_.png\"")
            && body.ends_with("--Bound--\r\n")
    );
}

#[test]
fn merge_as_maps_unsupported_and_host_refusals() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "POST",
        &format!("{INFO}/merge-as"),
        vec![
            Reply::json(200, "{}"),
            Reply::json(404, r#"{"detail":"Not Found"}"#),
            Reply::json(400, r#"{"detail":"unknown fs write op: github_merge_as"}"#),
            Reply::json(422, r#"{"detail":"bot can't merge"}"#),
        ],
    );
    let core = connected(transport);
    let merge = || {
        block_on(core.merge_pull_request_as("conv_a", PR, MergeMethod::Squash, "abc", Some("bot")))
    };
    merge().unwrap();
    for _ in 0..2 {
        assert!(
            matches!(merge(), Err(SessionError::Rejected { message, .. }) if message == MERGE_AS_UNSUPPORTED)
        );
    }
    assert!(
        matches!(merge(), Err(SessionError::Rejected { message, .. }) if message == "bot can't merge")
    );
    assert_eq!(
        body_json(&core.transport().writes()[0]),
        json!({"pr_url": PR, "merge_method": "squash", "expected_head": "abc", "account": "bot"})
    );
}

#[test]
fn base_remote_validates_selection_confirmation_and_capabilities() {
    let before = json!({"available": true, "provider": "github", "capabilities": {"base_remote_selection": true},
        "workspace_base_remotes": [{"name": "origin", "repository": "example/fork", "selected": false},
                                   {"name": "upstream", "repository": "example/app", "selected": true}]});
    let mut after = before.clone();
    after["workspace_base_remotes"][0]["selected"] = json!(true);
    let conflicting = after.to_string();
    after["workspace_base_remotes"][1]["selected"] = json!(false);
    let transport = RouteTransport::local();
    transport.ok(INFO, before.to_string());
    transport.enqueue(
        "POST",
        &format!("{INFO}/preferences"),
        vec![
            Reply::json(200, before.to_string()),
            Reply::json(200, conflicting),
            Reply::json(200, after.to_string()),
        ],
    );
    let core = connected(transport);
    let change = |remote, repo| block_on(core.set_pull_request_base_remote("conv_a", remote, repo));
    assert!(matches!(
        change("origin", "example/other"),
        Err(SessionError::InvalidInput { .. })
    ));
    change("upstream", "example/app").unwrap();
    assert_eq!(core.transport().writes(), []);
    assert!(matches!(
        change("origin", "example/fork"),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert!(matches!(
        change("origin", "example/fork"),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert!(change("origin", "example/fork").unwrap().base_remotes[0].selected);
    assert!(
        core.transport()
            .writes()
            .iter()
            .all(|p| body_json(p) == json!({"remote": "origin"}))
    );

    let mut owner_only = before.clone();
    owner_only["owner_only_changes"] = json!(true);
    let mut cap_off = before.clone();
    cap_off["capabilities"]["base_remote_selection"] = json!(false);
    let mut legacy = before;
    legacy.as_object_mut().unwrap().remove("capabilities");
    for denied in [owner_only, cap_off, legacy] {
        assert_eq!(info(&denied).base_remotes, []);
    }
}
