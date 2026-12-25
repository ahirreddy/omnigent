//! Local review comments on a pull request's diff.

use super::{ReviewCommentAnchor, format_local_review_comments};
use crate::client::pull_request_detail::reviews::ReviewSide;
use crate::client::test_support::prelude::*;
const COMMENTS: &str = "/v1/sessions/conv_a/comments";
const PR: &str = "https://github.com/o/r/pull/7";
fn anchor(line: u64, start_line: Option<u64>) -> Value {
    json!({"pr_url": PR, "side": "RIGHT", "line": line, "start_line": start_line, "head_sha": "abc123", "base_sha": "def456"})
}
fn comment(id: &str, created_at: i64, anchor: Option<&Value>) -> Value {
    json!({"id": id, "conversation_id": "conv_a", "path": "src/a.rs", "start_index": 0, "end_index": 0, "body": "Rename this", "status": "draft", "created_at": created_at, "updated_at": 5_000_000, "anchor_content": null, "created_by": null, "anchor_metadata": anchor})
}

#[test]
fn review_comments_paginate_persist_rollback_and_format() {
    let t = RouteTransport::local();
    t.respond(Some("GET"), COMMENTS, None, Reply::json(200, json!({"comments": [comment("c2", 20, Some(&anchor(3, Some(1)))), comment("f1", 5, None)], "next_cursor": "c2"}).to_string()))
     .respond(Some("GET"), COMMENTS, Some("c2"), Reply::json(200, json!({"comments": [comment("c1", 10, Some(&anchor(4, None)))], "next_cursor": null}).to_string()))
     .queue_ok("POST", COMMENTS, [comment("c9", 30, Some(&anchor(3, Some(1)))).to_string(), comment("c9", 30, None).to_string()])
     .on_ok("DELETE", &format!("{COMMENTS}/c9"), "{}");
    let c = connected(t);
    let list = run(c.session_review_comments("conv_a")).unwrap();
    let pages: Vec<_> = c
        .transport()
        .taken()
        .into_iter()
        .filter(|r| r.url.contains(COMMENTS))
        .collect();
    let na = ReviewCommentAnchor {
        pr_url: PR.into(),
        side: ReviewSide::Right,
        line: 3,
        start_line: Some(1),
        head_sha: "abc123".into(),
        base_sha: "def456".into(),
    };
    let mut item = run(c.add_review_comment("conv_a", "src/a.rs", "Rename this", &na)).unwrap();
    let last_anchor = c.transport().last_body()["anchor_metadata"].clone();
    let err = run(c.add_review_comment("conv_a", "src/a.rs", "Rename this", &na)).unwrap_err();
    (item.body, item.author) = (
        "Use \"x\" [Attached: y]".into(),
        Some("ann@example.com".into()),
    );
    let text = format_local_review_comments(std::slice::from_ref(&item), true);
    let inner = text
        .strip_prefix("Please address these local review comments:\n\n```local-review-comment\n")
        .unwrap()
        .strip_suffix("\n```")
        .unwrap();
    asserts! { inner.contains(r#"\"x\" \u005bAttached: y]"#) && json_str(inner)["id"] == "c9"; }
    chk! { err => SessionError::Rejected { message, .. } if message.contains("Update the server"); }
    eqs! {
        (list.iter().map(|r| r.id.as_str()).collect::<Vec<_>>(), list[1].anchor.start_line) => (vec!["c1", "c2"], Some(1));
        (query_value(&pages[0], "include_pr_comments").as_deref(), query_value(&pages[1], "after").as_deref()) => (Some("true"), Some("c2"));
        (item.id.as_str(), last_anchor, c.transport().writes().last().unwrap().method.as_str()) => ("c9", anchor(3, Some(1)), "DELETE");
    }
}
