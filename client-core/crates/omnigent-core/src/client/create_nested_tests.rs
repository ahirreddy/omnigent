//! Add nested agent over REST: create payload, policy/capability pre-flight, approval inheritance,
//! sandbox targeting, and server refusal mapping.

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
    let models = r#"{"models":[{"id":"fast","model":"codex-fast"}]}"#;
    let created = r#"{"id":"conv_new","status":"idle","created_at":1,"agent_id":"ag_codex","host_id":"mac","permission_level":4}"#;
    t.ok("/v1/info", info)
        .ok("/v1/hosts", HOSTS)
        .ok("/v1/agents", agents);
    t.ok("/v1/hosts/mac/harnesses/codex-native/model-options", models);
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
fn create_token_and_nested_create_contract() {
    let tok = json!({"labels": {CLIENT_CREATE_TOKEN_LABEL: TOKEN}});
    let created = summary_of(&tok, None, true);
    assert_eq!(created.client_create_token.as_deref(), Some(TOKEN));
    let kept = summary_of(&json!({}), Some(&created), true);
    assert_eq!(kept.client_create_token.as_deref(), Some(TOKEN));
    let clears = [
        json!({}),
        json!({CLIENT_CREATE_TOKEN_LABEL: ""}),
        Value::Null,
    ];
    for labels in clears {
        assert_eq!(
            summary_of(&json!({"labels": labels}), Some(&created), true).client_create_token,
            None
        );
    }
    let c = connected(server("any_host"));
    let go = |s: &CreationSelection, r: &NestedRequest, title: &str| {
        run(c.create_nested_session(s, r, title, None))
    };
    let res = go(&sel("mac"), &req("mac"), " ").unwrap();
    assert_eq!(res.session_id, "conv_new");
    let b = c.transport().last_body();
    assert!(b["sibling_source_id"] == "conv_source" && b["host_id"] == "mac");
    assert!(b["workspace"] == "/work/app" && b["labels"][CLIENT_CREATE_TOKEN_LABEL] == TOKEN);
    let absent = ["project_id", "initial_items", "parent_session_id", "title"];
    assert!(absent.iter().all(|k| b.get(k).is_none()));

    go(&sel("sbx"), &req("sbx"), "").unwrap();
    let mut fast = sel("mac");
    fast.model = Some("codex-fast".into());
    go(&fast, &req("sbx"), "").unwrap();
    let bodies = c.transport().write_bodies();
    assert!(bodies[1]["host_id"] == "sbx" && bodies[2]["model_override"] == "codex-fast");
    fast.model = Some("retired".into());
    unavail(go(&fast, &req("sbx"), ""));
    unavail(go(&sel("sbx"), &req("mac"), ""));
    assert_eq!(c.transport().writes().len(), 3);
}

