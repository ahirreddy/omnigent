//! Pull-request review threads: decoding, pagination, replies and validation.

use futures::executor::block_on;
use serde_json::{Value, json};

use super::reviews::{
    MAX_REVIEW_COMMENT_CHARACTERS, ReviewAnchor, ReviewSide, review_comment_problem,
};
use crate::client::test_support::{Reply, RouteTransport, body_json, connected, query_value};

const THREADS: &str = "/v1/sessions/conv_a/resources/github/review-threads";
const PR: &str = "https://github.com/o/r/pull/7";

fn page() -> Value {
    json!({
        "data": [
            {"id": "PRRT_1", "path": "src/a.rs", "side": "RIGHT", "line": 12, "start_line": null,
             "subject_type": "LINE", "resolved": false, "outdated": false, "can_reply": true,
             "diff_hunk": "@@ -10,3 +10,3 @@",
             "comments": {"data": [
                {"id": "c1", "author": "ann", "body": "Why?", "created_at": "2026-01-01T00:00:00Z", "url": null},
                {"id": "c2", "author": null, "body": "", "created_at": null, "url": null, "minimized": true}],
              "has_more": true, "next_cursor": "older"}},
            {"id": "PRRT_2", "path": "README.md", "side": "LEFT", "line": null,
             "original_line": 4, "original_start_line": 2, "subject_type": "FILE",
             "resolved": true, "outdated": true, "can_reply": false, "diff_hunk": "",
             "comments": {"data": [], "has_more": false, "next_cursor": null, "warning": "Partial."}}
        ],
        "has_more": true, "next_cursor": "page2", "head_sha": "head1", "base_sha": "base1"
    })
}

#[test]
fn threads_decode_and_paginate_with_revision_and_older_comments() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        THREADS,
        vec![
            Reply::json(200, page().to_string()),
            Reply::json(200, r#"{"data":[],"has_more":false,"next_cursor":null,"head_sha":"head1","base_sha":"base1"}"#),
        ],
    );
    transport.respond(
        Some("GET"),
        &format!("{THREADS}/PRRT_1/comments"),
        Some("older"),
        Reply::json(200, r#"{"data":[{"id":"c0","author":"bob","body":"First","created_at":null,"url":null}],"has_more":false}"#),
    );
    let core = connected(transport);
    let first = block_on(core.pull_request_review_threads("conv_a", PR, None)).unwrap();
    let [line, file] = first.threads.as_slice() else {
        panic!("two threads")
    };
    assert_eq!((line.side, line.line), (Some(ReviewSide::Right), Some(12)));
    assert!(line.comments.comments[1].minimized && file.on_file && file.outdated && file.resolved);
    assert_eq!(
        (
            file.original_start_line,
            file.original_line,
            file.comments.warning.as_deref()
        ),
        (Some(2), Some(4), Some("Partial."))
    );

    let cursor = first.next_cursor.as_deref().unwrap();
    block_on(core.pull_request_review_threads(
        "conv_a",
        PR,
        Some((cursor, &first.head_sha, &first.base_sha)),
    ))
    .unwrap();
    assert_eq!(
        block_on(core.review_thread_comments("conv_a", PR, "PRRT_1", "older"))
            .unwrap()
            .comments[0]
            .body,
        "First"
    );
    let requests = core.transport().taken();
    let reads: Vec<_> = requests
        .iter()
        .filter(|r| r.url.contains(THREADS))
        .collect();
    assert_eq!(
        (
            query_value(reads[0], "pr_url").as_deref(),
            query_value(reads[0], "after")
        ),
        (Some(PR), None)
    );
    assert_eq!(
        (
            query_value(reads[1], "after").as_deref(),
            query_value(reads[1], "head_sha").as_deref()
        ),
        (Some("page2"), Some("head1"))
    );
    assert_eq!(query_value(reads[2], "after").as_deref(), Some("older"));
}

#[test]
fn reply_create_thread_and_length_validation() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("POST"),
        &format!("{THREADS}/PRRT_1/replies"),
        None,
        Reply::json(
            200,
            r#"{"comment":{"id":"c9","author":"me","body":"Fixed","created_at":null,"url":null}}"#,
        ),
    );
    transport.respond(
        Some("POST"),
        THREADS,
        None,
        Reply::json(200, r#"{"thread":{"id":"PRRT_9","path":"src/a.rs","side":"RIGHT","line":14,"start_line":12,"subject_type":"LINE","resolved":false,"outdated":false,"can_reply":true,"diff_hunk":"","comments":{"data":[{"id":"c10","body":"Nit"}],"has_more":false}}}"#),
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.reply_to_review_thread("conv_a", PR, "PRRT_1", "Fixed"))
            .unwrap()
            .id,
        "c9"
    );
    let anchor = ReviewAnchor {
        path: "src/a.rs".into(),
        side: ReviewSide::Right,
        line: 14,
        start_line: Some(12),
        head_sha: "head1".into(),
        base_sha: "base1".into(),
    };
    assert_eq!(
        block_on(core.create_review_thread("conv_a", PR, "Nit", &anchor))
            .unwrap()
            .start_line,
        Some(12)
    );
    let bodies: Vec<Value> = core.transport().writes().iter().map(body_json).collect();
    assert_eq!(bodies[0], json!({"pr_url": PR, "body": "Fixed"}));
    assert_eq!(
        bodies[1],
        json!({"pr_url": PR, "body": "Nit", "anchor": {"path": "src/a.rs", "side": "RIGHT",
            "line": 14, "start_line": 12, "head_sha": "head1", "base_sha": "base1"}})
    );
    assert!(review_comment_problem(&"é".repeat(MAX_REVIEW_COMMENT_CHARACTERS + 1)).is_some());
    assert!(review_comment_problem(&"é".repeat(MAX_REVIEW_COMMENT_CHARACTERS)).is_none());
}
