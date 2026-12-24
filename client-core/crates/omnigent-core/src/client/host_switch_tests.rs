//! Switch host, resume on a host, live sign-in link, and managed sandbox moves.

use futures::executor::block_on;
use serde_json::json;

use super::super::SessionError;
use super::super::fork::RunnerLaunch;
use super::super::test_support::{
    Reply, RouteTransport, body_json, cache_row, connected, lines_after_connect, path_of,
};
use super::{SandboxMove, SandboxMoveTarget, SignInLink};
use crate::creation::{CreationError, CreationGit};

const SESSION: &str = "/v1/sessions/conv_a";
const RUNNERS: &str = "/v1/hosts/host_b/runners";
const MOVE: &str = "/v1/sessions/conv_a/managed-host";
const HOST_ID: &str = "0123456789abcdef0123456789abcdef";
const OWNED: &str =
    r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"host_id":"host_a"}"#;

fn hosts(status: &str) -> String {
    json!({"hosts": [{"host_id": "host_a", "name": "Old", "status": "offline"}, {"host_id": "host_b", "name": "New", "status": status}]}).to_string()
}

fn switching(launch: Reply) -> RouteTransport {
    let transport = RouteTransport::local();
    transport.respond(Some("PATCH"), SESSION, None, Reply::json(200, OWNED));
    transport.ok("/v1/hosts", hosts("online"));
    transport.respond(Some("POST"), RUNNERS, None, launch);
    transport
}

fn writes(transport: &RouteTransport) -> Vec<String> {
    transport
        .writes()
        .iter()
        .map(|r| format!("{} {}", r.method, path_of(r)))
        .collect()
}

fn moving(mints: bool, answer: Reply) -> RouteTransport {
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/info",
        json!({
            "single_user": true, "accounts_enabled": false, "managed_sandboxes_enabled": true,
            "move_to_managed_sandbox": true, "request_managed_sandbox_host_id": mints,
            "sandbox_provider": "modal", "sandbox_providers": ["modal", "docker"],
            "sandbox_provider_capabilities": {"modal": {"accepts_session_move": true}, "docker": {"accepts_session_move": false}}
        })
        .to_string(),
    );
    transport.respond(Some("PATCH"), SESSION, None, Reply::json(200, OWNED));
    transport.respond(Some("POST"), MOVE, None, answer);
    transport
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
    let core = connected(switching(Reply::json(201, r#"{"runner_id":"runner_new"}"#)));
    cache_row(&core, OWNED);
    assert_eq!(
        block_on(core.switch_session_host("conv_a", "host_b", " /work/app ")).unwrap(),
        RunnerLaunch::Launched {
            runner_id: "runner_new".into()
        }
    );
    assert_eq!(
        lines_after_connect(&core),
        [
            "GET /v1/hosts",
            "PATCH /v1/sessions/conv_a",
            "POST /v1/hosts/host_b/runners"
        ]
    );
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"runner_id": "", "model_override": "default", "silent": true}),
            json!({"session_id": "conv_a", "workspace": "/work/app"})
        ]
    );

    // Launch refusal after release yields a stranded switch rather than an Err.
    let stranded = connected(switching(Reply::json(
        400,
        r#"{"error":{"message":"outside sandbox"}}"#,
    )));
    assert!(matches!(
        block_on(stranded.switch_session_host("conv_a", "host_b", "/work/app")).unwrap(),
        RunnerLaunch::Failed(SessionError::Rejected { status: 400, .. })
    ));
}

