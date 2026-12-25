//! Add nested agent over REST: create payload, policy/capability pre-flight, approval inheritance,
//! sandbox targeting, and server refusal mapping.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use crate::client::SessionError as E;
use crate::client::create::FirstMessage;
use crate::client::sessions::test_support::summary_of;
use crate::client::test_support::{RouteTransport, connected, run};
use crate::creation::{CreationError as CE, CreationSelection, SandboxTarget};
use crate::nested_creation::{CLIENT_CREATE_TOKEN_LABEL, NESTED_AGENTS_UNAVAILABLE, NestedRequest};
use crate::testing::{chk, eqs, for_cases};
use serde_json::{Value, json};
const TOKEN: &str = "0123456789abcdef0123456789abcdef";
const HOSTS: &str = r#"{"hosts":[{"host_id":"mac","name":"mac","status":"online","configured_harnesses":{"codex-native":true}},{"host_id":"box","name":"box","status":"online","configured_harnesses":{"codex-native":true}},{"host_id":"sbx","name":"sbx","status":"online","sandbox_provider":"modal","configured_harnesses":{"codex-native":true}}]}"#;
fn server(policy: &str) -> RouteTransport {
    let t = RouteTransport::local();
    t.ok("/v1/info", format!(r#"{{"single_user":true,"accounts_enabled":false,"sibling_sessions":true,"sibling_session_destinations":"{policy}","managed_sandboxes_enabled":true,"sandbox_provider":"modal","request_managed_sandbox_host_id":true}}"#))
        .ok("/v1/hosts", HOSTS)
        .ok("/v1/agents", r#"{"data":[{"id":"ag_codex","name":"Codex","harness":"codex-native"}],"has_more":false}"#)
        .ok("/v1/hosts/mac/harnesses/codex-native/model-options", r#"{"models":[{"id":"fast","model":"codex-fast"}]}"#)
        .on("POST", "/v1/sessions", 201, r#"{"id":"conv_new","status":"idle","created_at":1,"agent_id":"ag_codex","host_id":"mac","permission_level":4}"#);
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
    let c = connected(server("any_host"));
    let go = |s: &CreationSelection, r: &NestedRequest, t: &str| {
        run(c.create_nested_session(s, r, t, None))
    };
    let sid = go(&sel("mac"), &req("mac"), " ").unwrap().session_id;
    let b = c.transport().last_body();
    let mut fast = sel("mac");
    fast.model = Some("codex-fast".into());
    go(&fast, &req("sbx"), "").unwrap();
    let mod_ov = c.transport().last_body()["model_override"].clone();
    fast.model = Some("retired".into());
    for_cases! { (h, mode, host, arg) in {
        ("codex-native", "read-only", "box", Some("read-only"));
        ("claude-native", "auto", "mac", Some("approvals_reviewer=\"auto_review\""));
        ("codex-native", "full-access", "box", None);
        ("claude-native", "bypassPermissions", "mac", None);
    } {
        let t = server("any_host");
        t.ok("/v1/sessions/conv_source", format!(r#"{{"id":"conv_source","host_id":"mac","created_at":1,"status":"idle","harness":"{h}","permission_mode":"{mode}","permission_level":4}}"#));
        let core = connected(t);
        let mut s = sel(host);
        s.approval_mode = Some("inherit".into());
        let res = run(core.create_nested_session(&s, &req("mac"), "", None));
        if let Some(arg) = arg { res.unwrap(); assert!(core.transport().last_body()["terminal_launch_args"].as_array().unwrap().iter().any(|a| a == arg)); }
        else { assert!(res.is_err() && core.transport().writes().is_empty()); }
    }}
    assert!(
        ["project_id", "initial_items", "parent_session_id", "title"]
            .iter()
            .all(|k| b.get(k).is_none())
    );
    chk! { go(&fast, &req("sbx"), "") => Err(E::Creation(CE::Unavailable(_))); go(&sel("sbx"), &req("mac"), "") => Err(E::Creation(CE::Unavailable(_))); }
    eqs! {
        (created.client_create_token.as_deref(), summary_of(&json!({}), Some(&created), true).client_create_token.as_deref(), summary_of(&json!({"labels": Value::Null}), Some(&created), true).client_create_token) => (Some(TOKEN), Some(TOKEN), None);
        (sid.as_str(), b["sibling_source_id"].as_str(), b["labels"][CLIENT_CREATE_TOKEN_LABEL].as_str(), mod_ov.as_str()) => ("conv_new", Some("conv_source"), Some(TOKEN), Some("codex-fast"));
    }
}

#[test]
fn preflight_policy_sandbox_minting_and_server_refusals() {
    let c = connected(server("current_host"));
    let (e_host, e_sb) = (
        run(c.create_nested_session(&sel("box"), &req("mac"), "", None)),
        run(c.create_nested_sandbox_session(
            &sel("mac"),
            &SandboxTarget::default(),
            &req("mac"),
            "",
        )),
    );
    c.transport().ok(
        "/v1/info",
        r#"{"single_user":true,"accounts_enabled":false}"#,
    );
    let e_dis = run(c.create_nested_session(&sel("mac"), &req("mac"), "", None));
    let mut bad = req("mac");
    bad.client_token = "not a token".into();
    let e_tok = run(c.create_nested_session(&sel("mac"), &bad, "", None));
    let c2 = connected(server("current_host_or_new_sandbox"));
    let target = SandboxTarget {
        provider: Some("modal".into()),
        host_id: Some("fedcba9876543210fedcba9876543210".into()),
        ..SandboxTarget::default()
    };
    run(c2.create_nested_sandbox_session(&sel("mac"), &target, &req("mac"), "Spike")).unwrap();
    let b = c2.transport().last_body();
    c2.transport().ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"sibling_sessions":true,"managed_sandboxes_enabled":true,"sandbox_provider":"modal"}"#);
    run(c2.create_nested_sandbox_session(&sel("mac"), &target, &req("mac"), "")).unwrap();
    let t = server("any_host");
    t.ok("/v1/sessions/conv_source", r#"{"id":"conv_source","status":"idle","created_at":1,"title":"Coord","host_id":"mac","workspace":"/work/app","permission_level":4}"#)
        .queue("POST", "/v1/sessions/conv_new/events", [(202, r#"{"queued":false,"item_id":"i1"}"#), (400, r#"{"error":{"message":"no"}}"#)]);
    let c3 = connected(t);
    for_cases! { (st, msg, want) in {
        (403, "Nested agents are disabled", NESTED_AGENTS_UNAVAILABLE);
        (409, "Sibling source is no longer available", "The source session is no longer available. Nothing was created.");
    } {
        c3.transport().queue("POST", "/v1/sessions", [(st, format!(r#"{{"error":{{"message":"{msg}"}}}}"#))]);
        chk! { run(c3.create_nested_session(&sel("mac"), &req("mac"), "", None)) => Err(E::Creation(CE::Rejected { status, message })) if status == st && message == want; }
    }}
    c3.transport().queue("POST", "/v1/sessions", [(503, "{}")]);
    let r503 = run(c3.create_nested_session(&sel("mac"), &req("mac"), "", None));
    let ok = run(c3.create_nested_session_and_send(&sel("mac"), &req("mac"), "", "Hi")).unwrap();
    let fail =
        run(c3.create_nested_session_and_send(&sel("mac"), &req("mac"), "", "Again")).unwrap();
    let src = run(c3.nested_source("conv_source")).unwrap();
    assert!(c2.transport().last_body().get("host_id").is_none());
    chk! {
        e_host => Err(E::Creation(CE::Unavailable(r))) if r.contains("current host");
        e_sb => Err(E::Creation(CE::Unavailable(_)));
        e_dis => Err(E::Creation(CE::Unavailable(m))) if m == NESTED_AGENTS_UNAVAILABLE;
        e_tok => Err(E::InvalidIdentifier { .. });
        ok.first_message => FirstMessage::Sent(_); fail.first_message => FirstMessage::Failed(_);
        run(c3.nested_source("conv_missing")) => Err(E::SessionNotFound { .. });
    }
    eqs! {
        (b["host_type"].as_str(), b["host_id"].as_str(), r503) => (Some("managed"), Some("fedcba9876543210fedcba9876543210"), Err(E::Creation(CE::Uncertain)));
        (src.title.as_str(), src.workspace.as_str()) => ("Coord", "/work/app");
    }
}
