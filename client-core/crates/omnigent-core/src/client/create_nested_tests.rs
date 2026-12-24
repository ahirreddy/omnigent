//! Add nested agent over REST: create payload, policy/capability pre-flight, approval inheritance,
//! sandbox targeting, and server refusal mapping.

use futures::executor::block_on;
use serde_json::{Value, json};

use crate::client::SessionError;
use crate::client::create::FirstMessage;
use crate::client::sessions::test_support::summary_of;
use crate::client::test_support::{Reply, RouteTransport, body_json, connected};
use crate::creation::{CreationError, CreationSelection, SandboxTarget};
use crate::nested_creation::{CLIENT_CREATE_TOKEN_LABEL, NESTED_AGENTS_UNAVAILABLE, NestedRequest};

const TOKEN: &str = "0123456789abcdef0123456789abcdef";

fn server(policy: &str) -> RouteTransport {
    let transport = RouteTransport::local();
    let host = |id: &str, sbx: &str| {
        format!(
            r#"{{"host_id":"{id}","name":"{id}","status":"online"{sbx},"configured_harnesses":{{"codex-native":true}}}}"#
        )
    };
    transport
        .ok("/v1/info", format!(r#"{{"single_user":true,"accounts_enabled":false,"sibling_sessions":true,"sibling_session_destinations":"{policy}","managed_sandboxes_enabled":true,"sandbox_provider":"modal","request_managed_sandbox_host_id":true}}"#))
        .ok("/v1/hosts", format!(r#"{{"hosts":[{},{},{}]}}"#, host("mac", ""), host("box", ""), host("sbx", r#","sandbox_provider":"modal""#)))
        .ok("/v1/agents", r#"{"data":[{"id":"ag_codex","name":"Codex","harness":"codex-native"}],"has_more":false}"#)
        .ok("/v1/hosts/mac/harnesses/codex-native/model-options", r#"{"models":[{"id":"fast","model":"codex-fast"}]}"#)
        .respond(Some("POST"), "/v1/sessions", None, Reply::json(201, r#"{"id":"conv_new","status":"idle","created_at":1,"agent_id":"ag_codex","host_id":"mac","permission_level":4}"#));
    transport
}

fn selection(host_id: &str) -> CreationSelection {
    CreationSelection {
        host_id: host_id.into(),
        agent_id: "ag_codex".into(),
        workspace: "/work/app".into(),
        project_id: Some("proj_ignored".into()),
        ..CreationSelection::default()
    }
}

fn request(source_host: &str) -> NestedRequest {
    NestedRequest {
        source_id: "conv_source".into(),
        source_host_id: Some(source_host.into()),
        client_token: TOKEN.into(),
    }
}

#[test]
fn create_token_and_nested_create_contract() {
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
    for labels in [
        json!({}),
        json!({CLIENT_CREATE_TOKEN_LABEL: ""}),
        Value::Null,
    ] {
        assert_eq!(
            summary_of(&json!({"labels": labels}), Some(&created), true).client_create_token,
            None
        );
    }

    let core = connected(server("any_host"));
    assert_eq!(
        block_on(core.create_nested_session(&selection("mac"), &request("mac"), " ", None))
            .unwrap()
            .session_id,
        "conv_new"
    );
    let body = body_json(&core.transport().writes()[0]);
    assert_eq!(
        (
            body["sibling_source_id"].as_str(),
            body["host_id"].as_str(),
            body["workspace"].as_str()
        ),
        (Some("conv_source"), Some("mac"), Some("/work/app"))
    );
    assert_eq!(body["labels"][CLIENT_CREATE_TOKEN_LABEL], TOKEN);
    for absent in ["project_id", "initial_items", "parent_session_id", "title"] {
        assert!(body.get(absent).is_none(), "{absent}: {body}");
    }

    block_on(core.create_nested_session(&selection("sbx"), &request("sbx"), "", None)).unwrap();
    block_on(core.create_nested_session(
        &CreationSelection {
            model: Some("codex-fast".into()),
            ..selection("mac")
        },
        &request("sbx"),
        "",
        None,
    ))
    .unwrap();
    let bodies = core.transport().write_bodies();
    assert_eq!(
        (
            bodies[1]["host_id"].as_str(),
            bodies[2]["model_override"].as_str()
        ),
        (Some("sbx"), Some("codex-fast"))
    );

    assert!(matches!(
        block_on(core.create_nested_session(
            &CreationSelection {
                model: Some("retired".into()),
                ..selection("mac")
            },
            &request("sbx"),
            "",
            None
        )),
        Err(SessionError::Creation(CreationError::Unavailable(_)))
    ));
    assert!(matches!(
        block_on(core.create_nested_session(&selection("sbx"), &request("mac"), "", None)),
        Err(SessionError::Creation(CreationError::Unavailable(_)))
    ));
    assert_eq!(core.transport().writes().len(), 3);
}

#[test]
fn inheriting_approval_mode_respects_source_and_destination() {
    for (harness, mode, host, expected_arg) in [
        ("codex-native", "read-only", "box", Some("read-only")),
        (
            "codex-native",
            "ask-for-approval",
            "mac",
            Some("approvals_reviewer=\"user\""),
        ),
        (
            "codex-native",
            "full-access",
            "mac",
            Some("danger-full-access"),
        ),
        (
            "claude-native",
            "auto",
            "mac",
            Some("approvals_reviewer=\"auto_review\""),
        ),
        ("codex-native", "full-access", "box", None),
        ("claude-native", "bypassPermissions", "mac", None),
    ] {
        let transport = server("any_host");
        transport.ok("/v1/sessions/conv_source", json!({"id":"conv_source","host_id":"mac","created_at":1,"status":"idle","harness":harness,"permission_mode":mode,"permission_level":4}).to_string());
        let core = connected(transport);
        let sel = CreationSelection {
            approval_mode: Some("inherit".into()),
            ..selection(host)
        };
        let result = block_on(core.create_nested_session(&sel, &request("mac"), "", None));
        if let Some(expected_arg) = expected_arg {
            result.unwrap();
            assert!(
                core.transport().write_bodies()[0]["terminal_launch_args"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .any(|a| a == expected_arg)
            );
        } else {
            assert!(result.is_err() && core.transport().writes().is_empty());
        }
    }
}

#[test]
fn preflight_policy_capability_and_input_validation() {
    let core = connected(server("current_host"));
    assert!(
        matches!(block_on(core.create_nested_session(&selection("box"), &request("mac"), "", None)), Err(SessionError::Creation(CreationError::Unavailable(r))) if r.contains("current host"))
    );
    assert!(matches!(
        block_on(core.create_nested_sandbox_session(
            &selection("mac"),
            &SandboxTarget::default(),
            &request("mac"),
            ""
        )),
        Err(SessionError::Creation(CreationError::Unavailable(_)))
    ));
    core.transport().ok(
        "/v1/info",
        r#"{"single_user":true,"accounts_enabled":false}"#,
    );
    assert_eq!(
        block_on(core.create_nested_session(&selection("mac"), &request("mac"), "", None)),
        Err(SessionError::Creation(CreationError::Unavailable(
            NESTED_AGENTS_UNAVAILABLE.into()
        )))
    );
    for bad in [
        NestedRequest {
            client_token: "not a token".into(),
            ..request("mac")
        },
        NestedRequest {
            source_id: String::new(),
            ..request("mac")
        },
        NestedRequest {
            source_host_id: Some("../x".into()),
            ..request("mac")
        },
    ] {
        assert!(matches!(
            block_on(core.create_nested_session(&selection("mac"), &bad, "", None)),
            Err(SessionError::InvalidIdentifier { .. })
        ));
    }
    let long = "x".repeat(121);
    assert!(matches!(
        block_on(core.create_nested_session(&selection("mac"), &request("mac"), &long, None)),
        Err(SessionError::Creation(CreationError::Unavailable(_)))
    ));
    assert_eq!(core.transport().writes(), []);
}

#[test]
fn new_sandbox_contract_and_host_id_minting() {
    let core = connected(server("current_host_or_new_sandbox"));
    let target = SandboxTarget {
        provider: Some("modal".into()),
        host_id: Some("fedcba9876543210fedcba9876543210".into()),
        ..SandboxTarget::default()
    };
    assert_eq!(
        block_on(core.create_nested_sandbox_session(
            &selection("mac"),
            &target,
            &request("mac"),
            "Spike"
        ))
        .unwrap()
        .session_id,
        "conv_new"
    );
    let body = body_json(&core.transport().writes()[0]);
    assert_eq!(
        (
            body["host_type"].as_str(),
            body["host_id"].as_str(),
            body["sibling_source_id"].as_str(),
            body["title"].as_str()
        ),
        (
            Some("managed"),
            Some("fedcba9876543210fedcba9876543210"),
            Some("conv_source"),
            Some("Spike")
        )
    );
    assert!(body["labels"][CLIENT_CREATE_TOKEN_LABEL] == TOKEN && body.get("project_id").is_none());

    core.transport().ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"sibling_sessions":true,"managed_sandboxes_enabled":true,"sandbox_provider":"modal"}"#);
    block_on(core.create_nested_sandbox_session(&selection("mac"), &target, &request("mac"), ""))
        .unwrap();
    assert!(core.transport().write_bodies()[1].get("host_id").is_none());
    let unregistered = CreationSelection {
        agent_id: "ag_gone".into(),
        ..selection("mac")
    };
    assert!(matches!(
        block_on(core.create_nested_sandbox_session(
            &unregistered,
            &SandboxTarget::default(),
            &request("mac"),
            ""
        )),
        Err(SessionError::Creation(CreationError::Unavailable(_)))
    ));
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn server_refusals_create_and_send_and_fresh_source() {
    let transport = server("any_host");
    transport
        .ok("/v1/sessions/conv_source", r#"{"id":"conv_source","status":"idle","created_at":1,"title":"Coordinator","host_id":"mac","workspace":"/work/app","permission_level":4}"#)
        .enqueue("POST", "/v1/sessions/conv_new/events", vec![Reply::json(202, r#"{"queued":false,"item_id":"item_1"}"#), Reply::json(400, r#"{"error":{"message":"no"}}"#)]);
    let core = connected(transport);

    for (status, message, expected) in [
        (403, "Nested agents are disabled", NESTED_AGENTS_UNAVAILABLE),
        (
            409,
            "Sibling source is no longer available",
            "The source session is no longer available. Nothing was created.",
        ),
        (
            400,
            "A family supports up to 100 sessions",
            "A family supports up to 100 sessions",
        ),
    ] {
        core.transport().enqueue(
            "POST",
            "/v1/sessions",
            vec![Reply::json(
                status,
                format!(r#"{{"error":{{"message":"{message}"}}}}"#),
            )],
        );
        assert_eq!(
            block_on(core.create_nested_session(&selection("mac"), &request("mac"), "", None)),
            Err(SessionError::Creation(CreationError::Rejected {
                status,
                message: expected.into()
            }))
        );
    }
    core.transport()
        .enqueue("POST", "/v1/sessions", vec![Reply::json(503, "{}")]);
    assert_eq!(
        block_on(core.create_nested_session(&selection("mac"), &request("mac"), "", None)),
        Err(SessionError::Creation(CreationError::Uncertain))
    );

    assert!(matches!(
        block_on(core.create_nested_session_and_send(
            &selection("mac"),
            &request("mac"),
            "",
            "Write the tests"
        ))
        .unwrap()
        .first_message,
        FirstMessage::Sent(_)
    ));
    let lines = core.transport().lines();
    assert_eq!(
        lines[lines.len() - 2..],
        ["POST /v1/sessions", "POST /v1/sessions/conv_new/events"]
    );
    assert!(matches!(
        block_on(core.create_nested_session_and_send(
            &selection("mac"),
            &request("mac"),
            "",
            "Again"
        ))
        .unwrap()
        .first_message,
        FirstMessage::Failed(_)
    ));
    assert!(
        block_on(core.create_nested_session_and_send(
            &selection("box"),
            &NestedRequest {
                client_token: String::new(),
                ..request("mac")
            },
            "",
            "Never"
        ))
        .is_err()
    );

    let src = block_on(core.nested_source("conv_source")).unwrap();
    assert_eq!(
        (src.title.as_str(), src.workspace.as_str()),
        ("Coordinator", "/work/app")
    );
    assert!(matches!(
        block_on(core.nested_source("conv_missing")),
        Err(SessionError::SessionNotFound { .. })
    ));
    assert!(matches!(
        block_on(core.nested_source("bad id")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
}
