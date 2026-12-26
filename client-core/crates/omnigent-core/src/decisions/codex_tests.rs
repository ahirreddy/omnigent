//! Codex decision parsing and wire answer parity tests (`fixtures/decisions/Codex--*.json`).

use super::tests::{chk, form_vals, no_opt, ok_form, ok_post, req, values};
use super::*;
use crate::{
    client::test_support::fixture_json,
    testing::{asserts, eqs, for_cases},
};
use DecisionKind as Kind;
use DecisionResponse as Resp;
use FieldKind as FK;
use serde_json::Value;
use std::collections::HashMap;
fn codex(name: &str) -> (Decision, Value) {
    let f = fixture_json(&format!("decisions/Codex--{name}.json"));
    let mut e = f["elicitation"].clone();
    e["params"]["content_preview"] = Value::String(
        f["codex"]["params"]
            .to_string()
            .chars()
            .take(1024)
            .collect(),
    );
    (
        Decision::from_request(&req(e), "conv_a"),
        f["answer"].clone(),
    )
}
fn codex_form(name: &str) -> (Decision, Value) {
    let (d, ans) = codex(name);
    ok_form(&d, &ans);
    (d, ans)
}

#[test]
fn request_user_input_and_mcp_forms() {
    let ((with_other, _), (only, _), (multi, _), (rep, _)) = (
        codex_form("ToolRequestUserInput--OptionsWithOther"),
        codex_form("ToolRequestUserInput--OptionsOnly"),
        codex_form("ToolRequestUserInput--SecretAndMultipleQuestions"),
        codex_form("ToolRequestUserInput--DefaultModeRepeatedOption"),
    );
    chk(
        &only.result_for(&Resp::Form {
            values: form_vals(r#"{"mcp_tool_call_approval_call_fixture":"Allow everything"}"#),
        }),
        "NotAnOption",
    );
    let (fs, (item, ans)) = (
        &multi.form().unwrap().fields,
        codex_form("McpServerElicitationRequest--FormEveryField"),
    );
    let (form, valid) = (item.form().unwrap(), values(ans["content"].clone()));
    for_cases! { (key, raw) in {
        ("approver_email", r#""lead""#); ("docs_url", r#""example.com/agenda""#); ("when", r#""2026-02-30""#);
        ("attendees", r#"["ana","bo","cy"]"#); ("count", "11");
    } { let mut copy = valid.clone(); copy.insert(key.to_owned(), serde_json::from_str(raw).unwrap()); assert!(form.validate(&copy).is_err(), "{key}"); } }
    eqs! { codex_form("ToolRequestUserInput--FreeText").0.form().unwrap().fields[0].kind => FK::Text; item.unsupported_reason() => None; }
    asserts! { !with_other.agent_keeps_working; with_other.form().unwrap().fields[0].allows_custom; !only.form().unwrap().fields[0].allows_custom; fs[1].is_secret; !fs[0].is_secret; fs.len() == 3; codex_form("RequestUserInputAsync--FreeText").0.agent_keeps_working; rep.agent_keeps_working; rep.form().unwrap().fields[0].options.len() == 2; }
}

#[test]
fn mcp_modes_and_command_file_approvals() {
    let (confirm, confirm_ans) = codex("McpServerElicitationRequest--ConfirmWithEmptyRequired");
    ok_post(&confirm, &Resp::Approve, &confirm_ans);
    let (choice, choice_ans) = codex("McpServerElicitationRequest--SingleSelect");
    ok_post(
        &choice,
        &Resp::Answer {
            value: "Retry".into(),
        },
        &choice_ans,
    );
    no_opt(
        &choice,
        &Resp::Answer {
            value: "Later".into(),
        },
    );
    let (persist, persist_ans) = codex("McpServerElicitationRequest--ToolCallApproval");
    ok_post(
        &persist,
        &Resp::ApprovePersist {
            mode: PersistMode::Session,
        },
        &persist_ans,
    );
    let (url, url_ans) = codex("McpServerElicitationRequest--Url");
    ok_post(&url, &Resp::Approve, &url_ans);
    no_opt(
        &url,
        &Resp::Form {
            values: HashMap::new(),
        },
    );
    let (cmd, cmd_ans) = codex("CommandExecutionRequestApproval--CommandPolicy");
    ok_post(
        &cmd,
        &Resp::ApproveCommandPolicy {
            policy: vec!["cargo".into(), "test".into()],
        },
        &cmd_ans,
    );
    eqs! { confirm.kind => Kind::Approval; persist.permissions.persist_modes => [PersistMode::Session, PersistMode::Always]; url.external_url() => Some("https://payments.example.com/checkout/123"); }
    for_cases! { (name, decline) in {
        ("CommandExecutionRequestApproval--NetworkAccess", true); ("FileChangeRequestApproval", false);
        ("PermissionsRequestApproval", false); ("ExecCommandApproval", true); ("ApplyPatchApproval", false);
    } {
        let (d, want) = codex(name);
        ok_post(&d, if decline { &Resp::Decline } else { &Resp::Approve }, &want);
        if name == "ApplyPatchApproval" { assert_eq!(d.permissions.file_changes.len(), 1); }
    } }
}
