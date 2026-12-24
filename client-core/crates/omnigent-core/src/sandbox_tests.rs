//! Sandbox repository, profile, listing, and fork branch rules.

use serde_json::json;

use super::*;

fn repo(url: &str, branch: &str) -> SandboxRepo {
    SandboxRepo {
        url: url.into(),
        branch: branch.into(),
    }
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn validates_repo_urls_branches_workspaces_and_identities() {
    for good in [
        "https://github.com/org/repo",
        "https://gitlab.example.com//g/s/r",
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
        "git@github.com/org/repo",
        "https://github.com/org/..",
    ] {
        assert!(!is_valid_sandbox_repo_url(bad), "{bad}");
    }
    assert!(is_valid_sandbox_branch("") && is_valid_sandbox_branch("feature/one"));
    for bad in [
        "-x",
        "/x",
        "x/",
        "x.",
        "a..b",
        "a@{b",
        "a b",
        "0123456789abcdef0123456789abcdef01234567",
    ] {
        assert!(!is_valid_sandbox_branch(bad), "{bad}");
    }

    assert_eq!(
        compose_sandbox_workspace(" https://g.com/o/r ", " main "),
        Some("https://g.com/o/r#main".to_owned())
    );
    assert_eq!(
        split_sandbox_workspace("https://g.com/o/r#a#b"),
        repo("https://g.com/o/r", "a#b")
    );
    assert_eq!(
        compose_sandbox_workspaces(&[repo("https://g.com/o/a", ""), repo(" ", "x")]),
        ["https://g.com/o/a"]
    );
    let long = format!("https://g.com/o/{}", "r".repeat(240));
    assert!(fits_sandbox_workspace(&long, "") && !fits_sandbox_workspace(&long, "branch-name"));
    assert_eq!(
        sandbox_branch_problem(&long, "branch-name").as_deref(),
        Some(WORKSPACE_LENGTH_MESSAGE)
    );
    assert_eq!(
        sandbox_url_problem(
            &format!("https://github.com/o/{}.git", "x".repeat(4096)),
            &[]
        )
        .as_deref(),
        Some(WORKSPACE_LENGTH_MESSAGE)
    );

    assert_eq!(
        derive_repo_name("https://github.com/org/repo.git/").as_deref(),
        Some("repo")
    );
    assert_eq!(
        repo_identity("git@github.com:Org/Repo.git"),
        repo_identity("https://github.com/org/repo/")
    );
    let selected = [repo("https://github.com/org/repo", "")];
    assert!(
        sandbox_url_problem("git@github.com:ORG/repo.git", &selected)
            .unwrap()
            .contains("already selected")
    );
    assert_eq!(
        sandbox_url_problem("https://github.com/org/other", &selected),
        None
    );

    let two = [
        repo("https://g.com/o/a", ""),
        repo("https://g.com/o/b", "dev"),
    ];
    assert_eq!(sandbox_repos_problem(&two, MAX_SANDBOX_REPOS), None);
    assert!(
        sandbox_repos_problem(&two, 1)
            .unwrap()
            .contains("at most 1 repository.")
    );
    assert_eq!(
        sandbox_repos_problem(&[repo("https://g.com/o/a", "a b")], 1).as_deref(),
        Some(INVALID_BRANCH_MESSAGE)
    );
    assert_eq!(sandbox_option_label(None), "New Sandbox");
    assert_eq!(sandbox_option_label(Some("e2b")), "E2B Sandbox");
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn profile_pages_github_listings_and_fork_branch_resolution() {
    let page = SandboxProfilePage::from_value(
        &json!({
            "profiles": [
                {"id": "p1", "name": "GPU", "description": "A100", "provider": "modal", "revision": "r1"},
                {"id": "p2", "name": "Other", "provider": "e2b", "revision": "r9"}
            ],
            "managed_providers": ["modal"],
            "next_cursor": "c2",
            "default_profile_ids": {"modal": "p1", "e2b": "p2"}
        }),
        "modal",
    )
    .unwrap();
    assert_eq!(
        (
            page.profiles.len(),
            page.has_more,
            page.default_profile_id.as_deref()
        ),
        (1, true, Some("p1"))
    );
    assert_eq!(
        sandbox_profile_problem(&page, "modal", None).as_deref(),
        Some("Choose a sandbox profile to continue.")
    );
    assert_eq!(
        sandbox_profile_problem(&page, "modal", Some(&page.profiles[0])),
        None
    );
    assert_eq!(sandbox_profile_problem(&page, "e2b", None), None);
    let empty = SandboxProfilePage {
        managed_providers: vec!["modal".into()],
        ..SandboxProfilePage::default()
    };
    assert_eq!(
        sandbox_profile_problem(&empty, "modal", None).as_deref(),
        Some("No sandbox profiles available for this provider.")
    );
    for malformed in [
        json!({"default_profile_ids": {"modal": 1}}),
        json!({"profiles": [{"id": 1}]}),
        json!({"profiles": [], "managed_providers": [1]}),
    ] {
        assert!(SandboxProfilePage::from_value(&malformed, "modal").is_err());
    }

    let list = GithubRepoList::from_value(&json!({"connected": true, "truncated": true, "repos": [{"full_name": "org/app", "clone_url": null, "default_branch": "main", "private": true}]})).unwrap();
    assert_eq!(list.repos[0].clone_url, "https://github.com/org/app.git");
    assert_eq!(
        GithubRepoList::from_value(&json!({"connected": false, "repos": [{"full_name": "x/y"}]}))
            .unwrap()
            .repos,
        []
    );
    assert_eq!(
        github_branches(&json!({"connected": true, "branches": ["main"]})).unwrap(),
        ["main"]
    );
    assert_eq!(
        github_branches(&json!({"connected": false, "branches": ["main"]})).unwrap(),
        Vec::<String>::new()
    );

    let original = [
        repo("https://g.com/o/a", "main"),
        repo("https://g.com/o/b", ""),
        repo("https://g.com/o/c", "dev"),
        repo("https://g.com/o/e", "release"),
    ];
    let live = repository_branches(&json!({"repositories": [
        {"url": "https://g.com/o/a", "branch": "feature", "pushed": true},
        {"url": "https://g.com/o/b", "branch": "local-only", "pushed": false},
        {"url": "https://g.com/o/c", "branch": "bad name", "pushed": true},
        {"url": "https://g.com/o/e", "branch": "unpushed", "pushed": false}
    ]}))
    .unwrap();
    let forked = fork_sandbox_repos(&original, &live);
    assert_eq!(
        forked
            .repos
            .iter()
            .map(|r| r.branch.as_str())
            .collect::<Vec<_>>(),
        ["feature", "", "dev", "release"]
    );
    assert!(
        forked.notes[0].1.ends_with("Using the default branch.")
            && forked.notes[1].1.ends_with("Using release.")
    );
    let dup = [
        repo("https://g.com/o/a", "main"),
        repo("https://g.com/o/a", "x"),
    ];
    assert_eq!(
        fork_sandbox_repos(
            &dup,
            &[RepositoryBranch {
                url: "https://g.com/o/a".into(),
                branch: Some("f".into()),
                pushed: Some(true)
            }]
        )
        .repos,
        dup
    );
}
