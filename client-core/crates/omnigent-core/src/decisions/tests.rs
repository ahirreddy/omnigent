//! Core decision parsing, schema validation, permission capabilities, ledger lifecycle, and
//! HTTP resolution mapping tests.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::form::{MAX_FIELD_OPTIONS, MAX_FORM_FIELDS};
use super::*;
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::testing::WORKSPACE_DOMAIN;
use crate::client::test_support::{fixture_json, fixture_lines, header, json_str};
use crate::http::{HttpResponse, TransportError};
use crate::testing::{asserts, dbg_has_all, eqs, for_cases};
use DecisionKind as Kind;
use DecisionResponse as Resp;
use FieldKind as FK;
use omnigent_protocol::{
    ElicitationAction, ElicitationRequest, ElicitationValue, FromWire, ServerStreamEvent,
};
use serde_json::{Value, json};
use std::collections::{BTreeMap, HashMap};
pub(super) fn req(value: Value) -> ElicitationRequest {
    ElicitationRequest::from_value(value).unwrap()
}
pub(super) fn card(value: &Value, session: &str) -> Decision {
    Decision::from_request(&req(value.clone()), session)
}
pub(super) fn params(p: &Value) -> Decision {
    card(
        &json!({"elicitation_id": "request", "params": p}),
        "session",
    )
}
pub(super) fn pstr(raw: &str) -> Decision {
    params(&json_str(raw))
}
pub(super) fn values(value: Value) -> BTreeMap<String, ElicitationValue> {
    serde_json::from_value(value).unwrap()
}
pub(super) fn vals(raw: &str) -> BTreeMap<String, ElicitationValue> {
    serde_json::from_str(raw).unwrap()
}
pub(super) fn form_values(value: Value) -> HashMap<String, ElicitationValue> {
    serde_json::from_value(value).unwrap()
}
pub(super) fn form_vals(raw: &str) -> HashMap<String, ElicitationValue> {
    serde_json::from_str(raw).unwrap()
}
pub(super) fn form_resp(answer: &Value) -> Resp {
    Resp::Form {
        values: form_values(answer["content"].clone()),
    }
}
pub(super) fn ok_post(d: &Decision, r: &Resp, want: &Value) {
    assert_eq!(
        serde_json::to_value(d.result_for(r).unwrap()).unwrap(),
        *want
    );
}
pub(super) fn ok_form(d: &Decision, ans: &Value) {
    ok_post(d, &form_resp(ans), ans);
}
pub(super) fn ok_fix(name: &str, resp: &Resp) -> Decision {
    let f = fixture_json(&format!("decisions/{name}.json"));
    let d = card(&f["elicitation"], "conv_a");
    ok_post(&d, resp, &f["answer"]);
    d
}
pub(super) fn ok_fix_form(name: &str) -> (Decision, Value) {
    let f = fixture_json(&format!("decisions/{name}.json"));
    let d = card(&f["elicitation"], "conv_a");
    ok_form(&d, &f["answer"]);
    (d, f["answer"].clone())
}
pub(super) fn no_opt(d: &Decision, r: &Resp) {
    assert_eq!(d.result_for(r), Err(DecisionError::NotOffered));
}
pub(super) use crate::testing::dbg_has as chk;
pub(super) fn kinds(d: &Decision) -> Vec<FK> {
    d.form().unwrap().fields.iter().map(|f| f.kind).collect()
}
fn dec(name: &str) -> Decision {
    card(&fixture_json(&format!("decisions/{name}.json")), "session")
}
fn ev(v: Value) -> ServerStreamEvent {
    ServerStreamEvent::from_value(v).unwrap()
}

