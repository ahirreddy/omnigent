//! Sandbox reads: profiles, GitHub listings and sandbox fork defaults.

use super::super::SessionError as E;
use super::super::test_support::{RouteTransport, connected, path_of, query_value, run};

fn source(t: &RouteTransport, repos: &str) {
    let body = format!(
        r#"{{"id":"conv_src","status":"idle","created_at":1,"permission_level":4,"labels":{{"omnigent.sandbox.repo":"{repos}"}},"sandbox_profile":{{"id":"p1","name":"GPU","provider":"modal","revision":"r1"}}}}"#
    );
    t.ok("/v1/sessions/conv_src", body);
}

#[test]
fn sandbox_profiles_and_github_listings() {
    let profs = r#"{"profiles":[{"id":"p1","name":"GPU","description":"","provider":"modal","revision":"r1"}],"managed_providers":["modal"],"next_cursor":null}"#;
    let branches = r#"{"connected":true,"branches":["main","dev"]}"#;
    let repos = r#"{"connected":true,"repos":[{"full_name":"o/r"}],"truncated":true}"#;
    let transport = RouteTransport::local();
    transport.ok("/v1/sandbox-profiles", profs);
    transport.ok("/v1/connections/github/repos/org/app/branches", branches);
    transport.ok("/v1/connections/github/repos", repos);
    let core = connected(transport);
    let profiles = run(core.sandbox_profiles("modal", "  gp ", Some("p1"))).unwrap();
    assert!(
        profiles.profiles[0].id == "p1" && profiles.requires_profile("modal") && !profiles.has_more
    );
    let req = core.transport().taken().pop().unwrap();
    for pair in "provider=modal search=gp profile_id=p1 limit=20".split(' ') {
        let (key, val) = pair.split_once('=').unwrap();
        assert_eq!(query_value(&req, key).as_deref(), Some(val), "{key}");
    }
    assert_eq!(
        run(core.github_branches("org/app")).unwrap(),
        ["main", "dev"]
    );
    let bad = run(core.github_branches("org/../x"));
    assert!(matches!(bad, Err(E::InvalidIdentifier { .. })));
    let listing = run(core.github_repos()).unwrap();
    assert!(listing.repos[0].clone_url == "https://github.com/o/r.git" && listing.truncated);
}

#[test]
fn fork_sandbox_defaults_branches_fallback_and_skip() {
    let t = RouteTransport::local();
    source(&t, "https://github.com/o/a#main https://github.com/o/b");
    let info_on = r#"{"single_user":true,"accounts_enabled":false,"session_fork_workspaces":true}"#;
    let ok = r#"{"repositories":[{"url":"https://github.com/o/a","branch":"feat","pushed":true},{"url":"https://github.com/o/b","branch":"wip","pushed":false}]}"#;
    let br = "/v1/sessions/conv_src/resources/repository-branches";
    t.ok("/v1/info", info_on);
    t.queue("GET", br, [(200, ok), (404, r#"{"detail":"no"}"#)]);
    let c = connected(t);
    let d = run(c.fork_sandbox_defaults("conv_src")).unwrap();
    let rs = &d.repos.repos;
    let got: Vec<_> = rs
        .iter()
        .map(|r| format!("{}#{}", r.url, r.branch))
        .collect();
    let want = "https://github.com/o/a#feat https://github.com/o/b#";
    assert_eq!(got.join(" "), want);
    assert_eq!(d.repos.notes.len(), 1);
    assert!(d.profile.unwrap().revision == "r1" && d.branch_check_error.is_none());
    let fb = run(c.fork_sandbox_defaults("conv_src")).unwrap();
    assert!(fb.repos.repos[0].branch == "main" && fb.branch_check_error.is_some());

    let lim = connected(RouteTransport::local());
    let two = "https://github.com/o/a https://github.com/o/b";
    source(lim.transport(), two);
    let off = r#"{"single_user":true,"accounts_enabled":false,"session_fork_workspaces":false}"#;
    lim.transport().ok("/v1/info", off);
    let defs = run(lim.fork_sandbox_defaults("conv_src")).unwrap();
    assert_eq!(defs.repos.repos.len(), 2);
    let no_br = lim
        .transport()
        .taken()
        .iter()
        .all(|r| !path_of(r).ends_with("repository-branches"));
    assert!(no_br);
}
