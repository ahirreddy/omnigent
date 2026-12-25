use super::*;
use crate::testing::{asserts, eqs, for_cases};
use serde_json::{Value, json};
fn info(value: &Value) -> Map<String, Value> {
    value.as_object().unwrap().clone()
}
fn family(rep: Option<&str>, pinned: bool) -> SessionFamily {
    SessionFamily {
        id: "lead".into(),
        representative_id: rep.map(str::to_owned),
        representative_title: Some("Coordinator".into()),
        pinned,
        pinned_at: pinned.then(|| "100".into()),
    }
}
fn row(id: &str, family: Option<SessionFamily>, pinned: bool) -> SessionSummary {
    let mut s = SessionSummary::new(id, id, "");
    (s.is_pinned, s.pin_stamp, s.family) = (pinned, pinned.then(|| "100".into()), family);
    s
}

#[test]
fn info_destinations_pin_inheritance_and_group_movement() {
    use SiblingDestinations::{AnyHost, CurrentHost, CurrentHostOrNewSandbox};
    for_cases! { (body, want) in {
        (json!({}), AnyHost);
        (json!({"sibling_session_destinations": "current_host_or_new_sandbox"}), CurrentHostOrNewSandbox);
        (json!({"sibling_session_destinations": "unknown"}), CurrentHost);
    } { assert_eq!(SiblingDestinations::from_info(&info(&body)), want); } }
    let (lead_pin, lead_unpin) = (
        row("lead", Some(family(Some("lead"), true)), true),
        row("lead", Some(family(Some("lead"), true)), false),
    );
    let (member, pin_member, headless, solo) = (
        row("peer", Some(family(Some("lead"), false)), true),
        row("peer", Some(family(Some("lead"), true)), false),
        row("orphan", Some(family(None, true)), true),
        row("solo", None, true),
    );
    let mut arch = row("old", None, true);
    arch.is_archived = true;
    let rows = [
        solo.clone(),
        lead_pin.clone(),
        member.clone(),
        headless.clone(),
        arch,
    ];
    eqs! { pinned_units(&rows).into_iter().map(|s| s.id.as_str()).collect::<Vec<_>>() => ["solo", "lead"]; }
    asserts! {
        sibling_sessions_enabled(&info(&json!({"sibling_sessions": true}))); !sibling_sessions_enabled(&info(&json!({"sibling_sessions": false})));
        member.is_nested_member(); !lead_pin.is_nested_member(); !headless.is_nested_member();
        shows_pinned(&member, Some(&lead_pin)); !shows_pinned(&member, Some(&lead_unpin)); !shows_pinned(&member, None); shows_pinned(&pin_member, None);
        !is_pin_unit(&headless); !is_pin_unit(&member);
        can_move_together(&[member.clone(), lead_pin, solo.clone()]); !can_move_together(&[member, solo]);
    }
}
