//! Changed files, pinned patches, file contents, commits, and compare diffs.

use serde_json::json;

use super::PullRequestInfo;
use super::changes::{
    COMPARE_UNSUPPORTED, ChangedFileStatus as St, Revision, decode_changes, decode_commits,
};
use crate::client::SessionError as E;
use crate::client::test_support::{
    RouteTransport, connected, core_ok, json_str, path_of, query_value, run,
};
use crate::http::HttpRequest;

const GITHUB: &str = "/v1/sessions/conv_a/resources/github";
const PR: &str = "https://github.com/o/r/pull/7";
const HEAD: &str = "1111111111111111111111111111111111111111";
const BASE: &str = "2222222222222222222222222222222222222222";
const REV: Revision<'static> = Revision {
    base_sha: BASE,
    head_sha: HEAD,
};
const CHANGES: &str = r#"{"object":"list","has_more":true,"total_count":5,"head_sha":"1111111111111111111111111111111111111111","base_sha":"2222222222222222222222222222222222222222","data":[{"path":"src/new.rs","name":"new.rs","status":"renamed","lines_added":2,"lines_removed":1,"previous_path":"src/old.rs"},{"path":"README.md","name":"README.md","status":"created"},{"path":"gone.txt","name":"gone.txt","status":"deleted","lines_added":0,"lines_removed":4},{"path":"x.py","name":"x.py","status":"modified","lines_added":1,"lines_removed":1}]}"#;
const COMMITS: &str = r#"{"object":"list","has_more":true,"data":[{"sha":"2222222222222222222222222222222222222222","title":"Add parser","author":"Ann","head_of":[{"number":41,"url":"https://github.com/o/r/pull/41","state":"OPEN"}]},{"sha":"1111111111111111111111111111111111111111","title":"","author":null}]}"#;

fn assert_qs(req: &HttpRequest, spec: &str) {
    for pair in spec.split(' ') {
        let (k, v) = pair.split_once('=').unwrap();
        assert_eq!(query_value(req, k).as_deref(), Some(v), "{k}");
    }
}

