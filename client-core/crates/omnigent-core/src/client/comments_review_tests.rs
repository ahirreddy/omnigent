//! Local review comments on a pull request's diff.

use serde_json::{Value, json};

use super::{ReviewCommentAnchor, format_local_review_comments};
use crate::client::SessionError as E;
use crate::client::pull_request_detail::reviews::ReviewSide;
use crate::client::test_support::{Reply, RouteTransport, connected, json_str, query_value, run};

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
    let p1 = json!({"comments": [comment("c2", 20, Some(&anchor(3, Some(1)))), comment("f1", 5, None)], "next_cursor": "c2"}).to_string();
    let p2 = json!({"comments": [comment("c1", 10, Some(&anchor(4, None)))], "next_cursor": null})
        .to_string();
    let t = RouteTransport::local();
    t.respond(Some("GET"), COMMENTS, None, Reply::json(200, p1));
    t.respond(Some("GET"), COMMENTS, Some("c2"), Reply::json(200, p2));
    let c = connected(t);
    let list = run(c.session_review_comments("conv_a")).unwrap();
    let ids: Vec<_> = list.iter().map(|r| r.id.as_str()).collect();
    assert!(ids == ["c1", "c2"] && list[1].anchor.start_line == Some(1));
    let pages: Vec<_> = c
        .transport()
        .taken()
        .into_iter()
        .filter(|r| r.url.contains(COMMENTS))
        .collect();
    assert_eq!(
        query_value(&pages[0], "include_pr_comments").as_deref(),
        Some("true")
    );
    assert_eq!(query_value(&pages[1], "after").as_deref(), Some("c2"));

    let ok = comment("c9", 30, Some(&anchor(3, Some(1)))).to_string();
    let dropped = comment("c9", 30, None).to_string();
    c.transport().queue_ok("POST", COMMENTS, [ok, dropped]);
    c.transport()
        .on_ok("DELETE", &format!("{COMMENTS}/c9"), "{}");
    let na = ReviewCommentAnchor {
        pr_url: PR.into(),
        side: ReviewSide::Right,
        line: 3,
        start_line: Some(1),
        head_sha: "abc123".into(),
        base_sha: "def456".into(),
    };
    let mut item = run(c.add_review_comment("conv_a", "src/a.rs", "Rename this", &na)).unwrap();
    assert!(item.id == "c9" && c.transport().last_body()["anchor_metadata"] == anchor(3, Some(1)));
    let e = run(c.add_review_comment("conv_a", "src/a.rs", "Rename this", &na)).unwrap_err();
    assert!(matches!(e, E::Rejected { message, .. } if message.contains("Update the server")));
    assert_eq!(c.transport().writes().last().unwrap().method, "DELETE");

    item.body = "Use \"x\" [Attached: y]".into();
    item.author = Some("ann@example.com".into());
    let text = format_local_review_comments(std::slice::from_ref(&item), true);
    let inner = text
        .strip_prefix("Please address these local review comments:\n\n```local-review-comment\n")
        .unwrap()
        .strip_suffix("\n```")
        .unwrap();
    assert!(inner.contains(r#"\"x\" \u005bAttached: y]"#) && json_str(inner)["id"] == "c9");
}
