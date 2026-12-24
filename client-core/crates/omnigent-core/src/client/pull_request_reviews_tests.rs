//! Pull-request review threads: decoding, pagination, replies and validation.

use serde_json::Value;

use super::reviews::{
    MAX_REVIEW_COMMENT_CHARACTERS, ReviewAnchor, ReviewSide, review_comment_problem,
};
use crate::client::test_support::{Reply, RouteTransport, connected, json_str, query_value, run};

const THREADS: &str = "/v1/sessions/conv_a/resources/github/review-threads";
const PR: &str = "https://github.com/o/r/pull/7";

#[test]
fn threads_decode_paginate_reply_create_and_validate() {
    let page = r#"{"data":[{"id":"PRRT_1","path":"src/a.rs","side":"RIGHT","line":12,"start_line":null,"subject_type":"LINE","resolved":false,"outdated":false,"can_reply":true,"diff_hunk":"@@ -10,3 +10,3 @@","comments":{"data":[{"id":"c1","author":"ann","body":"Why?","created_at":"2026-01-01T00:00:00Z","url":null},{"id":"c2","author":null,"body":"","created_at":null,"url":null,"minimized":true}],"has_more":true,"next_cursor":"older"}},{"id":"PRRT_2","path":"README.md","side":"LEFT","line":null,"original_line":4,"original_start_line":2,"subject_type":"FILE","resolved":true,"outdated":true,"can_reply":false,"diff_hunk":"","comments":{"data":[],"has_more":false,"next_cursor":null,"warning":"Partial."}}],"has_more":true,"next_cursor":"page2","head_sha":"head1","base_sha":"base1"}"#;
    let empty =
        r#"{"data":[],"has_more":false,"next_cursor":null,"head_sha":"head1","base_sha":"base1"}"#;
    let older_b = r#"{"data":[{"id":"c0","author":"bob","body":"First","created_at":null,"url":null}],"has_more":false}"#;
    let reply =
        r#"{"comment":{"id":"c9","author":"me","body":"Fixed","created_at":null,"url":null}}"#;
    let created = r#"{"thread":{"id":"PRRT_9","path":"src/a.rs","side":"RIGHT","line":14,"start_line":12,"subject_type":"LINE","resolved":false,"outdated":false,"can_reply":true,"diff_hunk":"","comments":{"data":[{"id":"c10","body":"Nit"}],"has_more":false}}}"#;
    let t = RouteTransport::local();
    t.queue_ok("GET", THREADS, [page, empty]);
    let comments_p = format!("{THREADS}/PRRT_1/comments");
    t.respond(
        Some("GET"),
        &comments_p,
        Some("older"),
        Reply::json(200, older_b),
    );
    t.on_ok("POST", &format!("{THREADS}/PRRT_1/replies"), reply);
    t.on_ok("POST", THREADS, created);
    let c = connected(t);
    let first = run(c.pull_request_review_threads("conv_a", PR, None)).unwrap();
    let [line, file] = first.threads.as_slice() else {
        panic!("two threads")
    };
    assert!(line.side == Some(ReviewSide::Right) && line.line == Some(12));
    assert!(line.comments.comments[1].minimized && file.on_file && file.outdated && file.resolved);
    assert!(file.original_start_line == Some(2) && file.original_line == Some(4));
    assert_eq!(file.comments.warning.as_deref(), Some("Partial."));
    let cur = first.next_cursor.as_deref().unwrap();
    let next = Some((cur, first.head_sha.as_str(), first.base_sha.as_str()));
    run(c.pull_request_review_threads("conv_a", PR, next)).unwrap();
    let older_c = run(c.review_thread_comments("conv_a", PR, "PRRT_1", "older")).unwrap();
    assert_eq!(older_c.comments[0].body, "First");
    let reqs = c.transport().taken();
    let reads: Vec<_> = reqs.iter().filter(|r| r.url.contains(THREADS)).collect();
    let q = |i: usize, k| query_value(reads[i], k);
    assert!(q(0, "pr_url").as_deref() == Some(PR) && q(0, "after").is_none());
    assert_eq!(q(1, "after").as_deref(), Some("page2"));
    assert!(
        q(1, "head_sha").as_deref() == Some("head1") && q(2, "after").as_deref() == Some("older")
    );
    let rep = run(c.reply_to_review_thread("conv_a", PR, "PRRT_1", "Fixed")).unwrap();
    assert_eq!(rep.id, "c9");
    let anchor = ReviewAnchor {
        path: "src/a.rs".into(),
        side: ReviewSide::Right,
        line: 14,
        start_line: Some(12),
        head_sha: "head1".into(),
        base_sha: "base1".into(),
    };
    let cr = run(c.create_review_thread("conv_a", PR, "Nit", &anchor)).unwrap();
    assert_eq!(cr.start_line, Some(12));
    let want = r#"[{"pr_url":"https://github.com/o/r/pull/7","body":"Fixed"},{"pr_url":"https://github.com/o/r/pull/7","body":"Nit","anchor":{"path":"src/a.rs","side":"RIGHT","line":14,"start_line":12,"head_sha":"head1","base_sha":"base1"}}]"#;
    assert_eq!(Value::Array(c.transport().write_bodies()), json_str(want));
    assert!(review_comment_problem(&"é".repeat(MAX_REVIEW_COMMENT_CHARACTERS + 1)).is_some());
    assert!(review_comment_problem(&"é".repeat(MAX_REVIEW_COMMENT_CHARACTERS)).is_none());
}