#[test]
fn switch_guards_path_host_permissions_and_refused_release() {
    let core = connected(switching(Reply::json(201, r#"{"runner_id":"r"}"#)));
    assert!(matches!(
        block_on(core.switch_session_host("conv_a", "host_b", "work/app")),
        Err(SessionError::Creation(CreationError::Unavailable(_)))
    ));
    core.transport().ok("/v1/hosts", hosts("offline"));
    assert!(
        matches!(block_on(core.switch_session_host("conv_a", "host_b", "/work/app")), Err(SessionError::Creation(CreationError::Unavailable(r))) if r.contains("offline"))
    );
    core.transport().ok("/v1/hosts", r#"{"hosts":[{"host_id":"host_b","name":"Box","status":"online","sandbox_provider":"modal"}]}"#);
    assert!(
        matches!(block_on(core.switch_session_host("conv_a", "host_b", "/work/app")), Err(SessionError::Creation(CreationError::Unavailable(r))) if r.contains("managed sandbox"))
    );
    cache_row(
        &core,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2}"#,
    );
    assert_eq!(
        block_on(core.switch_session_host("conv_a", "host_b", "/work/app")),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(writes(core.transport()), Vec::<String>::new());

    for (status, expected) in [
        (403, SessionError::ReadOnly),
        (
            404,
            SessionError::SessionNotFound {
                session_id: "conv_a".into(),
            },
        ),
    ] {
        let transport = switching(Reply::json(201, r#"{"runner_id":"r"}"#));
        transport.respond(Some("PATCH"), SESSION, None, Reply::json(status, "{}"));
        let core = connected(transport);
        assert_eq!(
            block_on(core.switch_session_host("conv_a", "host_b", "/work/app")),
            Err(expected)
        );
        assert_eq!(writes(core.transport()), ["PATCH /v1/sessions/conv_a"]);
    }
}

#[test]
fn resume_launches_with_worktree_maps_refusals_and_reads_sign_in_link() {
    let core = connected(switching(Reply::json(201, r#"{"runner_id":"runner_new"}"#)));
    let git = CreationGit {
        branch_name: "fix/login".into(),
        base_branch: Some("main".into()),
        existing_worktree: false,
    };
    assert_eq!(
        block_on(core.resume_session_on_host("conv_a", "host_b", "/work/app", Some(&git))).unwrap(),
        "runner_new"
    );
    assert_eq!(
        lines_after_connect(&core),
        ["GET /v1/hosts", "POST /v1/hosts/host_b/runners"]
    );
    assert_eq!(
        body_json(&core.transport().writes()[0]),
        json!({"session_id": "conv_a", "workspace": "/work/app", "git": {"branch_name": "fix/login", "base_branch": "main"}})
    );
    let bad_branch = CreationGit {
        branch_name: "no spaces".into(),
        ..git
    };
    assert!(matches!(
        block_on(core.resume_session_on_host("conv_a", "host_b", "/work/app", Some(&bad_branch))),
        Err(SessionError::Creation(CreationError::Unavailable(_)))
    ));
    assert_eq!(
        block_on(
            connected(switching(Reply::json(
                404,
                r#"{"error":{"message":"missing"}}"#
            )))
            .resume_session_on_host("conv_a", "host_b", "/work/app", None)
        ),
        Err(SessionError::SessionNotFound {
            session_id: "conv_a".into()
        })
    );
    assert_eq!(
        block_on(
            connected(switching(Reply::json(403, "{}"))).resume_session_on_host(
                "conv_a",
                "host_b",
                "/work/app",
                None
            )
        ),
        Err(SessionError::Forbidden)
    );

    core.transport().enqueue(
        "GET",
        "/v1/sessions/conv_a/sign-in-link",
        vec![
            Reply::json(
                200,
                r#"{"pending":true,"url":"https://example.cloud/oidc?x=1","code":"ABCD-1234"}"#,
            ),
            Reply::json(
                200,
                r#"{"pending":true,"url":"file:///etc/passwd","code":null}"#,
            ),
        ],
    );
    assert_eq!(
        block_on(core.session_sign_in_link("conv_a")).unwrap(),
        SignInLink {
            pending: true,
            url: Some("https://example.cloud/oidc?x=1".into()),
            code: Some("ABCD-1234".into())
        }
    );
    assert_eq!(
        block_on(core.session_sign_in_link("conv_a")).unwrap(),
        SignInLink::default()
    );
}

#[test]
fn sandbox_move_releases_runner_validates_inputs_and_handles_unconfirmed() {
    let core = connected(moving(true, Reply::json(202, OWNED)));
    for (move_target, wanted) in [
        (target("modal", "", "main"), "Add the repository"),
        (
            target("modal", "github.com/org/repo", ""),
            "repository URL like",
        ),
        (
            target("modal", "https://github.com/org/repo", "bad..name"),
            "valid branch name",
        ),
        (target("docker", "", ""), "can't move a session"),
    ] {
        assert!(
            matches!(block_on(core.move_session_to_sandbox("conv_a", &move_target)), Err(SessionError::Creation(CreationError::Unavailable(r))) if r.contains(wanted))
        );
    }
    assert_eq!(writes(core.transport()), Vec::<String>::new());

    assert!(matches!(
        block_on(core.move_session_to_sandbox(
            "conv_a",
            &target("modal", " https://github.com/org/repo ", " main ")
        ))
        .unwrap(),
        SandboxMove::Started
    ));
    assert_eq!(
        writes(core.transport()),
        [
            "PATCH /v1/sessions/conv_a",
            "POST /v1/sessions/conv_a/managed-host"
        ]
    );
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"runner_id": "", "model_override": "default", "silent": true}),
            json!({"sandbox_provider": "modal", "workspace": "https://github.com/org/repo#main", "host_id": HOST_ID})
        ]
    );

    let no_mint = connected(moving(false, Reply::json(202, OWNED)));
    block_on(no_mint.move_session_to_sandbox("conv_a", &target("modal", "", ""))).unwrap();
    assert_eq!(
        no_mint.transport().write_bodies().last(),
        Some(&json!({"sandbox_provider": "modal"}))
    );
    let unconfirmed = connected(moving(
        true,
        Reply::json(409, r#"{"error":{"message":"host in use"}}"#),
    ));
    assert!(matches!(
        block_on(unconfirmed.move_session_to_sandbox("conv_a", &target("modal", "", ""))).unwrap(),
        SandboxMove::Unconfirmed(_)
    ));
}
