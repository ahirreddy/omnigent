//! Claude decision parsing, permission updates, and wire answer parity tests
//! (`fixtures/decisions/Claude--*.json`).

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use std::collections::BTreeMap;

use serde_json::{Value, json};

use super::tests::{card, no_opt, ok_fix, ok_fix_form, ok_post, vals, values};
use super::*;
use crate::client::test_support::{fixture_json, json_str};
use DecisionKind as Kind;
use DecisionResponse as Resp;

fn c_fix(name: &str, resp: &Resp) -> Decision {
    ok_fix(&format!("Claude--{name}"), resp)
}
fn c_form(name: &str) -> (Decision, Value) {
    ok_fix_form(&format!("Claude--{name}"))
}

#[test]
fn ask_user_question_and_permission_fixtures() {
    let (single, s_ans) = c_form("AskUserQuestion--SingleSelect");
    assert!(single.form().unwrap().fields[0].allows_custom);
    no_opt(&single, &Resp::Approve);
    let (multi, _) = c_form("AskUserQuestion--MultiSelectWithOther");
    let empty = vals(r#"{"Which features should the first release include?":[]}"#);
    assert!(multi.result_for(&Resp::Form(empty)).is_err());
    assert_eq!(
        c_form("AskUserQuestion--FourQuestions")
            .0
            .form()
            .unwrap()
            .fields
            .len(),
        4
    );
    assert_eq!(
        c_fix("AskUserQuestion--NoUsableQuestion", &Resp::Approve).kind,
        Kind::Approval
    );

    let f = fixture_json("decisions/Claude--AskUserQuestion--PreviewWithNotes.json");
    let (item, ans) = (card(&f["elicitation"], "conv_a"), &f["answer"]);
    let q = &item.form().unwrap().fields[0];
    assert!(q.accepts_notes && q.options[0].preview.starts_with("+--------+"));
    let with_note = |v: &Value, k: &str, note: &str| Resp::FormWithNotes {
        values: values(v["content"].clone()),
        notes: BTreeMap::from([(k.to_owned(), note.to_owned())]),
    };
    let key = "Which layout should the settings screen use?";
    ok_post(
        &item,
        &with_note(ans, key, "  Let the sidebar collapse. "),
        ans,
    );
    let plain = json!({"action": "accept", "content": ans["content"]});
    ok_post(&item, &with_note(ans, key, " "), &plain);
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
    assert_eq!(
        bash.permissions.suggestions[0].label(),
        "Allow Bash(npm test:*) in this project"
    );
    assert!(bash.permissions.allow_auto_mode);
    let denied = perm(
        "Bash--DenyWithFeedback",
        &Resp::DeclineWithFeedback("Delete only build/cache.".into()),
    );
    no_opt(&denied, &Resp::ApproveSuggestions);
    assert!(
        perm("Edit--AcceptEdits", &Resp::ApproveAllEdits)
            .permissions
            .allow_all_edits
    );
    assert_eq!(
        perm("Read--AddDirectories", &Resp::ApproveDirectories)
            .permissions
            .permission_directories,
        ["/workspace/shared"]
    );
    assert_eq!(
        perm("WebFetch--RememberDomain", &Resp::ApproveRemembering).remember_label(),
        Some("docs.example.com")
    );
    let keep = Resp::DeclineWithFeedback("Split step 2 by time zone.".into());
    for (sub, resp) in [
        ("AutoMode", Resp::ApprovePlanMode(PermissionMode::Auto)),
        (
            "AcceptEdits",
            Resp::ApprovePlanMode(PermissionMode::AcceptEdits),
        ),
        ("ManualApproval", Resp::Approve),
        ("KeepPlanning", keep),
    ] {
        assert!(
            c_fix(&format!("ExitPlanMode--{sub}"), &resp).is_plan_review(),
            "{sub}"
        );
    }
    c_form("Elicitation--Form");
    let url = c_fix("Elicitation--Url", &Resp::Approve);
    assert_eq!(
        url.external_url(),
        Some("https://accounts.example.com/device?code=FIXTURE")
    );
    let bad = json!([
        json_str(r#"{"type":"setMode","mode":"auto","destination":"session"}"#),
        json_str(r#"{"type":"setMode","mode":"turbo","destination":"session"}"#)
    ]);
    assert_eq!(permission_updates::permission_updates(Some(&bad)), []);
    assert_eq!(
        PermissionMode::parse("acceptEdits"),
        Some(PermissionMode::AcceptEdits)
    );
    assert_eq!(PermissionMode::parse("Auto"), None);
}
