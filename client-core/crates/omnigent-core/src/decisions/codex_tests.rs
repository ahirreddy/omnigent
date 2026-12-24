//! Codex decision parsing and wire answer parity tests (`fixtures/decisions/Codex--*.json`).

use std::collections::BTreeMap;

use omnigent_protocol::{ElicitationRequest, ElicitationValue, FromWire};
use serde_json::{Value, json};

use super::*;
use crate::client::test_support::fixture_json;

const PREVIEW_LIMIT: usize = 1024;

fn codex(name: &str) -> (Decision, Value) {
    let fixture = fixture_json(&format!("decisions/Codex--{name}.json"));
    let mut elicitation = fixture["elicitation"].clone();
    let preview: String = fixture["codex"]["params"]
        .to_string()
        .chars()
        .take(PREVIEW_LIMIT)
        .collect();
    elicitation["params"]["content_preview"] = Value::String(preview);
    let request = ElicitationRequest::from_value(elicitation).unwrap();
    (
        Decision::from_request(&request, "conv_a"),
        fixture["answer"].clone(),
    )
}

fn posted(card: &Decision, response: &DecisionResponse) -> Value {
    serde_json::to_value(card.result_for(response).unwrap()).unwrap()
}

fn answers(value: Value) -> BTreeMap<String, ElicitationValue> {
    serde_json::from_value(value).unwrap()
}

fn form_response(answer: &Value) -> DecisionResponse {
    DecisionResponse::Form(answers(answer["content"].clone()))
}

fn field<'form>(form: &'form DecisionForm, key: &str) -> &'form FormField {
    form.fields
        .iter()
        .find(|field| field.key == key)
        .unwrap_or_else(|| panic!("no field {key}"))
}

fn labels(field: &FormField) -> Vec<&str> {
    field
        .options
        .iter()
        .map(|option| option.label.as_str())
        .collect()
}

#[test]
fn request_user_input_choices_free_text_and_secrets() {
    let (with_other, answer) = codex("ToolRequestUserInput--OptionsWithOther");
    assert!(!with_other.agent_keeps_working);
    let question = field(with_other.form().unwrap(), "ui_framework");
    assert!(question.allows_custom);
    assert_eq!(labels(question), ["SwiftUI (Recommended)", "UIKit"]);
    assert_eq!(posted(&with_other, &form_response(&answer)), answer);

    let (options_only, answer) = codex("ToolRequestUserInput--OptionsOnly");
    assert!(!options_only.form().unwrap().fields[0].allows_custom);
    assert!(matches!(
        options_only.result_for(&DecisionResponse::Form(answers(
            json!({"mcp_tool_call_approval_call_fixture": "Allow everything"})
        ))),
        Err(DecisionError::InvalidAnswer(
            AnswerError::NotAnOption { .. }
        ))
    ));
    assert_eq!(posted(&options_only, &form_response(&answer)), answer);

    let (free_text, answer) = codex("ToolRequestUserInput--FreeText");
    assert_eq!(free_text.form().unwrap().fields[0].kind, FieldKind::Text);
    assert_eq!(posted(&free_text, &form_response(&answer)), answer);

    let (multi, answer) = codex("ToolRequestUserInput--SecretAndMultipleQuestions");
    let shapes: Vec<(&str, FieldKind, bool)> = multi
        .form()
        .unwrap()
        .fields
        .iter()
        .map(|field| (field.key.as_str(), field.kind, field.is_secret))
        .collect();
    assert_eq!(
        shapes,
        [
            ("environment", FieldKind::SingleChoice, false),
            ("api_token", FieldKind::Text, true),
            ("notes", FieldKind::Text, false),
        ]
    );
    assert_eq!(posted(&multi, &form_response(&answer)), answer);
}

#[test]
fn async_and_non_blocking_questions_keep_codex_working() {
    let (async_q, answer) = codex("RequestUserInputAsync--FreeText");
    assert!(async_q.agent_keeps_working);
    assert_eq!(posted(&async_q, &form_response(&answer)), answer);

    let (repeated, answer) = codex("ToolRequestUserInput--DefaultModeRepeatedOption");
    assert!(repeated.agent_keeps_working);
    assert_eq!(
        labels(field(repeated.form().unwrap(), "test_scope")),
        ["Unit tests", "Unit and UI tests"]
    );
    assert_eq!(posted(&repeated, &form_response(&answer)), answer);
}

