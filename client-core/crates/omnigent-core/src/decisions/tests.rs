//! Core decision parsing, schema validation, permission capabilities, ledger lifecycle, and
//! HTTP resolution mapping tests.

use std::collections::BTreeMap;

use omnigent_protocol::{
    ElicitationAction, ElicitationRequest, ElicitationResolution, ElicitationValue, FromWire,
    ServerStreamEvent,
};
use serde_json::{Value, json};

use super::form::{MAX_FIELD_OPTIONS, MAX_FORM_FIELDS};
use super::ledger::MAX_RETIRED_IDS;
use super::*;
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::testing::WORKSPACE_DOMAIN;
use crate::http::{HttpResponse, TransportError};

fn fixture_text(path: &str) -> String {
    let path = format!("{}/../../fixtures/{path}", env!("CARGO_MANIFEST_DIR"));
    std::fs::read_to_string(&path).unwrap_or_else(|error| panic!("reading {path}: {error}"))
}

fn fixture_json(path: &str) -> Value {
    serde_json::from_str(&fixture_text(path)).unwrap()
}

fn fixture_lines(path: &str) -> Vec<Value> {
    fixture_text(path)
        .lines()
        .filter(|line| !line.trim().is_empty())
        .map(|line| serde_json::from_str(line).unwrap())
        .collect()
}

fn request(value: Value) -> ElicitationRequest {
    ElicitationRequest::from_value(value).unwrap()
}

fn decision(value: Value) -> Decision {
    Decision::from_request(&request(value), "session")
}

fn params(params: &Value) -> Decision {
    decision(json!({"elicitation_id": "request", "params": params}))
}

fn values(value: Value) -> BTreeMap<String, ElicitationValue> {
    serde_json::from_value(value).unwrap()
}

fn event(value: Value) -> ServerStreamEvent {
    ServerStreamEvent::from_value(value).unwrap()
}

fn pending_ids(decisions: &SessionDecisions) -> Vec<&str> {
    decisions
        .pending()
        .map(|decision| decision.id.as_str())
        .collect()
}

fn posted(card: &Decision, response: &DecisionResponse) -> Value {
    serde_json::to_value(card.result_for(response).unwrap()).unwrap()
}

// --- Typed form schemas and answer validation --------------------------------------------------

#[test]
fn typed_schema_validates_scalars_choices_defaults_and_unknown_fields() {
    let card = decision(fixture_json(
        "decisions/DecisionForm--TypedSchemaHasNativeFieldsAndValidatesWithoutCoercion.json",
    ));
    assert_eq!(card.unsupported_reason(), None);
    let form = card.form().unwrap();
    let kinds: Vec<FieldKind> = form.fields.iter().map(|field| field.kind).collect();
    assert_eq!(
        kinds,
        [FieldKind::Integer, FieldKind::Text, FieldKind::Boolean]
    );
    assert!(form.validate(&BTreeMap::new()).is_err());
    assert_eq!(
        form.validate(&values(json!({"name": "Omni", "count": 2, "ready": false}))),
        Ok(())
    );
    for (bad, check) in [
        (json!({"name": "O", "count": 2, "ready": false}), "TooShort"),
        (
            json!({"name": "Omni", "count": 2.5, "ready": false}),
            "NotAWholeNumber",
        ),
        (
            json!({"name": "Omni", "count": "2", "ready": false}),
            "WrongType",
        ),
        (
            json!({"name": "Omni", "count": 6, "ready": false}),
            "AboveMaximum",
        ),
        (
            json!({"name": "Omni", "count": 2, "ready": false, "extra": true}),
            "UnknownField",
        ),
    ] {
        let err = form.validate(&values(bad)).unwrap_err();
        assert!(format!("{err:?}").starts_with(check), "{err:?}");
    }

    let array_card = decision(fixture_json(
        "decisions/DecisionForm--ArrayChoicesValidateCountAndMembership.json",
    ));
    let array_form = array_card.form().unwrap();
    assert_eq!(
        array_form.validate(&values(json!({"tags": ["One", "Two"]}))),
        Ok(())
    );
    for bad in [
        json!({"tags": ["Other"]}),
        json!({"tags": ["One", "Two", "Three"]}),
        json!({"tags": ["One", "One"]}),
        json!({"tags": []}),
    ] {
        assert!(array_form.validate(&values(bad)).is_err());
    }
}

