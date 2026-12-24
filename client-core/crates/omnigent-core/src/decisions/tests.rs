//! Core decision parsing, schema validation, permission capabilities, ledger lifecycle, and
//! HTTP resolution mapping tests.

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
fn typed_schema_validates_scalars_choices_defaults_and_unknown_fields() {
    let typed = dec("DecisionForm--TypedSchemaHasNativeFieldsAndValidatesWithoutCoercion");
    let form = typed.form().unwrap();
    assert_eq!(typed.unsupported_reason(), None);
    assert_eq!(kinds(&typed), [FK::Integer, FK::Text, FK::Boolean]);
    assert!(form.validate(&BTreeMap::new()).is_err());
    let valid = vals(r#"{"name":"Omni","count":2,"ready":false}"#);
    assert_eq!(form.validate(&valid), Ok(()));
    for row in [
        r#"TooShort => {"name":"O","count":2,"ready":false}"#,
        r#"NotAWholeNumber => {"name":"Omni","count":2.5,"ready":false}"#,
        r#"WrongType => {"name":"Omni","count":"2","ready":false}"#,
        r#"AboveMaximum => {"name":"Omni","count":6,"ready":false}"#,
        r#"UnknownField => {"name":"Omni","count":2,"ready":false,"extra":true}"#,
    ] {
        let (want, raw) = row.split_once(" => ").unwrap();
        chk(&form.validate(&vals(raw)).unwrap_err(), want);
    }
    let af = dec("DecisionForm--ArrayChoicesValidateCountAndMembership");
    let af = af.form().unwrap();
    assert_eq!(af.validate(&vals(r#"{"tags":["One","Two"]}"#)), Ok(()));
    for tags in [r#""Other""#, r#""One","Two","Three""#, r#""One","One""#, ""] {
        let v = vals(&format!(r#"{{"tags":[{tags}]}}"#));
        assert!(af.validate(&v).is_err());
    }
}

#[test]
fn form_problem_defaults_enum_names_and_answers() {
    let mut title = FormField::new("title", "PR title", FK::Text);
    title.max_length = Some(5);
    let form = DecisionForm {
        fields: vec![FormField::new("pr", "PR", FK::Integer), title],
    };
    for row in [
        r#"Some(Some("title")) => {"pr":7,"title":"Too long"}"#,
        r#"Some(Some("pr")) => {"title":"Fix"}"#,
        r#"Some(None) => {"pr":7,"title":"Fix","extra":true}"#,
        r#"None => {"pr":7,"title":"Fix"}"#,
    ] {
        let (want, raw) = row.split_once(" => ").unwrap();
        chk(&form.problem(&vals(raw)).map(|p| p.field_key), want);
    }
    let def_of = |raw: &str| {
        let s = json!({"type": "object", "properties": {"f": json_str(raw)}, "required": ["f"]});
        let f = DecisionForm::from_schema(s.as_object().unwrap()).unwrap();
        f.fields[0].default_value.clone()
    };
    let good = def_of(r#"{"type":"integer","minimum":1.0,"default":3.0}"#);
    assert_eq!(good, Some(ElicitationValue::Integer(3)));
    for bad in [
        r#"{"type":"string","enum":["a"],"default":"z"}"#,
        r#"{"type":"integer","maximum":2,"default":3}"#,
        r#"{"type":"string","format":"email","default":"nobody"}"#,
        r#"{"type":"string","default":"  "}"#,
    ] {
        assert_eq!(def_of(bad), None, "{bad}");
    }
    let s = json_str(r#"{"properties":{"f":{"enum":["a","b","c"],"enumNames":["Alpha",7]}}}"#);
    let f = DecisionForm::from_schema(s.as_object().unwrap()).unwrap();
    let labels: Vec<&str> = f.fields[0]
        .options
        .iter()
        .map(|o| o.label.as_str())
        .collect();
    assert_eq!(labels, ["Alpha", "b", "c"]);
    let fix = fixture_json("decisions/DecisionForm--DecisionValuesEncodeAsFlatMCPScalars.json");
    assert_eq!(serde_json::to_value(values(fix.clone())).unwrap(), fix);
    let mut opt = FormField::new("k", "Title", FK::Text);
    opt.required = false;
    let empty = ElicitationValue::Text(String::new());
    for val in [None, Some(&ElicitationValue::Null), Some(&empty)] {
        assert_eq!(opt.validate(val), Ok(()));
    }
    let blank = ElicitationValue::Text(" \t\u{a0}\n".into());
    let miss = FormField::new("k", "Title", FK::Text).validate(Some(&blank));
    chk(&miss, "Missing|Title");
    let mut num = FormField::new("k", "Title", FK::Number);
    (num.minimum, num.maximum) = (Some(0.0), Some(10.0));
    assert_eq!(num.validate(Some(&ElicitationValue::Number(5.5))), Ok(()));
    for nf in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
        let r = num.validate(Some(&ElicitationValue::Number(nf)));
        chk(&r, "NotANumber|Title");
    }
}

#[test]
fn unsupported_and_unexpressible_schemas_fail_closed() {
    let nested = dec("DecisionForm--UnsupportedNestedSchemaNeverBecomesApproval");
    chk(&nested.unsupported_reason(), "Schema(UnsupportedKeyword");
    assert!(nested.result_for(&Resp::Approve).is_err());
    let pat = dec("DecisionForm--UnsupportedPatternNeverSilentlyDisappears");
    let m = pat.unsupported_reason().unwrap().to_string();
    assert!(m.contains("\"pattern\""));
    for path in [
        "decisions/DecisionForm--SchemaWithoutPropertiesAndMissingURLNeverBecomeApproval.jsonl",
        "decisions/DecisionForm--MalformedConstraintsFailClosed.jsonl",
        "decisions/EventParity--UnsupportedSchemaAndIncompleteURLModeCannotBecomeBinaryApproval.jsonl",
    ] {
        for line in fixture_lines(path) {
            let item = card(&line, "session");
            let blocked = item.unsupported_reason().is_some();
            assert!(blocked && item.result_for(&Resp::Approve).is_err());
        }
    }
    for row in [
        r#"UnknownMode|telepathy => {"mode":"telepathy"}"#,
        r#"NonObjectSchema => {"requestedSchema":"not a schema"}"#,
        r#"Unsupported => {"requestedSchema":{"type":"object","minProperties":1}}"#,
    ] {
        let (want, raw) = row.split_once(" => ").unwrap();
        chk(&pstr(raw).kind, want);
    }
    let ok_s = pstr(r#"{"requestedSchema":{"type":"object","title":"Allow?"}}"#);
    assert_eq!(ok_s.kind, Kind::Approval);
    let check = |s: &Value, w: &str| {
        let e = DecisionForm::from_schema(s.as_object().unwrap()).unwrap_err();
        chk(&e, w);
    };
    let many: Map<String, Value> = (0..=MAX_FORM_FIELDS)
        .map(|i| (format!("field{i}"), json!({"type": "string"})))
        .collect();
    check(&json!({"properties": many}), "TooManyFields");
    let opts: Vec<String> = (0..=MAX_FIELD_OPTIONS).map(|i| format!("o{i}")).collect();
    let too_o = json!({"type": "object", "properties": {"f": {"enum": opts}}});
    check(&too_o, "MalformedOptions");
    for row in [
        r#"S|UnsupportedSchemaKeyword|oneOf => {"oneOf":[],"properties":{}}"#,
        r#"S|NotAnObjectSchema => {"type":"object"}"#,
        r#"S|NoFields => {"properties":{}}"#,
        r#"S|RequiredFieldMissing|g => {"properties":{"f":{"type":"string"}},"required":["g"]}"#,
        r#"P|UnsupportedType|union => {"type":["string","number"]}"#,
        r#"P|UnsupportedKeyword|anyOf => {"anyOf":[{"type":"string"},{"type":"number"}]}"#,
        r#"P|non-strings => {"type":"array","items":{"type":"number","enum":["a"]}}"#,
        r#"P|ConstraintNotApplicable|minimum => {"type":"string","minimum":1}"#,
        r#"P|UnsupportedKeyword|oneOf => {"type":"string","oneOf":[{"type":"string","maxLength":3}]}"#,
        r#"P|UnsupportedFormat|uuid => {"type":"string","format":"uuid"}"#,
        r#"P|MalformedConstraint|default => {"type":"integer","default":1.5}"#,
    ] {
        let (spec, raw) = row.split_once(" => ").unwrap();
        let (kind, want) = spec.split_once('|').unwrap();
        let s = if kind == "P" {
            json!({"type": "object", "properties": {"f": json_str(raw)}})
        } else {
            json_str(raw)
        };
        check(&s, want);
    }
}

#[test]
fn ask_user_question_preview_dedup_and_limits() {
    let ask = dec("DecisionForm--AskUserQuestionPreservesIDsAndSupportsCustomAndMultiAnswers");
    let form = ask.form().unwrap();
    let keys: Vec<&str> = form.fields.iter().map(|f| f.key.as_str()).collect();
    assert_eq!(keys, ["scope", "What next?"]);
    let ok = vals(r#"{"scope":"Custom answer","What next?":["Tests","Accessibility"]}"#);
    assert_eq!(form.validate(&ok), Ok(()));
    chk(&form.validate(&vals(r#"{"scope":"Native"}"#)), "Missing");
    let prev = dec("DecisionForm--QuestionPreviewFallbackProducesForm");
    assert_eq!(prev.form().unwrap().fields[0].key, "Continue?");
    assert!(!prev.detail.contains("AskUserQuestion"));
    let cut = pstr(r#"{"content_preview":"AskUserQuestion({\"questions\":[{\"quest"}"#);
    assert_eq!(cut.kind, Kind::Approval);
    let bad = dec("DecisionForm--MalformedQuestionCannotBecomeApproval");
    assert_eq!(bad.form().unwrap().fields[0].kind, FK::Text);
    no_opt(&bad, &Resp::Approve);
    let empty =
        pstr(r#"{"ask_user_question":{"questions":[]},"content_preview":"AskQuestion({})"}"#);
    assert_eq!(empty.kind, Kind::Approval);
    let qs: Vec<Value> = (0..=MAX_FORM_FIELDS)
        .map(|i| json!({"question": format!("q{i}"), "options": [{"label": "x"}]}))
        .collect();
    let too_q = DecisionForm::from_questions(&json!({"questions": qs}));
    chk(&too_q, "TooManyFields");
    let rep_q = json_str(
        r#"{"questions":[{"question":"same","header":"First","options":[{"label":"x","description":"first x"},{"label":"y"},{"label":"x"}]},{"question":"same","options":[{"label":"z"}]}]}"#,
    );
    let rep = DecisionForm::from_questions(&rep_q).unwrap();
    assert_eq!((rep.fields.len(), rep.fields[0].options.len()), (1, 2));
    let first = |raw: &str| {
        let q = json!({"questions": [json_str(raw)]});
        DecisionForm::from_questions(&q).map(|mut f| f.fields.remove(0))
    };
    let no_o = first(r#"{"question":"Name it","options":[],"isOther":false}"#);
    chk(&no_o, "MalformedOptions");
    let ed_raw = r#"{"id":"0","question":"Name it","options":[],"isOther":true,"textInput":{"default":"Draft"}}"#;
    let ed = first(ed_raw).unwrap();
    assert_eq!(ed.kind, FK::Text);
    chk(&ed.default_value, "Some(Text(\"Draft\"))");
    let pick = first(r#"{"question":"Pick","options":[{"label":"A"}],"isOther":false}"#).unwrap();
    assert!(!pick.allows_custom);
}

#[test]
fn external_handoff_and_permission_capabilities() {
    let ext_p = "decisions/DecisionForm--ExternalRequestOnlyExposesSafeExplicitHandoff.jsonl";
    let lines = fixture_lines(ext_p);
    let safe = card(&lines[0], "session");
    assert_eq!(safe.external_url(), Some("https://example.invalid/confirm"));
    let acc = safe.result_for(&Resp::Approve).map(|r| r.action);
    assert_eq!(acc, Ok(ElicitationAction::Accept));
    no_opt(&safe, &Resp::Answer("done".into()));
    let bad_u = card(&lines[1], "session");
    chk(&bad_u.unsupported_reason(), "UnsafeConfirmationUrl");
    for url in [
        "https://user:pass@example.invalid/",
        "file:///etc/passwd",
        "https://",
    ] {
        let d = params(&json!({"mode": "url", "url": url}));
        assert_eq!(d.external_url(), None);
    }
    let rel = pstr(r#"{"mode":"url","url":"/approve/abc"}"#);
    assert_eq!(rel.kind, Kind::Approval);
    let bh =
        r#"{"phase":"browser_handoff","browser_handoff":{"tab_id":"tab_a","backend":"remote"}}"#;
    chk(&pstr(bh).browser_handoff, "remote: true|tab_id: \"tab_a\"");
    let no_bh = r#"{"message":"Approve?","browser_handoff":{"tab_id":"tab_a","backend":"remote"}}"#;
    assert_eq!(pstr(no_bh).browser_handoff, None);
    let cmd = dec("DecisionForm--CommandPolicyAndMetadataRemainExplicit");
    let pol = vec!["swift".to_owned(), "test".to_owned()];
    assert_eq!(cmd.permissions.exec_policy_amendment.as_ref(), Some(&pol));
    let pol_ok =
        json_str(r#"{"action":"accept","content":{"execpolicy_amendment":["swift","test"]}}"#);
    ok_post(&cmd, &Resp::ApproveCommandPolicy(pol), &pol_ok);
    let pl_p = "decisions/DecisionForm--PlanAndRememberCapabilitiesAreExplicit.jsonl";
    let plans = fixture_lines(pl_p);
    assert!(card(&plans[0], "session").is_plan_review());
    let rem = card(&plans[1], "session");
    assert_eq!(rem.remember_label(), Some("example.invalid"));
    let cx = r#"{"_meta":{"codex_approval_kind":"mcp_tool_call","persist":["session","always","bogus"]}}"#;
    let alw = json_str(r#"{"action":"accept","_meta":{"persist":"always"}}"#);
    ok_post(&pstr(cx), &Resp::ApprovePersist(PersistMode::Always), &alw);
    let ag = r#"{"phase":"agy_permission","action_description":"Running pwd","always_allow_pattern":"pwd"}"#;
    let sess = Resp::ApprovePersist(PersistMode::Session);
    assert!(pstr(ag).result_for(&sess).is_ok());
    no_opt(&pstr(r#"{"phase":"agy_permission"}"#), &sess);
    let sc = r#"{"allow_auto_mode":true,"permission_directories":["/workspace","/tmp/build"]}"#;
    let auto_ok = json_str(r#"{"action":"accept","content":{"allow_auto_mode":true}}"#);
    let dirs_ok = json_str(r#"{"action":"accept","content":{"allow_directories":true}}"#);
    ok_post(&pstr(sc), &Resp::ApproveAutoMode, &auto_ok);
    ok_post(&pstr(sc), &Resp::ApproveDirectories, &dirs_ok);
}

#[test]
fn decline_feedback_and_ledger_reconciliation() {
    let fb = Resp::DeclineWithFeedback("  Run unit tests  ".into());
    let fb_ok = json_str(r#"{"action":"decline","content":{"feedback":"Run unit tests"}}"#);
    for policy in ["claude_native_permission", "devin_native_permission"] {
        let item = params(&json!({"phase": "pre_tool_use", "policy_name": policy}));
        assert!(item.accepts_feedback());
        ok_post(&item, &fb, &fb_ok);
        no_opt(&item, &Resp::DeclineWithFeedback(" ".into()));
    }
    for raw in [
        r#"{"command":"cargo test","policy_name":"codex_native"}"#,
        r#"{"phase":"pre_tool_use","policy_name":"kimi_native_permission"}"#,
        r#"{"phase":"pre_tool_use","policy_name":"claude_native_permission","exit_plan_mode":{"plan":"Do it"},"accepts_feedback":false}"#,
    ] {
        let b = pstr(raw);
        assert!(!b.accepts_feedback());
        no_opt(&b, &fb);
    }
    let adv = pstr(r#"{"policy_name":"example_permission","accepts_feedback":true}"#);
    assert!(adv.result_for(&fb).is_ok());
    let p_ex = "events/EventParity--ElicitationResolutionRequiresExactIDAndToolOutputCannotResolveIt.jsonl";
    let mut d = SessionDecisions::new("fixture-session");
    let out: Vec<_> = fixture_lines(p_ex)
        .into_iter()
        .map(|l| d.apply_event(&ev(l)))
        .collect();
    let want = "[Some(Request(Added)), None, Some(Resolved(Unknown)), Some(Resolved(Retired(AnsweredElsewhere)))]";
    chk(&out, want);
    assert!(!d.needs_response());
    let p_rep = "events/LiveEventReconciliation--ResolvedElicitationReplayCannotReappearAndUnknownResolutionDoesNotStopResponse.jsonl";
    let replay = fixture_lines(p_rep);
    let mut rep = SessionDecisions::new("fixture-session");
    for l in &replay {
        rep.apply_event(&ev(l.clone()));
    }
    rep.reconcile(&[req(replay[4].clone())]);
    assert_eq!(rep.entries(), []);
    let dup = rep.prepare_resolve("ask1", &Resp::Approve, false);
    chk(&dup, "AlreadyResolved");
    let p_ch =
        "events/LiveConversationReducer--ApprovalAndSingleFieldQuestionUseOriginatingSession.jsonl";
    let child = fixture_lines(p_ch);
    let mut par = SessionDecisions::new("parent");
    par.apply_event(&ev(child[0].clone()));
    let rr = par
        .prepare_resolve("ask1", &Resp::Answer("Yes".into()), false)
        .unwrap();
    let ep = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
    assert_eq!(rr.session_id, "child1");
    let http = rr.http_request(&ep, None, ResolveRoute::Dedicated).unwrap();
    let want_u = "http://127.0.0.1:6767/v1/sessions/child1/elicitations/ask1/resolve";
    assert_eq!(http.url, want_u);
    par.apply_event(&ev(child[1].clone()));
    assert_eq!(par.pending().count(), 0);
}

#[test]
fn ledger_aging_approval_event_route_and_http_status_mapping() {
    let mut l = SessionDecisions::new("conv_a");
    let ask = |id: &str| req(json!({"elicitation_id": id, "params": {"message": "Approve?"}}));
    assert_eq!(l.apply_request(&ask("ask1")), RequestOutcome::Added);
    let ro = l.prepare_resolve("ask1", &Resp::Approve, true);
    assert_eq!(ro, Err(DecisionError::ReadOnly));
    let miss = l.prepare_resolve("missing", &Resp::Approve, false);
    chk(&miss, "NotFound");
    l.record_answered("ask1", Resp::Approve).unwrap();
    assert_eq!(l.apply_request(&ask("ask1")), RequestOutcome::Stale);
    let dup = l.prepare_resolve("ask1", &Resp::Approve, false);
    chk(&dup, "AlreadyResolved");
    l.apply_request(&ask("ask2"));
    l.reconcile(&[ask("ask3")]);
    let ids: Vec<&str> = l.pending().map(|x| x.id.as_str()).collect();
    assert_eq!(ids, ["ask3"]);
    assert!(l.is_retired("ask2"));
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
    let ep = ServerEndpoint::new(&format!("{root}?o=123")).unwrap();
    let tok = SecretString::new("fixture-token");
    let http = resolve
        .http_request(&ep, Some(&tok), ResolveRoute::ApprovalEvent)
        .unwrap();
    assert_eq!(http.url, format!("{root}/v1/sessions/child/events"));
    assert_eq!(header(&http, "X-Databricks-Org-Id"), Some("123"));
    assert_eq!(header(&http, "Authorization"), Some("Bearer fixture-token"));
    let body: Value = serde_json::from_slice(http.body.as_deref().unwrap()).unwrap();
    let want =
        json_str(r#"{"type":"approval","data":{"elicitation_id":"elicit_1","action":"accept"}}"#);
    assert_eq!(body, want);
    let bad_v = json_str(r#"{"elicitation_id":"../x","params":{}}"#);
    let bad_r = card(&bad_v, "parent").resolve_request(&Resp::Approve);
    chk(&bad_r, "InvalidIdentifier");
    for (code, want) in [
        (202, "Ok(ResolveAcknowledgement { status: 202 })"),
        (302, "Redirect { status: 302 }"),
        (401, "Unauthorized"),
        (403, "Forbidden"),
        (404, "SessionNotFound"),
        (422, "Rejected { status: 422, body: \"nope\" }"),
        (500, "Uncertain"),
    ] {
        let r = HttpResponse {
            status: code,
            headers: Vec::new(),
            body: b"nope".to_vec(),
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
        (unadv, Resp::ApproveRemembering),
        (unadv, Resp::ApproveAutoMode),
        (unadv, Resp::ApproveDirectories),
        (unadv, Resp::ApprovePersist(PersistMode::Always)),
    ] {
        assert_eq!(
            run_fix(name, &resp).0,
            Err(DecisionError::NotOffered),
            "{name}"
        );
    }
}
