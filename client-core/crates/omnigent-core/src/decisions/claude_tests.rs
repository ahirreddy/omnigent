//! Claude decision parsing, permission updates, and wire answer parity tests
//! (`fixtures/decisions/Claude--*.json`).

use std::collections::BTreeMap;

use omnigent_protocol::{ElicitationRequest, ElicitationValue, FromWire};
use serde_json::{Value, json};

use super::*;
use crate::client::test_support::fixture_json;

fn claude(name: &str) -> (Decision, Value) {
    let fixture = fixture_json(&format!("decisions/Claude--{name}.json"));
    let request = ElicitationRequest::from_value(fixture["elicitation"].clone()).unwrap();
    (
        Decision::from_request(&request, "conv_a"),
        fixture["answer"].clone(),
    )
}

fn posted(card: &Decision, response: &DecisionResponse) -> Value {
    serde_json::to_value(card.result_for(response).unwrap()).unwrap()
}

fn answers(value: &Value) -> BTreeMap<String, ElicitationValue> {
    serde_json::from_value(value.clone()).unwrap()
}

#[test]
fn ask_user_question_single_multi_four_and_no_options_fallback() {
    let (single, answer) = claude("AskUserQuestion--SingleSelect");
    let form = single.form().unwrap();
    assert!(form.fields[0].allows_custom);
    assert_eq!(
        posted(
            &single,
            &DecisionResponse::Form(answers(&answer["content"]))
        ),
        answer
    );
    assert_eq!(
        single.result_for(&DecisionResponse::Approve),
        Err(DecisionError::NotOffered)
    );

    let (multi, answer) = claude("AskUserQuestion--MultiSelectWithOther");
    assert_eq!(
        multi.form().unwrap().fields[0].kind,
        FieldKind::MultipleChoice
    );
    assert_eq!(
        posted(&multi, &DecisionResponse::Form(answers(&answer["content"]))),
        answer
    );
    assert!(
        multi
            .result_for(&DecisionResponse::Form(answers(&json!({
                "Which features should the first release include?": []
            }))))
            .is_err()
    );

    let (four, answer) = claude("AskUserQuestion--FourQuestions");
    assert_eq!(four.form().unwrap().fields.len(), 4);
    assert_eq!(
        posted(&four, &DecisionResponse::Form(answers(&answer["content"]))),
        answer
    );

    let (fallback, answer) = claude("AskUserQuestion--NoUsableQuestion");
    assert_eq!(fallback.kind, DecisionKind::Approval);
    assert_eq!(posted(&fallback, &DecisionResponse::Approve), answer);
}

#[test]
fn preview_question_accepts_trimmed_notes_and_non_note_question_refuses_them() {
    let (card, answer) = claude("AskUserQuestion--PreviewWithNotes");
    let question = &card.form().unwrap().fields[0];
    assert!(question.accepts_notes);
    assert!(question.options[0].preview.starts_with("+--------+"));
    let key = "Which layout should the settings screen use?".to_owned();
    let with_note = DecisionResponse::FormWithNotes {
        values: answers(&answer["content"]),
        notes: BTreeMap::from([(key.clone(), "  Let the sidebar collapse. ".to_owned())]),
    };
    assert_eq!(posted(&card, &with_note), answer);
    let blank_note = DecisionResponse::FormWithNotes {
        values: answers(&answer["content"]),
        notes: BTreeMap::from([(key, " ".to_owned())]),
    };
    assert_eq!(
        posted(&card, &blank_note),
        json!({"action": "accept", "content": answer["content"]})
    );

    let (single, single_answer) = claude("AskUserQuestion--SingleSelect");
    let refused = DecisionResponse::FormWithNotes {
        values: answers(&single_answer["content"]),
        notes: BTreeMap::from([(
            "Which date library should the parser use?".to_owned(),
            "Pin it.".to_owned(),
        )]),
    };
    assert_eq!(single.result_for(&refused), Err(DecisionError::NotOffered));
}

