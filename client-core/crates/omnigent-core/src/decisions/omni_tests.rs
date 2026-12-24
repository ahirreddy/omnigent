//! Omnigent policy, MCP, workflow, and mirrored subagent decision tests.

use std::collections::BTreeMap;

use omnigent_protocol::{ElicitationRequest, ElicitationValue, FromWire, ServerStreamEvent};
use serde_json::{Value, json};

use super::*;
use crate::auth::endpoint::ServerEndpoint;
use crate::client::test_support::fixture_json;

fn omni(name: &str) -> (Decision, Value) {
    let fixture = fixture_json(&format!("decisions/{name}.json"));
    (
        card(&fixture["elicitation"], "conv_a"),
        fixture["answer"].clone(),
    )
}

fn card(elicitation: &Value, carrying_session: &str) -> Decision {
    Decision::from_request(
        &ElicitationRequest::from_value(elicitation.clone()).unwrap(),
        carrying_session,
    )
}

fn posted(card: &Decision, response: &DecisionResponse) -> Value {
    serde_json::to_value(card.result_for(response).unwrap()).unwrap()
}

fn form_response(answer: &Value) -> DecisionResponse {
    DecisionResponse::Form(serde_json::from_value(answer["content"].clone()).unwrap())
}

#[test]
fn policy_ask_and_held_gates_are_inline_approvals() {
    let (tool_call, answer) = omni("Omni--PolicyAsk--ToolCall");
    assert_eq!(tool_call.kind, DecisionKind::Approval);
    assert_eq!(tool_call.external_url(), None);
    assert_eq!(
        tool_call.policy_name.as_deref(),
        Some("__ask_on_scheduled_task_change")
    );
    assert_eq!(posted(&tool_call, &DecisionResponse::Approve), answer);

    let held = fixture_json("decisions/Omni--PolicyAsk--HeldGate.json");
    for key in ["elicitation", "request_phase"] {
        let gate = card(&held[key], "conv_a");
        assert_eq!(gate.kind, DecisionKind::Approval, "{key}");
        assert!(!gate.accepts_feedback());
        assert_eq!(posted(&gate, &DecisionResponse::Decline), held["answer"]);
    }
}

#[test]
fn mcp_forms_python_optional_fields_url_and_workflow_questions() {
    let (form_card, answer) = omni("Omni--McpElicitation--Form");
    assert_eq!(form_card.form().unwrap().fields.len(), 2);
    assert_eq!(posted(&form_card, &form_response(&answer)), answer);

    let (opt_card, answer) = omni("Omni--McpElicitation--OptionalFields");
    let opt_form = opt_card.form().unwrap();
    let required: Vec<(&str, bool)> = opt_form
        .fields
        .iter()
        .map(|field| (field.key.as_str(), field.required))
        .collect();
    assert_eq!(
        required,
        [
            ("attempts", false),
            ("channel", false),
            ("hotfix", false),
            ("notes", false),
            ("version", true),
        ]
    );
    assert_eq!(posted(&opt_card, &form_response(&answer)), answer);
    let below = DecisionResponse::Form(BTreeMap::from([
        (
            "version".to_owned(),
            ElicitationValue::Text("2.4.0".to_owned()),
        ),
        ("attempts".to_owned(), ElicitationValue::Integer(0)),
    ]));
    assert!(matches!(
        opt_card.result_for(&below),
        Err(DecisionError::InvalidAnswer(
            AnswerError::BelowMinimum { .. }
        ))
    ));

    let (url_card, answer) = omni("Omni--McpElicitation--Url");
    assert_eq!(
        url_card.external_url(),
        Some("https://tracker.example.com/oauth/consent?request=42")
    );
    assert_eq!(posted(&url_card, &DecisionResponse::Approve), answer);

    let (workflow, answer) = omni("Omni--WorkflowRequestInput");
    assert_eq!(workflow.form().unwrap().fields.len(), 2);
    assert_eq!(posted(&workflow, &form_response(&answer)), answer);
}

#[test]
fn mirrored_subagent_requests_route_to_child_and_retire_on_parent() {
    let fixture = fixture_json("decisions/Subagent--MirroredRequests.json");
    let endpoint = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
    let requests = fixture["requests"].as_array().unwrap();
    let mut parent = SessionDecisions::new("conv_parent");

    let mut ids = Vec::new();
    for entry in requests {
        let label = entry["label"].as_str().unwrap();
        let req = ElicitationRequest::from_value(entry["elicitation"].clone()).unwrap();
        assert_eq!(parent.apply_request(&req), RequestOutcome::Added);
        ids.push(req.elicitation_id.clone());

        let decision = card(&entry["elicitation"], "conv_parent");
        assert!(decision.targets_other_session(), "{label}");
        let response = match label {
            "codex-request-user-input" | "pi-editor" => form_response(&entry["answer"]),
            "omni-policy-ask" => DecisionResponse::Decline,
            "mcp-url" | "kiro-unconfirmed" => DecisionResponse::Approve,
            "agy-permission" => DecisionResponse::ApprovePersist(PersistMode::Always),
            other => panic!("no response for {other}"),
        };
        let http = decision
            .resolve_request(&response)
            .unwrap()
            .http_request(&endpoint, None, ResolveRoute::Dedicated)
            .unwrap();
        assert_eq!(
            http.url,
            format!(
                "http://127.0.0.1:6767/v1/sessions/conv_child/elicitations/{}/resolve",
                decision.id
            ),
            "{label}"
        );
        let body: Value = serde_json::from_slice(&http.body.unwrap()).unwrap();
        assert_eq!(body, entry["answer"], "{label}");
    }

    for id in &ids {
        assert!(parent.needs_response());
        let resolved = ServerStreamEvent::from_value(json!({
            "type": "response.elicitation_resolved", "elicitation_id": id, "action": "accept",
        }))
        .unwrap();
        parent.apply_event(&resolved);
    }
    assert!(!parent.needs_response());
    assert!(matches!(
        parent.prepare_resolve(&ids[0], &DecisionResponse::Form(BTreeMap::new()), false),
        Err(DecisionError::AlreadyResolved { .. })
    ));
}
