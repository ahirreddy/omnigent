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
const CHANGES: &str = r#"{"object":"list","has_more":true,"total_count":5,"head_sha":"1111111111111111111111111111111111111111","base_sha":"2222222222222222222222222222222222222222","warning":"4 of 5 shown","data":[{"path":"src/new.rs","name":"new.rs","status":"renamed","lines_added":2,"lines_removed":1,"previous_path":"src/old.rs"},{"path":"README.md","name":"README.md","status":"created","lines_added":null,"lines_removed":null},{"path":"gone.txt","name":"gone.txt","status":"deleted","lines_added":0,"lines_removed":4},{"path":"x.py","name":"x.py","status":"modified","lines_added":1,"lines_removed":1}]}"#;
const COMMITS: &str = r#"{"object":"list","has_more":true,"data":[{"sha":"2222222222222222222222222222222222222222","title":"Add parser","author":"Ann","head_of":[{"number":41,"url":"https://github.com/o/r/pull/41","state":"OPEN"}]},{"sha":"1111111111111111111111111111111111111111","title":"","author":null}]}"#;

fn err<T>(r: Result<T, E>) -> E {
    r.err().unwrap()
}

fn assert_qs(req: &HttpRequest, spec: &str) {
    for pair in spec.split(' ') {
        let (k, v) = pair.split_once('=').unwrap();
        assert_eq!(query_value(req, k).as_deref(), Some(v), "{k}");
    }
}

#[test]
fn decodes_changed_files_commits_and_provider_info() {
    let ch = decode_changes(&json_str(CHANGES)).unwrap();
    assert!(ch.available && ch.has_more && ch.total_count == Some(5));
    assert!(ch.head_sha.as_deref() == Some(HEAD) && ch.base_sha.as_deref() == Some(BASE));
    let sts: Vec<_> = ch.files.iter().map(|f| f.status).collect();
    assert_eq!(sts, [St::Renamed, St::Created, St::Deleted, St::Modified]);
    assert_eq!(ch.files[0].previous_path.as_deref(), Some("src/old.rs"));
    assert!(ch.files[0].lines_added == Some(2) && ch.files[1].lines_added.is_none());
    assert!(decode_changes(&json_str(r#"{"data":[{"status":"modified"}]}"#)).is_err());

    let cm = decode_commits(&json_str(COMMITS)).unwrap();
    assert!(
        cm.has_more && cm.commits[0].title == "Add parser" && cm.commits[0].head_of[0].number == 41
    );
    assert_eq!(cm.commits[1].head_of, []);

    let raw = r#"{"available":true,"auth":{"authenticated":true},"repo":{"name_with_owner":"o/r"},"pr":{"number":7,"url":"https://github.com/o/r/pull/7","state":"OPEN","head_repository_url":"https://github.com/fork/r"}}"#;
    let mut base = json_str(raw);
    let leg = PullRequestInfo::from_value(&base).unwrap();
    assert_eq!(leg.provider.as_deref(), Some("github"));
    let hr = leg.pull_request.unwrap().head_repository_url;
    assert_eq!(hr.as_deref(), Some("https://github.com/fork/r"));
    base["provider"] = json!("gitlab");
    assert_eq!(
        PullRequestInfo::from_value(&base)
            .unwrap()
            .provider
            .as_deref(),
        Some("gitlab")
    );
    base["provider"] = json!(null);
    assert_eq!(PullRequestInfo::from_value(&base).unwrap().provider, None);
}

#[test]
fn changes_and_patch_pin_revision_and_handle_missing_workspace() {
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
    let get_ch = || run(c.pull_request_changes("conv_a", Some(PR), Some(REV))).unwrap();
    assert_eq!(get_ch().files.len(), 4);
    let missing = get_ch();
    assert!(!missing.available);
    assert_eq!(missing.files, []);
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
    let pinned_qs = format!("pr_url={PR} head_sha={HEAD} base_sha={BASE}");
    for r in &reads[..3] {
        assert_qs(r, &pinned_qs);
    }
    assert_eq!(query_value(reads[3], "head_sha"), None);
    assert_eq!(query_value(reads[3], "pr_url").as_deref(), Some(PR));
}

#[test]
fn file_contents_escapes_path_segments_and_rejects_bad_paths() {
    let path = format!("{GITHUB}/diff/src/a%20b/c%23d.rs");
    let body = r#"{"path":"src/a b/c#d.rs","before":"one\ntwo\n","after":null}"#;
    let c = core_ok(&path, body);
    let file = "src/a b/c#d.rs";
    let f = run(c.pull_request_file_contents(
        "conv_a",
        file,
        Some("main"),
        Some(PR),
        Some("src/old.rs"),
        Some(REV),
    ))
    .unwrap();
    assert!(f.before.as_deref() == Some("one\ntwo\n") && f.after.is_none());
    let req = c.transport().taken().pop().unwrap();
    let qs = format!("base=main previous_path=src/old.rs head_sha={HEAD} base_sha={BASE}");
    assert_qs(&req, &qs);
    let get = |p| run(c.pull_request_file_contents("conv_a", p, None, None, None, None));
    for bad in ["", "a/../b", "a//b", "./a"] {
        assert!(matches!(err(get(bad)), E::InvalidInput { .. }));
    }
}

#[test]
fn commit_and_compare_routes_handle_missing_server_support() {
    let nf = r#"{"detail":"Not Found"}"#;
    let sha_err = r#"{"detail":"full commit SHA"}"#;
    let patch = r#"{"patch":"diff --git a/x b/x\n"}"#;
    let cmp_ok = r#"{"patch":"","head_sha":"h"}"#;
    let g = |s: &str| format!("{GITHUB}/{s}");
    let t = RouteTransport::local();
    t.queue(
        "GET",
        &g("commits"),
        [(200, COMMITS), (404, nf), (400, sha_err)],
    );
    t.queue("GET", &g("commit-diff"), [(200, patch), (404, nf)]);
    t.queue("GET", &g("compare-diff"), [(200, cmp_ok), (404, nf)]);
    let c = connected(t);
    let list = |sha| run(c.pull_request_commits("conv_a", PR, sha));
    assert_eq!(list(HEAD).unwrap().unwrap().commits.len(), 2);
    assert_eq!(list(HEAD), Ok(None));
    assert!(matches!(
        err(list("short")),
        E::Rejected { status: 400, .. }
    ));
    let cd = || run(c.pull_request_commit_diff("conv_a", PR, BASE));
    assert!(cd().unwrap().unwrap().patch.starts_with("diff --git") && cd() == Ok(None));
    let cmp = || run(c.pull_request_compare_diff("conv_a", PR, BASE, HEAD));
    assert_eq!(cmp().unwrap().head_sha.as_deref(), Some("h"));
    let e = err(cmp());
    assert!(matches!(e, E::Rejected { status: 404, message } if message == COMPARE_UNSUPPORTED));
    let reqs = c.transport().taken();
    let find = |route: &str| reqs.iter().find(|r| path_of(r) == g(route)).unwrap();
    assert_qs(find("commits"), &format!("head_sha={HEAD}"));
    assert_qs(find("commit-diff"), &format!("commit_sha={BASE}"));
    let cmp_qs = format!("from_sha={BASE} head_sha={HEAD} pr_url={PR}");
    assert_qs(find("compare-diff"), &cmp_qs);
}
