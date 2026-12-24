//! Codex decision parsing and wire answer parity tests (`fixtures/decisions/Codex--*.json`).

use std::collections::BTreeMap;

use omnigent_protocol::ElicitationValue;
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

fn field<'a>(form: &'a DecisionForm, key: &str) -> &'a FormField {
    form.fields.iter().find(|f| f.key == key).unwrap()
}

fn labels(field: &FormField) -> Vec<&str> {
    field.options.iter().map(|o| o.label.as_str()).collect()
}

#[test]
fn request_user_input_and_async_questions() {
    let (with_other, _) = codex_form("ToolRequestUserInput--OptionsWithOther");
    let q = field(with_other.form().unwrap(), "ui_framework");
    assert!(!with_other.agent_keeps_working && q.allows_custom);
    assert_eq!(labels(q), ["SwiftUI (Recommended)", "UIKit"]);
    let (only, _) = codex_form("ToolRequestUserInput--OptionsOnly");
    assert!(!only.form().unwrap().fields[0].allows_custom);
    let bad = vals(r#"{"mcp_tool_call_approval_call_fixture":"Allow everything"}"#);
    chk(&only.result_for(&Resp::Form(bad)), "NotAnOption");
    let (free, _) = codex_form("ToolRequestUserInput--FreeText");
    assert_eq!(free.form().unwrap().fields[0].kind, FK::Text);
    let (multi, _) = codex_form("ToolRequestUserInput--SecretAndMultipleQuestions");
    let fs = &multi.form().unwrap().fields;
    let shapes: Vec<_> = fs
        .iter()
        .map(|f| format!("{}:{:?}:{}", f.key, f.kind, f.is_secret))
        .collect();
    let want = "environment:SingleChoice:false,api_token:Text:true,notes:Text:false";
    assert_eq!(shapes.join(","), want);
    let (async_q, _) = codex_form("RequestUserInputAsync--FreeText");
    assert!(async_q.agent_keeps_working);
    let (rep, _) = codex_form("ToolRequestUserInput--DefaultModeRepeatedOption");
    assert!(rep.agent_keeps_working);
    let scope = field(rep.form().unwrap(), "test_scope");
    assert_eq!(labels(scope), ["Unit tests", "Unit and UI tests"]);
}

#[test]
fn mcp_form_covers_all_field_formats_constraints_and_defaults() {
    let (item, ans) = codex_form("McpServerElicitationRequest--FormEveryField");
    let form = item.form().unwrap();
    assert_eq!(item.unsupported_reason(), None);
    let fmts: Vec<_> = form
        .fields
        .iter()
        .filter(|f| f.kind == FK::Text)
        .map(|f| format!("{}:{:?}", f.key, f.format))
        .collect();
    let want = "approver_email:Some(Email),docs_url:Some(Uri),start:Some(DateTime),topic:None,when:Some(Date)";
    assert_eq!(fmts.join(","), want);
    let att_d = &field(form, "attendees").default_value;
    chk(att_d, "TextList([\"ana\"])");
    let cnt_d = &field(form, "count").default_value;
    assert_eq!(*cnt_d, Some(ElicitationValue::Integer(3)));
    let valid = values(ans["content"].clone());
    for row in [
        r#"approver_email => "lead""#,
        r#"docs_url => "example.com/agenda""#,
        r#"start => "tomorrow""#,
        r#"when => "2026-02-30""#,
        r#"attendees => ["ana","bo","cy"]"#,
        r#"attendees => ["Ana Lima"]"#,
        r#"room => "east""#,
        "count => 11",
    ] {
        let (key, raw) = row.split_once(" => ").unwrap();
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
    let modes = [PersistMode::Session, PersistMode::Always];
    assert_eq!(persist.permissions.persist_modes, modes);
    let sess = Resp::ApprovePersist(PersistMode::Session);
    ok_post(&persist, &sess, &persist_ans);
    let (url, url_ans) = codex("McpServerElicitationRequest--Url");
    let want_u = Some("https://payments.example.com/checkout/123");
    assert_eq!(url.external_url(), want_u);
    ok_post(&url, &Resp::Approve, &url_ans);
    no_opt(&url, &Resp::Form(BTreeMap::new()));
    let (cmd, cmd_ans) = codex("CommandExecutionRequestApproval--CommandPolicy");
    let pol = vec!["cargo".to_owned(), "test".to_owned()];
    assert_eq!(cmd.permissions.exec_policy_amendment.as_ref(), Some(&pol));
    ok_post(&cmd, &Resp::ApproveCommandPolicy(pol), &cmd_ans);
    for (name, decline) in [
        ("CommandExecutionRequestApproval--NetworkAccess", true),
        ("FileChangeRequestApproval", false),
        ("PermissionsRequestApproval", false),
        ("ExecCommandApproval", true),
        ("ApplyPatchApproval", false),
    ] {
        let (d, want) = codex(name);
        let resp = if decline {
            Resp::Decline
        } else {
            Resp::Approve
        };
        assert_eq!(d.kind, Kind::Approval, "{name}");
        ok_post(&d, &resp, &want);
        if name == "ApplyPatchApproval" {
            assert_eq!(d.permissions.file_changes.len(), 1);
        }
    }
}
