//! Add nested agent rules: destination policy matrix, composer host choices, and request bodies.

use serde_json::{Value, json};

use crate::session_families::SiblingDestinations;

use super::*;
use crate::creation::{CreationCapabilities, CreationHost, HarnessReadiness};

fn host(id: &str, sandbox: Option<&str>) -> CreationHost {
    CreationHost {
        host_id: id.into(),
        name: id.into(),
        status: "online".into(),
        sandbox_provider: sandbox.map(str::to_owned),
        configured_harnesses: Some(
            std::iter::once(("codex-native".to_owned(), HarnessReadiness::Ready)).collect(),
        ),
    }
}

fn catalog(policy: SiblingDestinations, sandboxes: bool) -> CreationCatalog {
    CreationCatalog {
        hosts: vec![
            host("mac", None),
            host("box", None),
            host("sbx_source", Some("modal")),
            host("sbx_other", Some("modal")),
        ],
        agents: vec![CreationAgent {
            id: "ag_codex".into(),
            name: "Codex".into(),
            harness: Some("codex-native".into()),
            ..CreationAgent::default()
        }],
        capabilities: CreationCapabilities {
            managed_sandboxes: sandboxes,
            default_sandbox_provider: Some("modal".into()),
            sibling_sessions: true,
            sibling_destinations: policy,
            ..CreationCapabilities::default()
        },
    }
}

fn selection(host_id: &str) -> CreationSelection {
    CreationSelection {
        host_id: host_id.into(),
        agent_id: "ag_codex".into(),
        workspace: "/work/app".into(),
        ..CreationSelection::default()
    }
}

fn request() -> NestedRequest {
    NestedRequest {
        source_id: "conv_source".into(),
        source_host_id: Some("mac".into()),
        client_token: "0123456789abcdef0123456789abcdef".into(),
    }
}

#[test]
fn destination_policy_host_choices_and_validation() {
    use NestedDestination::{Host, NewSandbox};
    use SiblingDestinations::{AnyHost, CurrentHost, CurrentHostOrNewSandbox};
    for (policy, dest, src, allowed) in [
        (CurrentHost, Host("mac"), Some("mac"), true),
        (CurrentHost, Host("box"), Some("mac"), false),
        (CurrentHost, NewSandbox, Some("mac"), false),
        (CurrentHost, Host("mac"), None, false),
        (CurrentHostOrNewSandbox, Host("mac"), Some("mac"), true),
        (CurrentHostOrNewSandbox, Host("box"), Some("mac"), false),
        (CurrentHostOrNewSandbox, NewSandbox, Some("mac"), true),
        (AnyHost, Host("box"), None, true),
        (AnyHost, NewSandbox, Some("mac"), true),
    ] {
        assert_eq!(
            destination_refusal(policy, src, dest).is_none(),
            allowed,
            "{policy:?} {dest:?}"
        );
    }

    let any_cat = catalog(AnyHost, true);
    let any = NestedHostChoices::new(&any_cat, Some("sbx_source"));
    assert_eq!(any.host_ids, ["mac", "box", "sbx_source"]);
    assert!(
        any.offers_new_sandbox
            && any.offers_connect_host
            && any.allows_host("box")
            && !any.allows_host("sbx_other")
    );

    let current = NestedHostChoices::new(&catalog(CurrentHost, true), Some("sbx_source"));
    assert!(
        current.host_ids == ["sbx_source"]
            && !current.offers_new_sandbox
            && !current.offers_connect_host
    );
    let or_sbx = NestedHostChoices::new(&catalog(CurrentHostOrNewSandbox, true), Some("mac"));
    assert!(or_sbx.host_ids == ["mac"] && or_sbx.offers_new_sandbox && !or_sbx.offers_connect_host);
    assert!(!NestedHostChoices::new(&catalog(AnyHost, false), Some("mac")).offers_new_sandbox);

    assert_eq!(
        any_cat.validate_nested(&selection("sbx_source"), &[], Some("sbx_source")),
        Ok(())
    );
    assert!(
        any_cat
            .nested_unavailable_reason("ag_codex", "sbx_other", Some("sbx_source"))
            .is_some()
    );
    assert!(matches!(
        catalog(CurrentHost, true).validate_nested(&selection("box"), &[], Some("mac")),
        Err(CreationError::Unavailable(r)) if r.contains("current host")
    ));
    assert!(matches!(
        catalog(CurrentHost, true).validate_nested_sandbox(&selection("mac"), &SandboxTarget::default(), Some("mac")),
        Err(CreationError::Unavailable(r)) if r.contains("current host")
    ));
    assert_eq!(
        catalog(CurrentHostOrNewSandbox, true).validate_nested_sandbox(
            &selection("mac"),
            &SandboxTarget::default(),
            None
        ),
        Ok(())
    );
    let mut off = any_cat;
    off.capabilities.sibling_sessions = false;
    assert_eq!(
        off.validate_nested(&selection("mac"), &[], Some("mac")),
        Err(CreationError::Unavailable(
            NESTED_AGENTS_UNAVAILABLE.to_owned()
        ))
    );
}

#[test]
fn creation_bodies_and_server_rejection_messages() {
    let agent = catalog(SiblingDestinations::AnyHost, true).agents[0].clone();
    let filed = CreationSelection {
        project_id: Some("proj_1".into()),
        ..selection("mac")
    };
    let body = nested_creation_body(&filed, "", &agent, None, &request());
    assert_eq!(body["sibling_source_id"], "conv_source");
    assert_eq!(body["host_type"], "external");
    assert_eq!(
        body["labels"][CLIENT_CREATE_TOKEN_LABEL],
        "0123456789abcdef0123456789abcdef"
    );
    assert_eq!(body["labels"]["omnigent.wrapper"], "codex-native-ui");
    for absent in [
        "project_id",
        "initial_items",
        "parent_session_id",
        "git",
        "title",
    ] {
        assert!(body.get(absent).is_none(), "{absent}");
    }

    let sbx = nested_sandbox_creation_body(
        &filed,
        &SandboxTarget {
            provider: Some("modal".into()),
            ..SandboxTarget::default()
        },
        "",
        &agent,
        &request(),
    );
    assert_eq!(sbx["host_type"], "managed");
    assert_eq!(sbx["sibling_source_id"], "conv_source");
    assert_eq!(sbx["workspace"], Value::Null);
    assert!(sbx.get("project_id").is_none());
    assert_eq!(
        with_sibling_fields(json!("bad"), &request(), &filed, &agent),
        json!("bad")
    );

    let err = |m: &str| format!(r#"{{"error":{{"code":"forbidden","message":"{m}"}}}}"#);
    for (raw, status, expected) in [
        ("Nested agents are disabled", 403, NESTED_AGENTS_UNAVAILABLE),
        (
            "Session is not owned or available",
            403,
            "Only the owner of an active session can add a nested agent to it.",
        ),
        (
            "Sessions shared with edit access cannot send messages",
            403,
            "A session shared with edit access can't have nested agents.",
        ),
        (
            "Sibling source is no longer available",
            409,
            "The source session is no longer available. Nothing was created.",
        ),
        (
            "This session ID is still used by another family",
            409,
            "The source session already belongs to another group. Nothing was created.",
        ),
        (
            "A family supports up to 100 sessions",
            400,
            "A family supports up to 100 sessions",
        ),
    ] {
        assert_eq!(
            nested_rejection(err(raw).as_bytes(), status),
            expected,
            "{raw}"
        );
    }
    assert_eq!(
        nested_rejection(b"<html>", 409),
        "The server rejected session creation (HTTP 409). Review your choices."
    );
}
