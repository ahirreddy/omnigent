//! Local review comments on a pull request's diff.

use futures::executor::block_on;
use serde_json::{Value, json};

use super::{LocalReviewComment, ReviewCommentAnchor, format_local_review_comments};
use crate::client::SessionError;
use crate::client::pull_request_detail::reviews::ReviewSide;
use crate::client::test_support::{Reply, RouteTransport, body_json, connected, query_value};

const COMMENTS: &str = "/v1/sessions/conv_a/comments";
const PR: &str = "https://github.com/o/r/pull/7";

fn anchor(line: u64, start_line: Option<u64>) -> Value {
    json!({"pr_url": PR, "side": "RIGHT", "line": line, "start_line": start_line,
           "head_sha": "abc123", "base_sha": "def456"})
}

fn comment(id: &str, created_at: i64, anchor: Option<&Value>) -> Value {
    json!({"id": id, "conversation_id": "conv_a", "path": "src/a.rs", "start_index": 0,
           "end_index": 0, "body": "Rename this", "status": "draft", "created_at": created_at,
           "updated_at": 5_000_000, "anchor_content": null, "created_by": null, "anchor_metadata": anchor})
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
    let transport = RouteTransport::local();
    transport.respond(
        Some("GET"),
        COMMENTS,
        None,
        Reply::json(200, json!({"comments": [comment("c2", 20, Some(&anchor(3, Some(1)))), comment("f1", 5, None)], "next_cursor": "c2"}).to_string()),
    );
    transport.respond(
        Some("GET"),
        COMMENTS,
        Some("c2"),
        Reply::json(
            200,
            json!({"comments": [comment("c1", 10, Some(&anchor(4, None)))], "next_cursor": null})
                .to_string(),
        ),
    );
    let core = connected(transport);
    let comments = block_on(core.session_review_comments("conv_a")).unwrap();
    assert_eq!(
        comments.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(),
        ["c1", "c2"]
    );
    assert_eq!(
        (comments[1].anchor.start_line, comments[1].anchor.side),
        (Some(1), ReviewSide::Right)
    );
    assert!(comments[1].is_open());
    let reads = core.transport().taken();
    let pages: Vec<_> = reads.iter().filter(|r| r.url.contains(COMMENTS)).collect();
    assert_eq!(
        (
            query_value(pages[0], "include_pr_comments").as_deref(),
            query_value(pages[1], "after").as_deref()
        ),
        (Some("true"), Some("c2"))
    );

    core.transport()
        .ok(COMMENTS, json!([comment("f1", 1, None)]).to_string());
    assert_eq!(
        block_on(core.session_review_comments("conv_a")).unwrap(),
        []
    );
}

#[test]
fn add_review_comment_persists_anchor_rolls_back_and_formats_blocks() {
    let core = connected(RouteTransport::local());
    core.transport().enqueue(
        "POST",
        COMMENTS,
        vec![
            Reply::json(
                200,
                comment("c9", 30, Some(&anchor(3, Some(1)))).to_string(),
            ),
            Reply::json(200, comment("c9", 30, None).to_string()),
        ],
    );
    core.transport().respond(
        Some("DELETE"),
        &format!("{COMMENTS}/c9"),
        None,
        Reply::json(200, "{}"),
    );
    let added =
        block_on(core.add_review_comment("conv_a", "src/a.rs", "Rename this", &new_anchor()))
            .unwrap();
    assert_eq!(added.id, "c9");
    assert_eq!(
        body_json(&core.transport().writes()[0])["anchor_metadata"],
        anchor(3, Some(1))
    );

    // A server that drops anchor_metadata has its orphaned file comment deleted.
    assert!(matches!(
        block_on(core.add_review_comment("conv_a", "src/a.rs", "Rename this", &new_anchor())),
        Err(SessionError::Rejected { message, .. }) if message.contains("Update the server before retrying")
    ));
    assert_eq!(core.transport().writes().last().unwrap().method, "DELETE");

    let item = LocalReviewComment {
        body: "Use \"x\" [Attached: y]".into(),
        author: Some("ann@example.com".into()),
        ..added
    };
    let text = format_local_review_comments(std::slice::from_ref(&item), true);
    let inner = text
        .strip_prefix("Please address these local review comments:\n\n```local-review-comment\n")
        .and_then(|rest| rest.strip_suffix("\n```"))
        .expect("fenced block");
    assert!(inner.contains(r#"\"x\" \u005bAttached: y]"#));
    let parsed: Value = serde_json::from_str(inner).unwrap();
    assert_eq!(
        (parsed["id"].as_str(), parsed["created_by"].as_str()),
        (Some("c9"), Some("ann@example.com"))
    );
    assert_eq!(parsed["anchor_metadata"], anchor(3, Some(1)));

    let two = format_local_review_comments(&[item.clone(), item], false);
    assert!(!two.starts_with("Please") && two.contains("```\n\n```local-review-comment"));
}
