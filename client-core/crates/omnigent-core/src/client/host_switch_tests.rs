//! Switch host, resume on a host, live sign-in link, and managed sandbox moves.

use super::super::fork::RunnerLaunch;
use super::super::test_support::prelude::*;
use super::{SandboxMove, SandboxMoveTarget, SignInLink};
use crate::creation::{CreationError as CE, CreationGit};
use SessionError as E;
const SESSION: &str = "/v1/sessions/conv_a";
const RUNNERS: &str = "/v1/hosts/host_b/runners";
const MOVE: &str = "/v1/sessions/conv_a/managed-host";
const HOST_ID: &str = "0123456789abcdef0123456789abcdef";
const OWNED: &str =
    r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"host_id":"host_a"}"#;
fn hosts(status: &str) -> String {
    format!(
        r#"{{"hosts":[{{"host_id":"host_a","name":"Old","status":"offline"}},{{"host_id":"host_b","name":"New","status":"{status}"}}]}}"#
    )
}
fn switching(status: u16, body: &str) -> ClientCore<RouteTransport> {
    let t = RouteTransport::local();
    t.on_ok("PATCH", SESSION, OWNED)
        .ok("/v1/hosts", hosts("online"))
        .on("POST", RUNNERS, status, body);
    connected(t)
}
fn writes(t: &RouteTransport) -> String {
    t.writes()
        .iter()
        .map(|r| format!("{} {}", r.method, path_of(r)))
        .collect::<Vec<_>>()
        .join(",")
}
fn moving(mints: bool, status: u16, body: &str) -> ClientCore<RouteTransport> {
    let t = RouteTransport::local();
    t.ok("/v1/info", format!(r#"{{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,"move_to_managed_sandbox":true,"request_managed_sandbox_host_id":{mints},"sandbox_provider":"modal","sandbox_providers":["modal","docker"],"sandbox_provider_capabilities":{{"modal":{{"accepts_session_move":true}},"docker":{{"accepts_session_move":false}}}}}}"#))
        .on_ok("PATCH", SESSION, OWNED)
        .on("POST", MOVE, status, body);
    connected(t)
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
    let c = switching(201, r#"{"runner_id":"runner_new"}"#);
    cache_row(&c, OWNED);
    let got = run(c.switch_session_host("conv_a", "host_b", " /work/app ")).unwrap();
    let res = run(switching(400, r#"{"error":{"message":"outside sandbox"}}"#)
        .switch_session_host("conv_a", "host_b", "/work/app"))
    .unwrap();
    c.transport().ok("/v1/hosts", hosts("offline"));
    let off = run(c.switch_session_host("conv_a", "host_b", "/work/app"))
        .err()
        .unwrap();
    cache_row(
        &c,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2}"#,
    );
    let ro = run(c.switch_session_host("conv_a", "host_b", "/work/app"));
    let rc = switching(201, r#"{"runner_id":"runner_new"}"#);
    let git = CreationGit {
        branch_name: "fix/login".into(),
        base_branch: Some("main".into()),
        existing_worktree: false,
    };
    let rid = run(rc.resume_session_on_host("conv_a", "host_b", "/work/app", Some(&git))).unwrap();
    rc.transport().queue_ok(
        "GET",
        "/v1/sessions/conv_a/sign-in-link",
        [
            r#"{"pending":true,"url":"https://example.cloud/oidc?x=1","code":"ABCD-1234"}"#,
            r#"{"pending":true,"url":"file:///etc/passwd","code":null}"#,
        ],
    );
    let (link, bad_link) = (
        run(rc.session_sign_in_link("conv_a")).unwrap(),
        run(rc.session_sign_in_link("conv_a")).unwrap(),
    );
    asserts! { link.pending && link.code.as_deref() == Some("ABCD-1234"); }
    chk! {
        got => RunnerLaunch::Launched { runner_id } if runner_id == "runner_new";
        res => RunnerLaunch::Failed(E::Rejected { status: 400, .. });
        off => E::Creation(CE::Unavailable(r)) if r.contains("offline");
        ro => Err(E::ReadOnly);
    }
    eqs! {
        (lines_after_connect(&c)[..3].join(",").as_str(), c.transport().write_bodies()) => ("GET /v1/hosts,PATCH /v1/sessions/conv_a,POST /v1/hosts/host_b/runners", vec![json!({"runner_id": "", "model_override": "default", "silent": true}), json!({"session_id": "conv_a", "workspace": "/work/app"})]);
        (rid.as_str(), rc.transport().last_body(), bad_link) => ("runner_new", json!({"session_id": "conv_a", "workspace": "/work/app", "git": {"branch_name": "fix/login", "base_branch": "main"}}), SignInLink::default());
    }
}

#[test]
fn sandbox_move_releases_runner_validates_inputs_and_handles_unconfirmed() {
    let c = moving(true, 202, OWNED);
    for_cases! { (p, r, b, want) in {
        ("modal", "", "main", "Add the repository");
        ("modal", "https://github.com/org/repo", "bad..name", "valid branch name");
        ("docker", "", "", "can't move a session");
    } {
        assert!(matches!(run(c.move_session_to_sandbox("conv_a", &target(p, r, b))), Err(E::Creation(CE::Unavailable(m))) if m.contains(want)));
    }}
    let empty_w = writes(c.transport());
    let started = run(c.move_session_to_sandbox(
        "conv_a",
        &target("modal", " https://github.com/org/repo ", " main "),
    ))
    .unwrap();
    let no_mint = moving(false, 202, OWNED);
    run(no_mint.move_session_to_sandbox("conv_a", &target("modal", "", ""))).unwrap();
    let unconf = run(moving(true, 409, r#"{"error":{"message":"host in use"}}"#)
        .move_session_to_sandbox("conv_a", &target("modal", "", "")))
    .unwrap();
    chk! { started => SandboxMove::Started; unconf => SandboxMove::Unconfirmed(_); }
    eqs! {
        (empty_w.as_str(), writes(c.transport()).as_str()) => ("", "PATCH /v1/sessions/conv_a,POST /v1/sessions/conv_a/managed-host");
        (c.transport().write_bodies(), no_mint.transport().last_body()) => (vec![json!({"runner_id": "", "model_override": "default", "silent": true}), json!({"sandbox_provider": "modal", "workspace": "https://github.com/org/repo#main", "host_id": HOST_ID})], json!({"sandbox_provider": "modal"}));
    }
}
