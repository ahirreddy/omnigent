//! Sandbox reads: profiles, GitHub listings and sandbox fork defaults.

use futures::executor::block_on;

use super::super::SessionError;
use super::super::test_support::{Reply, RouteTransport, connected, path_of, query_value};
use crate::sandbox::SandboxRepo;

fn source(transport: &RouteTransport, repos: &str) {
    transport.ok(
        "/v1/sessions/conv_src",
        format!(
            r#"{{"id":"conv_src","status":"idle","created_at":1,"permission_level":4,
                "labels":{{"omnigent.sandbox.repo":"{repos}"}},
                "sandbox_profile":{{"id":"p1","name":"GPU","provider":"modal","revision":"r1"}}}}"#
        ),
    );
}

#[test]
fn sandbox_profiles_and_github_listings() {
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/sandbox-profiles",
        r#"{"profiles":[{"id":"p1","name":"GPU","description":"","provider":"modal","revision":"r1"}],
            "managed_providers":["modal"],"next_cursor":null}"#,
    );
    transport.ok(
        "/v1/connections/github/repos/org/app/branches",
        r#"{"connected":true,"branches":["main","dev"]}"#,
    );
    transport.ok(
        "/v1/connections/github/repos",
        r#"{"connected":true,"repos":[{"full_name":"o/r"}],"truncated":true}"#,
    );
    let core = connected(transport);
    let page = block_on(core.sandbox_profiles("modal", "  gp ", Some("p1"))).unwrap();
    assert!(page.profiles[0].id == "p1" && page.requires_profile("modal") && !page.has_more);
    let req = core.transport().taken().pop().unwrap();
    for (k, v) in [
        ("provider", "modal"),
        ("search", "gp"),
        ("profile_id", "p1"),
        ("limit", "20"),
    ] {
        assert_eq!(query_value(&req, k).as_deref(), Some(v), "{k}");
    }
    assert_eq!(
        block_on(core.github_branches("org/app")).unwrap(),
        ["main", "dev"]
    );
    assert!(matches!(
        block_on(core.github_branches("org/../x")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
    let listing = block_on(core.github_repos()).unwrap();
    assert!(listing.repos[0].clone_url == "https://github.com/o/r.git" && listing.truncated);
}

#[test]
fn fork_sandbox_defaults_branches_fallback_and_skip() {
    let transport = RouteTransport::local();
    source(
        &transport,
        "https://github.com/o/a#main https://github.com/o/b",
    );
    transport.ok(
        "/v1/info",
        r#"{"single_user":true,"accounts_enabled":false,"session_fork_workspaces":true}"#,
    );
    transport.enqueue(
        "GET",
        "/v1/sessions/conv_src/resources/repository-branches",
        vec![
            Reply::json(
                200,
                r#"{"repositories":[{"url":"https://github.com/o/a","branch":"feat","pushed":true},
                    {"url":"https://github.com/o/b","branch":"wip","pushed":false}]}"#,
            ),
            Reply::json(404, r#"{"detail":"no"}"#),
        ],
    );
    let core = connected(transport);
    let defaults = block_on(core.fork_sandbox_defaults("conv_src")).unwrap();
    assert_eq!(
        defaults.repos.repos,
        [
            SandboxRepo {
                url: "https://github.com/o/a".into(),
                branch: "feat".into()
            },
            SandboxRepo {
                url: "https://github.com/o/b".into(),
                branch: String::new()
            },
        ]
    );
    assert!(
        defaults.repos.notes.len() == 1
            && defaults.profile.unwrap().revision == "r1"
            && defaults.branch_check_error.is_none()
    );

    let fallback = block_on(core.fork_sandbox_defaults("conv_src")).unwrap();
    assert!(fallback.repos.repos[0].branch == "main" && fallback.branch_check_error.is_some());

    // Servers without session_fork_workspaces skip repository-branches for multi-repo sessions.
    let limited = connected(RouteTransport::local());
    source(
        limited.transport(),
        "https://github.com/o/a https://github.com/o/b",
    );
    limited.transport().ok(
        "/v1/info",
        r#"{"single_user":true,"accounts_enabled":false,"session_fork_workspaces":false}"#,
    );
    assert_eq!(
        block_on(limited.fork_sandbox_defaults("conv_src"))
            .unwrap()
            .repos
            .repos
            .len(),
        2
    );
    assert!(
        limited
            .transport()
            .taken()
            .iter()
            .all(|r| !path_of(r).ends_with("repository-branches"))
    );
}