#[test]
fn inheriting_approval_mode_respects_source_and_destination() {
    let chk = |h: &str, mode: &str, host: &str, arg: Option<&str>| {
        let t = server("any_host");
        let src = format!(
            r#"{{"id":"conv_source","host_id":"mac","created_at":1,"status":"idle","harness":"{h}","permission_mode":"{mode}","permission_level":4}}"#
        );
        t.ok("/v1/sessions/conv_source", src);
        let c = connected(t);
        let mut s = sel(host);
        s.approval_mode = Some("inherit".into());
        let res = run(c.create_nested_session(&s, &req("mac"), "", None));
        if let Some(arg) = arg {
            res.unwrap();
            let last = c.transport().last_body();
            assert!(
                last["terminal_launch_args"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .any(|a| a == arg)
            );
        } else {
            assert!(res.is_err());
            assert_eq!(c.transport().writes(), []);
        }
    };
    chk("codex-native", "read-only", "box", Some("read-only"));
    let user = Some("approvals_reviewer=\"user\"");
    chk("codex-native", "ask-for-approval", "mac", user);
    let full = Some("danger-full-access");
    chk("codex-native", "full-access", "mac", full);
    let auto = Some("approvals_reviewer=\"auto_review\"");
    chk("claude-native", "auto", "mac", auto);
    chk("codex-native", "full-access", "box", None);
    chk("claude-native", "bypassPermissions", "mac", None);
}

#[test]
fn preflight_policy_capability_and_input_validation() {
    let c = connected(server("current_host"));
    let go = |s: &CreationSelection, r: &NestedRequest, t: &str| {
        run(c.create_nested_session(s, r, t, None))
    };
    let e = err(go(&sel("box"), &req("mac"), ""));
    assert!(matches!(e, E::Creation(CE::Unavailable(r)) if r.contains("current host")));
    let dt = SandboxTarget::default();
    unavail(run(c.create_nested_sandbox_session(
        &sel("mac"),
        &dt,
        &req("mac"),
        "",
    )));
    let plain = r#"{"single_user":true,"accounts_enabled":false}"#;
    c.transport().ok("/v1/info", plain);
    let e = err(go(&sel("mac"), &req("mac"), ""));
    assert!(matches!(e, E::Creation(CE::Unavailable(m)) if m == NESTED_AGENTS_UNAVAILABLE));
    let bad_req = |src: &str, host: &str, tok: &str| {
        let mut r = req(host);
        r.source_id = src.into();
        r.client_token = tok.into();
        let e = err(go(&sel("mac"), &r, ""));
        assert!(matches!(e, E::InvalidIdentifier { .. }));
    };
    bad_req("conv_source", "mac", "not a token");
    bad_req("", "mac", TOKEN);
    bad_req("conv_source", "../x", TOKEN);
    unavail(go(&sel("mac"), &req("mac"), &"x".repeat(121)));
    assert_eq!(c.transport().writes(), []);
}

#[test]
fn new_sandbox_contract_and_host_id_minting() {
    let c = connected(server("current_host_or_new_sandbox"));
    let target = SandboxTarget {
        provider: Some("modal".into()),
        host_id: Some("fedcba9876543210fedcba9876543210".into()),
        ..SandboxTarget::default()
    };
    let sbx = |s: &CreationSelection, t: &SandboxTarget, title: &str| {
        run(c.create_nested_sandbox_session(s, t, &req("mac"), title))
    };
    let res = sbx(&sel("mac"), &target, "Spike").unwrap();
    assert_eq!(res.session_id, "conv_new");
    let b = c.transport().last_body();
    assert!(b["host_type"] == "managed" && b["title"] == "Spike");
    assert_eq!(b["host_id"], "fedcba9876543210fedcba9876543210");
    assert!(
        b["sibling_source_id"] == "conv_source" && b["labels"][CLIENT_CREATE_TOKEN_LABEL] == TOKEN
    );
    assert!(b.get("project_id").is_none());
    let no_mint = r#"{"single_user":true,"accounts_enabled":false,"sibling_sessions":true,"managed_sandboxes_enabled":true,"sandbox_provider":"modal"}"#;
    c.transport().ok("/v1/info", no_mint);
    sbx(&sel("mac"), &target, "").unwrap();
    assert!(c.transport().last_body().get("host_id").is_none());
    let mut gone = sel("mac");
    gone.agent_id = "ag_gone".into();
    unavail(sbx(&gone, &SandboxTarget::default(), ""));
}

#[test]
fn server_refusals_create_and_send_and_fresh_source() {
    let src_row = r#"{"id":"conv_source","status":"idle","created_at":1,"title":"Coordinator","host_id":"mac","workspace":"/work/app","permission_level":4}"#;
    let e1 = r#"{"queued":false,"item_id":"item_1"}"#;
    let e2 = r#"{"error":{"message":"no"}}"#;
    let t = server("any_host");
    t.ok("/v1/sessions/conv_source", src_row);
    t.queue(
        "POST",
        "/v1/sessions/conv_new/events",
        [(202, e1), (400, e2)],
    );
    let c = connected(t);
    let refusal = |st: u16, msg: &str, want: &str| {
        let body = format!(r#"{{"error":{{"message":"{msg}"}}}}"#);
        c.transport().queue("POST", "/v1/sessions", [(st, body)]);
        let e = err(run(c.create_nested_session(
            &sel("mac"),
            &req("mac"),
            "",
            None,
        )));
        assert!(
            matches!(e, E::Creation(CE::Rejected { status, message }) if status == st && message == want)
        );
    };
    refusal(403, "Nested agents are disabled", NESTED_AGENTS_UNAVAILABLE);
    let gone = "The source session is no longer available. Nothing was created.";
    refusal(409, "Sibling source is no longer available", gone);
    let cap = "A family supports up to 100 sessions";
    refusal(400, cap, cap);
    c.transport().queue("POST", "/v1/sessions", [(503, "{}")]);
    let got = run(c.create_nested_session(&sel("mac"), &req("mac"), "", None));
    assert_eq!(got, Err(E::Creation(CE::Uncertain)));

    let send = |s: &CreationSelection, r: &NestedRequest, msg: &str| {
        run(c.create_nested_session_and_send(s, r, "", msg))
    };
    let ok = send(&sel("mac"), &req("mac"), "Write the tests")
        .unwrap()
        .first_message;
    assert!(matches!(ok, FirstMessage::Sent(_)));
    let lines = c.transport().lines();
    let tail = "POST /v1/sessions,POST /v1/sessions/conv_new/events";
    assert_eq!(lines[lines.len() - 2..].join(","), tail);
    let fail = send(&sel("mac"), &req("mac"), "Again")
        .unwrap()
        .first_message;
    assert!(matches!(fail, FirstMessage::Failed(_)));
    let mut no_tok = req("mac");
    no_tok.client_token = String::new();
    assert!(send(&sel("box"), &no_tok, "Never").is_err());

    let src = run(c.nested_source("conv_source")).unwrap();
    assert!(src.title == "Coordinator" && src.workspace == "/work/app");
    assert!(matches!(
        err(run(c.nested_source("conv_missing"))),
        E::SessionNotFound { .. }
    ));
    assert!(matches!(
        err(run(c.nested_source("bad id"))),
        E::InvalidIdentifier { .. }
    ));
}
