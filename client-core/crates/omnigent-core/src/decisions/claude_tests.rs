//! Claude decision parsing, permission updates, and wire answer parity tests.

use super::tests::{card, form_vals, form_values, no_opt, ok_fix, ok_fix_form, ok_post};
use super::*;
use crate::{
    client::test_support::{fixture_json, json_str},
    testing::{asserts, eqs, for_cases},
};
use DecisionKind as Kind;
use DecisionResponse as Resp;
use serde_json::{Value, json};
use std::collections::HashMap;
fn c_fix(name: &str, resp: &Resp) -> Decision {
    ok_fix(&format!("Claude--{name}"), resp)
}
fn c_form(name: &str) -> (Decision, Value) {
    ok_fix_form(&format!("Claude--{name}"))
}

#[test]
fn ask_user_question_and_permission_fixtures() {
    let ((single, s_ans), (multi, _)) = (
        c_form("AskUserQuestion--SingleSelect"),
        c_form("AskUserQuestion--MultiSelectWithOther"),
    );
    no_opt(&single, &Resp::Approve);
    let f = fixture_json("decisions/Claude--AskUserQuestion--PreviewWithNotes.json");
    let (item, ans) = (card(&f["elicitation"], "conv_a"), &f["answer"]);
    let q = &item.form().unwrap().fields[0];
    let with_note = |v: &Value, k: &str, note: &str| Resp::FormWithNotes {
        values: form_values(v["content"].clone()),
        notes: HashMap::from([(k.to_owned(), note.to_owned())]),
    };
    let key = "Which layout should the settings screen use?";
    ok_post(
        &item,
        &with_note(ans, key, "  Let the sidebar collapse. "),
        ans,
    );
    ok_post(
        &item,
        &with_note(ans, key, " "),
        &json!({"action": "accept", "content": ans["content"]}),
    );
    no_opt(
        &single,
        &with_note(
            &s_ans,
            "Which date library should the parser use?",
            "Pin it.",
        ),
    );
    let perm = |sub: &str, r: &Resp| c_fix(&format!("PermissionRequest--{sub}"), r);
    let bash = perm("Bash--AlwaysAllowSuggestion", &Resp::ApproveSuggestions);
    no_opt(
        &perm(
            "Bash--DenyWithFeedback",
            &Resp::DeclineWithFeedback {
                feedback: "Delete only build/cache.".into(),
            },
        ),
        &Resp::ApproveSuggestions,
    );
    for_cases! { (sub, resp) in {
        ("AutoMode", Resp::ApprovePlanMode { mode: PermissionMode::Auto });
        ("AcceptEdits", Resp::ApprovePlanMode { mode: PermissionMode::AcceptEdits });
        ("ManualApproval", Resp::Approve);
        ("KeepPlanning", Resp::DeclineWithFeedback { feedback: "Split step 2 by time zone.".into() });
    } { assert!(c_fix(&format!("ExitPlanMode--{sub}"), &resp).is_plan_review(), "{sub}"); } }
    c_form("Elicitation--Form");
    let bad = json!([
        json_str(r#"{"type":"setMode","mode":"auto","destination":"session"}"#),
        json_str(r#"{"type":"setMode","mode":"turbo","destination":"session"}"#)
    ]);
    eqs! {
        c_form("AskUserQuestion--FourQuestions").0.form().unwrap().fields.len() => 4;
        c_fix("AskUserQuestion--NoUsableQuestion", &Resp::Approve).kind => Kind::Approval;
        bash.permissions.suggestions[0].label() => "Allow Bash(npm test:*) in this project";
        perm("Read--AddDirectories", &Resp::ApproveDirectories).permissions.permission_directories => ["/workspace/shared"];
        perm("WebFetch--RememberDomain", &Resp::ApproveRemembering).remember_label() => Some("docs.example.com");
        c_fix("Elicitation--Url", &Resp::Approve).external_url() => Some("https://accounts.example.com/device?code=FIXTURE");
        permission_updates::permission_updates(Some(&bad)) => [];
        (PermissionMode::parse("acceptEdits"), PermissionMode::parse("Auto")) => (Some(PermissionMode::AcceptEdits), None);
    }
    asserts! {
        single.form().unwrap().fields[0].allows_custom;
        multi.result_for(&Resp::Form { values: form_vals(r#"{"Which features should the first release include?":[]}"#) }).is_err();
        q.accepts_notes; q.options[0].preview.starts_with("+--------+");
        bash.permissions.allow_auto_mode; perm("Edit--AcceptEdits", &Resp::ApproveAllEdits).permissions.allow_all_edits;
    }
}
