//! Codex decision parsing and wire answer parity tests (`fixtures/decisions/Codex--*.json`).

use std::collections::BTreeMap;

use serde_json::Value;

use super::tests::{chk, no_opt, ok_form, ok_post, req, vals, values};
use super::*;
use crate::client::test_support::fixture_json;
use DecisionKind as Kind;
use DecisionResponse as Resp;
use FieldKind as FK;

fn codex(name: &str) -> (Decision, Value) {
    let f = fixture_json(&format!("decisions/Codex--{name}.json"));
    let mut e = f["elicitation"].clone();
    let preview: String = f["codex"]["params"]
        .to_string()
        .chars()
        .take(1024)
        .collect();
    e["params"]["content_preview"] = Value::String(preview);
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
    let (with_other, _) = codex_form("ToolRequestUserInput--OptionsWithOther");
    assert!(!with_other.agent_keeps_working && with_other.form().unwrap().fields[0].allows_custom);
    let (only, _) = codex_form("ToolRequestUserInput--OptionsOnly");
    assert!(!only.form().unwrap().fields[0].allows_custom);
    let bad = vals(r#"{"mcp_tool_call_approval_call_fixture":"Allow everything"}"#);
    chk(&only.result_for(&Resp::Form(bad)), "NotAnOption");
    assert_eq!(
        codex_form("ToolRequestUserInput--FreeText")
            .0
            .form()
            .unwrap()
            .fields[0]
            .kind,
        FK::Text
    );
    let (multi, _) = codex_form("ToolRequestUserInput--SecretAndMultipleQuestions");
    let fs = &multi.form().unwrap().fields;
    assert!(fs[1].is_secret && !fs[0].is_secret && fs.len() == 3);
    assert!(
        codex_form("RequestUserInputAsync--FreeText")
            .0
            .agent_keeps_working
    );
    let (rep, _) = codex_form("ToolRequestUserInput--DefaultModeRepeatedOption");
    assert!(rep.agent_keeps_working && rep.form().unwrap().fields[0].options.len() == 2);

    let (item, ans) = codex_form("McpServerElicitationRequest--FormEveryField");
    let form = item.form().unwrap();
    assert_eq!(item.unsupported_reason(), None);
    let valid = values(ans["content"].clone());
    for (key, raw) in [
        ("approver_email", r#""lead""#),
        ("docs_url", r#""example.com/agenda""#),
        ("when", r#""2026-02-30""#),
        ("attendees", r#"["ana","bo","cy"]"#),
        ("count", "11"),
    ] {
        let mut copy = valid.clone();
        copy.insert(key.to_owned(), serde_json::from_str(raw).unwrap());
        assert!(form.validate(&copy).is_err(), "{key}");
    }
}

#[test]
fn mcp_modes_and_command_file_approvals() {
    let (confirm, confirm_ans) = codex("McpServerElicitationRequest--ConfirmWithEmptyRequired");
    assert_eq!(confirm.kind, Kind::Approval);
    ok_post(&confirm, &Resp::Approve, &confirm_ans);
    let (choice, choice_ans) = codex("McpServerElicitationRequest--SingleSelect");
    ok_post(&choice, &Resp::Answer("Retry".into()), &choice_ans);
    no_opt(&choice, &Resp::Answer("Later".into()));
    let (persist, persist_ans) = codex("McpServerElicitationRequest--ToolCallApproval");
    assert_eq!(
        persist.permissions.persist_modes,
        [PersistMode::Session, PersistMode::Always]
    );
    ok_post(
        &persist,
        &Resp::ApprovePersist(PersistMode::Session),
        &persist_ans,
    );
    let (url, url_ans) = codex("McpServerElicitationRequest--Url");
    assert_eq!(
        url.external_url(),
        Some("https://payments.example.com/checkout/123")
    );
    ok_post(&url, &Resp::Approve, &url_ans);
    no_opt(&url, &Resp::Form(BTreeMap::new()));
    let (cmd, cmd_ans) = codex("CommandExecutionRequestApproval--CommandPolicy");
    let pol = vec!["cargo".to_owned(), "test".to_owned()];
    ok_post(&cmd, &Resp::ApproveCommandPolicy(pol), &cmd_ans);
    for (name, decline) in [
        ("CommandExecutionRequestApproval--NetworkAccess", true),
        ("FileChangeRequestApproval", false),
        ("PermissionsRequestApproval", false),
        ("ExecCommandApproval", true),
        ("ApplyPatchApproval", false),
    ] {
        let (d, want) = codex(name);
        ok_post(
            &d,
            if decline {
                &Resp::Decline
            } else {
                &Resp::Approve
            },
            &want,
        );
        if name == "ApplyPatchApproval" {
            assert_eq!(d.permissions.file_changes.len(), 1);
        }
    }
}
