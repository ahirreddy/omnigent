//! Changed files, pinned patches, file contents, commits, and compare diffs.

use futures::executor::block_on;
use serde_json::json;

use super::PullRequestInfo;
use super::changes::{
    COMPARE_UNSUPPORTED, ChangedFileStatus, Revision, decode_changes, decode_commits,
};
use crate::client::SessionError;
use crate::client::test_support::{Reply, RouteTransport, connected, path_of, query_value};

const GITHUB: &str = "/v1/sessions/conv_a/resources/github";
const PR: &str = "https://github.com/o/r/pull/7";
const HEAD: &str = "1111111111111111111111111111111111111111";
const BASE: &str = "2222222222222222222222222222222222222222";

fn changes() -> String {
    json!({
        "object": "list", "has_more": true, "total_count": 5, "head_sha": HEAD, "base_sha": BASE,
        "warning": "4 of 5 shown",
        "data": [
            {"path": "src/new.rs", "name": "new.rs", "status": "renamed", "lines_added": 2, "lines_removed": 1, "previous_path": "src/old.rs"},
            {"path": "README.md", "name": "README.md", "status": "created", "lines_added": null, "lines_removed": null},
            {"path": "gone.txt", "name": "gone.txt", "status": "deleted", "lines_added": 0, "lines_removed": 4},
            {"path": "x.py", "name": "x.py", "status": "modified", "lines_added": 1, "lines_removed": 1}
        ]
    })
    .to_string()
}

fn commits() -> String {
    json!({"object": "list", "has_more": true, "data": [
        {"sha": BASE, "title": "Add parser", "author": "Ann", "head_of": [{"number": 41, "url": "https://github.com/o/r/pull/41", "state": "OPEN"}]},
        {"sha": HEAD, "title": "", "author": null}
    ]})
    .to_string()
}

#[test]
fn decodes_changed_files_commits_and_provider_info() {
    let changed = decode_changes(&serde_json::from_str(&changes()).unwrap()).unwrap();
    assert!(changed.available && changed.has_more && changed.total_count == Some(5));
    assert_eq!(
        (changed.head_sha.as_deref(), changed.base_sha.as_deref()),
        (Some(HEAD), Some(BASE))
    );
    assert_eq!(
        changed.files.iter().map(|f| f.status).collect::<Vec<_>>(),
        [
            ChangedFileStatus::Renamed,
            ChangedFileStatus::Created,
            ChangedFileStatus::Deleted,
            ChangedFileStatus::Modified
        ]
    );
    assert_eq!(
        (
            changed.files[0].previous_path.as_deref(),
            changed.files[0].lines_added,
            changed.files[1].lines_added
        ),
        (Some("src/old.rs"), Some(2), None)
    );
    assert!(decode_changes(&json!({"data": [{"status": "modified"}]})).is_err());

    let listed = decode_commits(&serde_json::from_str(&commits()).unwrap()).unwrap();
    assert!(listed.has_more && listed.commits[1].head_of.is_empty());
    assert_eq!(
        (
            listed.commits[0].title.as_str(),
            listed.commits[0].head_of[0].number
        ),
        ("Add parser", 41)
    );

    let mut base = json!({"available": true, "auth": {"authenticated": true}, "repo": {"name_with_owner": "o/r"},
        "pr": {"number": 7, "url": PR, "state": "OPEN", "head_repository_url": "https://github.com/fork/r"}});
    let legacy = PullRequestInfo::from_value(&base).unwrap();
    assert_eq!(legacy.provider.as_deref(), Some("github"));
    assert_eq!(
        legacy.pull_request.unwrap().head_repository_url.as_deref(),
        Some("https://github.com/fork/r")
    );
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
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        &format!("{GITHUB}/changes"),
        vec![
            Reply::json(200, changes()),
            Reply::json(404, r#"{"detail":"no fs"}"#),
        ],
    );
    transport.ok(
        &format!("{GITHUB}/diff"),
        json!({"patch": "diff --git a/x b/x\n", "head_sha": HEAD, "base_sha": BASE}).to_string(),
    );
    let core = connected(transport);
    let rev = Revision {
        base_sha: BASE,
        head_sha: HEAD,
    };
    assert_eq!(
        block_on(core.pull_request_changes("conv_a", Some(PR), Some(rev)))
            .unwrap()
            .files
            .len(),
        4
    );
    let missing = block_on(core.pull_request_changes("conv_a", Some(PR), Some(rev))).unwrap();
    assert!(!missing.available && missing.files.is_empty());
    let patch = block_on(core.pull_request_patch("conv_a", Some(PR), Some(rev))).unwrap();
    assert_eq!(
        (patch.head_sha.as_deref(), patch.base_sha.as_deref()),
        (Some(HEAD), Some(BASE))
    );
    // Missing base_sha leaves the read unpinned.
    block_on(core.pull_request_patch(
        "conv_a",
        Some(PR),
        Some(Revision {
            base_sha: "",
            head_sha: HEAD,
        }),
    ))
    .unwrap();

    let requests = core.transport().taken();
    let reads: Vec<_> = requests
        .iter()
        .filter(|r| path_of(r).starts_with(GITHUB))
        .collect();
    for read in &reads[..3] {
        assert_eq!(
            (
                query_value(read, "pr_url").as_deref(),
                query_value(read, "head_sha").as_deref(),
                query_value(read, "base_sha").as_deref()
            ),
            (Some(PR), Some(HEAD), Some(BASE))
        );
    }
    assert_eq!(
        (
            query_value(reads[3], "head_sha"),
            query_value(reads[3], "pr_url").as_deref()
        ),
        (None, Some(PR))
    );
}