#[test]
fn form_problem_defaults_enum_names_and_scalar_round_trip() {
    let mut title = FormField::new("title", "PR title", FieldKind::Text);
    title.max_length = Some(5);
    let form = DecisionForm {
        fields: vec![FormField::new("pr", "PR", FieldKind::Integer), title],
    };
    let too_long = form
        .problem(&values(json!({"pr": 7, "title": "Too long"})))
        .unwrap();
    assert_eq!(too_long.field_key.as_deref(), Some("title"));
    let missing = form.problem(&values(json!({"title": "Fix"}))).unwrap();
    assert_eq!(missing.field_key.as_deref(), Some("pr"));
    let unknown = form
        .problem(&values(json!({"pr": 7, "title": "Fix", "extra": true})))
        .unwrap();
    assert_eq!(unknown.field_key, None);
    assert_eq!(
        form.problem(&values(json!({"pr": 7, "title": "Fix"}))),
        None
    );

    let field_default = |property: Value| {
        DecisionForm::from_schema(
            json!({"type": "object", "properties": {"f": property}, "required": ["f"]})
                .as_object()
                .unwrap(),
        )
        .unwrap()
        .fields
        .remove(0)
        .default_value
    };
    assert_eq!(
        field_default(json!({"type": "integer", "minimum": 1.0, "default": 3.0})),
        Some(ElicitationValue::Integer(3))
    );
    for invalid_default in [
        json!({"type": "string", "enum": ["a"], "default": "z"}),
        json!({"type": "integer", "maximum": 2, "default": 3}),
        json!({"type": "string", "format": "email", "default": "nobody"}),
        json!({"type": "string", "default": "  "}),
    ] {
        assert_eq!(
            field_default(invalid_default.clone()),
            None,
            "{invalid_default}"
        );
    }

    let labeled = DecisionForm::from_schema(
        json!({"properties": {"f": {"enum": ["a", "b", "c"], "enumNames": ["Alpha", 7]}}})
            .as_object()
            .unwrap(),
    )
    .unwrap();
    let labels: Vec<&str> = labeled.fields[0]
        .options
        .iter()
        .map(|option| option.label.as_str())
        .collect();
    assert_eq!(labels, ["Alpha", "b", "c"]);

    let fixture = fixture_json("decisions/DecisionForm--DecisionValuesEncodeAsFlatMCPScalars.json");
    assert_eq!(
        serde_json::to_value(values(fixture.clone())).unwrap(),
        fixture
    );
}

#[test]
fn answers_validate_optional_whitespace_choice_and_non_finite_numbers() {
    let optional = FormField {
        required: false,
        ..FormField::new("k", "Title", FieldKind::Text)
    };
    assert_eq!(optional.validate(None), Ok(()));
    assert_eq!(optional.validate(Some(&ElicitationValue::Null)), Ok(()));
    assert_eq!(
        optional.validate(Some(&ElicitationValue::Text(String::new()))),
        Ok(())
    );
    assert_eq!(
        FormField::new("k", "Title", FieldKind::Text)
            .validate(Some(&ElicitationValue::Text(" \t\u{a0}\n".to_owned()))),
        Err(AnswerError::Missing {
            field: "Title".to_owned()
        })
    );
    let number = FormField {
        minimum: Some(0.0),
        maximum: Some(10.0),
        ..FormField::new("k", "Title", FieldKind::Number)
    };
    assert_eq!(
        number.validate(Some(&ElicitationValue::Number(5.5))),
        Ok(())
    );
    for non_finite in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
        assert_eq!(
            number.validate(Some(&ElicitationValue::Number(non_finite))),
            Err(AnswerError::NotANumber {
                field: "Title".to_owned()
            })
        );
    }
}

// --- Fail-closed unsupported and malformed schemas ---------------------------------------------

