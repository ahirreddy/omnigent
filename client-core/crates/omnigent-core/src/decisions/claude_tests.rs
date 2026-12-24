//! Claude decision parsing, permission updates, and wire answer parity tests
//! (`fixtures/decisions/Claude--*.json`).

use std::collections::BTreeMap;

use serde_json::{Value, json};

use super::tests::{card, no_opt, ok_fix, ok_fix_form, ok_post, pstr, vals, values};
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
fn ask_user_question_variants_and_preview_notes() {
    let (single, s_ans) = c_form("AskUserQuestion--SingleSelect");
    assert!(single.form().unwrap().fields[0].allows_custom);
    no_opt(&single, &Resp::Approve);
    let (multi, _) = c_form("AskUserQuestion--MultiSelectWithOther");
    let empty = vals(r#"{"Which features should the first release include?":[]}"#);
    assert_eq!(
        multi.form().unwrap().fields[0].kind,
        FieldKind::MultipleChoice
    );
    assert!(multi.result_for(&Resp::Form(empty)).is_err());
    let (four, _) = c_form("AskUserQuestion--FourQuestions");
    assert_eq!(four.form().unwrap().fields.len(), 4);
    let fb = c_fix("AskUserQuestion--NoUsableQuestion", &Resp::Approve);
    assert_eq!(fb.kind, Kind::Approval);

    let f = fixture_json("decisions/Claude--AskUserQuestion--PreviewWithNotes.json");
    let (item, ans) = (card(&f["elicitation"], "conv_a"), &f["answer"]);
    let q = &item.form().unwrap().fields[0];
    assert!(q.accepts_notes && q.options[0].preview.starts_with("+--------+"));
    let with_note = |v: &Value, k: &str, note: &str| Resp::FormWithNotes {
        values: values(v["content"].clone()),
        notes: BTreeMap::from([(k.to_owned(), note.to_owned())]),
    };
    let key = "Which layout should the settings screen use?";
    let noted = with_note(ans, key, "  Let the sidebar collapse. ");
    ok_post(&item, &noted, ans);
    let plain = json!({"action": "accept", "content": ans["content"]});
    ok_post(&item, &with_note(ans, key, " "), &plain);
    let sk = "Which date library should the parser use?";
    no_opt(&single, &with_note(&s_ans, sk, "Pin it."));
}

#[test]
fn permission_requests_exit_plan_mode_and_mcp_elicitations() {
    let perm = |sub: &str, r: &Resp| c_fix(&format!("PermissionRequest--{sub}"), r);
    let bash = perm("Bash--AlwaysAllowSuggestion", &Resp::ApproveSuggestions);
    let sug = &bash.permissions.suggestions[0];
    assert_eq!(sug.label(), "Allow Bash(npm test:*) in this project");
    assert!(sug.destination.persists() && bash.permissions.allow_auto_mode);
    let deny_r = Resp::DeclineWithFeedback("Delete only build/cache.".into());
    let denied = perm("Bash--DenyWithFeedback", &deny_r);
    no_opt(&denied, &Resp::ApproveSuggestions);
    let edit = perm("Edit--AcceptEdits", &Resp::ApproveAllEdits);
    assert!(edit.permissions.allow_all_edits);
    assert_eq!(edit.permissions.suggestions, []);
    let dirs = perm("Read--AddDirectories", &Resp::ApproveDirectories);
    assert_eq!(
        dirs.permissions.permission_directories,
        ["/workspace/shared"]
    );
    let fetch = perm("WebFetch--RememberDomain", &Resp::ApproveRemembering);
    assert_eq!(fetch.remember_label(), Some("docs.example.com"));
    let keep = Resp::DeclineWithFeedback("Split step 2 by time zone.".into());
    let ae = PermissionMode::AcceptEdits;
    for (sub, resp) in [
        ("AutoMode", Resp::ApprovePlanMode(PermissionMode::Auto)),
        ("AcceptEdits", Resp::ApprovePlanMode(ae)),
        ("ManualApproval", Resp::Approve),
        ("KeepPlanning", keep),
    ] {
        let d = c_fix(&format!("ExitPlanMode--{sub}"), &resp);
        assert!(d.is_plan_review(), "{sub}");
    }
    let no_plan = pstr(r#"{"message":"m","plan_modes":["auto"]}"#);
    assert_eq!(no_plan.permissions.plan_modes, []);
    c_form("Elicitation--Form");
    let url = c_fix("Elicitation--Url", &Resp::Approve);
    let want_u = Some("https://accounts.example.com/device?code=FIXTURE");
    assert_eq!(url.external_url(), want_u);
}

#[test]
fn permission_updates_format_labels_reject_malformed_and_round_trip_modes() {
    let raw = r#"[{"type":"addRules","rules":[{"toolName":"Read"},{"toolName":"Bash","ruleContent":"git log:*"}],"behavior":"allow","destination":"userSettings"},{"type":"replaceRules","rules":[{"toolName":"Edit"}],"behavior":"allow","destination":"cliArg"},{"type":"removeRules","rules":[{"toolName":"Write"}],"behavior":"deny","destination":"localSettings"},{"type":"setMode","mode":"dontAsk","destination":"session"},{"type":"addDirectories","directories":["/a","/b"],"destination":"localSettings"},{"type":"removeDirectories","directories":["/a"],"destination":"session"}]"#;
    let updates = permission_updates::permission_updates(Some(&json_str(raw)));
    let labels: Vec<String> = updates.iter().map(PermissionUpdate::label).collect();
    let want = concat!(
        "Allow Read, Bash(git log:*) in all your projects|",
        "Replace the allow rules with Edit until Claude restarts|",
        "Remove the deny rules for Write in this project|",
        "Switch to don't-ask mode for this session|",
        "Allow access to /a, /b in this project|",
        "Remove access to /a for this session",
    );
    assert_eq!(labels.join("|"), want);
    let valid = json_str(r#"{"type":"setMode","mode":"auto","destination":"session"}"#);
    for bad in [
        r#"{"type":"setMode","mode":"turbo","destination":"session"}"#,
        r#"{"type":"addRules","rules":[],"behavior":"allow","destination":"session"}"#,
        r#"{"type":"addDirectories","directories":[" "],"destination":"session"}"#,
        r#"{"type":"grantEverything","destination":"session"}"#,
    ] {
        let pair = json!([valid.clone(), json_str(bad)]);
        assert_eq!(permission_updates::permission_updates(Some(&pair)), []);
    }
    for mode in [
        PermissionMode::Default,
        PermissionMode::AcceptEdits,
        PermissionMode::Plan,
        PermissionMode::BypassPermissions,
        PermissionMode::DontAsk,
        PermissionMode::Auto,
    ] {
        assert_eq!(PermissionMode::parse(mode.as_str()), Some(mode));
    }
    assert_eq!(PermissionMode::parse("Auto"), None);
}
