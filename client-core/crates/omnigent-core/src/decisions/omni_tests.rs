//! Omnigent policy, MCP, workflow, and mirrored subagent decision tests.

use std::collections::BTreeMap;

use omnigent_protocol::{FromWire, ServerStreamEvent};
use serde_json::{Value, json};

use super::tests::{card, chk, form_resp, ok_fix, ok_fix_form, ok_post, req, vals};
use super::*;
use crate::auth::endpoint::ServerEndpoint;
use crate::client::test_support::fixture_json;
use DecisionKind as Kind;
use DecisionResponse as Resp;

#[test]
fn policy_ask_mcp_forms_url_and_workflow_questions() {
    let tc = ok_fix("Omni--PolicyAsk--ToolCall", &Resp::Approve);
    assert_eq!((&tc.kind, tc.external_url()), (&Kind::Approval, None));
    assert_eq!(
        tc.policy_name.as_deref(),
        Some("__ask_on_scheduled_task_change")
    );
    let held = fixture_json("decisions/Omni--PolicyAsk--HeldGate.json");
    for key in ["elicitation", "request_phase"] {
        let gate = card(&held[key], "conv_a");
        assert_eq!(gate.kind, Kind::Approval, "{key}");
        assert!(!gate.accepts_feedback());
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
    let fs = &opt.form().unwrap().fields;
    let reqs: Vec<_> = fs
        .iter()
        .map(|f| format!("{}:{}", f.key, f.required))
        .collect();
    let want_r = "attempts:false,channel:false,hotfix:false,notes:false,version:true";
    assert_eq!(reqs.join(","), want_r);
    let below = Resp::Form(vals(r#"{"version":"2.4.0","attempts":0}"#));
    chk(&opt.result_for(&below), "BelowMinimum");
    let url = ok_fix("Omni--McpElicitation--Url", &Resp::Approve);
    let want_u = Some("https://tracker.example.com/oauth/consent?request=42");
    assert_eq!(url.external_url(), want_u);
}

#[test]
fn mirrored_subagent_requests_route_to_child_and_retire_on_parent() {
    let fixture = fixture_json("decisions/Subagent--MirroredRequests.json");
    let ep = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
    let mut parent = SessionDecisions::new("conv_parent");
    let mut ids = Vec::new();
    for entry in fixture["requests"].as_array().unwrap() {
        let label = entry["label"].as_str().unwrap();
        let request = req(entry["elicitation"].clone());
        assert_eq!(parent.apply_request(&request), RequestOutcome::Added);
        ids.push(request.elicitation_id);
        let d = card(&entry["elicitation"], "conv_parent");
        assert!(d.targets_other_session(), "{label}");
        let resp = match label {
            "codex-request-user-input" | "pi-editor" => form_resp(&entry["answer"]),
            "omni-policy-ask" => Resp::Decline,
            "mcp-url" | "kiro-unconfirmed" => Resp::Approve,
            "agy-permission" => Resp::ApprovePersist(PersistMode::Always),
            other => panic!("no response for {other}"),
        };
        let rr = d.resolve_request(&resp).unwrap();
        let http = rr.http_request(&ep, None, ResolveRoute::Dedicated).unwrap();
        let id = &d.id;
        let want =
            format!("http://127.0.0.1:6767/v1/sessions/conv_child/elicitations/{id}/resolve");
        let body: Value = serde_json::from_slice(&http.body.unwrap()).unwrap();
        assert_eq!(http.url, want, "{label}");
        assert_eq!(body, entry["answer"], "{label}");
    }
    for id in &ids {
        assert!(parent.needs_response());
        let ev = json!({"type": "response.elicitation_resolved", "elicitation_id": id, "action": "accept"});
        parent.apply_event(&ServerStreamEvent::from_value(ev).unwrap());
    }
    assert!(!parent.needs_response());
    let res = parent.prepare_resolve(&ids[0], &Resp::Form(BTreeMap::new()), false);
    chk(&res, "AlreadyResolved");
}
