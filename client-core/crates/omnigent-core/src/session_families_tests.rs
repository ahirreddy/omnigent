use serde_json::{Value, json};

use super::*;

fn info(value: &Value) -> Map<String, Value> {
    value.as_object().unwrap().clone()
}

fn family(representative: Option<&str>, pinned: bool) -> SessionFamily {
    SessionFamily {
        id: "lead".to_owned(),
        representative_id: representative.map(str::to_owned),
        representative_title: Some("Coordinator".to_owned()),
        pinned,
        pinned_at: pinned.then(|| "100".to_owned()),
    }
}

fn row(id: &str, family: Option<SessionFamily>, pinned: bool) -> SessionSummary {
    SessionSummary {
        is_pinned: pinned,
        pin_stamp: pinned.then(|| "100".to_owned()),
        family,
        ..SessionSummary::new(id, id, "")
    }
}

#[test]
fn info_parses_destinations_and_sibling_flag() {
    for (body, expected) in [
        (json!({}), SiblingDestinations::AnyHost),
        (
            json!({"sibling_session_destinations": "any_host"}),
            SiblingDestinations::AnyHost,
        ),
        (
            json!({"sibling_session_destinations": "current_host_or_new_sandbox"}),
            SiblingDestinations::CurrentHostOrNewSandbox,
        ),
        (
            json!({"sibling_session_destinations": "current_host"}),
            SiblingDestinations::CurrentHost,
        ),
        (
            json!({"sibling_session_destinations": "unknown"}),
            SiblingDestinations::CurrentHost,
        ),
        (
            json!({"sibling_session_destinations": 7}),
            SiblingDestinations::CurrentHost,
        ),
    ] {
        assert_eq!(
            SiblingDestinations::from_info(&info(&body)),
            expected,
            "{body}"
        );
    }
    assert!(sibling_sessions_enabled(&info(
        &json!({"sibling_sessions": true})
    )));
    for off in [
        json!({}),
        json!({"sibling_sessions": false}),
        json!({"sibling_sessions": "true"}),
    ] {
        assert!(!sibling_sessions_enabled(&info(&off)), "{off}");
    }
}

#[test]
fn pin_inheritance_pin_units_and_group_movement() {
    let lead_pinned = row("lead", Some(family(Some("lead"), true)), true);
    let lead_unpinned = row("lead", Some(family(Some("lead"), true)), false);
    let member = row("peer", Some(family(Some("lead"), false)), true);
    assert!(member.is_nested_member() && !lead_pinned.is_nested_member());
    assert!(
        shows_pinned(&member, Some(&lead_pinned)) && !shows_pinned(&member, Some(&lead_unpinned))
    );
    assert!(!shows_pinned(&member, None));
    let pinned_member = row("peer", Some(family(Some("lead"), true)), false);
    assert!(shows_pinned(&pinned_member, None));
    assert!(shows_pinned(
        &pinned_member,
        Some(&row("other", None, false))
    ));
    let headless = row("orphan", Some(family(None, true)), true);
    assert!(!headless.is_nested_member() && !is_pin_unit(&headless) && !is_pin_unit(&member));

    let solo = row("solo", None, true);
    let archived = SessionSummary {
        is_archived: true,
        ..row("old", None, true)
    };
    let unpinned = row("idle", None, false);
    let rows = [
        solo.clone(),
        lead_pinned.clone(),
        member.clone(),
        headless,
        archived,
        unpinned,
    ];
    let ids: Vec<&str> = pinned_units(&rows)
        .into_iter()
        .map(|s| s.id.as_str())
        .collect();
    assert_eq!(ids, ["solo", "lead"]);

    assert!(can_move_together(&[]));
    assert!(can_move_together(&[solo.clone(), lead_pinned.clone()]));
    assert!(can_move_together(&[
        member.clone(),
        lead_pinned,
        solo.clone()
    ]));
    assert!(!can_move_together(&[member, solo]));
}