#[test]
fn decodes_changes_commits_and_pins_revisions() {
    let ch = decode_changes(&json_str(CHANGES)).unwrap();
    let sts: Vec<_> = ch.files.iter().map(|f| f.status).collect();
    assert_eq!(sts, [St::Renamed, St::Created, St::Deleted, St::Modified]);
    assert!(
        ch.files[0].previous_path.as_deref() == Some("src/old.rs") && ch.total_count == Some(5)
    );
    assert!(decode_changes(&json_str(r#"{"data":[{"status":"modified"}]}"#)).is_err());
    let cm = decode_commits(&json_str(COMMITS)).unwrap();
    assert!(cm.has_more && cm.commits[0].head_of[0].number == 41);
    let mut base = json_str(
        r#"{"available":true,"auth":{"authenticated":true},"repo":{"name_with_owner":"o/r"},"pr":{"number":7,"url":"https://github.com/o/r/pull/7","state":"OPEN","head_repository_url":"https://github.com/fork/r"}}"#,
    );
    let leg = PullRequestInfo::from_value(&base).unwrap();
    assert_eq!(leg.provider.as_deref(), Some("github"));
    base["provider"] = json!("gitlab");
    assert_eq!(
        PullRequestInfo::from_value(&base)
            .unwrap()
            .provider
            .as_deref(),
        Some("gitlab")
    );

    let t = RouteTransport::local();
    let diff =
        format!(r#"{{"patch":"diff --git a/x b/x\n","head_sha":"{HEAD}","base_sha":"{BASE}"}}"#);
    t.queue(
        "GET",
        &format!("{GITHUB}/changes"),
        [(200, CHANGES), (404, r#"{"detail":"no fs"}"#)],
    );
    t.ok(&format!("{GITHUB}/diff"), diff);
    let c = connected(t);
    assert_eq!(
        run(c.pull_request_changes("conv_a", Some(PR), Some(REV)))
            .unwrap()
            .files
            .len(),
        4
    );
    assert!(
        !run(c.pull_request_changes("conv_a", Some(PR), Some(REV)))
            .unwrap()
            .available
    );
    let p = run(c.pull_request_patch("conv_a", Some(PR), Some(REV))).unwrap();
    assert!(p.head_sha.as_deref() == Some(HEAD) && p.base_sha.as_deref() == Some(BASE));
    let unpinned = Revision {
        base_sha: "",
        head_sha: HEAD,
    };
    run(c.pull_request_patch("conv_a", Some(PR), Some(unpinned))).unwrap();
    let reqs = c.transport().taken();
    let reads: Vec<_> = reqs
        .iter()
        .filter(|r| path_of(r).starts_with(GITHUB))
        .collect();
    assert_qs(
        reads[0],
        &format!("pr_url={PR} head_sha={HEAD} base_sha={BASE}"),
    );
    assert_eq!(query_value(reads[3], "head_sha"), None);
}

#[test]
fn file_contents_commits_and_compare_routes() {
    let path = format!("{GITHUB}/diff/src/a%20b/c%23d.rs");
    let core = core_ok(
        &path,
        r#"{"path":"src/a b/c#d.rs","before":"one\n","after":null}"#,
    );
    let file = run(core.pull_request_file_contents(
        "conv_a",
        "src/a b/c#d.rs",
        Some("main"),
        Some(PR),
        Some("src/old.rs"),
        Some(REV),
    ))
    .unwrap();
    assert!(file.before.as_deref() == Some("one\n") && file.after.is_none());
    let req = core.transport().taken().pop().unwrap();
    assert_qs(
        &req,
        &format!("base=main previous_path=src/old.rs head_sha={HEAD} base_sha={BASE}"),
    );
    for bad in ["", "a/../b", "a//b"] {
        let res = run(core.pull_request_file_contents("conv_a", bad, None, None, None, None));
        assert!(matches!(res, Err(E::InvalidInput { .. })));
    }
    let nf = r#"{"detail":"Not Found"}"#;
    let route = |s: &str| format!("{GITHUB}/{s}");
    let tr = RouteTransport::local();
    tr.queue(
        "GET",
        &route("commits"),
        [(200, COMMITS), (404, nf), (400, r#"{"detail":"full SHA"}"#)],
    );
    tr.queue(
        "GET",
        &route("commit-diff"),
        [(200, r#"{"patch":"diff --git a/x b/x\n"}"#), (404, nf)],
    );
    tr.queue(
        "GET",
        &route("compare-diff"),
        [(200, r#"{"patch":"","head_sha":"h"}"#), (404, nf)],
    );
    let core = connected(tr);
    assert_eq!(
        run(core.pull_request_commits("conv_a", PR, HEAD))
            .unwrap()
            .unwrap()
            .commits
            .len(),
        2
    );
    assert_eq!(run(core.pull_request_commits("conv_a", PR, HEAD)), Ok(None));
    assert!(matches!(
        run(core.pull_request_commits("conv_a", PR, "short")),
        Err(E::Rejected { status: 400, .. })
    ));
    assert!(
        run(core.pull_request_commit_diff("conv_a", PR, BASE))
            .unwrap()
            .is_some()
    );
    assert_eq!(
        run(core.pull_request_commit_diff("conv_a", PR, BASE)),
        Ok(None)
    );
    assert_eq!(
        run(core.pull_request_compare_diff("conv_a", PR, BASE, HEAD))
            .unwrap()
            .head_sha
            .as_deref(),
        Some("h")
    );
    let err = run(core.pull_request_compare_diff("conv_a", PR, BASE, HEAD)).unwrap_err();
    assert!(matches!(err, E::Rejected { status: 404, message } if message == COMPARE_UNSUPPORTED));
}
