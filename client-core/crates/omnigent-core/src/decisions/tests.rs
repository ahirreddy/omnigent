//! Core decision parsing, schema validation, permission capabilities, ledger lifecycle, and
//! HTTP resolution mapping tests.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use std::collections::BTreeMap;
use std::fmt::Debug;

use omnigent_protocol::{
    ElicitationAction, ElicitationRequest, ElicitationValue, FromWire, ServerStreamEvent,
};
use serde_json::{Value, json};

use super::form::{MAX_FIELD_OPTIONS, MAX_FORM_FIELDS};
use super::*;
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::testing::WORKSPACE_DOMAIN;
use crate::client::test_support::{fixture_json, fixture_lines, header, json_str};
use crate::http::{HttpResponse, TransportError};
use DecisionKind as Kind;
use DecisionResponse as Resp;
use FieldKind as FK;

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
pub(super) fn form_resp(answer: &Value) -> Resp {
    Resp::Form(values(answer["content"].clone()))
}
pub(super) fn ok_post(d: &Decision, r: &Resp, want: &Value) {
    let body = serde_json::to_value(d.result_for(r).unwrap()).unwrap();
    assert_eq!(body, *want);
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
pub(super) fn chk(actual: &impl Debug, wants: &str) {
    let text = format!("{actual:?}");
    for want in wants.split('|') {
        assert!(text.contains(want), "got {text}, missing {want}");
    }
}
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
    assert_eq!(kinds(&typed), [FK::Integer, FK::Text, FK::Boolean]);
    assert_eq!(
        form.validate(&vals(r#"{"name":"Omni","count":2,"ready":false}"#)),
        Ok(())
    );
    for (want, raw) in [
        ("TooShort", r#"{"name":"O","count":2,"ready":false}"#),
        (
            "NotAWholeNumber",
            r#"{"name":"Omni","count":2.5,"ready":false}"#,
        ),
        ("WrongType", r#"{"name":"Omni","count":"2","ready":false}"#),
        (
            "UnknownField",
            r#"{"name":"Omni","count":2,"ready":false,"extra":true}"#,
        ),
    ] {
        chk(&form.validate(&vals(raw)).unwrap_err(), want);
    }
    let af = dec("DecisionForm--ArrayChoicesValidateCountAndMembership");
    let af = af.form().unwrap();
    assert_eq!(af.validate(&vals(r#"{"tags":["One","Two"]}"#)), Ok(()));
    for tags in [r#""Other""#, r#""One","One""#, ""] {
        assert!(
            af.validate(&vals(&format!(r#"{{"tags":[{tags}]}}"#)))
                .is_err()
        );
    }
    let def_of = |raw: &str| {
        let s = json!({"type": "object", "properties": {"f": json_str(raw)}, "required": ["f"]});
        let f = DecisionForm::from_schema(s.as_object().unwrap()).unwrap();
        f.fields[0].default_value.clone()
    };
    assert_eq!(
        def_of(r#"{"type":"integer","minimum":1,"default":3.0}"#),
        Some(ElicitationValue::Integer(3))
    );
    assert_eq!(
        def_of(r#"{"type":"string","enum":["a"],"default":"z"}"#),
        None
    );
    let s = json_str(r#"{"properties":{"f":{"enum":["a","b"],"enumNames":["Alpha",7]}}}"#);
    let f = DecisionForm::from_schema(s.as_object().unwrap()).unwrap();
    assert_eq!(
        (
            f.fields[0].options[0].label.as_str(),
            f.fields[0].options[1].label.as_str()
        ),
        ("Alpha", "b")
    );
    let fix = fixture_json("decisions/DecisionForm--DecisionValuesEncodeAsFlatMCPScalars.json");
    assert_eq!(serde_json::to_value(values(fix.clone())).unwrap(), fix);
    let mut num = FormField::new("k", "Title", FK::Number);
    (num.minimum, num.maximum) = (Some(0.0), Some(10.0));
    chk(
        &num.validate(Some(&ElicitationValue::Number(f64::NAN))),
        "NotANumber|Title",
    );
}

#[test]
fn unsupported_schemas_and_question_limits_fail_closed() {
    let nested = dec("DecisionForm--UnsupportedNestedSchemaNeverBecomesApproval");
    chk(&nested.unsupported_reason(), "Schema(UnsupportedKeyword");
    assert!(nested.result_for(&Resp::Approve).is_err());
    let pat = dec("DecisionForm--UnsupportedPatternNeverSilentlyDisappears");
    assert!(
        pat.unsupported_reason()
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
            let item = card(&line, "session");
            assert!(
                item.unsupported_reason().is_some() && item.result_for(&Resp::Approve).is_err()
            );
        }
    }
    chk(
        &pstr(r#"{"mode":"telepathy"}"#).kind,
        "UnknownMode|telepathy",
    );
    chk(
        &pstr(r#"{"requestedSchema":"bad"}"#).kind,
        "NonObjectSchema",
    );
    assert_eq!(
        pstr(r#"{"requestedSchema":{"type":"object","title":"Ok?"}}"#).kind,
        Kind::Approval
    );
    let check = |s: &Value, w: &str| {
        chk(
            &DecisionForm::from_schema(s.as_object().unwrap()).unwrap_err(),
            w,
        );
    };
    let many: Map<String, Value> = (0..=MAX_FORM_FIELDS)
        .map(|i| (format!("f{i}"), json!({"type": "string"})))
        .collect();
    check(&json!({"properties": many}), "TooManyFields");
    let opts: Vec<String> = (0..=MAX_FIELD_OPTIONS).map(|i| format!("o{i}")).collect();
    let too_o = json!({"type": "object", "properties": {"f": {"enum": opts}}});
    check(&too_o, "MalformedOptions");
    let bad_p = json!({"type": "object", "properties": {"f": {"type": "string", "minimum": 1}}});
    check(&bad_p, "ConstraintNotApplicable|minimum");
    let ask = dec("DecisionForm--AskUserQuestionPreservesIDsAndSupportsCustomAndMultiAnswers");
    let form = ask.form().unwrap();
    let ok = vals(r#"{"scope":"Custom","What next?":["Tests","Accessibility"]}"#);
    assert_eq!(form.validate(&ok), Ok(()));
    chk(&form.validate(&vals(r#"{"scope":"Native"}"#)), "Missing");
    let prev = dec("DecisionForm--QuestionPreviewFallbackProducesForm");
    assert_eq!(prev.form().unwrap().fields[0].key, "Continue?");
    let bad = dec("DecisionForm--MalformedQuestionCannotBecomeApproval");
    assert_eq!(bad.form().unwrap().fields[0].kind, FK::Text);
    no_opt(&bad, &Resp::Approve);
    let q = json_str(
        r#"{"questions":[{"id":"0","question":"Name","options":[],"isOther":true,"textInput":{"default":"Draft"}}]}"#,
    );
    let ed = DecisionForm::from_questions(&q).unwrap().fields.remove(0);
    assert_eq!(ed.kind, FK::Text);
    chk(&ed.default_value, "Some(Text(\"Draft\"))");
}

#[test]
fn external_handoff_permissions_and_feedback() {
    let ext_p = "decisions/DecisionForm--ExternalRequestOnlyExposesSafeExplicitHandoff.jsonl";
    let lines = fixture_lines(ext_p);
    let safe = card(&lines[0], "session");
    assert_eq!(safe.external_url(), Some("https://example.invalid/confirm"));
    assert_eq!(
        safe.result_for(&Resp::Approve).map(|r| r.action),
        Ok(ElicitationAction::Accept)
    );
    no_opt(&safe, &Resp::Answer("done".into()));
    chk(
        &card(&lines[1], "session").unsupported_reason(),
        "UnsafeConfirmationUrl",
    );
    for url in ["https://user:pass@example.invalid/", "file:///etc/passwd"] {
        assert_eq!(
            params(&json!({"mode": "url", "url": url})).external_url(),
            None
        );
    }
    let bh =
        r#"{"phase":"browser_handoff","browser_handoff":{"tab_id":"tab_a","backend":"remote"}}"#;
    chk(&pstr(bh).browser_handoff, "remote: true|tab_id: \"tab_a\"");
    let cmd = dec("DecisionForm--CommandPolicyAndMetadataRemainExplicit");
    let pol = vec!["swift".to_owned(), "test".to_owned()];
    let pol_ok =
        json_str(r#"{"action":"accept","content":{"execpolicy_amendment":["swift","test"]}}"#);
    ok_post(&cmd, &Resp::ApproveCommandPolicy(pol), &pol_ok);
    let plans =
        fixture_lines("decisions/DecisionForm--PlanAndRememberCapabilitiesAreExplicit.jsonl");
    assert!(card(&plans[0], "session").is_plan_review());
    assert_eq!(
        card(&plans[1], "session").remember_label(),
        Some("example.invalid")
    );
    let cx = r#"{"_meta":{"codex_approval_kind":"mcp_tool_call","persist":["session","always"]}}"#;
    let alw = json_str(r#"{"action":"accept","_meta":{"persist":"always"}}"#);
    ok_post(&pstr(cx), &Resp::ApprovePersist(PersistMode::Always), &alw);
    let sc = r#"{"allow_auto_mode":true,"permission_directories":["/workspace"]}"#;
    let auto_ok = json_str(r#"{"action":"accept","content":{"allow_auto_mode":true}}"#);
    let dirs_ok = json_str(r#"{"action":"accept","content":{"allow_directories":true}}"#);
    ok_post(&pstr(sc), &Resp::ApproveAutoMode, &auto_ok);
    ok_post(&pstr(sc), &Resp::ApproveDirectories, &dirs_ok);
    let fb = Resp::DeclineWithFeedback("  Run tests  ".into());
    let fb_ok = json_str(r#"{"action":"decline","content":{"feedback":"Run tests"}}"#);
    let cl = pstr(r#"{"phase":"pre_tool_use","policy_name":"claude_native_permission"}"#);
    ok_post(&cl, &fb, &fb_ok);
    no_opt(&cl, &Resp::DeclineWithFeedback(" ".into()));
    let no_fb = pstr(
        r#"{"phase":"pre_tool_use","policy_name":"claude_native_permission","accepts_feedback":false}"#,
    );
    no_opt(&no_fb, &fb);
}

#[test]
fn ledger_reconciliation_aging_routes_and_status_mapping() {
    let p_ex = "events/EventParity--ElicitationResolutionRequiresExactIDAndToolOutputCannotResolveIt.jsonl";
    let mut d = SessionDecisions::new("fixture-session");
    let out: Vec<_> = fixture_lines(p_ex)
        .into_iter()
        .map(|l| d.apply_event(&ev(l)))
        .collect();
    chk(
        &out,
        "[Some(Request(Added)), None, Some(Resolved(Unknown)), Some(Resolved(Retired(AnsweredElsewhere)))]",
    );
    let p_rep = "events/LiveEventReconciliation--ResolvedElicitationReplayCannotReappearAndUnknownResolutionDoesNotStopResponse.jsonl";
    let replay = fixture_lines(p_rep);
    let mut rep = SessionDecisions::new("fixture-session");
    for l in &replay {
        rep.apply_event(&ev(l.clone()));
    }
    rep.reconcile(&[req(replay[4].clone())]);
    assert_eq!(rep.entries().len(), 0);
    chk(
        &rep.prepare_resolve("ask1", &Resp::Approve, false),
        "AlreadyResolved",
    );
    let p_ch =
        "events/LiveConversationReducer--ApprovalAndSingleFieldQuestionUseOriginatingSession.jsonl";
    let child = fixture_lines(p_ch);
    let mut par = SessionDecisions::new("parent");
    par.apply_event(&ev(child[0].clone()));
    let rr = par
        .prepare_resolve("ask1", &Resp::Answer("Yes".into()), false)
        .unwrap();
    let ep = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
    let http = rr.http_request(&ep, None, ResolveRoute::Dedicated).unwrap();
    assert_eq!(
        http.url,
        "http://127.0.0.1:6767/v1/sessions/child1/elicitations/ask1/resolve"
    );
    par.apply_event(&ev(child[1].clone()));
    assert_eq!(par.pending().count(), 0);
    let mut l = SessionDecisions::new("conv_a");
    let ask = |id: &str| req(json!({"elicitation_id": id, "params": {"message": "Ok?"}}));
    l.apply_request(&ask("ask1"));
    assert_eq!(
        l.prepare_resolve("ask1", &Resp::Approve, true),
        Err(DecisionError::ReadOnly)
    );
    l.record_answered("ask1", Resp::Approve).unwrap();
    assert_eq!(l.apply_request(&ask("ask1")), RequestOutcome::Stale);
    for i in 0..=MAX_RETIRED_IDS {
        let v = json!({"elicitation_id": format!("gone-{i}")});
        l.apply_resolved(&serde_json::from_value(v).unwrap());
    }
    assert!(!l.is_retired("gone-0") && l.is_retired(&format!("gone-{MAX_RETIRED_IDS}")));
    let raw = r#"{"elicitation_id":"elicit_1","params":{"target_session_id":"child"}}"#;
    let resolve = card(&json_str(raw), "parent")
        .resolve_request(&Resp::Approve)
        .unwrap();
    let root = format!("https://example.cloud.{WORKSPACE_DOMAIN}/api/2.0/omnigent");
    let dep = ServerEndpoint::new(&format!("{root}?o=123")).unwrap();
    let tok = SecretString::new("fixture-token");
    let http = resolve
        .http_request(&dep, Some(&tok), ResolveRoute::ApprovalEvent)
        .unwrap();
    assert_eq!(http.url, format!("{root}/v1/sessions/child/events"));
    assert_eq!(header(&http, "X-Databricks-Org-Id"), Some("123"));
    assert_eq!(header(&http, "Authorization"), Some("Bearer fixture-token"));
    for (code, want) in [
        (202, "Ok(ResolveAcknowledgement { status: 202 })"),
        (401, "Unauthorized"),
        (404, "SessionNotFound"),
        (422, "Rejected"),
        (500, "Uncertain"),
    ] {
        let r = HttpResponse {
            status: code,
            headers: Vec::new(),
            body: b"no".to_vec(),
        };
        chk(&resolve_response(Ok(r)), want);
    }
    let tout = TransportError::Timeout {
        message: "slow".into(),
    };
    chk(&resolve_response(Err(tout)), "Uncertain|slow");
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
        assert_eq!(path, exp["path"].as_str().unwrap(), "{name}");
        assert_eq!(body, exp["body"], "{name}");
    };
    let form = vals(r#"{"name":"Exact answer","count":2,"enabled":false,"scope":["A","B"]}"#);
    let f_fix = "LocalServerSessionClient--StructuredFormPostsTypedContentWithoutCoercion.jsonl";
    posts(f_fix, &Resp::Form(form));
    let pfx = "LocalServerSessionClient--ExplicitPermissionResponsesMatchMainAppWire";
    let pol = vec!["swift".into(), "test".into()];
    let fb = Resp::DeclineWithFeedback("Use a smaller change".into());
    for (label, resp) in [
        ("allow-all-edits", Resp::ApproveAllEdits),
        ("remember-scope", Resp::ApproveRemembering),
        ("exit-plan-mode", fb),
        ("command-policy", Resp::ApproveCommandPolicy(pol)),
    ] {
        posts(&format!("{pfx}--{label}.jsonl"), &resp);
    }
    let key_fix = "LocalServerSessionClient--QuestionResolutionUsesRequestedAnswerKey.jsonl";
    posts(key_fix, &Resp::Answer("B".into()));
    let unadv = "LocalServerSessionClient--UnadvertisedPermissionOptionsNeverPost.jsonl";
    let typed = "LocalServerSessionClient--TypedQuestionNeverPostsBinaryApproval.jsonl";
    for (name, resp) in [
        (key_fix, Resp::Answer("C".into())),
        (typed, Resp::Approve),
        (unadv, Resp::ApproveAllEdits),
        (unadv, Resp::ApprovePersist(PersistMode::Always)),
    ] {
        assert_eq!(
            run_fix(name, &resp).0,
            Err(DecisionError::NotOffered),
            "{name}"
        );
    }
}