#[test]
fn unsupported_and_malformed_schema_fixtures_fail_closed() {
    let nested = decision(fixture_json(
        "decisions/DecisionForm--UnsupportedNestedSchemaNeverBecomesApproval.json",
    ));
    assert!(matches!(
        nested.unsupported_reason(),
        Some(UnsupportedReason::Schema(
            FormError::UnsupportedKeyword { .. }
        ))
    ));
    assert!(nested.result_for(&DecisionResponse::Approve).is_err());

    let pattern = decision(fixture_json(
        "decisions/DecisionForm--UnsupportedPatternNeverSilentlyDisappears.json",
    ));
    assert!(
        pattern
            .unsupported_reason()
            .unwrap()
            .to_string()
            .contains("\"pattern\"")
    );

    for path in [
        "decisions/DecisionForm--SchemaWithoutPropertiesAndMissingURLNeverBecomeApproval.jsonl",
        "decisions/DecisionForm--MalformedConstraintsFailClosed.jsonl",
        "decisions/EventParity--UnsupportedSchemaAndIncompleteURLModeCannotBecomeBinaryApproval.jsonl",
    ] {
        for line in fixture_lines(path) {
            let card = decision(line.clone());
            assert!(card.unsupported_reason().is_some(), "{path}: {line}");
            assert!(card.result_for(&DecisionResponse::Approve).is_err());
        }
    }

    assert_eq!(
        params(&json!({"mode": "telepathy"})).unsupported_reason(),
        Some(&UnsupportedReason::UnknownMode {
            mode: "telepathy".to_owned()
        })
    );
    assert_eq!(
        params(&json!({"requestedSchema": "not a schema"})).unsupported_reason(),
        Some(&UnsupportedReason::NonObjectSchema)
    );
    assert!(matches!(
        params(&json!({"requestedSchema": {"type": "object", "minProperties": 1}})).kind,
        DecisionKind::Unsupported { .. }
    ));
    assert_eq!(
        params(&json!({"requestedSchema": {"type": "object", "title": "Allow?"}})).kind,
        DecisionKind::Approval
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn unexpressible_schemas_are_refused() {
    let many: Map<String, Value> = (0..=MAX_FORM_FIELDS)
        .map(|i| (format!("field{i}"), json!({"type": "string"})))
        .collect();
    let too_many_opts: Vec<String> = (0..=MAX_FIELD_OPTIONS).map(|i| format!("o{i}")).collect();
    let prop = |p: Value| json!({"type": "object", "properties": {"f": p}});
    let f = || "f".to_owned();
    let cases = [
        (
            json!({"oneOf": [], "properties": {}}),
            FormError::UnsupportedSchemaKeyword {
                keyword: "oneOf".into(),
            },
        ),
        (json!({"type": "object"}), FormError::NotAnObjectSchema),
        (json!({"properties": {}}), FormError::NoFields),
        (
            json!({"properties": many}),
            FormError::TooManyFields {
                count: MAX_FORM_FIELDS + 1,
            },
        ),
        (
            json!({"properties": {"f": {"type": "string"}}, "required": ["g"]}),
            FormError::RequiredFieldMissing { field: "g".into() },
        ),
        (
            prop(json!({"type": ["string", "number"]})),
            FormError::UnsupportedType {
                field: f(),
                type_name: "union".into(),
            },
        ),
        (
            prop(json!({"anyOf": [{"type": "string"}, {"type": "number"}]})),
            FormError::UnsupportedKeyword {
                field: f(),
                keyword: "anyOf".into(),
            },
        ),
        (
            prop(json!({"type": "array", "items": {"type": "number", "enum": ["a"]}})),
            FormError::UnsupportedType {
                field: f(),
                type_name: "array of non-strings".into(),
            },
        ),
        (
            prop(json!({"type": "string", "minimum": 1})),
            FormError::ConstraintNotApplicable {
                field: f(),
                keyword: "minimum".into(),
            },
        ),
        (
            prop(json!({"enum": too_many_opts})),
            FormError::MalformedOptions { field: f() },
        ),
        (
            prop(json!({"type": "string", "oneOf": [{"type": "string", "maxLength": 3}]})),
            FormError::UnsupportedKeyword {
                field: f(),
                keyword: "oneOf".into(),
            },
        ),
        (
            prop(json!({"type": "string", "format": "uuid"})),
            FormError::UnsupportedFormat {
                field: f(),
                format: "uuid".into(),
            },
        ),
        (
            prop(json!({"type": "integer", "default": 1.5})),
            FormError::MalformedConstraint {
                field: f(),
                keyword: "default".into(),
            },
        ),
    ];
    for (schema, expected) in cases {
        assert_eq!(
            DecisionForm::from_schema(schema.as_object().unwrap()).unwrap_err(),
            expected,
            "{schema}"
        );
    }
}

// --- AskUserQuestion and preview fallback ------------------------------------------------------

#[test]
fn ask_user_question_and_preview_fallback_preserve_ids_options_and_limits() {
    let card = decision(fixture_json(
        "decisions/DecisionForm--AskUserQuestionPreservesIDsAndSupportsCustomAndMultiAnswers.json",
    ));
    let form = card.form().unwrap();
    let keys: Vec<&str> = form.fields.iter().map(|field| field.key.as_str()).collect();
    assert_eq!(keys, ["scope", "What next?"]);
    assert_eq!(
        form.validate(&values(
            json!({"scope": "Custom answer", "What next?": ["Tests", "Accessibility"]})
        )),
        Ok(())
    );
    assert!(matches!(
        form.validate(&values(json!({"scope": "Native"}))),
        Err(AnswerError::Missing { .. })
    ));

    let preview_card = decision(fixture_json(
        "decisions/DecisionForm--QuestionPreviewFallbackProducesForm.json",
    ));
    assert_eq!(preview_card.form().unwrap().fields[0].key, "Continue?");
    assert!(!preview_card.detail.contains("AskUserQuestion"));
    let truncated = params(&json!({"content_preview": "AskUserQuestion({\"questions\":[{\"quest"}));
    assert_eq!(truncated.kind, DecisionKind::Approval);

    let malformed_q = decision(fixture_json(
        "decisions/DecisionForm--MalformedQuestionCannotBecomeApproval.json",
    ));
    assert_eq!(malformed_q.form().unwrap().fields[0].kind, FieldKind::Text);
    assert_eq!(
        malformed_q.result_for(&DecisionResponse::Approve),
        Err(DecisionError::NotOffered)
    );

    let empty = params(&json!({
        "ask_user_question": {"questions": []},
        "content_preview": "AskQuestion({})",
    }));
    assert_eq!(empty.kind, DecisionKind::Approval);
}

#[test]
fn question_dedup_limits_and_typed_answer_rules() {
    let too_many: Vec<Value> = (0..=MAX_FORM_FIELDS)
        .map(|index| json!({"question": format!("q{index}"), "options": [{"label": "x"}]}))
        .collect();
    assert_eq!(
        DecisionForm::from_questions(&json!({"questions": too_many})),
        Err(FormError::TooManyFields {
            count: MAX_FORM_FIELDS + 1
        })
    );
    let repeated = DecisionForm::from_questions(&json!({"questions": [
        {"question": "same", "header": "First", "options": [
            {"label": "x", "description": "first x"}, {"label": "y"}, {"label": "x"},
        ]},
        {"question": "same", "options": [{"label": "z"}]},
    ]}))
    .unwrap();
    assert_eq!(repeated.fields.len(), 1);
    assert_eq!(repeated.fields[0].options.len(), 2);

    let first = |question: Value| {
        DecisionForm::from_questions(&json!({"questions": [question]}))
            .map(|mut form| form.fields.remove(0))
    };
    assert_eq!(
        first(json!({"question": "Name it", "options": [], "isOther": false})),
        Err(FormError::MalformedOptions {
            field: "Name it".to_owned()
        })
    );
    let editor = first(json!({
        "id": "0", "question": "Name it", "options": [], "isOther": true,
        "textInput": {"default": "Draft"},
    }))
    .unwrap();
    assert_eq!(
        (editor.kind, editor.default_value),
        (
            FieldKind::Text,
            Some(ElicitationValue::Text("Draft".to_owned()))
        )
    );
    assert!(
        !first(json!({"question": "Pick", "options": [{"label": "A"}], "isOther": false}))
            .unwrap()
            .allows_custom
    );
}

// --- External handoff, permissions, and wire encoding ------------------------------------------

#[test]
fn external_and_browser_handoffs_enforce_safe_explicit_binding() {
    let lines = fixture_lines(
        "decisions/DecisionForm--ExternalRequestOnlyExposesSafeExplicitHandoff.jsonl",
    );
    let safe = decision(lines[0].clone());
    assert_eq!(safe.external_url(), Some("https://example.invalid/confirm"));
    assert_eq!(
        safe.result_for(&DecisionResponse::Approve)
            .map(|result| result.action),
        Ok(ElicitationAction::Accept)
    );
    assert_eq!(
        safe.result_for(&DecisionResponse::Answer("done".to_owned())),
        Err(DecisionError::NotOffered)
    );
    assert_eq!(
        decision(lines[1].clone()).unsupported_reason(),
        Some(&UnsupportedReason::UnsafeConfirmationUrl)
    );
    for url in [
        "https://user:pass@example.invalid/",
        "file:///etc/passwd",
        "https://",
    ] {
        assert_eq!(
            params(&json!({"mode": "url", "url": url})).external_url(),
            None
        );
    }
    assert_eq!(
        params(&json!({"mode": "url", "url": "/approve/abc"})).kind,
        DecisionKind::Approval
    );

    let page = json!({"tab_id": "tab_a", "backend": "remote"});
    assert_eq!(
        params(&json!({"phase": "browser_handoff", "browser_handoff": page})).browser_handoff,
        Some(BrowserHandoff {
            remote: true,
            tab_id: "tab_a".into()
        })
    );
    assert_eq!(
        params(&json!({"message": "Approve?", "browser_handoff": page})).browser_handoff,
        None
    );
}

#[test]
fn permission_capabilities_and_feedback_gating_stay_explicit() {
    let cmd = decision(fixture_json(
        "decisions/DecisionForm--CommandPolicyAndMetadataRemainExplicit.json",
    ));
    let policy = vec!["swift".to_owned(), "test".to_owned()];
    assert_eq!(cmd.permissions.exec_policy_amendment, Some(policy.clone()));
    assert_eq!(
        posted(&cmd, &DecisionResponse::ApproveCommandPolicy(policy)),
        json!({"action": "accept", "content": {"execpolicy_amendment": ["swift", "test"]}})
    );

    let plan_lines =
        fixture_lines("decisions/DecisionForm--PlanAndRememberCapabilitiesAreExplicit.jsonl");
    assert!(decision(plan_lines[0].clone()).is_plan_review());
    assert_eq!(
        decision(plan_lines[1].clone()).remember_label(),
        Some("example.invalid")
    );

    let codex = params(&json!({
        "_meta": {"codex_approval_kind": "mcp_tool_call", "persist": ["session", "always", "bogus"]}
    }));
    assert_eq!(
        posted(
            &codex,
            &DecisionResponse::ApprovePersist(PersistMode::Always)
        ),
        json!({"action": "accept", "_meta": {"persist": "always"}})
    );
    let agy = params(&json!({
        "phase": "agy_permission", "action_description": "Running pwd", "always_allow_pattern": "pwd"
    }));
    assert!(
        agy.result_for(&DecisionResponse::ApprovePersist(PersistMode::Session))
            .is_ok()
    );
    assert_eq!(
        params(&json!({"phase": "agy_permission"}))
            .result_for(&DecisionResponse::ApprovePersist(PersistMode::Session)),
        Err(DecisionError::NotOffered)
    );

    let scoped = params(&json!({
        "allow_auto_mode": true, "permission_directories": ["/workspace", "/tmp/build"]
    }));
    assert_eq!(
        posted(&scoped, &DecisionResponse::ApproveAutoMode),
        json!({"action": "accept", "content": {"allow_auto_mode": true}})
    );
    assert_eq!(
        posted(&scoped, &DecisionResponse::ApproveDirectories),
        json!({"action": "accept", "content": {"allow_directories": true}})
    );
}

#[test]
fn decline_feedback_respects_bridge_policy_and_explicit_advertisement() {
    let feedback = DecisionResponse::DeclineWithFeedback("  Run unit tests  ".to_owned());
    for policy in ["claude_native_permission", "devin_native_permission"] {
        let card = params(&json!({"phase": "pre_tool_use", "policy_name": policy}));
        assert!(card.accepts_feedback());
        assert_eq!(
            posted(&card, &feedback),
            json!({"action": "decline", "content": {"feedback": "Run unit tests"}})
        );
        assert_eq!(
            card.result_for(&DecisionResponse::DeclineWithFeedback(" ".to_owned())),
            Err(DecisionError::NotOffered)
        );
    }
    for blocked in [
        params(&json!({"command": "cargo test", "policy_name": "codex_native"})),
        params(&json!({"phase": "pre_tool_use", "policy_name": "kimi_native_permission"})),
        params(&json!({
            "phase": "pre_tool_use", "policy_name": "claude_native_permission",
            "exit_plan_mode": {"plan": "Do it"}, "accepts_feedback": false,
        })),
    ] {
        assert!(!blocked.accepts_feedback());
        assert_eq!(
            blocked.result_for(&feedback),
            Err(DecisionError::NotOffered)
        );
    }
    assert!(
        params(&json!({"policy_name": "example_permission", "accepts_feedback": true}))
            .result_for(&feedback)
            .is_ok()
    );
}

// --- SessionDecisions ledger, reconciliation, and HTTP resolution ------------------------------

#[test]
fn ledger_resolution_replay_retirement_and_originating_session_routing() {
    let exact_lines = fixture_lines(
        "events/EventParity--ElicitationResolutionRequiresExactIDAndToolOutputCannotResolveIt.jsonl",
    );
    let mut decisions = SessionDecisions::new("fixture-session");
    let outcomes: Vec<Option<DecisionEventOutcome>> = exact_lines
        .into_iter()
        .map(|line| decisions.apply_event(&event(line)))
        .collect();
    assert_eq!(
        outcomes,
        [
            Some(DecisionEventOutcome::Request(RequestOutcome::Added)),
            None,
            Some(DecisionEventOutcome::Resolved(ResolvedOutcome::Unknown)),
            Some(DecisionEventOutcome::Resolved(ResolvedOutcome::Retired(
                ElicitationResolution::AnsweredElsewhere
            ))),
        ]
    );
    assert!(!decisions.needs_response());

    let replay_lines = fixture_lines(
        "events/LiveEventReconciliation--ResolvedElicitationReplayCannotReappearAndUnknownResolutionDoesNotStopResponse.jsonl",
    );
    let mut replayed = SessionDecisions::new("fixture-session");
    for line in &replay_lines {
        replayed.apply_event(&event(line.clone()));
    }
    replayed.reconcile(&[request(replay_lines[4].clone())]);
    assert_eq!(replayed.entries(), []);
    assert_eq!(
        replayed.prepare_resolve("ask1", &DecisionResponse::Approve, false),
        Err(DecisionError::AlreadyResolved {
            decision_id: "ask1".to_owned()
        })
    );

    let child_lines = fixture_lines(
        "events/LiveConversationReducer--ApprovalAndSingleFieldQuestionUseOriginatingSession.jsonl",
    );
    let mut parent = SessionDecisions::new("parent");
    parent.apply_event(&event(child_lines[0].clone()));
    let resolve = parent
        .prepare_resolve("ask1", &DecisionResponse::Answer("Yes".to_owned()), false)
        .unwrap();
    assert_eq!(resolve.session_id, "child1");
    let endpoint = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
    assert_eq!(
        resolve
            .http_request(&endpoint, None, ResolveRoute::Dedicated)
            .unwrap()
            .url,
        "http://127.0.0.1:6767/v1/sessions/child1/elicitations/ask1/resolve"
    );
    parent.apply_event(&event(child_lines[1].clone()));
    assert_eq!(parent.pending().count(), 0);
}

#[test]
fn ledger_reconcile_read_only_single_answer_and_retired_id_aging() {
    let mut decisions = SessionDecisions::new("conv_a");
    let ask = |id: &str| request(json!({"elicitation_id": id, "params": {"message": "Approve?"}}));
    assert_eq!(decisions.apply_request(&ask("ask1")), RequestOutcome::Added);
    assert_eq!(
        decisions.prepare_resolve("ask1", &DecisionResponse::Approve, true),
        Err(DecisionError::ReadOnly)
    );
    assert_eq!(
        decisions.prepare_resolve("missing", &DecisionResponse::Approve, false),
        Err(DecisionError::NotFound {
            decision_id: "missing".to_owned()
        })
    );
    decisions
        .record_answered("ask1", DecisionResponse::Approve)
        .unwrap();
    assert_eq!(decisions.apply_request(&ask("ask1")), RequestOutcome::Stale);
    assert!(matches!(
        decisions.prepare_resolve("ask1", &DecisionResponse::Approve, false),
        Err(DecisionError::AlreadyResolved { .. })
    ));

    decisions.apply_request(&ask("ask2"));
    decisions.reconcile(std::slice::from_ref(&ask("ask3")));
    assert_eq!(pending_ids(&decisions), ["ask3"]);
    assert!(decisions.is_retired("ask2"));

    for index in 0..=MAX_RETIRED_IDS {
        decisions.apply_resolved(
            &serde_json::from_value(json!({"elicitation_id": format!("gone-{index}")})).unwrap(),
        );
    }
    assert!(!decisions.is_retired("gone-0"));
    assert!(decisions.is_retired(&format!("gone-{MAX_RETIRED_IDS}")));
}

#[test]
fn approval_event_route_and_http_response_mapping() {
    let card = Decision::from_request(
        &request(json!({"elicitation_id": "elicit_1", "params": {"target_session_id": "child"}})),
        "parent",
    );
    let resolve = card.resolve_request(&DecisionResponse::Approve).unwrap();
    let root = format!("https://example.cloud.{WORKSPACE_DOMAIN}/api/2.0/omnigent");
    let endpoint = ServerEndpoint::new(&format!("{root}?o=123")).unwrap();
    let bearer = SecretString::new("fixture-token");
    let http = resolve
        .http_request(&endpoint, Some(&bearer), ResolveRoute::ApprovalEvent)
        .unwrap();
    assert_eq!(http.url, format!("{root}/v1/sessions/child/events"));
    let header = |name: &str| {
        http.headers
            .iter()
            .find(|header| header.name == name)
            .map(|header| header.value.as_str())
    };
    assert_eq!(header("X-Databricks-Org-Id"), Some("123"));
    assert_eq!(header("Authorization"), Some("Bearer fixture-token"));
    let body: Value = serde_json::from_slice(http.body.as_deref().unwrap()).unwrap();
    assert_eq!(
        body,
        json!({"type": "approval", "data": {"elicitation_id": "elicit_1", "action": "accept"}})
    );
    let bad = Decision::from_request(
        &request(json!({"elicitation_id": "../x", "params": {}})),
        "parent",
    );
    assert!(matches!(
        bad.resolve_request(&DecisionResponse::Approve),
        Err(DecisionError::InvalidIdentifier { .. })
    ));

    let status = |status: u16| {
        resolve_response(Ok(HttpResponse {
            status,
            headers: Vec::new(),
            body: b"nope".to_vec(),
        }))
    };
    assert_eq!(status(202), Ok(ResolveAcknowledgement { status: 202 }));
    assert_eq!(status(302), Err(ResolveError::Redirect { status: 302 }));
    assert_eq!(status(401), Err(ResolveError::Unauthorized));
    assert_eq!(status(403), Err(ResolveError::Forbidden));
    assert_eq!(status(404), Err(ResolveError::SessionNotFound));
    assert_eq!(
        status(422),
        Err(ResolveError::Rejected {
            status: 422,
            body: "nope".to_owned()
        })
    );
    assert!(matches!(status(500), Err(ResolveError::Uncertain { .. })));
    assert!(matches!(
        resolve_response(Err(TransportError::Timeout {
            message: "slow".to_owned()
        })),
        Err(ResolveError::Uncertain { message }) if message.contains("slow")
    ));
}

// --- Client wire parity fixtures ---------------------------------------------------------------

fn answer_fixture(
    name: &str,
    response: &DecisionResponse,
) -> (Result<(String, Value), DecisionError>, Option<Value>) {
    let lines = fixture_lines(&format!("decisions/{name}"));
    let snapshot = &lines[0]["response"];
    let pending: Vec<ElicitationRequest> =
        serde_json::from_value(snapshot["pending_elicitations"].clone()).unwrap();
    let mut decisions = SessionDecisions::new(snapshot["id"].as_str().unwrap());
    decisions.reconcile(&pending);
    let endpoint = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
    let result = decisions
        .prepare_resolve(&pending[0].elicitation_id, response, false)
        .map(|resolve| {
            let http = resolve
                .http_request(&endpoint, None, ResolveRoute::Dedicated)
                .unwrap();
            let body: Value = serde_json::from_slice(http.body.as_deref().unwrap()).unwrap();
            let path = http
                .url
                .trim_start_matches("http://127.0.0.1:6767")
                .to_owned();
            (path, body)
        });
    (result, lines.get(1).map(|line| line["request"].clone()))
}

fn assert_posts(name: &str, response: &DecisionResponse) {
    let (result, expected) = answer_fixture(name, response);
    let (path, body) = result.unwrap();
    let expected = expected.unwrap();
    assert_eq!(path, expected["path"].as_str().unwrap(), "{name}");
    assert_eq!(body, expected["body"], "{name}");
}

#[test]
fn server_client_wire_parity_for_forms_questions_and_permissions() {
    assert_posts(
        "LocalServerSessionClient--StructuredFormPostsTypedContentWithoutCoercion.jsonl",
        &DecisionResponse::Form(values(
            json!({"name": "Exact answer", "count": 2, "enabled": false, "scope": ["A", "B"]}),
        )),
    );
    for (label, response) in [
        ("allow-all-edits", DecisionResponse::ApproveAllEdits),
        ("remember-scope", DecisionResponse::ApproveRemembering),
        (
            "exit-plan-mode",
            DecisionResponse::DeclineWithFeedback("Use a smaller change".to_owned()),
        ),
        (
            "command-policy",
            DecisionResponse::ApproveCommandPolicy(vec!["swift".to_owned(), "test".to_owned()]),
        ),
    ] {
        assert_posts(
            &format!(
                "LocalServerSessionClient--ExplicitPermissionResponsesMatchMainAppWire--{label}.jsonl"
            ),
            &response,
        );
    }
    assert_posts(
        "LocalServerSessionClient--QuestionResolutionUsesRequestedAnswerKey.jsonl",
        &DecisionResponse::Answer("B".to_owned()),
    );
    assert_eq!(
        answer_fixture(
            "LocalServerSessionClient--QuestionResolutionUsesRequestedAnswerKey.jsonl",
            &DecisionResponse::Answer("C".to_owned()),
        )
        .0,
        Err(DecisionError::NotOffered)
    );
    assert_eq!(
        answer_fixture(
            "LocalServerSessionClient--TypedQuestionNeverPostsBinaryApproval.jsonl",
            &DecisionResponse::Approve,
        )
        .0,
        Err(DecisionError::NotOffered)
    );
    for unadvertised in [
        DecisionResponse::ApproveAllEdits,
        DecisionResponse::ApproveRemembering,
        DecisionResponse::ApproveAutoMode,
        DecisionResponse::ApproveDirectories,
        DecisionResponse::ApprovePersist(PersistMode::Always),
    ] {
        assert_eq!(
            answer_fixture(
                "LocalServerSessionClient--UnadvertisedPermissionOptionsNeverPost.jsonl",
                &unadvertised,
            )
            .0,
            Err(DecisionError::NotOffered)
        );
    }
}
