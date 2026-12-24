use serde_json::{Value, json};

use super::*;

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
    for (body, want) in [
        (json!({}), AnyHost),
        (json!({"sibling_session_destinations": "any_host"}), AnyHost),
        (
            json!({"sibling_session_destinations": "current_host_or_new_sandbox"}),
            CurrentHostOrNewSandbox,
        ),
        (
            json!({"sibling_session_destinations": "current_host"}),
            CurrentHost,
        ),
        (
            json!({"sibling_session_destinations": "unknown"}),
            CurrentHost,
        ),
        (json!({"sibling_session_destinations": 7}), CurrentHost),
    ] {
        assert_eq!(SiblingDestinations::from_info(&info(&body)), want);
    }
    assert!(sibling_sessions_enabled(&info(
        &json!({"sibling_sessions": true})
    )));
    for off in [
        json!({}),
        json!({"sibling_sessions": false}),
        json!({"sibling_sessions": "true"}),
    ] {
        assert!(!sibling_sessions_enabled(&info(&off)));
    }

    let lead_pin = row("lead", Some(family(Some("lead"), true)), true);
    let lead_unpin = row("lead", Some(family(Some("lead"), true)), false);
    let member = row("peer", Some(family(Some("lead"), false)), true);
    let pin_member = row("peer", Some(family(Some("lead"), true)), false);
    let headless = row("orphan", Some(family(None, true)), true);
    assert!(
        member.is_nested_member() && !lead_pin.is_nested_member() && !headless.is_nested_member()
    );
    assert!(shows_pinned(&member, Some(&lead_pin)) && !shows_pinned(&member, Some(&lead_unpin)));
    assert!(!shows_pinned(&member, None) && shows_pinned(&pin_member, None));
    assert!(shows_pinned(&pin_member, Some(&row("other", None, false))));
    assert!(!is_pin_unit(&headless) && !is_pin_unit(&member));

    let solo = row("solo", None, true);
    let mut arch = row("old", None, true);
    arch.is_archived = true;
    let rows = [
        solo.clone(),
        lead_pin.clone(),
        member.clone(),
        headless,
        arch,
        row("idle", None, false),
    ];
    let ids: Vec<_> = pinned_units(&rows)
        .into_iter()
        .map(|s| s.id.as_str())
        .collect();
    assert_eq!(ids, ["solo", "lead"]);

    assert!(can_move_together(&[]) && can_move_together(&[solo.clone(), lead_pin.clone()]));
    assert!(can_move_together(&[member.clone(), lead_pin, solo.clone()]));
    assert!(!can_move_together(&[member, solo]));
}
