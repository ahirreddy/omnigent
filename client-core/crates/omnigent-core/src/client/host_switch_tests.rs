//! Switch host, resume on a host, live sign-in link, and managed sandbox moves.

use serde_json::json;

use super::super::SessionError as E;
use super::super::fork::RunnerLaunch;
use super::super::test_support::{
    RouteTransport, cache_row, connected, json_str, lines_after_connect, path_of, run,
};
use super::{SandboxMove, SandboxMoveTarget, SignInLink};
use crate::creation::{CreationError as CE, CreationGit};

const SESSION: &str = "/v1/sessions/conv_a";
const RUNNERS: &str = "/v1/hosts/host_b/runners";
const MOVE: &str = "/v1/sessions/conv_a/managed-host";
const HOST_ID: &str = "0123456789abcdef0123456789abcdef";
const OWNED: &str =
    r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"host_id":"host_a"}"#;

fn err<T>(r: Result<T, E>) -> E {
    r.err().unwrap()
}
fn hosts(status: &str) -> String {
    format!(
        r#"{{"hosts":[{{"host_id":"host_a","name":"Old","status":"offline"}},{{"host_id":"host_b","name":"New","status":"{status}"}}]}}"#
    )
}
fn switching(status: u16, body: &str) -> RouteTransport {
    let t = RouteTransport::local();
    t.on_ok("PATCH", SESSION, OWNED)
        .ok("/v1/hosts", hosts("online"))
        .on("POST", RUNNERS, status, body);
    t
}
fn writes(t: &RouteTransport) -> String {
    t.writes()
        .iter()
        .map(|r| format!("{} {}", r.method, path_of(r)))
        .collect::<Vec<_>>()
        .join(",")
}
fn moving(mints: bool, status: u16, body: &str) -> RouteTransport {
    let t = RouteTransport::local();
    let info = format!(
        r#"{{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,"move_to_managed_sandbox":true,"request_managed_sandbox_host_id":{mints},"sandbox_provider":"modal","sandbox_providers":["modal","docker"],"sandbox_provider_capabilities":{{"modal":{{"accepts_session_move":true}},"docker":{{"accepts_session_move":false}}}}}}"#
    );
    t.ok("/v1/info", info)
        .on_ok("PATCH", SESSION, OWNED)
        .on("POST", MOVE, status, body);
    t
}
fn target(provider: &str, repository: &str, branch: &str) -> SandboxMoveTarget {
    SandboxMoveTarget {
        provider: Some(provider.into()),
        repository: repository.into(),
        branch: branch.into(),
        host_id: Some(HOST_ID.into()),
    }
}

#[test]
fn switch_and_resume_release_runner_and_enforce_guards() {
    let c = connected(switching(201, r#"{"runner_id":"runner_new"}"#));
    cache_row(&c, OWNED);
    let got = run(c.switch_session_host("conv_a", "host_b", " /work/app ")).unwrap();
    assert!(matches!(got, RunnerLaunch::Launched { runner_id } if runner_id == "runner_new"));
    let want = "GET /v1/hosts,PATCH /v1/sessions/conv_a,POST /v1/hosts/host_b/runners";
    assert_eq!(lines_after_connect(&c).join(","), want);
    let b1 = r#"{"runner_id":"","model_override":"default","silent":true}"#;
    let b2 = r#"{"session_id":"conv_a","workspace":"/work/app"}"#;
    assert_eq!(c.transport().write_bodies(), [b1, b2].map(json_str));
    let stranded = connected(switching(400, r#"{"error":{"message":"outside sandbox"}}"#));
    let res = run(stranded.switch_session_host("conv_a", "host_b", "/work/app")).unwrap();
    assert!(matches!(
        res,
        RunnerLaunch::Failed(E::Rejected { status: 400, .. })
    ));
    c.transport().ok("/v1/hosts", hosts("offline"));
    let off = err(run(c.switch_session_host("conv_a", "host_b", "/work/app")));
    assert!(matches!(off, E::Creation(CE::Unavailable(r)) if r.contains("offline")));
    cache_row(
        &c,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2}"#,
    );
    assert_eq!(
        run(c.switch_session_host("conv_a", "host_b", "/work/app")),
        Err(E::ReadOnly)
    );

    let rc = connected(switching(201, r#"{"runner_id":"runner_new"}"#));
    let git = CreationGit {
        branch_name: "fix/login".into(),
        base_branch: Some("main".into()),
        existing_worktree: false,
    };
    let rid = run(rc.resume_session_on_host("conv_a", "host_b", "/work/app", Some(&git))).unwrap();
    assert_eq!(rid, "runner_new");
    let want_g = r#"{"session_id":"conv_a","workspace":"/work/app","git":{"branch_name":"fix/login","base_branch":"main"}}"#;
    assert_eq!(rc.transport().last_body(), json_str(want_g));
    let ok = r#"{"pending":true,"url":"https://example.cloud/oidc?x=1","code":"ABCD-1234"}"#;
    let bad = r#"{"pending":true,"url":"file:///etc/passwd","code":null}"#;
    rc.transport()
        .queue_ok("GET", "/v1/sessions/conv_a/sign-in-link", [ok, bad]);
    let link = run(rc.session_sign_in_link("conv_a")).unwrap();
    assert!(link.pending && link.code.as_deref() == Some("ABCD-1234"));
    assert_eq!(
        run(rc.session_sign_in_link("conv_a")).unwrap(),
        SignInLink::default()
    );
}

#[test]
fn sandbox_move_releases_runner_validates_inputs_and_handles_unconfirmed() {
    let c = connected(moving(true, 202, OWNED));
    for (p, r, b, want) in [
        ("modal", "", "main", "Add the repository"),
        (
            "modal",
            "https://github.com/org/repo",
            "bad..name",
            "valid branch name",
        ),
        ("docker", "", "", "can't move a session"),
    ] {
        let e = err(run(c.move_session_to_sandbox("conv_a", &target(p, r, b))));
        assert!(matches!(e, E::Creation(CE::Unavailable(m)) if m.contains(want)));
    }
    assert_eq!(writes(c.transport()), "");
    let ok = target("modal", " https://github.com/org/repo ", " main ");
    assert!(matches!(
        run(c.move_session_to_sandbox("conv_a", &ok)).unwrap(),
        SandboxMove::Started
    ));
    assert_eq!(
        writes(c.transport()),
        "PATCH /v1/sessions/conv_a,POST /v1/sessions/conv_a/managed-host"
    );
    let b1 = r#"{"runner_id":"","model_override":"default","silent":true}"#;
    let b2 = format!(
        r#"{{"sandbox_provider":"modal","workspace":"https://github.com/org/repo#main","host_id":"{HOST_ID}"}}"#
    );
    assert_eq!(c.transport().write_bodies(), [json_str(b1), json_str(&b2)]);
    let no_mint = connected(moving(false, 202, OWNED));
    run(no_mint.move_session_to_sandbox("conv_a", &target("modal", "", ""))).unwrap();
    assert_eq!(
        no_mint.transport().last_body(),
        json!({"sandbox_provider": "modal"})
    );
    let unconf = connected(moving(true, 409, r#"{"error":{"message":"host in use"}}"#));
    let res = run(unconf.move_session_to_sandbox("conv_a", &target("modal", "", ""))).unwrap();
    assert!(matches!(res, SandboxMove::Unconfirmed(_)));
}
