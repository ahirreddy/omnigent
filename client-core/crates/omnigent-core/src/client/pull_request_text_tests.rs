//! A PR's commit activity, capabilities, accounts, text edits, attachments, and base remotes.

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
    let raw = r#"{"available":true,"repo":{"name_with_owner":"o/r"},"auth":{"authenticated":true},"pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","head_sha":"def","base_sha":"abc","timeline_events":[{"id":"c1","kind":"commit","author":"ann","message":"Add sidebar","sha":"1111111aaaa"},{"id":"f1","kind":"force_push","previous_sha":"2222222bbbb"},{"id":"x1","kind":"renamed"}],"timeline_partial":true}}"#;
    json_str(raw)
}

#[test]
fn decodes_timeline_capabilities_and_accounts_with_legacy_defaults() {
    let mut body = with_timeline();
    let caps = r#"{"details_editing":true,"attachment_uploads":true,"review_threads":true,"review_thread_replies":true,"review_thread_creation":false,"commit_history":true,"line_counts":false,"linked_pr_diff":true,"account_switching":false,"base_remote_selection":false,"merge_as_account":true}"#;
    let auth = r#"{"authenticated":true,"selected_account":"ann","accounts":[{"login":"ann","active":false},{"login":"bot","active":true}]}"#;
    let disp = r#"{"display_name":"GitLab","request_name":"merge request"}"#;
    (body["capabilities"], body["auth"], body["provider_display"]) =
        (json_str(caps), json_str(auth), json_str(disp));

    let got = info(&body);
    let pr = got.pull_request.unwrap();
    assert!(pr.base_sha.as_deref() == Some("abc") && pr.timeline_partial);
    assert_eq!(pr.timeline_events.len(), 2);
    let fp = ForcePush {
        previous_sha: Some("2222222bbbb".into()),
    };
    assert!(pr.timeline_events[0].kind == Commit && pr.timeline_events[1].kind == fp);
    let c = got.capabilities;
    assert!(c.details_editing && c.merge_as_account && !c.line_counts);
    assert_eq!(got.selected_account.as_deref(), Some("ann"));
    assert_eq!(got.request_name.as_deref(), Some("merge request"));
    let logins: Vec<_> = got.accounts.iter().map(|a| a.login.as_str()).collect();
    assert_eq!(logins, ["ann", "bot"]);

    let mut legacy = with_timeline();
    legacy["auth"] = Value::Null;
    legacy["accounts"] = json_str(r#"[{"login":"old","active":true}]"#);
    legacy["selected_account"] = json_str(r#""old""#);
    let got = info(&legacy);
    let want = PullRequestCapabilities {
        line_counts: true,
        linked_pr_diff: true,
        account_switching: true,
        base_remote_selection: true,
        ..PullRequestCapabilities::default()
    };
    assert!(got.selected_account.as_deref() == Some("old") && got.capabilities == want);
}

#[test]
fn editing_details_preferences_and_attachments_send_expected_payloads() {
    let mut pref = with_timeline();
    pref["auth"]["selected_account"] = json_str(r#""bot""#);
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let details = [
        r#"{"title":"New","body":"Body"}"#,
        r#"{"title":"New","body":" "}"#,
    ];
    let up_ok = r#"{"url":"https://example.test/a.png","name":"a.png","content_type":"image/png"}"#;
    api.queue_ok("POST", &format!("{INFO}/details"), details);
    api.on_ok("POST", &format!("{INFO}/preferences"), pref.to_string());
    api.on_ok("POST", &format!("{INFO}/attachments"), up_ok);
    let edit = |t, b| run(core.update_pull_request_details("conv_a", PR, t, b));
    let text = edit(Some(" New "), None).unwrap();
    assert!(text.title == "New" && text.body.as_deref() == Some("Body"));
    assert_eq!(edit(None, Some("")).unwrap().body, None);
    for (t, b) in [(Some("  "), None), (None, None)] {
        assert!(matches!(edit(t, b), Err(InvalidInput { .. })));
    }
    let acct = |pr, who| run(core.set_pull_request_account("conv_a", pr, who)).unwrap();
    assert_eq!(
        acct(Some(PR), "bot").selected_account.as_deref(),
        Some("bot")
    );
    acct(None, "");
    let w1 = json_str(&format!(r#"{{"pr_url":"{PR}","title":"New"}}"#));
    let w2 = json_str(&format!(r#"{{"pr_url":"{PR}","body":""}}"#));
    let w3 = json_str(&format!(r#"{{"account":"bot","pr_url":"{PR}"}}"#));
    let w4 = json_str(r#"{"account":""}"#);
    assert_eq!(api.write_bodies(), [w1, w2, w3, w4]);
    assert!(attachment_problem("a.pdf", "application/pdf", 1).is_some());
    assert!(attachment_problem("", "image/png", 10 * 1024 * 1024 + 1).is_some());
    assert!(attachment_problem("clip.mov", "video/quicktime", 70 * 1024 * 1024).is_none());
    let mk = |ct: &str| PullRequestAttachment {
        url: "https://example.test/i".into(),
        name: "i.png".into(),
        content_type: ct.into(),
    };
    let img_md = mk("image/png").markdown("Screen [shot].png");
    let vid_md = mk("video/mp4").markdown("clip.mp4");
    assert_eq!(img_md, "![Screen shot](https://example.test/i)");
    assert_eq!(vid_md, "https://example.test/i");
    let up = core.upload_pull_request_attachment(
        "conv_a",
        PR,
        "shot \"1\".png",
        "image/png",
        b"PNGDATA",
        "Bound",
    );
    assert_eq!(run(up).unwrap().url, "https://example.test/a.png");
    let req = api.writes().pop().unwrap();
    let ct = header(&req, "Content-Type");
    assert_eq!(ct, Some("multipart/form-data; boundary=Bound"));
    let raw = String::from_utf8(req.body.unwrap()).unwrap();
    assert!(raw.contains("name=\"pr_url\"") && raw.contains("filename=\"shot _1_.png\""));
    assert!(raw.ends_with("--Bound--\r\n"));
}

#[test]
fn merge_as_and_base_remote_map_errors_confirmation_and_capabilities() {
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let e1 = r#"{"detail":"Not Found"}"#;
    let e2 = r#"{"detail":"unknown fs write op: github_merge_as"}"#;
    let e3 = r#"{"detail":"bot can't merge"}"#;
    let q = [(200, "{}"), (404, e1), (400, e2), (422, e3)];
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
    let raw = r#"{"available":true,"provider":"github","capabilities":{"base_remote_selection":true},"workspace_base_remotes":[{"name":"origin","repository":"example/fork","selected":false},{"name":"upstream","repository":"example/app","selected":true}]}"#;
    let before = json_str(raw);
    let mut after = before.clone();
    after["workspace_base_remotes"][0]["selected"] = Value::Bool(true);
    let conflict = after.to_string();
    after["workspace_base_remotes"][1]["selected"] = Value::Bool(false);
    let core = connected(RouteTransport::local());
    let api = core.transport();
    api.ok(INFO, before.to_string());
    let replies = [before.to_string(), conflict, after.to_string()];
    api.queue_ok("POST", &format!("{INFO}/preferences"), replies);
    let set = |r, repo| run(core.set_pull_request_base_remote("conv_a", r, repo));
    let bad_repo = set("origin", "example/other");
    assert!(matches!(bad_repo, Err(InvalidInput { .. })));
    set("upstream", "example/app").unwrap();
    assert_eq!(api.writes(), []);
    for _ in 0..2 {
        let res = set("origin", "example/fork");
        assert!(matches!(res, Err(DeliveryUncertain { .. })));
    }
    assert!(set("origin", "example/fork").unwrap().base_remotes[0].selected);
    let want = json_str(r#"{"remote":"origin"}"#);
    assert!(api.write_bodies().iter().all(|b| *b == want));
    let (mut owner_only, mut cap_off, mut legacy) = (before.clone(), before.clone(), before);
    owner_only["owner_only_changes"] = Value::Bool(true);
    cap_off["capabilities"]["base_remote_selection"] = Value::Bool(false);
    legacy.as_object_mut().unwrap().remove("capabilities");
    for denied in [owner_only, cap_off, legacy] {
        assert_eq!(info(&denied).base_remotes, []);
    }
}
