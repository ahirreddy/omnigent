//! Harness elicitation and permission parity tests (Pi, Devin, Cursor, Antigravity, Copilot,
//! ACP, `OpenCode`, Kiro, and native/SDK harness matrices).

use std::collections::BTreeMap;

use omnigent_protocol::ElicitationValue;
use serde_json::{Value, json};

use super::tests::{
    card, chk, kinds, no_opt, ok_fix, ok_fix_form, ok_post, pstr, req, vals, values,
};
use super::*;
use crate::client::test_support::{fixture_json, json_str};
use DecisionKind as Kind;
use DecisionResponse as Resp;
use FieldKind as FK;

fn only_field(d: &Decision) -> &FormField {
    let form = d.form().unwrap();
    assert_eq!(form.fields.len(), 1);
    &form.fields[0]
}

#[test]
fn pi_confirm_select_input_and_editor_variants() {
    assert_eq!(ok_fix("Pi--Confirm", &Resp::Approve).kind, Kind::Approval);
    let (select, _) = ok_fix_form("Pi--Select");
    let f = only_field(&select);
    assert_eq!((f.key.as_str(), f.kind), ("0", FK::SingleChoice));
    assert!(!f.allows_custom);
    let bad = Resp::Form(vals(r#"{"0":"Other"}"#));
    chk(&select.result_for(&bad), "NotAnOption");
    let labels: Vec<Value> = (1..=150)
        .map(|i| json!({"label": format!("model-{i}")}))
        .collect();
    let q = json!({"questions": [{"id": "0", "question": "Pick", "options": labels, "multiSelect": false, "isOther": false}]});
    assert_eq!(
        DecisionForm::from_questions(&q).unwrap().fields[0]
            .options
            .len(),
        150
    );
    let (input, _) = ok_fix_form("Pi--Input");
    assert_eq!(only_field(&input).detail, "release/x.y");
    assert!(input.result_for(&Resp::Form(vals(r#"{"0":" "}"#))).is_err());
    let (editor, _) = ok_fix_form("Pi--Editor");
    assert!(only_field(&editor).exact_text);
    let exact = json_str(r#"{"action":"accept","content":{"0":"  Fixes\n"}}"#);
    let resp = Resp::Form(vals(r#"{"0":"  Fixes\n"}"#));
    ok_post(&editor, &resp, &exact);
    assert!(editor.result_for(&Resp::Form(BTreeMap::new())).is_err());
}

#[test]
fn native_harness_questions_and_permissions() {
    let (sc, mc) = (FK::SingleChoice, FK::MultipleChoice);
    for (name, want) in [
        ("Devin--AskUserQuestion", [sc, mc]),
        ("Cursor--AskQuestion", [sc, mc]),
        ("Antigravity--AskQuestion", [mc, FK::Text]),
    ] {
        assert_eq!(kinds(&ok_fix_form(name).0), want, "{name}");
    }
    let perm = ok_fix(
        "Antigravity--Permission",
        &Resp::ApprovePersist(PersistMode::Session),
    );
    assert_eq!(perm.kind, Kind::Approval);
    assert!(perm.permissions.offers_persist(PersistMode::Always));
    let native = fixture_json("decisions/NativePermission--Harnesses.json");
    for (name, fix) in native.as_object().unwrap() {
        let item = card(&fix["elicitation"], "conv_a");
        assert_eq!(item.kind, Kind::Approval, "{name}");
        assert_eq!(item.accepts_feedback(), name == "devin", "{name}");
        let ans = &fix["answer"];
        let fb = ans["content"]["feedback"].as_str();
        let resp = fb.map_or(Resp::Approve, |s| Resp::DeclineWithFeedback(s.into()));
        ok_post(&item, &resp, ans);
    }
    let sdk = fixture_json("decisions/SdkPermission--Harnesses.json");
    for (name, fix) in sdk.as_object().unwrap() {
        let item = card(&fix["elicitation"], "conv_a");
        assert_eq!(item.kind, Kind::Approval, "{name}");
        assert!(!item.accepts_feedback(), "{name}");
        let resp = if fix["answer"]["action"] == "decline" {
            Resp::Decline
        } else {
            Resp::Approve
        };
        ok_post(&item, &resp, &fix["answer"]);
    }
    ok_fix("Copilot--PermissionRequest--Shell", &Resp::Approve);
    let acp_ans = Resp::Answer("Yes, allow `ls` commands (this session)".into());
    let acp = ok_fix("Acp--RequestPermission--Choice", &acp_ans);
    chk(&acp.kind, "Choice");
}

#[test]
fn opencode_form_and_kiro_native_delivery_lifecycle() {
    let (item, ans) = ok_fix_form("OpenCode--FormEveryField");
    let fs = &item.form().unwrap().fields;
    let shapes: Vec<_> = fs
        .iter()
        .map(|f| format!("{}:{:?}:{}", f.key, f.kind, f.allows_custom))
        .collect();
    let want = "channel:SingleChoice:true,platforms:MultipleChoice:true,notify:SingleChoice:false,build:Text:false,notes:Text:false,signin:SingleChoice:false";
    assert_eq!(shapes.join(","), want);
    let mut bad = values(ans["content"].clone());
    bad.insert("notify".into(), ElicitationValue::Text("Maybe".into()));
    chk(&item.result_for(&Resp::Form(bad)), "NotAnOption");
    ok_fix("Kiro--NativePermission--Ready", &Resp::Approve);
    let fix = fixture_json("decisions/Kiro--NativePermission--Unconfirmed.json");
    no_opt(&card(&fix["sending"], "conv_a"), &Resp::Approve);
    let unconf = ok_fix("Kiro--NativePermission--Unconfirmed", &Resp::Decline);
    assert!(unconf.awaits_redelivery());
    no_opt(&unconf, &Resp::Approve);
    let ready_f = fixture_json("decisions/Kiro--NativePermission--Ready.json");
    let ready_req = req(ready_f["elicitation"].clone());
    let mut d = SessionDecisions::new("conv_a");
    d.apply_request(&ready_req);
    d.record_answered(&ready_req.elicitation_id, Resp::Decline)
        .unwrap();
    let stale = d.apply_request(&req(fix["sending"].clone()));
    let repl = d.apply_request(&req(fix["elicitation"].clone()));
    assert_eq!(
        (stale, repl),
        (RequestOutcome::Stale, RequestOutcome::Replaced)
    );
    assert!(d.needs_response());
    let mal = pstr(r#"{"message":"Approve?","native_delivery":{"state":"paused","attempt":"a1"}}"#);
    assert_eq!(mal.permissions.native_delivery, None);
}
