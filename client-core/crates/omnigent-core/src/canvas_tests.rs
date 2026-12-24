//! Ported from the web's `canvas/canvasLayout.test.ts`.

use std::collections::BTreeMap;

use super::*;
use crate::config::session::SessionConfiguration;

fn session(id: &str, updated_at: i64) -> SessionSummary {
    let mut s = SessionSummary::new(id, id, "");
    s.updated_at = updated_at;
    s
}

const fn at(x: i64, y: i64) -> CanvasPosition {
    CanvasPosition { x, y }
}

fn project(id: Option<&str>, name: &str) -> ProjectSummary {
    ProjectSummary {
        id: id.map(str::to_owned),
        name: name.into(),
        icon: None,
        muted: false,
    }
}

#[test]
fn grid_placement_reset_eligibility_and_snapping() {
    let sessions = [session("a", 1), session("b", 3), session("c", 2)];
    let refs: Vec<&SessionSummary> = sessions.iter().collect();
    let pos = merge_session_positions(&refs, &BTreeMap::new());
    assert_eq!(
        (pos.get("b"), pos.get("c"), pos.get("a")),
        (Some(&at(0, 0)), Some(&at(320, 0)), Some(&at(0, 160)))
    );

    let saved = BTreeMap::from([("a".into(), at(0, 0)), ("gone".into(), at(640, 0))]);
    let merged = merge_session_positions(&refs[..2], &saved);
    assert_eq!(
        (merged.len(), merged.get("a"), merged.get("b")),
        (2, Some(&at(0, 0)), Some(&at(320, 0)))
    );

    let mut filed = session("filed", 2);
    filed.project_id = Some("p1".into());
    let mut labelled = session("labelled", 1);
    labelled.project_label = Some("Legacy".into());
    let mut shared = session("shared", 3);
    (shared.project_id, shared.owner) = (Some("p1".into()), Some("other".into()));
    let projects = [project(Some("p1"), "Docs"), project(None, "Legacy")];
    assert_eq!(canvas_id_for(&filed, &projects, Some("me")), "p1");
    assert_eq!(
        canvas_id_for(&labelled, &projects, Some("me")),
        "name:Legacy"
    );
    assert_eq!(
        canvas_id_for(&shared, &projects, Some("me")),
        MAIN_CANVAS_ID
    );
    let board = merge_canvas_positions(
        &[filed.clone(), labelled, shared],
        &projects,
        &BTreeMap::new(),
        Some("me"),
    );
    assert!(board.len() == 3 && board.values().all(|p| *p == at(0, 0)));

    let saved = BTreeMap::from([
        ("filed".into(), at(96, 96)),
        ("main".into(), at(640, 640)),
        ("unloaded".into(), at(32, 32)),
    ]);
    let reset = reset_canvas_positions(
        &[filed, session("main", 1)],
        &projects[..1],
        &saved,
        None,
        MAIN_CANVAS_ID,
    );
    assert_eq!(reset.get("main"), Some(&at(0, 0)));
    assert_eq!(
        (reset.get("filed"), reset.get("unloaded")),
        (Some(&at(96, 96)), Some(&at(32, 32)))
    );

    let mut arch = session("a", 1);
    arch.is_archived = true;
    let mut them = session("t", 1);
    them.owner = Some("them".into());
    let mut child = session("c", 1);
    child.configuration = Some(SessionConfiguration {
        parent_id: Some("mine".into()),
        ..SessionConfiguration::default()
    });
    assert!(is_canvas_session(&session("mine", 1), Some("me")));
    for bad in [arch, them, child] {
        assert!(!is_canvas_session(&bad, Some("me")));
    }
    assert_eq!(snap(47, 48), at(32, 64));
    assert_eq!(snap(-16, -17), at(0, -32));
    assert_eq!(snap(9_000_000, 0), at(MAX_ABS_COORDINATE, 0));
}
