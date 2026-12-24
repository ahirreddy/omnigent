//! Interrupt marker detection, history hiding, and live reply marking tests.

use omnigent_protocol::{ConversationItem, FromWire as _};

use super::{Harness, events, fixture};
use crate::reconcile::history_rows;
use crate::reducer::{RowRole, project_item};

fn history() -> Vec<ConversationItem> {
    fixture("items/InterruptMarker--MarkersAreNotUserBubblesAndMarkTheCutOffReply.json")
        .as_array()
        .expect("items")
        .iter()
        .map(|item| ConversationItem::from_value(item.clone()).expect("decodes"))
        .collect()
}

#[test]
fn history_detects_hides_and_marks_cut_off_replies_without_marking_user_bubbles() {
    let items = history();
    let flags: Vec<(&str, bool)> = items
        .iter()
        .map(|item| (item.id.as_str(), item.is_interrupt_marker()))
        .collect();
    assert_eq!(
        flags,
        [
            ("u1", false),
            ("a1", false),
            ("cancel1", true),
            ("u2", false),
            ("a2", false),
            ("native1", true),
            ("mention", false),
            ("lookalike", false),
            ("attached", false),
        ]
    );
    for item in items.iter().filter(|item| item.is_interrupt_marker()) {
        assert!(item.is_hidden_context());
        assert_eq!(project_item(item), Ok(None));
    }

    let rows = history_rows(&items).expect("projects");
    let shown: Vec<(&str, RowRole, bool)> = rows
        .iter()
        .map(|row| (row.id.as_str(), row.role, row.interrupted))
        .collect();
    assert_eq!(
        shown,
        [
            ("u1", RowRole::User, false),
            ("a1", RowRole::Assistant, true),
            ("u2", RowRole::User, false),
            ("a2", RowRole::Assistant, true),
            ("mention", RowRole::User, false),
            ("lookalike", RowRole::User, false),
            ("attached", RowRole::User, false),
        ]
    );

    let user_only: Vec<ConversationItem> = items
        .into_iter()
        .filter(|item| ["u1", "cancel1"].contains(&item.id.as_str()))
        .collect();
    let user_rows = history_rows(&user_only).expect("projects");
    assert_eq!(user_rows.len(), 1);
    assert!(!user_rows[0].interrupted);
}

#[test]
fn streamed_marker_marks_reply_idempotently_instead_of_adding_user_row() {
    let mut harness = Harness::new("session1");
    let lines = events("InterruptMarker--RunnerMarkerFromStreamMarksTheCutOffReply.jsonl");
    harness.send_all(&lines[..4]);
    assert!(!harness.last().interrupted);
    assert!(harness.send(lines[4].clone()).effects.changed);
    assert_eq!(harness.last().id, "a1");
    assert!(harness.last().interrupted);
    harness.send(lines[5].clone());
    let shown: Vec<(&str, RowRole, bool)> = harness
        .snapshot()
        .rows
        .iter()
        .map(|row| (row.id.as_str(), row.role, row.interrupted))
        .collect();
    assert_eq!(
        shown,
        [
            ("u1", RowRole::User, false),
            ("a1", RowRole::Assistant, true),
            ("u2", RowRole::User, false),
        ]
    );
    assert!(!harness.send(lines[4].clone()).effects.changed);
}
