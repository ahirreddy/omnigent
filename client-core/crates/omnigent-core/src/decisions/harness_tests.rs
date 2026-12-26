//! Harness elicitation and permission parity tests (Pi, Devin, Cursor, Antigravity, Copilot, ACP, `OpenCode`, Kiro, and native/SDK harness matrices).

use super::tests::{
    card, chk, form_vals, form_values, kinds, no_opt, ok_fix, ok_fix_form, ok_post, req,
};
use super::*;
use crate::{
    client::test_support::{fixture_json, json_str},
    testing::{asserts, eqs, for_cases},
};
use DecisionKind as Kind;
use DecisionResponse as Resp;
use FieldKind as FK;
use omnigent_protocol::ElicitationValue;
use std::collections::HashMap;
fn only_field(d: &Decision) -> &FormField {
    &d.form().unwrap().fields[0]
}

#[test]
fn pi_native_and_sdk_harness_fixtures() {
    let ((select, _), (input, _), (editor, _)) = (
        ok_fix_form("Pi--Select"),
        ok_fix_form("Pi--Input"),
        ok_fix_form("Pi--Editor"),
    );
    chk(
        &select.result_for(&Resp::Form {
            values: form_vals(r#"{"0":"Other"}"#),
        }),
        "NotAnOption",
    );
    ok_post(
        &editor,
        &Resp::Form {
            values: form_vals(r#"{"0":"  Fixes\n"}"#),
        },
        &json_str(r#"{"action":"accept","content":{"0":"  Fixes\n"}}"#),
    );
    let (sc, mc) = (FK::SingleChoice, FK::MultipleChoice);
    for_cases! { (name, want) in { ("Devin--AskUserQuestion", [sc, mc]); ("Cursor--AskQuestion", [sc, mc]); ("Antigravity--AskQuestion", [mc, FK::Text]); } { assert_eq!(kinds(&ok_fix_form(name).0), want, "{name}"); } }
    let perm = ok_fix(
        "Antigravity--Permission",
        &Resp::ApprovePersist {
            mode: PersistMode::Session,
        },
    );
    for (name, fix) in fixture_json("decisions/NativePermission--Harnesses.json")
        .as_object()
        .unwrap()
    {
        let item = card(&fix["elicitation"], "conv_a");
        assert_eq!(item.accepts_feedback(), name == "devin", "{name}");
        let resp = fix["answer"]["content"]["feedback"]
            .as_str()
            .map_or(Resp::Approve, |s| Resp::DeclineWithFeedback {
                feedback: s.into(),
            });
        ok_post(&item, &resp, &fix["answer"]);
    }
    for (name, fix) in fixture_json("decisions/SdkPermission--Harnesses.json")
        .as_object()
        .unwrap()
    {
        let item = card(&fix["elicitation"], "conv_a");
        assert!(!item.accepts_feedback(), "{name}");
        ok_post(
            &item,
            if fix["answer"]["action"] == "decline" {
                &Resp::Decline
            } else {
                &Resp::Approve
            },
            &fix["answer"],
        );
    }
    ok_fix("Copilot--PermissionRequest--Shell", &Resp::Approve);
    chk(
        &ok_fix(
            "Acp--RequestPermission--Choice",
            &Resp::Answer {
                value: "Yes, allow `ls` commands (this session)".into(),
            },
        )
        .kind,
        "Choice",
    );
    eqs! { ok_fix("Pi--Confirm", &Resp::Approve).kind => Kind::Approval; only_field(&input).detail => "release/x.y"; }
    asserts! { !only_field(&select).allows_custom; only_field(&editor).exact_text; editor.result_for(&Resp::Form { values: HashMap::new() }).is_err(); perm.permissions.offers_persist(PersistMode::Always); }
}

#[test]
fn opencode_form_and_kiro_native_delivery_lifecycle() {
    let (item, ans) = ok_fix_form("OpenCode--FormEveryField");
    let shapes: Vec<_> = item
        .form()
        .unwrap()
        .fields
        .iter()
        .map(|f| format!("{}:{:?}:{}", f.key, f.kind, f.allows_custom))
        .collect();
    let mut bad = form_values(ans["content"].clone());
    bad.insert("notify".into(), ElicitationValue::Text("Maybe".into()));
    chk(&item.result_for(&Resp::Form { values: bad }), "NotAnOption");
    ok_fix("Kiro--NativePermission--Ready", &Resp::Approve);
    let fix = fixture_json("decisions/Kiro--NativePermission--Unconfirmed.json");
    no_opt(&card(&fix["sending"], "conv_a"), &Resp::Approve);
    let unconf = ok_fix("Kiro--NativePermission--Unconfirmed", &Resp::Decline);
    no_opt(&unconf, &Resp::Approve);
    let ready_req =
        req(fixture_json("decisions/Kiro--NativePermission--Ready.json")["elicitation"].clone());
    let mut d = SessionDecisions::new("conv_a");
    d.apply_request(&ready_req);
    d.record_answered(&ready_req.elicitation_id, Resp::Decline)
        .unwrap();
    let (stale, repl) = (
        d.apply_request(&req(fix["sending"].clone())),
        d.apply_request(&req(fix["elicitation"].clone())),
    );
    eqs! {
        shapes.join(",") => "channel:SingleChoice:true,platforms:MultipleChoice:true,notify:SingleChoice:false,build:Text:false,notes:Text:false,signin:SingleChoice:false";
        (stale, repl) => (RequestOutcome::Stale, RequestOutcome::Replaced);
    }
    asserts! { unconf.awaits_redelivery(); d.needs_response(); }
}