#[test]
fn file_contents_escapes_path_segments_and_rejects_bad_paths() {
    let transport = RouteTransport::local();
    transport.ok(
        &format!("{GITHUB}/diff/src/a%20b/c%23d.rs"),
        r#"{"path":"src/a b/c#d.rs","before":"one\ntwo\n","after":null}"#,
    );
    let core = connected(transport);
    let rev = Revision {
        base_sha: BASE,
        head_sha: HEAD,
    };
    let contents = block_on(core.pull_request_file_contents(
        "conv_a",
        "src/a b/c#d.rs",
        Some("main"),
        Some(PR),
        Some("src/old.rs"),
        Some(rev),
    ))
    .unwrap();
    assert_eq!(
        (contents.before.as_deref(), contents.after),
        (Some("one\ntwo\n"), None)
    );
    let req = core.transport().taken().pop().unwrap();
    assert_eq!(
        (
            query_value(&req, "base").as_deref(),
            query_value(&req, "previous_path").as_deref(),
            query_value(&req, "head_sha").as_deref(),
            query_value(&req, "base_sha").as_deref()
        ),
        (Some("main"), Some("src/old.rs"), Some(HEAD), Some(BASE))
    );
    for refused in ["", "a/../b", "a//b", "./a"] {
        assert!(matches!(
            block_on(core.pull_request_file_contents("conv_a", refused, None, None, None, None)),
            Err(SessionError::InvalidInput { .. })
        ));
    }
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn commit_and_compare_routes_handle_missing_server_support() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        &format!("{GITHUB}/commits"),
        vec![
            Reply::json(200, commits()),
            Reply::json(404, r#"{"detail":"Not Found"}"#),
            Reply::json(400, r#"{"detail":"full commit SHA"}"#),
        ],
    );
    transport.enqueue(
        "GET",
        &format!("{GITHUB}/commit-diff"),
        vec![
            Reply::json(200, r#"{"patch":"diff --git a/x b/x\n"}"#),
            Reply::json(404, r#"{"detail":"Not Found"}"#),
        ],
    );
    transport.enqueue(
        "GET",
        &format!("{GITHUB}/compare-diff"),
        vec![
            Reply::json(200, r#"{"patch":"","head_sha":"h"}"#),
            Reply::json(404, r#"{"detail":"Not Found"}"#),
        ],
    );
    let core = connected(transport);

    assert_eq!(
        block_on(core.pull_request_commits("conv_a", PR, HEAD))
            .unwrap()
            .unwrap()
            .commits
            .len(),
        2
    );
    assert_eq!(
        block_on(core.pull_request_commits("conv_a", PR, HEAD)),
        Ok(None)
    );
    assert!(matches!(
        block_on(core.pull_request_commits("conv_a", PR, "short")),
        Err(SessionError::Rejected { status: 400, .. })
    ));
    assert!(
        block_on(core.pull_request_commit_diff("conv_a", PR, BASE))
            .unwrap()
            .unwrap()
            .patch
            .starts_with("diff --git")
    );
    assert_eq!(
        block_on(core.pull_request_commit_diff("conv_a", PR, BASE)),
        Ok(None)
    );
    assert_eq!(
        block_on(core.pull_request_compare_diff("conv_a", PR, BASE, HEAD))
            .unwrap()
            .head_sha
            .as_deref(),
        Some("h")
    );
    assert!(
        matches!(block_on(core.pull_request_compare_diff("conv_a", PR, BASE, HEAD)), Err(SessionError::Rejected { status: 404, message }) if message == COMPARE_UNSUPPORTED)
    );

    let requests = core.transport().taken();
    let find = |route: &str| {
        requests
            .iter()
            .find(|r| path_of(r) == format!("{GITHUB}/{route}"))
            .unwrap()
    };
    assert_eq!(
        (
            query_value(find("commits"), "head_sha").as_deref(),
            query_value(find("commit-diff"), "commit_sha").as_deref()
        ),
        (Some(HEAD), Some(BASE))
    );
    let compare = find("compare-diff");
    assert_eq!(
        (
            query_value(compare, "from_sha").as_deref(),
            query_value(compare, "head_sha").as_deref(),
            query_value(compare, "pr_url").as_deref()
        ),
        (Some(BASE), Some(HEAD), Some(PR))
    );
}
