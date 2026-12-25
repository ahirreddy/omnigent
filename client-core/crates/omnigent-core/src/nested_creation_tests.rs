//! Add nested agent rules: destination policy matrix, composer host choices, and request bodies.

use super::*;
use crate::creation::{CreationCapabilities, CreationHost, HarnessReadiness};
use crate::session_families::SiblingDestinations;
use crate::testing::{asserts, chk, eqs, for_cases};
use serde_json::{Value, json};
fn host(id: &str, sandbox: Option<&str>) -> CreationHost {
    CreationHost {
        host_id: id.into(),
        name: id.into(),
        status: "online".into(),
        sandbox_provider: sandbox.map(str::to_owned),
        configured_harnesses: Some(
            std::iter::once(("codex-native".into(), HarnessReadiness::Ready)).collect(),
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
fn sel(host_id: &str) -> CreationSelection {
    CreationSelection {
        host_id: host_id.into(),
        agent_id: "ag_codex".into(),
        workspace: "/work/app".into(),
        ..CreationSelection::default()
    }
}
fn req() -> NestedRequest {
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
    for_cases! { (pol, dest, src, ok) in {
        (CurrentHost, Host("mac"), Some("mac"), true); (CurrentHost, Host("box"), Some("mac"), false);
        (CurrentHost, NewSandbox, Some("mac"), false); (CurrentHostOrNewSandbox, NewSandbox, Some("mac"), true);
        (CurrentHostOrNewSandbox, Host("box"), Some("mac"), false); (AnyHost, Host("box"), None, true);
    } { assert_eq!(destination_refusal(pol, src, dest).is_none(), ok); } }
    let (any_cat, cur_cat, sbx) = (
        catalog(AnyHost, true),
        catalog(CurrentHost, true),
        SandboxTarget::default(),
    );
    let (any, cur) = (
        NestedHostChoices::new(&any_cat, Some("sbx_source")),
        NestedHostChoices::new(&cur_cat, Some("sbx_source")),
    );
    let mut off = any_cat.clone();
    off.capabilities.sibling_sessions = false;
    eqs! {
        any.host_ids => ["mac", "box", "sbx_source"];
        any_cat.validate_nested(&sel("sbx_source"), &[], Some("sbx_source")) => Ok(());
        catalog(CurrentHostOrNewSandbox, true).validate_nested_sandbox(&sel("mac"), &sbx, None) => Ok(());
        off.validate_nested(&sel("mac"), &[], Some("mac")) => Err(CreationError::Unavailable(NESTED_AGENTS_UNAVAILABLE.into()));
    }
    chk! { cur_cat.validate_nested(&sel("box"), &[], Some("mac")) => Err(CreationError::Unavailable(_)); cur_cat.validate_nested_sandbox(&sel("mac"), &sbx, Some("mac")) => Err(CreationError::Unavailable(_)); }
    asserts! { any.offers_new_sandbox; any.allows_host("box"); !any.allows_host("sbx_other"); cur.host_ids == ["sbx_source"]; !cur.offers_new_sandbox; any_cat.nested_unavailable_reason("ag_codex", "sbx_other", Some("sbx_source")).is_some(); }
}

#[test]
fn creation_bodies_and_server_rejection_messages() {
    let agent = catalog(SiblingDestinations::AnyHost, true).agents[0].clone();
    let mut filed = sel("mac");
    filed.project_id = Some("proj_1".into());
    let body = nested_creation_body(&filed, "", &agent, None, &req());
    let tgt = SandboxTarget {
        provider: Some("modal".into()),
        ..SandboxTarget::default()
    };
    let sbx = nested_sandbox_creation_body(&filed, &tgt, "", &agent, &req());
    for_cases! { (raw, status, expected) in {
        ("Nested agents are disabled", 403, NESTED_AGENTS_UNAVAILABLE);
        ("Sibling source is no longer available", 409, "The source session is no longer available. Nothing was created.");
        ("A family supports up to 100 sessions", 400, "A family supports up to 100 sessions");
    } { assert_eq!(nested_rejection(format!(r#"{{"error":{{"code":"forbidden","message":"{raw}"}}}}"#).as_bytes(), status), expected, "{raw}"); } }
    eqs! { body["labels"][CLIENT_CREATE_TOKEN_LABEL] => "0123456789abcdef0123456789abcdef"; with_sibling_fields(json!("bad"), &req(), &filed, &agent) => json!("bad"); }
    asserts! {
        body["sibling_source_id"] == "conv_source"; body["host_type"] == "external";
        ["project_id", "initial_items", "parent_session_id", "title"].iter().all(|k| body.get(k).is_none());
        sbx["host_type"] == "managed"; sbx["workspace"] == Value::Null; nested_rejection(b"<html>", 409).contains("HTTP 409");
    }
}
