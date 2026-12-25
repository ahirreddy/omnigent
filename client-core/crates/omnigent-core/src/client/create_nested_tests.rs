//! Add nested agent over REST: create payload, policy/capability pre-flight, approval inheritance,
//! sandbox targeting, and server refusal mapping.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use serde_json::{Value, json};

use crate::client::SessionError as E;
use crate::client::create::FirstMessage;
use crate::client::sessions::test_support::summary_of;
use crate::client::test_support::{RouteTransport, connected, run};
use crate::creation::{CreationError as CE, CreationSelection, SandboxTarget};
use crate::nested_creation::{CLIENT_CREATE_TOKEN_LABEL, NESTED_AGENTS_UNAVAILABLE, NestedRequest};

const TOKEN: &str = "0123456789abcdef0123456789abcdef";
const HOSTS: &str = r#"{"hosts":[{"host_id":"mac","name":"mac","status":"online","configured_harnesses":{"codex-native":true}},{"host_id":"box","name":"box","status":"online","configured_harnesses":{"codex-native":true}},{"host_id":"sbx","name":"sbx","status":"online","sandbox_provider":"modal","configured_harnesses":{"codex-native":true}}]}"#;

fn err<T>(r: Result<T, E>) -> E {
    r.err().unwrap()
}
fn unavail<T>(r: Result<T, E>) {
    assert!(matches!(err(r), E::Creation(CE::Unavailable(_))));
}
fn server(policy: &str) -> RouteTransport {
    let t = RouteTransport::local();
    let info = format!(
        r#"{{"single_user":true,"accounts_enabled":false,"sibling_sessions":true,"sibling_session_destinations":"{policy}","managed_sandboxes_enabled":true,"sandbox_provider":"modal","request_managed_sandbox_host_id":true}}"#
    );
    let agents =
        r#"{"data":[{"id":"ag_codex","name":"Codex","harness":"codex-native"}],"has_more":false}"#;
    let created = r#"{"id":"conv_new","status":"idle","created_at":1,"agent_id":"ag_codex","host_id":"mac","permission_level":4}"#;
    t.ok("/v1/info", info)
        .ok("/v1/hosts", HOSTS)
        .ok("/v1/agents", agents);
    t.ok(
        "/v1/hosts/mac/harnesses/codex-native/model-options",
        r#"{"models":[{"id":"fast","model":"codex-fast"}]}"#,
    );
    t.on("POST", "/v1/sessions", 201, created);
    t
}
fn sel(host_id: &str) -> CreationSelection {
    CreationSelection {
        host_id: host_id.into(),
        agent_id: "ag_codex".into(),
        workspace: "/work/app".into(),
        project_id: Some("proj_ignored".into()),
        ..CreationSelection::default()
    }
}
fn req(source_host: &str) -> NestedRequest {
    NestedRequest {
        source_id: "conv_source".into(),
        source_host_id: Some(source_host.into()),
        client_token: TOKEN.into(),
    }
}

#[test]
fn create_token_contract_and_approval_inheritance() {
    let created = summary_of(
        &json!({"labels": {CLIENT_CREATE_TOKEN_LABEL: TOKEN}}),
        None,
        true,
    );
    assert_eq!(created.client_create_token.as_deref(), Some(TOKEN));
    assert_eq!(
        summary_of(&json!({}), Some(&created), true)
            .client_create_token
            .as_deref(),
        Some(TOKEN)
    );
    assert_eq!(
        summary_of(&json!({"labels": Value::Null}), Some(&created), true).client_create_token,
        None
    );
    let c = connected(server("any_host"));
    let go = |s: &CreationSelection, r: &NestedRequest, t: &str| {
        run(c.create_nested_session(s, r, t, None))
    };
    assert_eq!(
        go(&sel("mac"), &req("mac"), " ").unwrap().session_id,
        "conv_new"
    );
    let b = c.transport().last_body();
    assert!(
        b["sibling_source_id"] == "conv_source" && b["labels"][CLIENT_CREATE_TOKEN_LABEL] == TOKEN
    );
    assert!(
        ["project_id", "initial_items", "parent_session_id", "title"]
            .iter()
            .all(|k| b.get(k).is_none())
    );
    let mut fast = sel("mac");
    fast.model = Some("codex-fast".into());
    go(&fast, &req("sbx"), "").unwrap();
    assert_eq!(c.transport().last_body()["model_override"], "codex-fast");
    fast.model = Some("retired".into());
    unavail(go(&fast, &req("sbx"), ""));
    unavail(go(&sel("sbx"), &req("mac"), ""));
    for (h, mode, host, arg) in [
        ("codex-native", "read-only", "box", Some("read-only")),
        (
            "claude-native",
            "auto",
            "mac",
            Some("approvals_reviewer=\"auto_review\""),
        ),
        ("codex-native", "full-access", "box", None),
        ("claude-native", "bypassPermissions", "mac", None),
    ] {
        let t = server("any_host");
        let src = format!(
            r#"{{"id":"conv_source","host_id":"mac","created_at":1,"status":"idle","harness":"{h}","permission_mode":"{mode}","permission_level":4}}"#
        );
        t.ok("/v1/sessions/conv_source", src);
        let core = connected(t);
        let mut s = sel(host);
        s.approval_mode = Some("inherit".into());
        let res = run(core.create_nested_session(&s, &req("mac"), "", None));
        if let Some(arg) = arg {
            res.unwrap();
            let args = core.transport().last_body()["terminal_launch_args"].clone();
            assert!(args.as_array().unwrap().iter().any(|a| a == arg));
        } else {
            assert!(res.is_err() && core.transport().writes().is_empty());
        }
    }
}

