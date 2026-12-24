//! Harness elicitation and permission parity tests (Pi, Devin, Cursor, Antigravity, Copilot,
//! ACP, `OpenCode`, Kiro, and native/SDK harness matrices).

use std::collections::BTreeMap;

use omnigent_protocol::{ElicitationRequest, ElicitationValue, FromWire};
use serde_json::{Value, json};

use super::*;
use crate::client::test_support::fixture_json;

fn harness(name: &str) -> (Decision, Value) {
    let fixture = fixture_json(&format!("decisions/{name}.json"));
    let request = ElicitationRequest::from_value(fixture["elicitation"].clone()).unwrap();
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

fn only_field(card: &Decision) -> &FormField {
    let form = card.form().unwrap();
    assert_eq!(form.fields.len(), 1);
    &form.fields[0]
}

#[test]
fn pi_confirm_select_input_and_editor_variants() {
    let (confirm, answer) = harness("Pi--Confirm");
    assert_eq!(confirm.kind, DecisionKind::Approval);
    assert_eq!(posted(&confirm, &DecisionResponse::Approve), answer);

    let (select, answer) = harness("Pi--Select");
    let field = only_field(&select);
    assert_eq!(
        (field.key.as_str(), field.kind, field.allows_custom),
        ("0", FieldKind::SingleChoice, false)
    );
    assert_eq!(posted(&select, &form_response(&answer)), answer);
    assert!(matches!(
        select.result_for(&DecisionResponse::Form(answers(json!({"0": "Other"})))),
        Err(DecisionError::InvalidAnswer(
            AnswerError::NotAnOption { .. }
        ))
    ));

    let labels: Vec<Value> = (1..=150)
        .map(|index| json!({"label": format!("model-{index}")}))
        .collect();
    let uncapped = DecisionForm::from_questions(&json!({"questions": [{
        "id": "0", "question": "Pick", "options": labels, "multiSelect": false, "isOther": false,
    }]}))
    .unwrap();
    assert_eq!(uncapped.fields[0].options.len(), 150);

    let (input, answer) = harness("Pi--Input");
    assert_eq!(only_field(&input).detail, "release/x.y");
    assert_eq!(posted(&input, &form_response(&answer)), answer);
    assert!(
        input
            .result_for(&DecisionResponse::Form(answers(json!({"0": " "}))))
            .is_err()
    );

    let (editor, answer) = harness("Pi--Editor");
    assert!(only_field(&editor).exact_text);
    assert_eq!(posted(&editor, &form_response(&answer)), answer);
    assert_eq!(
        posted(
            &editor,
            &DecisionResponse::Form(answers(json!({"0": "  Fixes\n"})))
        ),
        json!({"action": "accept", "content": {"0": "  Fixes\n"}})
    );
    assert!(
        editor
            .result_for(&DecisionResponse::Form(BTreeMap::new()))
            .is_err()
    );
}

#[test]
fn native_harness_questions_and_antigravity_permission() {
    for (name, expected_kinds) in [
        (
            "Devin--AskUserQuestion",
            [FieldKind::SingleChoice, FieldKind::MultipleChoice],
        ),
        (
            "Cursor--AskQuestion",
            [FieldKind::SingleChoice, FieldKind::MultipleChoice],
        ),
        (
            "Antigravity--AskQuestion",
            [FieldKind::MultipleChoice, FieldKind::Text],
        ),
    ] {
        let (card, answer) = harness(name);
        let kinds: Vec<FieldKind> = card
            .form()
            .unwrap()
            .fields
            .iter()
            .map(|field| field.kind)
            .collect();
        assert_eq!(kinds, expected_kinds, "{name}");
        assert_eq!(posted(&card, &form_response(&answer)), answer, "{name}");
    }

    let (perm, answer) = harness("Antigravity--Permission");
    assert_eq!(perm.kind, DecisionKind::Approval);
    assert!(perm.permissions.offers_persist(PersistMode::Always));
    assert_eq!(
        posted(
            &perm,
            &DecisionResponse::ApprovePersist(PersistMode::Session)
        ),
        answer
    );
}

#[test]
fn native_sdk_copilot_and_acp_permissions() {
    let native = fixture_json("decisions/NativePermission--Harnesses.json");
    for (name, fixture) in native.as_object().unwrap() {
        let request = ElicitationRequest::from_value(fixture["elicitation"].clone()).unwrap();
        let card = Decision::from_request(&request, "conv_a");
        assert_eq!(card.kind, DecisionKind::Approval, "{name}");
        assert_eq!(card.accepts_feedback(), name == "devin", "{name}");
        let answer = &fixture["answer"];
        let response = answer["content"]["feedback"]
            .as_str()
            .map_or(DecisionResponse::Approve, |feedback| {
                DecisionResponse::DeclineWithFeedback(feedback.to_owned())
            });
        assert_eq!(posted(&card, &response), *answer, "{name}");
    }

    let sdk = fixture_json("decisions/SdkPermission--Harnesses.json");
    for (name, fixture) in sdk.as_object().unwrap() {
        let request = ElicitationRequest::from_value(fixture["elicitation"].clone()).unwrap();
        let card = Decision::from_request(&request, "conv_a");
        assert_eq!(card.kind, DecisionKind::Approval, "{name}");
        assert!(!card.accepts_feedback(), "{name}");
        let response = match fixture["answer"]["action"].as_str() {
            Some("decline") => DecisionResponse::Decline,
            _ => DecisionResponse::Approve,
        };
        assert_eq!(posted(&card, &response), fixture["answer"], "{name}");
    }

    let (copilot, copilot_answer) = harness("Copilot--PermissionRequest--Shell");
    assert_eq!(posted(&copilot, &DecisionResponse::Approve), copilot_answer);

    let (acp, acp_answer) = harness("Acp--RequestPermission--Choice");
    assert!(matches!(acp.kind, DecisionKind::Choice { .. }));
    assert_eq!(
        posted(
            &acp,
            &DecisionResponse::Answer("Yes, allow `ls` commands (this session)".to_owned())
        ),
        acp_answer
    );
}

#[test]
fn opencode_form_covers_every_field_type_and_rejects_invalid_yes_no() {
    let (card, answer) = harness("OpenCode--FormEveryField");
    let form = card.form().unwrap();
    let shapes: Vec<(&str, FieldKind, bool)> = form
        .fields
        .iter()
        .map(|field| (field.key.as_str(), field.kind, field.allows_custom))
        .collect();
    assert_eq!(
        shapes,
        [
            ("channel", FieldKind::SingleChoice, true),
            ("platforms", FieldKind::MultipleChoice, true),
            ("notify", FieldKind::SingleChoice, false),
            ("build", FieldKind::Text, false),
            ("notes", FieldKind::Text, false),
            ("signin", FieldKind::SingleChoice, false),
        ]
    );
    assert_eq!(posted(&card, &form_response(&answer)), answer);
    let mut invalid = answers(answer["content"].clone());
    invalid.insert(
        "notify".to_owned(),
        ElicitationValue::Text("Maybe".to_owned()),
    );
    assert!(matches!(
        card.result_for(&DecisionResponse::Form(invalid)),
        Err(DecisionError::InvalidAnswer(
            AnswerError::NotAnOption { .. }
        ))
    ));
}

#[test]
fn kiro_native_delivery_lifecycle_and_malformed_fallback() {
    let (ready, ready_answer) = harness("Kiro--NativePermission--Ready");
    assert_eq!(posted(&ready, &DecisionResponse::Approve), ready_answer);

    let fixture = fixture_json("decisions/Kiro--NativePermission--Unconfirmed.json");
    let sending = Decision::from_request(
        &ElicitationRequest::from_value(fixture["sending"].clone()).unwrap(),
        "conv_a",
    );
    assert_eq!(
        sending.result_for(&DecisionResponse::Approve),
        Err(DecisionError::NotOffered)
    );

    let (unconfirmed, unconfirmed_answer) = harness("Kiro--NativePermission--Unconfirmed");
    assert!(unconfirmed.awaits_redelivery());
    assert_eq!(
        posted(&unconfirmed, &DecisionResponse::Decline),
        unconfirmed_answer
    );
    assert_eq!(
        unconfirmed.result_for(&DecisionResponse::Approve),
        Err(DecisionError::NotOffered)
    );

    let ready_req = ElicitationRequest::from_value(
        fixture_json("decisions/Kiro--NativePermission--Ready.json")["elicitation"].clone(),
    )
    .unwrap();
    let mut decisions = SessionDecisions::new("conv_a");
    decisions.apply_request(&ready_req);
    decisions
        .record_answered(&ready_req.elicitation_id, DecisionResponse::Decline)
        .unwrap();
    assert_eq!(
        decisions
            .apply_request(&ElicitationRequest::from_value(fixture["sending"].clone()).unwrap()),
        RequestOutcome::Stale
    );
    assert_eq!(
        decisions.apply_request(
            &ElicitationRequest::from_value(fixture["elicitation"].clone()).unwrap()
        ),
        RequestOutcome::Replaced
    );
    assert!(decisions.needs_response());

    let malformed = ElicitationRequest::from_value(json!({
        "elicitation_id": "e1",
        "params": {"message": "Approve?", "native_delivery": {"state": "paused", "attempt": "a1"}},
    }))
    .unwrap();
    assert_eq!(
        Decision::from_request(&malformed, "conv_a")
            .permissions
            .native_delivery,
        None
    );
}
