//! Harness elicitation and permission parity tests (Pi, Devin, Cursor, Antigravity, Copilot,
//! ACP, `OpenCode`, Kiro, and native/SDK harness matrices).

use std::collections::BTreeMap;

use omnigent_protocol::ElicitationValue;

use super::tests::{card, chk, kinds, no_opt, ok_fix, ok_fix_form, ok_post, req, vals, values};
use super::*;
use crate::client::test_support::{fixture_json, json_str};
use DecisionKind as Kind;
use DecisionResponse as Resp;
use FieldKind as FK;

fn only_field(d: &Decision) -> &FormField {
    &d.form().unwrap().fields[0]
}

#[test]
fn pi_native_and_sdk_harness_fixtures() {
    assert_eq!(ok_fix("Pi--Confirm", &Resp::Approve).kind, Kind::Approval);
    let (select, _) = ok_fix_form("Pi--Select");
    assert!(!only_field(&select).allows_custom);
    chk(
        &select.result_for(&Resp::Form(vals(r#"{"0":"Other"}"#))),
        "NotAnOption",
    );
    let (input, _) = ok_fix_form("Pi--Input");
    assert_eq!(only_field(&input).detail, "release/x.y");
    let (editor, _) = ok_fix_form("Pi--Editor");
    assert!(only_field(&editor).exact_text);
    let exact = json_str(r#"{"action":"accept","content":{"0":"  Fixes\n"}}"#);
    ok_post(&editor, &Resp::Form(vals(r#"{"0":"  Fixes\n"}"#)), &exact);
    assert!(editor.result_for(&Resp::Form(BTreeMap::new())).is_err());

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
    assert!(perm.permissions.offers_persist(PersistMode::Always));
    for (name, fix) in fixture_json("decisions/NativePermission--Harnesses.json")
        .as_object()
        .unwrap()
    {
        let item = card(&fix["elicitation"], "conv_a");
        assert_eq!(item.accepts_feedback(), name == "devin", "{name}");
        let ans = &fix["answer"];
        let resp = ans["content"]["feedback"]
            .as_str()
            .map_or(Resp::Approve, |s| Resp::DeclineWithFeedback(s.into()));
        ok_post(&item, &resp, ans);
    }
    for (name, fix) in fixture_json("decisions/SdkPermission--Harnesses.json")
        .as_object()
        .unwrap()
    {
        let item = card(&fix["elicitation"], "conv_a");
        let resp = if fix["answer"]["action"] == "decline" {
            Resp::Decline
        } else {
            Resp::Approve
        };
        assert!(!item.accepts_feedback(), "{name}");
        ok_post(&item, &resp, &fix["answer"]);
    }
    ok_fix("Copilot--PermissionRequest--Shell", &Resp::Approve);
    let acp_ans = Resp::Answer("Yes, allow `ls` commands (this session)".into());
    chk(
        &ok_fix("Acp--RequestPermission--Choice", &acp_ans).kind,
        "Choice",
    );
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
}
