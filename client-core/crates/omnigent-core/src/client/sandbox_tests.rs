//! Sandbox reads: profiles, GitHub listings and sandbox fork defaults.

use crate::client::test_support::prelude::*;
use SessionError as E;
fn source(t: &RouteTransport, repos: &str) {
    t.ok("/v1/sessions/conv_src", format!(
        r#"{{"id":"conv_src","status":"idle","created_at":1,"permission_level":4,"labels":{{"omnigent.sandbox.repo":"{repos}"}},"sandbox_profile":{{"id":"p1","name":"GPU","provider":"modal","revision":"r1"}}}}"#
    ));
}

#[test]
fn sandbox_profiles_github_and_fork_defaults() {
    let t = RouteTransport::local();
    t.ok("/v1/sandbox-profiles", r#"{"profiles":[{"id":"p1","name":"GPU","description":"","provider":"modal","revision":"r1"}],"managed_providers":["modal"],"next_cursor":null}"#)
     .ok("/v1/connections/github/repos/org/app/branches", r#"{"connected":true,"branches":["main","dev"]}"#)
     .ok("/v1/connections/github/repos", r#"{"connected":true,"repos":[{"full_name":"o/r"}],"truncated":true}"#);
    let c = connected(t);
    let profiles = run(c.sandbox_profiles("modal", "  gp ", Some("p1"))).unwrap();
    let req = c.transport().taken().pop().unwrap();
    for_cases! { (k, v) in { ("provider", "modal"); ("search", "gp"); ("profile_id", "p1"); ("limit", "20"); } {
        assert_eq!(query_value(&req, k).as_deref(), Some(v), "{k}");
    }}
    let listing = run(c.github_repos()).unwrap();
    let t2 = RouteTransport::local();
    source(&t2, "https://github.com/o/a#main https://github.com/o/b");
    t2.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"session_fork_workspaces":true}"#)
      .queue("GET", "/v1/sessions/conv_src/resources/repository-branches", [
          (200, r#"{"repositories":[{"url":"https://github.com/o/a","branch":"feat","pushed":true},{"url":"https://github.com/o/b","branch":"wip","pushed":false}]}"#),
          (404, r#"{"detail":"no"}"#),
      ]);
    let c2 = connected(t2);
    let (d, fb) = (
        run(c2.fork_sandbox_defaults("conv_src")).unwrap(),
        run(c2.fork_sandbox_defaults("conv_src")).unwrap(),
    );
    let got: Vec<_> = d
        .repos
        .repos
        .iter()
        .map(|r| format!("{}#{}", r.url, r.branch))
        .collect();
    let lim = core_local();
    source(
        lim.transport(),
        "https://github.com/o/a https://github.com/o/b",
    );
    lim.transport().ok(
        "/v1/info",
        r#"{"single_user":true,"accounts_enabled":false,"session_fork_workspaces":false}"#,
    );
    let defs = run(lim.fork_sandbox_defaults("conv_src")).unwrap();
    asserts! {
        profiles.profiles[0].id == "p1" && profiles.requires_profile("modal") && !profiles.has_more;
        listing.repos[0].clone_url == "https://github.com/o/r.git" && listing.truncated;
        d.profile.unwrap().revision == "r1" && d.branch_check_error.is_none();
        fb.repos.repos[0].branch == "main" && fb.branch_check_error.is_some();
        lim.transport().taken().iter().all(|r| !path_of(r).ends_with("repository-branches"));
    }
    chk! { run(c.github_branches("org/../x")) => Err(E::InvalidIdentifier { .. }); }
    eqs! {
        (run(c.github_branches("org/app")).unwrap(), d.repos.notes.len(), defs.repos.repos.len()) => (vec!["main".into(), "dev".into()], 1, 2);
        got.join(" ") => "https://github.com/o/a#feat https://github.com/o/b#";
    }
}