#[test]
fn mcp_form_covers_all_field_formats_constraints_and_defaults() {
    let (card, answer) = codex("McpServerElicitationRequest--FormEveryField");
    assert_eq!(card.unsupported_reason(), None);
    let form = card.form().unwrap();
    let formats: Vec<(&str, Option<TextFormat>)> = form
        .fields
        .iter()
        .filter(|field| field.kind == FieldKind::Text)
        .map(|field| (field.key.as_str(), field.format))
        .collect();
    assert_eq!(
        formats,
        [
            ("approver_email", Some(TextFormat::Email)),
            ("docs_url", Some(TextFormat::Uri)),
            ("start", Some(TextFormat::DateTime)),
            ("topic", None),
            ("when", Some(TextFormat::Date)),
        ]
    );
    assert_eq!(
        field(form, "attendees").default_value,
        Some(ElicitationValue::TextList(vec!["ana".to_owned()]))
    );
    assert_eq!(
        field(form, "count").default_value,
        Some(ElicitationValue::Integer(3))
    );
    assert_eq!(posted(&card, &form_response(&answer)), answer);

    let valid = answers(answer["content"].clone());
    let with = |key: &str, value: Value| {
        let mut values = valid.clone();
        values.insert(key.to_owned(), serde_json::from_value(value).unwrap());
        form.validate(&values)
    };
    for (key, bad) in [
        ("approver_email", json!("lead")),
        ("docs_url", json!("example.com/agenda")),
        ("start", json!("tomorrow")),
        ("when", json!("2026-02-30")),
        ("attendees", json!(["ana", "bo", "cy"])),
        ("attendees", json!(["Ana Lima"])),
        ("room", json!("east")),
        ("count", json!(11)),
    ] {
        assert!(with(key, bad).is_err(), "{key}");
    }
}

#[test]
fn mcp_confirm_choice_persistence_and_url_modes() {
    let (confirm, answer) = codex("McpServerElicitationRequest--ConfirmWithEmptyRequired");
    assert_eq!(confirm.kind, DecisionKind::Approval);
    assert_eq!(posted(&confirm, &DecisionResponse::Approve), answer);

    let (choice, answer) = codex("McpServerElicitationRequest--SingleSelect");
    assert_eq!(
        posted(&choice, &DecisionResponse::Answer("Retry".to_owned())),
        answer
    );
    assert_eq!(
        choice.result_for(&DecisionResponse::Answer("Later".to_owned())),
        Err(DecisionError::NotOffered)
    );

    let (persist, answer) = codex("McpServerElicitationRequest--ToolCallApproval");
    assert_eq!(
        persist.permissions.persist_modes,
        [PersistMode::Session, PersistMode::Always]
    );
    assert_eq!(
        posted(
            &persist,
            &DecisionResponse::ApprovePersist(PersistMode::Session)
        ),
        answer
    );

    let (url, answer) = codex("McpServerElicitationRequest--Url");
    assert_eq!(
        url.external_url(),
        Some("https://payments.example.com/checkout/123")
    );
    assert_eq!(posted(&url, &DecisionResponse::Approve), answer);
    assert_eq!(
        url.result_for(&DecisionResponse::Form(BTreeMap::new())),
        Err(DecisionError::NotOffered)
    );
}

#[test]
fn command_network_file_change_and_legacy_approvals() {
    let (cmd, answer) = codex("CommandExecutionRequestApproval--CommandPolicy");
    let policy = vec!["cargo".to_owned(), "test".to_owned()];
    assert_eq!(
        cmd.permissions.exec_policy_amendment.as_ref(),
        Some(&policy)
    );
    assert_eq!(
        posted(&cmd, &DecisionResponse::ApproveCommandPolicy(policy)),
        answer
    );

    for (name, response) in [
        (
            "CommandExecutionRequestApproval--NetworkAccess",
            DecisionResponse::Decline,
        ),
        ("FileChangeRequestApproval", DecisionResponse::Approve),
        ("PermissionsRequestApproval", DecisionResponse::Approve),
        ("ExecCommandApproval", DecisionResponse::Decline),
        ("ApplyPatchApproval", DecisionResponse::Approve),
    ] {
        let (card, answer) = codex(name);
        assert_eq!(card.kind, DecisionKind::Approval, "{name}");
        assert_eq!(posted(&card, &response), answer, "{name}");
    }
    let (patch, _) = codex("ApplyPatchApproval");
    assert_eq!(patch.permissions.file_changes.len(), 1);
}
