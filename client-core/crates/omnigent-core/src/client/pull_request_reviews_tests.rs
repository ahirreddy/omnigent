//! Pull-request review threads: decoding, pagination, replies and validation.

use super::reviews::{
    MAX_REVIEW_COMMENT_CHARACTERS, ReviewAnchor, ReviewSide, review_comment_problem,
};
use crate::client::test_support::prelude::*;
const THREADS: &str = "/v1/sessions/conv_a/resources/github/review-threads";
const PR: &str = "https://github.com/o/r/pull/7";

#[test]
fn threads_decode_paginate_reply_create_and_validate() {
    let t = RouteTransport::local();
    t.queue_ok("GET", THREADS, [
        r#"{"data":[{"id":"PRRT_1","path":"src/a.rs","side":"RIGHT","line":12,"start_line":null,"subject_type":"LINE","resolved":false,"outdated":false,"can_reply":true,"diff_hunk":"@@ -10,3 +10,3 @@","comments":{"data":[{"id":"c1","author":"ann","body":"Why?","created_at":"2026-01-01T00:00:00Z","url":null},{"id":"c2","author":null,"body":"","created_at":null,"url":null,"minimized":true}],"has_more":true,"next_cursor":"older"}},{"id":"PRRT_2","path":"README.md","side":"LEFT","line":null,"original_line":4,"original_start_line":2,"subject_type":"FILE","resolved":true,"outdated":true,"can_reply":false,"diff_hunk":"","comments":{"data":[],"has_more":false,"next_cursor":null,"warning":"Partial."}}],"has_more":true,"next_cursor":"page2","head_sha":"head1","base_sha":"base1"}"#,
        r#"{"data":[],"has_more":false,"next_cursor":null,"head_sha":"head1","base_sha":"base1"}"#,
    ]).respond(Some("GET"), &format!("{THREADS}/PRRT_1/comments"), Some("older"), Reply::json(200, r#"{"data":[{"id":"c0","author":"bob","body":"First","created_at":null,"url":null}],"has_more":false}"#))
      .on_ok("POST", &format!("{THREADS}/PRRT_1/replies"), r#"{"comment":{"id":"c9","author":"me","body":"Fixed","created_at":null,"url":null}}"#)
      .on_ok("POST", THREADS, r#"{"thread":{"id":"PRRT_9","path":"src/a.rs","side":"RIGHT","line":14,"start_line":12,"subject_type":"LINE","resolved":false,"outdated":false,"can_reply":true,"diff_hunk":"","comments":{"data":[{"id":"c10","body":"Nit"}],"has_more":false}}}"#);
    let c = connected(t);
    let first = run(c.pull_request_review_threads("conv_a", PR, None)).unwrap();
    let [line, file] = first.threads.as_slice() else {
        panic!("two threads")
    };
    run(c.pull_request_review_threads(
        "conv_a",
        PR,
        Some((
            first.next_cursor.as_deref().unwrap(),
            first.head_sha.as_str(),
            first.base_sha.as_str(),
        )),
    ))
    .unwrap();
    let older_c = run(c.review_thread_comments("conv_a", PR, "PRRT_1", "older")).unwrap();
    let reqs = c.transport().taken();
    let reads: Vec<_> = reqs.iter().filter(|r| r.url.contains(THREADS)).collect();
    let q = |i: usize, k| query_value(reads[i], k);
    let rep = run(c.reply_to_review_thread("conv_a", PR, "PRRT_1", "Fixed")).unwrap();
    let cr = run(c.create_review_thread(
        "conv_a",
        PR,
        "Nit",
        &ReviewAnchor {
            path: "src/a.rs".into(),
            side: ReviewSide::Right,
            line: 14,
            start_line: Some(12),
            head_sha: "head1".into(),
            base_sha: "base1".into(),
        },
    ))
    .unwrap();
    asserts! {
        line.side == Some(ReviewSide::Right) && line.line == Some(12) && line.comments.comments[1].minimized;
        file.on_file && file.outdated && file.resolved && file.original_start_line == Some(2) && file.original_line == Some(4);
        review_comment_problem(&"é".repeat(MAX_REVIEW_COMMENT_CHARACTERS + 1)).is_some();
        review_comment_problem(&"é".repeat(MAX_REVIEW_COMMENT_CHARACTERS)).is_none();
    }
    eqs! {
        (file.comments.warning.as_deref(), older_c.comments[0].body.as_str(), rep.id.as_str(), cr.start_line) => (Some("Partial."), "First", "c9", Some(12));
        (q(0, "pr_url").as_deref(), q(0, "after"), q(1, "after").as_deref(), q(1, "head_sha").as_deref(), q(2, "after").as_deref()) => (Some(PR), None, Some("page2"), Some("head1"), Some("older"));
        Value::Array(c.transport().write_bodies()) => json!([{"pr_url":PR,"body":"Fixed"},{"pr_url":PR,"body":"Nit","anchor":{"path":"src/a.rs","side":"RIGHT","line":14,"start_line":12,"head_sha":"head1","base_sha":"base1"}}]);
    }
}
