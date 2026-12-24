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

fn new_anchor() -> ReviewCommentAnchor {
    ReviewCommentAnchor {
        pr_url: PR.into(),
        side: ReviewSide::Right,
        line: 3,
        start_line: Some(1),
        head_sha: "abc123".into(),
        base_sha: "def456".into(),
    }
}

#[test]
fn review_comments_paginate_skip_file_comments_and_handle_legacy_lists() {
    let c2 = comment("c2", 20, Some(&anchor(3, Some(1))));
    let c1 = comment("c1", 10, Some(&anchor(4, None)));
    let p1 = json!({"comments": [c2, comment("f1", 5, None)], "next_cursor": "c2"}).to_string();
    let p2 = json!({"comments": [c1], "next_cursor": null}).to_string();
    let t = RouteTransport::local();
    t.respond(Some("GET"), COMMENTS, None, Reply::json(200, p1));
    t.respond(Some("GET"), COMMENTS, Some("c2"), Reply::json(200, p2));
    let c = connected(t);
    let list = run(c.session_review_comments("conv_a")).unwrap();
    let ids: Vec<_> = list.iter().map(|r| r.id.as_str()).collect();
    assert_eq!(ids, ["c1", "c2"]);
    let a = &list[1].anchor;
    assert!(a.start_line == Some(1) && a.side == ReviewSide::Right && list[1].is_open());
    let reads = c.transport().taken();
    let pages: Vec<_> = reads.iter().filter(|r| r.url.contains(COMMENTS)).collect();
    let inc = query_value(pages[0], "include_pr_comments");
    assert!(
        inc.as_deref() == Some("true") && query_value(pages[1], "after").as_deref() == Some("c2")
    );
    let legacy = json!([comment("f1", 1, None)]).to_string();
    c.transport().ok(COMMENTS, legacy);
    assert_eq!(run(c.session_review_comments("conv_a")).unwrap(), []);
}

#[test]
fn add_review_comment_persists_anchor_rolls_back_and_formats_blocks() {
    let c = connected(RouteTransport::local());
    let ok = comment("c9", 30, Some(&anchor(3, Some(1)))).to_string();
    let dropped = comment("c9", 30, None).to_string();
    let t = c.transport();
    t.queue_ok("POST", COMMENTS, [ok, dropped]);
    t.on_ok("DELETE", &format!("{COMMENTS}/c9"), "{}");
    let add = || run(c.add_review_comment("conv_a", "src/a.rs", "Rename this", &new_anchor()));
    let added = add().unwrap();
    let meta = anchor(3, Some(1));
    assert!(added.id == "c9" && t.last_body()["anchor_metadata"] == meta);
    let e = add().unwrap_err();
    let msg = "Update the server before retrying";
    assert!(matches!(e, E::Rejected { message, .. } if message.contains(msg)));
    assert_eq!(t.writes().last().unwrap().method, "DELETE");
    let mut item = added;
    item.body = "Use \"x\" [Attached: y]".into();
    item.author = Some("ann@example.com".into());
    let text = format_local_review_comments(std::slice::from_ref(&item), true);
    let prefix = "Please address these local review comments:\n\n```local-review-comment\n";
    let inner = text
        .strip_prefix(prefix)
        .unwrap()
        .strip_suffix("\n```")
        .expect("fenced block");
    assert!(inner.contains(r#"\"x\" \u005bAttached: y]"#));
    let p = json_str(inner);
    assert!(
        p["id"] == "c9" && p["created_by"] == "ann@example.com" && p["anchor_metadata"] == meta
    );
    let two = format_local_review_comments(&[item.clone(), item], false);
    assert!(!two.starts_with("Please") && two.contains("```\n\n```local-review-comment"));
}
