//! Omnigent policy, MCP, workflow, and mirrored subagent decision tests.

use super::tests::{card, chk, form_resp, form_vals, ok_fix, ok_fix_form, ok_post, req};
use super::*;
use crate::{auth::endpoint::ServerEndpoint, client::test_support::fixture_json, testing::eqs};
use DecisionKind as Kind;
use DecisionResponse as Resp;
use omnigent_protocol::{FromWire, ServerStreamEvent};
use serde_json::{Value, json};
use std::collections::HashMap;

#[test]
fn policy_ask_mcp_forms_url_and_workflow_questions() {
    let tc = ok_fix("Omni--PolicyAsk--ToolCall", &Resp::Approve);
    let held = fixture_json("decisions/Omni--PolicyAsk--HeldGate.json");
    for key in ["elicitation", "request_phase"] {
        let gate = card(&held[key], "conv_a");
        assert!(
            gate.kind == Kind::Approval && !gate.accepts_feedback(),
            "{key}"
        );
        ok_post(&gate, &Resp::Decline, &held["answer"]);
    }
    for name in ["Omni--McpElicitation--Form", "Omni--WorkflowRequestInput"] {
        assert_eq!(
            ok_fix_form(name).0.form().unwrap().fields.len(),
            2,
            "{name}"
        );
    }
    let (opt, _) = ok_fix_form("Omni--McpElicitation--OptionalFields");
    let reqs: Vec<_> = opt
        .form()
        .unwrap()
        .fields
        .iter()
        .map(|f| format!("{}:{}", f.key, f.required))
        .collect();
    chk(
        &opt.result_for(&Resp::Form {
            values: form_vals(r#"{"version":"2.4.0","attempts":0}"#),
        }),
        "BelowMinimum",
    );
    eqs! {
        (&tc.kind, tc.external_url(), tc.policy_name.as_deref()) => (&Kind::Approval, None, Some("__ask_on_scheduled_task_change"));
        reqs.join(",") => "attempts:false,channel:false,hotfix:false,notes:false,version:true";
        ok_fix("Omni--McpElicitation--Url", &Resp::Approve).external_url() => Some("https://tracker.example.com/oauth/consent?request=42");
    }
}

#[test]
fn mirrored_subagent_requests_route_to_child_and_retire_on_parent() {
    let fixture = fixture_json("decisions/Subagent--MirroredRequests.json");
    let ep = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
    let (mut parent, mut ids) = (SessionDecisions::new("conv_parent"), Vec::new());
    for entry in fixture["requests"].as_array().unwrap() {
        let (label, request) = (
            entry["label"].as_str().unwrap(),
            req(entry["elicitation"].clone()),
        );
        assert_eq!(parent.apply_request(&request), RequestOutcome::Added);
        ids.push(request.elicitation_id);
        let d = card(&entry["elicitation"], "conv_parent");
        assert!(d.targets_other_session(), "{label}");
        let resp = match label {
            "codex-request-user-input" | "pi-editor" => form_resp(&entry["answer"]),
            "omni-policy-ask" => Resp::Decline,
            "mcp-url" | "kiro-unconfirmed" => Resp::Approve,
            "agy-permission" => Resp::ApprovePersist {
                mode: PersistMode::Always,
            },
            other => panic!("no response for {other}"),
        };
        let http = d
            .resolve_request(&resp)
            .unwrap()
            .http_request(&ep, None, ResolveRoute::Dedicated)
            .unwrap();
        let body: Value = serde_json::from_slice(&http.body.unwrap()).unwrap();
        assert_eq!(
            (http.url, body),
            (
                format!(
                    "http://127.0.0.1:6767/v1/sessions/conv_child/elicitations/{}/resolve",
                    d.id
                ),
                entry["answer"].clone()
            ),
            "{label}"
        );
    }
    for id in &ids {
        assert!(parent.needs_response());
        parent.apply_event(&ServerStreamEvent::from_value(json!({"type": "response.elicitation_resolved", "elicitation_id": id, "action": "accept"})).unwrap());
    }
    assert!(!parent.needs_response());
    chk(
        &parent.prepare_resolve(
            &ids[0],
            &Resp::Form {
                values: HashMap::new(),
            },
            false,
        ),
        "AlreadyResolved",
    );
}
