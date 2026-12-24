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
    t.on_ok("PATCH", SESSION, OWNED);
    t.ok("/v1/hosts", hosts("online"))
        .on("POST", RUNNERS, status, body);
    t
}

fn writes(t: &RouteTransport) -> String {
    let w = t.writes();
    w.iter()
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
fn switch_releases_runner_and_handles_stranded_launch() {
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
}

#[test]
fn switch_guards_path_host_permissions_and_refused_release() {
    let c = connected(switching(201, r#"{"runner_id":"r"}"#));
    let sw = |w: &str| run(c.switch_session_host("conv_a", "host_b", w));
    assert!(matches!(
        err(sw("work/app")),
        E::Creation(CE::Unavailable(_))
    ));
    c.transport().ok("/v1/hosts", hosts("offline"));
    assert!(
        matches!(err(sw("/work/app")), E::Creation(CE::Unavailable(r)) if r.contains("offline"))
    );
    let sbx = r#"{"hosts":[{"host_id":"host_b","name":"Box","status":"online","sandbox_provider":"modal"}]}"#;
    c.transport().ok("/v1/hosts", sbx);
    assert!(
        matches!(err(sw("/work/app")), E::Creation(CE::Unavailable(r)) if r.contains("managed sandbox"))
    );
    let ro = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2}"#;
    cache_row(&c, ro);
    assert_eq!(sw("/work/app"), Err(E::ReadOnly));
    assert_eq!(writes(c.transport()), "");
    let patch_err = |status: u16| {
        let t = switching(201, r#"{"runner_id":"r"}"#);
        t.on("PATCH", SESSION, status, "{}");
        let c = connected(t);
        let e = err(run(c.switch_session_host("conv_a", "host_b", "/work/app")));
        assert_eq!(writes(c.transport()), "PATCH /v1/sessions/conv_a");
        e
    };
    assert_eq!(patch_err(403), E::ReadOnly);
    assert!(matches!(patch_err(404), E::SessionNotFound { session_id } if session_id == "conv_a"));
}

#[test]
fn resume_launches_with_worktree_maps_refusals_and_reads_sign_in_link() {
    let c = connected(switching(201, r#"{"runner_id":"runner_new"}"#));
    let mut git = CreationGit {
        branch_name: "fix/login".into(),
        base_branch: Some("main".into()),
        existing_worktree: false,
    };
    let res = |c: &super::super::ClientCore<RouteTransport>, g: Option<&CreationGit>| {
        run(c.resume_session_on_host("conv_a", "host_b", "/work/app", g))
    };
    assert_eq!(res(&c, Some(&git)).unwrap(), "runner_new");
    let lines = "GET /v1/hosts,POST /v1/hosts/host_b/runners";
    assert_eq!(lines_after_connect(&c).join(","), lines);
    let want = r#"{"session_id":"conv_a","workspace":"/work/app","git":{"branch_name":"fix/login","base_branch":"main"}}"#;
    assert_eq!(c.transport().last_body(), json_str(want));
    git.branch_name = "no spaces".into();
    assert!(matches!(
        err(res(&c, Some(&git))),
        E::Creation(CE::Unavailable(_))
    ));
    let c404 = connected(switching(404, r#"{"error":{"message":"missing"}}"#));
    assert!(
        matches!(err(res(&c404, None)), E::SessionNotFound { session_id } if session_id == "conv_a")
    );
    let c403 = connected(switching(403, "{}"));
    assert_eq!(res(&c403, None), Err(E::Forbidden));
    let ok = r#"{"pending":true,"url":"https://example.cloud/oidc?x=1","code":"ABCD-1234"}"#;
    let bad = r#"{"pending":true,"url":"file:///etc/passwd","code":null}"#;
    let path = "/v1/sessions/conv_a/sign-in-link";
    c.transport().queue_ok("GET", path, [ok, bad]);
    let link = run(c.session_sign_in_link("conv_a")).unwrap();
    assert!(link.pending && link.url.as_deref() == Some("https://example.cloud/oidc?x=1"));
    assert_eq!(link.code.as_deref(), Some("ABCD-1234"));
    let empty = run(c.session_sign_in_link("conv_a")).unwrap();
    assert_eq!(empty, SignInLink::default());
}

#[test]
fn sandbox_move_releases_runner_validates_inputs_and_handles_unconfirmed() {
    let c = connected(moving(true, 202, OWNED));
    let mv = |t: &SandboxMoveTarget| run(c.move_session_to_sandbox("conv_a", t));
    let bad = |p, r, b, want| {
        let e = err(mv(&target(p, r, b)));
        assert!(matches!(e, E::Creation(CE::Unavailable(m)) if m.contains(want)));
    };
    bad("modal", "", "main", "Add the repository");
    bad("modal", "github.com/org/repo", "", "repository URL like");
    bad(
        "modal",
        "https://github.com/org/repo",
        "bad..name",
        "valid branch name",
    );
    bad("docker", "", "", "can't move a session");
    assert_eq!(writes(c.transport()), "");

    let ok = target("modal", " https://github.com/org/repo ", " main ");
    assert!(matches!(mv(&ok).unwrap(), SandboxMove::Started));
    let want_w = "PATCH /v1/sessions/conv_a,POST /v1/sessions/conv_a/managed-host";
    assert_eq!(writes(c.transport()), want_w);
    let b1 = r#"{"runner_id":"","model_override":"default","silent":true}"#;
    let b2 = format!(
        r#"{{"sandbox_provider":"modal","workspace":"https://github.com/org/repo#main","host_id":"{HOST_ID}"}}"#
    );
    assert_eq!(c.transport().write_bodies(), [json_str(b1), json_str(&b2)]);

    let no_mint = connected(moving(false, 202, OWNED));
    let empty_t = target("modal", "", "");
    run(no_mint.move_session_to_sandbox("conv_a", &empty_t)).unwrap();
    assert_eq!(
        no_mint.transport().last_body(),
        json!({"sandbox_provider": "modal"})
    );
    let unconf = connected(moving(true, 409, r#"{"error":{"message":"host in use"}}"#));
    let res = run(unconf.move_session_to_sandbox("conv_a", &empty_t)).unwrap();
    assert!(matches!(res, SandboxMove::Unconfirmed(_)));
}