#[test]
fn typed_schema_defaults_and_array_choices() {
    let typed = dec("DecisionForm--TypedSchemaHasNativeFieldsAndValidatesWithoutCoercion");
    let form = typed.form().unwrap();
    for_cases! { (want, raw) in {
        ("TooShort", r#"{"name":"O","count":2,"ready":false}"#);
        ("NotAWholeNumber", r#"{"name":"Omni","count":2.5,"ready":false}"#);
        ("WrongType", r#"{"name":"Omni","count":"2","ready":false}"#);
        ("UnknownField", r#"{"name":"Omni","count":2,"ready":false,"extra":true}"#);
    } { chk(&form.validate(&vals(raw)).unwrap_err(), want); }}
    let af_d = dec("DecisionForm--ArrayChoicesValidateCountAndMembership");
    let af = af_d.form().unwrap();
    for tags in [r#""Other""#, r#""One","One""#, ""] {
        assert!(
            af.validate(&vals(&format!(r#"{{"tags":[{tags}]}}"#)))
                .is_err()
        );
    }
    let def_of = |raw: &str| {
        let s = json!({"type": "object", "properties": {"f": json_str(raw)}, "required": ["f"]});
        DecisionForm::from_schema(s.as_object().unwrap())
            .unwrap()
            .fields[0]
            .default_value
            .clone()
    };
    let s = json_str(r#"{"properties":{"f":{"enum":["a","b"],"enumNames":["Alpha",7]}}}"#);
    let f = DecisionForm::from_schema(s.as_object().unwrap()).unwrap();
    let fix = fixture_json("decisions/DecisionForm--DecisionValuesEncodeAsFlatMCPScalars.json");
    let mut num = FormField::new("k", "Title", FK::Number);
    (num.minimum, num.maximum) = (Some(0.0), Some(10.0));
    chk(
        &num.validate(Some(&ElicitationValue::Number(f64::NAN))),
        "NotANumber|Title",
    );
    eqs! {
        kinds(&typed) => [FK::Integer, FK::Text, FK::Boolean];
        form.validate(&vals(r#"{"name":"Omni","count":2,"ready":false}"#)) => Ok(());
        af.validate(&vals(r#"{"tags":["One","Two"]}"#)) => Ok(());
        def_of(r#"{"type":"integer","minimum":1,"default":3.0}"#) => Some(ElicitationValue::Integer(3));
        def_of(r#"{"type":"string","enum":["a"],"default":"z"}"#) => None;
        (f.fields[0].options[0].label.as_str(), f.fields[0].options[1].label.as_str()) => ("Alpha", "b");
        serde_json::to_value(values(fix.clone())).unwrap() => fix;
    }
}

#[test]
fn unsupported_schemas_and_question_limits_fail_closed() {
    let nested = dec("DecisionForm--UnsupportedNestedSchemaNeverBecomesApproval");
    let pat = dec("DecisionForm--UnsupportedPatternNeverSilentlyDisappears");
    for path in [
        "decisions/DecisionForm--SchemaWithoutPropertiesAndMissingURLNeverBecomeApproval.jsonl",
        "decisions/DecisionForm--MalformedConstraintsFailClosed.jsonl",
        "decisions/EventParity--UnsupportedSchemaAndIncompleteURLModeCannotBecomeBinaryApproval.jsonl",
    ] {
        for line in fixture_lines(path) {
            let item = card(&line, "session");
            assert!(
                item.unsupported_reason().is_some() && item.result_for(&Resp::Approve).is_err()
            );
        }
    }
    let schema_err = |s: Value| DecisionForm::from_schema(s.as_object().unwrap()).unwrap_err();
    let many: Map<String, Value> = (0..=MAX_FORM_FIELDS)
        .map(|i| (format!("f{i}"), json!({"type": "string"})))
        .collect();
    let opts: Vec<String> = (0..=MAX_FIELD_OPTIONS).map(|i| format!("o{i}")).collect();
    let ask = dec("DecisionForm--AskUserQuestionPreservesIDsAndSupportsCustomAndMultiAnswers");
    let form = ask.form().unwrap();
    let prev = dec("DecisionForm--QuestionPreviewFallbackProducesForm");
    let bad = dec("DecisionForm--MalformedQuestionCannotBecomeApproval");
    no_opt(&bad, &Resp::Approve);
    let q = json_str(
        r#"{"questions":[{"id":"0","question":"Name","options":[],"isOther":true,"textInput":{"default":"Draft"}}]}"#,
    );
    let ed = DecisionForm::from_questions(&q).unwrap().fields.remove(0);
    dbg_has_all! {
        nested.unsupported_reason() => "Schema(UnsupportedKeyword";
        pstr(r#"{"mode":"telepathy"}"#).kind => "UnknownMode|telepathy";
        pstr(r#"{"requestedSchema":"bad"}"#).kind => "NonObjectSchema";
        schema_err(json!({"properties": many})) => "TooManyFields";
        schema_err(json!({"type": "object", "properties": {"f": {"enum": opts}}})) => "MalformedOptions";
        schema_err(json!({"type": "object", "properties": {"f": {"type": "string", "minimum": 1}}})) => "ConstraintNotApplicable|minimum";
        form.validate(&vals(r#"{"scope":"Native"}"#)) => "Missing";
        ed.default_value => "Some(Text(\"Draft\"))";
    }
    asserts! { nested.result_for(&Resp::Approve).is_err(); pat.unsupported_reason().unwrap().to_string().contains("\"pattern\""); }
    eqs! {
        pstr(r#"{"requestedSchema":{"type":"object","title":"Ok?"}}"#).kind => Kind::Approval;
        form.validate(&vals(r#"{"scope":"Custom","What next?":["Tests","Accessibility"]}"#)) => Ok(());
        (prev.form().unwrap().fields[0].key.as_str(), bad.form().unwrap().fields[0].kind, ed.kind) => ("Continue?", FK::Text, FK::Text);
    }
}

#[test]
fn external_handoff_permissions_and_feedback() {
    let lines = fixture_lines(
        "decisions/DecisionForm--ExternalRequestOnlyExposesSafeExplicitHandoff.jsonl",
    );
    let safe = card(&lines[0], "session");
    no_opt(
        &safe,
        &Resp::Answer {
            value: "done".into(),
        },
    );
    for url in ["https://user:pass@example.invalid/", "file:///etc/passwd"] {
        assert_eq!(
            params(&json!({"mode": "url", "url": url})).external_url(),
            None
        );
    }
    let cmd = dec("DecisionForm--CommandPolicyAndMetadataRemainExplicit");
    let plans =
        fixture_lines("decisions/DecisionForm--PlanAndRememberCapabilitiesAreExplicit.jsonl");
    let sc = pstr(r#"{"allow_auto_mode":true,"permission_directories":["/workspace"]}"#);
    let fb = Resp::DeclineWithFeedback {
        feedback: "  Run tests  ".into(),
    };
    let cl = pstr(r#"{"phase":"pre_tool_use","policy_name":"claude_native_permission"}"#);
    for_cases! { (d, r, want) in {
        (&cmd, Resp::ApproveCommandPolicy { policy: vec!["swift".into(), "test".into()] }, r#"{"action":"accept","content":{"execpolicy_amendment":["swift","test"]}}"#);
        (&pstr(r#"{"_meta":{"codex_approval_kind":"mcp_tool_call","persist":["session","always"]}}"#), Resp::ApprovePersist { mode: PersistMode::Always }, r#"{"action":"accept","_meta":{"persist":"always"}}"#);
        (&sc, Resp::ApproveAutoMode, r#"{"action":"accept","content":{"allow_auto_mode":true}}"#);
        (&sc, Resp::ApproveDirectories, r#"{"action":"accept","content":{"allow_directories":true}}"#);
        (&cl, fb.clone(), r#"{"action":"decline","content":{"feedback":"Run tests"}}"#);
    } { ok_post(d, &r, &json_str(want)); }}
    no_opt(
        &cl,
        &Resp::DeclineWithFeedback {
            feedback: " ".into(),
        },
    );
    no_opt(
        &pstr(
            r#"{"phase":"pre_tool_use","policy_name":"claude_native_permission","accepts_feedback":false}"#,
        ),
        &fb,
    );
    dbg_has_all! {
        card(&lines[1], "session").unsupported_reason() => "UnsafeConfirmationUrl";
        pstr(r#"{"phase":"browser_handoff","browser_handoff":{"tab_id":"tab_a","backend":"remote"}}"#).browser_handoff => "remote: true|tab_id: \"tab_a\"";
    }
    assert!(card(&plans[0], "session").is_plan_review());
    eqs! {
        (safe.external_url(), safe.result_for(&Resp::Approve).map(|r| r.action)) => (Some("https://example.invalid/confirm"), Ok(ElicitationAction::Accept));
        card(&plans[1], "session").remember_label() => Some("example.invalid");
    }
}

#[test]
fn ledger_reconciliation_aging_routes_and_status_mapping() {
    let mut d = SessionDecisions::new("fixture-session");
    let out: Vec<_> = fixture_lines("events/EventParity--ElicitationResolutionRequiresExactIDAndToolOutputCannotResolveIt.jsonl").into_iter().map(|l| d.apply_event(&ev(l))).collect();
    chk(
        &out,
        "[Some(Request(Added)), None, Some(Resolved(Unknown)), Some(Resolved(Retired(AnsweredElsewhere)))]",
    );
    let replay = fixture_lines(
        "events/LiveEventReconciliation--ResolvedElicitationReplayCannotReappearAndUnknownResolutionDoesNotStopResponse.jsonl",
    );
    let mut rep = SessionDecisions::new("fixture-session");
    for l in &replay {
        rep.apply_event(&ev(l.clone()));
    }
    rep.reconcile(&[req(replay[4].clone())]);
    chk(
        &rep.prepare_resolve("ask1", &Resp::Approve, false),
        "AlreadyResolved",
    );
    let child = fixture_lines(
        "events/LiveConversationReducer--ApprovalAndSingleFieldQuestionUseOriginatingSession.jsonl",
    );
    let mut par = SessionDecisions::new("parent");
    par.apply_event(&ev(child[0].clone()));
    let ep = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
    let http1 = par
        .prepare_resolve(
            "ask1",
            &Resp::Answer {
                value: "Yes".into(),
            },
            false,
        )
        .unwrap()
        .http_request(&ep, None, ResolveRoute::Dedicated)
        .unwrap();
    par.apply_event(&ev(child[1].clone()));
    let mut l = SessionDecisions::new("conv_a");
    let ask = |id: &str| req(json!({"elicitation_id": id, "params": {"message": "Ok?"}}));
    l.apply_request(&ask("ask1"));
    let ro_err = l.prepare_resolve("ask1", &Resp::Approve, true);
    l.record_answered("ask1", Resp::Approve).unwrap();
    let stale = l.apply_request(&ask("ask1"));
    for i in 0..=MAX_RETIRED_IDS {
        l.apply_resolved(
            &serde_json::from_value(json!({"elicitation_id": format!("gone-{i}")})).unwrap(),
        );
    }
    let resolve = card(
        &json_str(r#"{"elicitation_id":"elicit_1","params":{"target_session_id":"child"}}"#),
        "parent",
    )
    .resolve_request(&Resp::Approve)
    .unwrap();
    let root = format!("https://example.cloud.{WORKSPACE_DOMAIN}/api/2.0/omnigent");
    let dep = ServerEndpoint::new(&format!("{root}?o=123")).unwrap();
    let http2 = resolve
        .http_request(
            &dep,
            Some(&SecretString::new("fixture-token")),
            ResolveRoute::ApprovalEvent,
        )
        .unwrap();
    for_cases! { (code, want) in {
        (202, "Ok(ResolveAcknowledgement { status: 202 })"); (401, "Unauthorized");
        (404, "SessionNotFound"); (422, "Rejected"); (500, "Uncertain");
    } { chk(&resolve_response(Ok(HttpResponse { status: code, headers: Vec::new(), body: b"no".to_vec() })), want); }}
    chk(
        &resolve_response(Err(TransportError::Timeout {
            message: "slow".into(),
        })),
        "Uncertain|slow",
    );
    asserts! { rep.entries().is_empty(); !l.is_retired("gone-0"); l.is_retired(&format!("gone-{MAX_RETIRED_IDS}")); }
    eqs! {
        (http1.url.as_str(), par.pending().count()) => ("http://127.0.0.1:6767/v1/sessions/child1/elicitations/ask1/resolve", 0);
        (ro_err, stale) => (Err(DecisionError::ReadOnly), RequestOutcome::Stale);
        (http2.url.as_str(), header(&http2, "X-Databricks-Org-Id"), header(&http2, "Authorization")) => (format!("{root}/v1/sessions/child/events").as_str(), Some("123"), Some("Bearer fixture-token"));
    }
}

#[test]
fn server_client_wire_parity_for_forms_questions_and_permissions() {
    let ep = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
    let run_fix = |name: &str, resp: &Resp| {
        let lines = fixture_lines(&format!("decisions/{name}"));
        let snap = &lines[0]["response"];
        let pending: Vec<ElicitationRequest> =
            serde_json::from_value(snap["pending_elicitations"].clone()).unwrap();
        let mut d = SessionDecisions::new(snap["id"].as_str().unwrap());
        d.reconcile(&pending);
        let res = d
            .prepare_resolve(&pending[0].elicitation_id, resp, false)
            .map(|r| {
                let h = r.http_request(&ep, None, ResolveRoute::Dedicated).unwrap();
                let b: Value = serde_json::from_slice(h.body.as_deref().unwrap()).unwrap();
                (
                    h.url.trim_start_matches("http://127.0.0.1:6767").to_owned(),
                    b,
                )
            });
        (res, lines.get(1).map(|l| l["request"].clone()))
    };
    let posts = |name: &str, resp: &Resp| {
        let (res, exp) = run_fix(name, resp);
        let ((path, body), exp) = (res.unwrap(), exp.unwrap());
        assert_eq!(
            (path.as_str(), &body),
            (exp["path"].as_str().unwrap(), &exp["body"]),
            "{name}"
        );
    };
    posts(
        "LocalServerSessionClient--StructuredFormPostsTypedContentWithoutCoercion.jsonl",
        &Resp::Form {
            values: form_vals(
                r#"{"name":"Exact answer","count":2,"enabled":false,"scope":["A","B"]}"#,
            ),
        },
    );
    let pfx = "LocalServerSessionClient--ExplicitPermissionResponsesMatchMainAppWire";
    for_cases! { (label, resp) in {
        ("allow-all-edits", Resp::ApproveAllEdits);
        ("remember-scope", Resp::ApproveRemembering);
        ("exit-plan-mode", Resp::DeclineWithFeedback { feedback: "Use a smaller change".into() });
        ("command-policy", Resp::ApproveCommandPolicy { policy: vec!["swift".into(), "test".into()] });
    } { posts(&format!("{pfx}--{label}.jsonl"), &resp); }}
    let key_fix = "LocalServerSessionClient--QuestionResolutionUsesRequestedAnswerKey.jsonl";
    posts(key_fix, &Resp::Answer { value: "B".into() });
    let unadv = "LocalServerSessionClient--UnadvertisedPermissionOptionsNeverPost.jsonl";
    let typed = "LocalServerSessionClient--TypedQuestionNeverPostsBinaryApproval.jsonl";
    for_cases! { (name, resp) in {
        (key_fix, Resp::Answer { value: "C".into() }); (typed, Resp::Approve);
        (unadv, Resp::ApproveAllEdits); (unadv, Resp::ApprovePersist { mode: PersistMode::Always });
    } { assert_eq!(run_fix(name, &resp).0, Err(DecisionError::NotOffered), "{name}"); }}
}
