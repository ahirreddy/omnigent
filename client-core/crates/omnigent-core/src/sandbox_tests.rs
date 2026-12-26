//! Sandbox repository, profile, listing, and fork branch rules.

use super::*;
use crate::testing::{asserts, eqs};
use serde_json::{Value, json};
fn repo(url: &str, branch: &str) -> SandboxRepo {
    SandboxRepo {
        url: url.into(),
        branch: branch.into(),
    }
}
fn parse(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap()
}

#[test]
fn validates_repo_urls_branches_workspaces_and_identities() {
    for good in [
        "https://github.com/org/repo",
        "git@github.com:org/repo.git",
        "  https://github.com/org/repo  ",
    ] {
        assert!(is_valid_sandbox_repo_url(good), "{good}");
    }
    for bad in [
        "",
        "http://github.com/org/repo",
        "https://u:t@github.com/org/repo",
        "https://github.com/org/repo#main",
        "https://github.com/org/..",
    ] {
        assert!(!is_valid_sandbox_repo_url(bad), "{bad}");
    }
    for bad in [
        "-x",
        "a..b",
        "a@{b",
        "a b",
        "0123456789abcdef0123456789abcdef01234567",
    ] {
        assert!(!is_valid_sandbox_branch(bad), "{bad}");
    }
    let long = format!("https://g.com/o/{}", "r".repeat(240));
    let sel = [repo("https://github.com/org/repo", "")];
    let two = [
        repo("https://g.com/o/a", ""),
        repo("https://g.com/o/b", "dev"),
    ];
    eqs! {
        compose_sandbox_workspace(" https://g.com/o/r ", " main ").as_deref() => Some("https://g.com/o/r#main");
        split_sandbox_workspace("https://g.com/o/r#a#b") => repo("https://g.com/o/r", "a#b");
        sandbox_branch_problem(&long, "branch-name").as_deref() => Some(WORKSPACE_LENGTH_MESSAGE);
        derive_repo_name("https://github.com/org/repo.git/").as_deref() => Some("repo");
        repo_identity("git@github.com:Org/Repo.git") => repo_identity("https://github.com/org/repo/");
        sandbox_option_label(Some("e2b")) => "E2B Sandbox";
    }
    asserts! {
        is_valid_sandbox_branch(""); is_valid_sandbox_branch("feature/one"); fits_sandbox_workspace(&long, ""); !fits_sandbox_workspace(&long, "branch-name");
        sandbox_url_problem("git@github.com:ORG/repo.git", &sel).unwrap().contains("already selected");
        sandbox_repos_problem(&two, 1).unwrap().contains("at most 1 repository.");
    }
}

#[test]
fn profile_pages_github_listings_and_fork_branches() {
    let page = SandboxProfilePage::from_value(&parse(r#"{"profiles":[{"id":"p1","name":"GPU","provider":"modal","revision":"r1"},{"id":"p2","name":"Other","provider":"e2b","revision":"r9"}],"managed_providers":["modal"],"next_cursor":"c2","default_profile_ids":{"modal":"p1"}}"#), "modal").unwrap();
    let empty = SandboxProfilePage {
        managed_providers: vec!["modal".into()],
        ..SandboxProfilePage::default()
    };
    let gh_raw = r#"{"connected":true,"truncated":true,"repos":[{"full_name":"org/app","clone_url":null,"default_branch":"main","private":true}]}"#;
    let orig = [
        repo("https://g.com/o/a", "main"),
        repo("https://g.com/o/b", ""),
        repo("https://g.com/o/c", "dev"),
        repo("https://g.com/o/e", "release"),
    ];
    let live = parse(
        r#"{"repositories":[{"url":"https://g.com/o/a","branch":"feature","pushed":true},{"url":"https://g.com/o/b","branch":"local-only","pushed":false},{"url":"https://g.com/o/c","branch":"bad name","pushed":true},{"url":"https://g.com/o/e","branch":"unpushed","pushed":false}]}"#,
    );
    let forked = fork_sandbox_repos(&orig, &repository_branches(&live).unwrap());
    eqs! {
        (page.profiles.len(), page.has_more, page.default_profile_id.as_deref()) => (1, true, Some("p1"));
        sandbox_profile_problem(&page, "modal", Some(&page.profiles[0])) => None;
        GithubRepoList::from_value(&parse(gh_raw)).unwrap().repos[0].clone_url => "https://github.com/org/app.git";
        GithubRepoList::from_value(&json!({"connected": false, "repos": [{"full_name": "x/y"}]})).unwrap().repos => [];
        forked.repos.iter().map(|r| r.branch.as_str()).collect::<Vec<_>>() => ["feature", "", "dev", "release"];
    }
    asserts! {
        sandbox_profile_problem(&page, "modal", None).is_some();
        sandbox_profile_problem(&empty, "modal", None).unwrap().contains("No sandbox profiles");
        SandboxProfilePage::from_value(&parse(r#"{"profiles":[{"id":1}]}"#), "modal").is_err();
        forked.notes[0].note.ends_with("Using the default branch."); forked.notes[1].note.ends_with("Using release.");
    }
}