#[test]
fn permission_requests_dedup_suggestions_and_encode_each_choice() {
    let (bash, answer) = claude("PermissionRequest--Bash--AlwaysAllowSuggestion");
    assert_eq!(
        bash.permissions.suggestions[0].label(),
        "Allow Bash(npm test:*) in this project"
    );
    assert!(bash.permissions.suggestions[0].destination.persists());
    assert!(bash.permissions.allow_auto_mode);
    assert_eq!(posted(&bash, &DecisionResponse::ApproveSuggestions), answer);

    let (deny, answer) = claude("PermissionRequest--Bash--DenyWithFeedback");
    assert_eq!(
        deny.result_for(&DecisionResponse::ApproveSuggestions),
        Err(DecisionError::NotOffered)
    );
    assert_eq!(
        posted(
            &deny,
            &DecisionResponse::DeclineWithFeedback("Delete only build/cache.".to_owned())
        ),
        answer
    );

    let (edit, answer) = claude("PermissionRequest--Edit--AcceptEdits");
    assert!(edit.permissions.allow_all_edits);
    assert_eq!(edit.permissions.suggestions, []);
    assert_eq!(posted(&edit, &DecisionResponse::ApproveAllEdits), answer);

    let (dirs, answer) = claude("PermissionRequest--Read--AddDirectories");
    assert_eq!(
        dirs.permissions.permission_directories,
        ["/workspace/shared"]
    );
    assert_eq!(posted(&dirs, &DecisionResponse::ApproveDirectories), answer);

    let (fetch, answer) = claude("PermissionRequest--WebFetch--RememberDomain");
    assert_eq!(fetch.remember_label(), Some("docs.example.com"));
    assert_eq!(
        posted(&fetch, &DecisionResponse::ApproveRemembering),
        answer
    );
}

#[test]
fn exit_plan_mode_and_mcp_elicitations() {
    for (name, response) in [
        (
            "ExitPlanMode--AutoMode",
            DecisionResponse::ApprovePlanMode(PermissionMode::Auto),
        ),
        (
            "ExitPlanMode--AcceptEdits",
            DecisionResponse::ApprovePlanMode(PermissionMode::AcceptEdits),
        ),
        ("ExitPlanMode--ManualApproval", DecisionResponse::Approve),
        (
            "ExitPlanMode--KeepPlanning",
            DecisionResponse::DeclineWithFeedback("Split step 2 by time zone.".to_owned()),
        ),
    ] {
        let (card, answer) = claude(name);
        assert!(card.is_plan_review(), "{name}");
        assert_eq!(posted(&card, &response), answer, "{name}");
    }
    let outside = Decision::from_request(
        &ElicitationRequest::from_value(json!({
            "elicitation_id": "e1", "params": {"message": "m", "plan_modes": ["auto"]}
        }))
        .unwrap(),
        "conv_a",
    );
    assert_eq!(outside.permissions.plan_modes, []);

    let (form, answer) = claude("Elicitation--Form");
    assert_eq!(
        posted(&form, &DecisionResponse::Form(answers(&answer["content"]))),
        answer
    );
    let (url, answer) = claude("Elicitation--Url");
    assert_eq!(
        url.external_url(),
        Some("https://accounts.example.com/device?code=FIXTURE")
    );
    assert_eq!(posted(&url, &DecisionResponse::Approve), answer);
}

#[test]
fn permission_updates_format_labels_reject_malformed_and_round_trip_modes() {
    let updates = permission_updates::permission_updates(Some(&json!([
        {"type": "addRules", "rules": [{"toolName": "Read"}, {"toolName": "Bash", "ruleContent": "git log:*"}], "behavior": "allow", "destination": "userSettings"},
        {"type": "replaceRules", "rules": [{"toolName": "Edit"}], "behavior": "allow", "destination": "cliArg"},
        {"type": "removeRules", "rules": [{"toolName": "Write"}], "behavior": "deny", "destination": "localSettings"},
        {"type": "setMode", "mode": "dontAsk", "destination": "session"},
        {"type": "addDirectories", "directories": ["/a", "/b"], "destination": "localSettings"},
        {"type": "removeDirectories", "directories": ["/a"], "destination": "session"},
    ])));
    let labels: Vec<String> = updates.iter().map(PermissionUpdate::label).collect();
    assert_eq!(
        labels,
        [
            "Allow Read, Bash(git log:*) in all your projects",
            "Replace the allow rules with Edit until Claude restarts",
            "Remove the deny rules for Write in this project",
            "Switch to don't-ask mode for this session",
            "Allow access to /a, /b in this project",
            "Remove access to /a for this session",
        ]
    );

    let valid = json!({"type": "setMode", "mode": "auto", "destination": "session"});
    for bad in [
        json!({"type": "setMode", "mode": "turbo", "destination": "session"}),
        json!({"type": "addRules", "rules": [], "behavior": "allow", "destination": "session"}),
        json!({"type": "addDirectories", "directories": [" "], "destination": "session"}),
        json!({"type": "grantEverything", "destination": "session"}),
    ] {
        assert_eq!(
            permission_updates::permission_updates(Some(&json!([valid.clone(), bad]))),
            []
        );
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
