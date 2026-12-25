//! Ported from the web's `canvas/canvasLayout.test.ts`.

use super::*;
use crate::{
    config::session::SessionConfiguration,
    testing::{asserts, eqs},
};
use std::collections::BTreeMap;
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
    let merged = merge_session_positions(
        &refs[..2],
        &BTreeMap::from([("a".into(), at(0, 0)), ("gone".into(), at(640, 0))]),
    );
    let (mut filed, mut labelled, mut shared) = (
        session("filed", 2),
        session("labelled", 1),
        session("shared", 3),
    );
    (
        filed.project_id,
        labelled.project_label,
        shared.project_id,
        shared.owner,
    ) = (
        Some("p1".into()),
        Some("Legacy".into()),
        Some("p1".into()),
        Some("other".into()),
    );
    let projects = [project(Some("p1"), "Docs"), project(None, "Legacy")];
    let (cid_f, cid_l, cid_s) = (
        canvas_id_for(&filed, &projects, Some("me")),
        canvas_id_for(&labelled, &projects, Some("me")),
        canvas_id_for(&shared, &projects, Some("me")),
    );
    let board = merge_canvas_positions(
        &[filed.clone(), labelled, shared],
        &projects,
        &BTreeMap::new(),
        Some("me"),
    );
    let saved = BTreeMap::from([("filed".into(), at(96, 96)), ("main".into(), at(640, 640))]);
    let reset = reset_canvas_positions(
        &[filed, session("main", 1)],
        &projects[..1],
        &saved,
        None,
        MAIN_CANVAS_ID,
    );
    let (mut arch, mut child) = (session("a", 1), session("c", 1));
    arch.is_archived = true;
    child.configuration = Some(SessionConfiguration {
        parent_id: Some("mine".into()),
        ..SessionConfiguration::default()
    });
    eqs! {
        (pos.get("b"), pos.get("c"), pos.get("a")) => (Some(&at(0, 0)), Some(&at(320, 0)), Some(&at(0, 160)));
        (merged.len(), merged.get("b")) => (2, Some(&at(320, 0)));
        (cid_f.as_str(), cid_l.as_str(), cid_s.as_str()) => ("p1", "name:Legacy", MAIN_CANVAS_ID);
        (reset.get("main"), reset.get("filed")) => (Some(&at(0, 0)), Some(&at(96, 96)));
        (snap(47, 48), snap(-16, -17), snap(9_000_000, 0)) => (at(32, 64), at(0, -32), at(MAX_ABS_COORDINATE, 0));
    }
    asserts! { board.len() == 3; board.values().all(|p| *p == at(0, 0)); is_canvas_session(&session("mine", 1), Some("me")); !is_canvas_session(&arch, Some("me")); !is_canvas_session(&child, Some("me")); }
}
