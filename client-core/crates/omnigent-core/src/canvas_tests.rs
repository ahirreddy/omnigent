//! Ported from the web's `canvas/canvasLayout.test.ts`.

use std::collections::BTreeMap;

use super::*;
use crate::config::session::SessionConfiguration;

fn session(id: &str, updated_at: i64) -> SessionSummary {
    SessionSummary {
        updated_at,
        ..SessionSummary::new(id.to_owned(), id.to_owned(), String::new())
    }
}

fn at(x: i64, y: i64) -> CanvasPosition {
    CanvasPosition { x, y }
}

fn project(id: Option<&str>, name: &str) -> ProjectSummary {
    ProjectSummary {
        id: id.map(str::to_owned),
        name: name.to_owned(),
        icon: None,
        muted: false,
    }
}

#[test]
fn grid_placement_skips_saved_spots_and_isolates_project_boards() {
    let sessions = [session("a", 1), session("b", 3), session("c", 2)];
    let refs: Vec<&SessionSummary> = sessions.iter().collect();
    let positions = merge_session_positions(&refs, &BTreeMap::new());
    assert_eq!(
        (positions.get("b"), positions.get("c"), positions.get("a")),
        (Some(&at(0, 0)), Some(&at(320, 0)), Some(&at(0, 160)))
    );

    let saved = BTreeMap::from([("a".to_owned(), at(0, 0)), ("gone".to_owned(), at(640, 0))]);
    let merged = merge_session_positions(&refs[..2], &saved);
    assert_eq!(
        (merged.len(), merged.get("a"), merged.get("b")),
        (2, Some(&at(0, 0)), Some(&at(320, 0)))
    );

    let filed = SessionSummary {
        project_id: Some("p1".into()),
        ..session("filed", 2)
    };
    let labelled = SessionSummary {
        project_label: Some("Legacy".into()),
        ..session("labelled", 1)
    };
    let shared = SessionSummary {
        project_id: Some("p1".into()),
        owner: Some("other".into()),
        ..session("shared", 3)
    };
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
    let board_pos = merge_canvas_positions(
        &[filed, labelled, shared],
        &projects,
        &BTreeMap::new(),
        Some("me"),
    );
    assert!(board_pos.len() == 3 && board_pos.values().all(|pos| *pos == at(0, 0)));
}

#[test]
fn reset_eligibility_and_grid_snapping() {
    let filed = SessionSummary {
        project_id: Some("p1".into()),
        ..session("filed", 2)
    };
    let projects = [project(Some("p1"), "Docs")];
    let saved = BTreeMap::from([
        ("filed".to_owned(), at(96, 96)),
        ("main".to_owned(), at(640, 640)),
        ("unloaded".to_owned(), at(32, 32)),
    ]);
    let reset = reset_canvas_positions(
        &[filed, session("main", 1)],
        &projects,
        &saved,
        None,
        MAIN_CANVAS_ID,
    );
    assert_eq!(
        (reset.get("main"), reset.get("filed"), reset.get("unloaded")),
        (Some(&at(0, 0)), Some(&at(96, 96)), Some(&at(32, 32)))
    );

    assert!(is_canvas_session(&session("mine", 1), Some("me")));
    assert!(!is_canvas_session(
        &SessionSummary {
            is_archived: true,
            ..session("a", 1)
        },
        Some("me")
    ));
    assert!(!is_canvas_session(
        &SessionSummary {
            owner: Some("them".into()),
            ..session("t", 1)
        },
        Some("me")
    ));
    let child = SessionSummary {
        configuration: Some(SessionConfiguration {
            parent_id: Some("mine".into()),
            ..SessionConfiguration::default()
        }),
        ..session("c", 1)
    };
    assert!(!is_canvas_session(&child, Some("me")));

    assert_eq!(
        (snap(47, 48), snap(-16, -17), snap(9_000_000, 0)),
        (at(32, 64), at(0, -32), at(MAX_ABS_COORDINATE, 0))
    );
}