#[test]
fn preflight_policy_sandbox_minting_and_server_refusals() {
    let c = connected(server("current_host"));
    let e = err(run(c.create_nested_session(
        &sel("box"),
        &req("mac"),
        "",
        None,
    )));
    assert!(matches!(e, E::Creation(CE::Unavailable(r)) if r.contains("current host")));
    let dt = SandboxTarget::default();
    unavail(run(c.create_nested_sandbox_session(
        &sel("mac"),
        &dt,
        &req("mac"),
        "",
    )));
    c.transport().ok(
        "/v1/info",
        r#"{"single_user":true,"accounts_enabled":false}"#,
    );
    let e = err(run(c.create_nested_session(
        &sel("mac"),
        &req("mac"),
        "",
        None,
    )));
    assert!(matches!(e, E::Creation(CE::Unavailable(m)) if m == NESTED_AGENTS_UNAVAILABLE));
    let mut bad = req("mac");
    bad.client_token = "not a token".into();
    assert!(matches!(
        err(run(c.create_nested_session(&sel("mac"), &bad, "", None))),
        E::InvalidIdentifier { .. }
    ));
    let c = connected(server("current_host_or_new_sandbox"));
    let target = SandboxTarget {
        provider: Some("modal".into()),
        host_id: Some("fedcba9876543210fedcba9876543210".into()),
        ..SandboxTarget::default()
    };
    run(c.create_nested_sandbox_session(&sel("mac"), &target, &req("mac"), "Spike")).unwrap();
    let b = c.transport().last_body();
    assert!(b["host_type"] == "managed" && b["host_id"] == "fedcba9876543210fedcba9876543210");
    let no_mint = r#"{"single_user":true,"accounts_enabled":false,"sibling_sessions":true,"managed_sandboxes_enabled":true,"sandbox_provider":"modal"}"#;
    c.transport().ok("/v1/info", no_mint);
    run(c.create_nested_sandbox_session(&sel("mac"), &target, &req("mac"), "")).unwrap();
    assert!(c.transport().last_body().get("host_id").is_none());
    let t = server("any_host");
    let src_row = r#"{"id":"conv_source","status":"idle","created_at":1,"title":"Coord","host_id":"mac","workspace":"/work/app","permission_level":4}"#;
    t.ok("/v1/sessions/conv_source", src_row);
    t.queue(
        "POST",
        "/v1/sessions/conv_new/events",
        [
            (202, r#"{"queued":false,"item_id":"i1"}"#),
            (400, r#"{"error":{"message":"no"}}"#),
        ],
    );
    let c = connected(t);
    for (st, msg, want) in [
        (403, "Nested agents are disabled", NESTED_AGENTS_UNAVAILABLE),
        (
            409,
            "Sibling source is no longer available",
            "The source session is no longer available. Nothing was created.",
        ),
    ] {
        c.transport().queue(
            "POST",
            "/v1/sessions",
            [(st, format!(r#"{{"error":{{"message":"{msg}"}}}}"#))],
        );
        let e = err(run(c.create_nested_session(
            &sel("mac"),
            &req("mac"),
            "",
            None,
        )));
        assert!(
            matches!(e, E::Creation(CE::Rejected { status, message }) if status == st && message == want)
        );
    }
    c.transport().queue("POST", "/v1/sessions", [(503, "{}")]);
    assert_eq!(
        run(c.create_nested_session(&sel("mac"), &req("mac"), "", None)),
        Err(E::Creation(CE::Uncertain))
    );
    let ok = run(c.create_nested_session_and_send(&sel("mac"), &req("mac"), "", "Hi")).unwrap();
    assert!(matches!(ok.first_message, FirstMessage::Sent(_)));
    let fail =
        run(c.create_nested_session_and_send(&sel("mac"), &req("mac"), "", "Again")).unwrap();
    assert!(matches!(fail.first_message, FirstMessage::Failed(_)));
    let src = run(c.nested_source("conv_source")).unwrap();
    assert!(src.title == "Coord" && src.workspace == "/work/app");
    assert!(matches!(
        err(run(c.nested_source("conv_missing"))),
        E::SessionNotFound { .. }
    ));
}
