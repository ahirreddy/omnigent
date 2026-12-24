//! `insta` snapshots and mid-turn reconciliation regressions on recorded server fixtures.

use omnigent_protocol::{ConversationItem, FromWire, SessionSnapshot};

use super::{Harness, fixture, render, sse_data};
use crate::reconcile::{ConversationSync, header_from_snapshot, history_rows, history_snapshot};
use crate::reducer::{ActivityKind, Row, RowRole, TurnStatus};

const SESSION: &str = "facbcc05b00f4321b98b1929d217abc5";

fn recorded_snapshot() -> SessionSnapshot {
    let envelope = fixture("items/recorded-session-snapshot-after-turn.json");
    SessionSnapshot::from_value(envelope["response"].clone()).expect("snapshot decodes")
}

fn recorded_pages() -> Vec<ConversationItem> {
    (1..=3)
        .flat_map(|page| {
            let envelope = fixture(&format!("items/recorded-items-page-{page}.json"));
            envelope["response"]["data"]
                .as_array()
                .expect("page rows")
                .iter()
                .map(|item| ConversationItem::from_value(item.clone()).expect("item decodes"))
                .collect::<Vec<_>>()
        })
        .collect()
}

fn ids(rows: &[Row]) -> Vec<&str> {
    rows.iter().map(|row| row.id.as_str()).collect()
}

fn kinds(rows: &[Row]) -> Vec<&'static str> {
    rows.iter()
        .map(|row| match (row.role, row.activity_kind()) {
            (RowRole::User, _) => "user",
            (_, Some(ActivityKind::ToolCall | ActivityKind::ToolResult)) => "tool",
            (RowRole::Assistant, None) => "text",
            _ => "other",
        })
        .collect()
}

#[test]
fn recorded_turn_with_tool_call_folds_into_rows() {
    let mut harness = Harness::new(SESSION);
    harness.send_all(&sse_data("recorded-turn-text-tool-completion.jsonl"));
    assert_eq!(harness.snapshot().header.status, TurnStatus::Idle);
    assert!(!harness.snapshot().rows.iter().any(|row| row.is_streaming));
    insta::assert_snapshot!(
        "recorded-turn-text-tool-completion",
        render(harness.snapshot())
    );
}

#[test]
fn recorded_reconnect_turn_folds_into_a_fresh_reducer() {
    let mut harness = Harness::new(SESSION);
    harness.send_all(&sse_data("recorded-reconnect-last-event-id-turn2.jsonl"));
    assert_eq!(
        harness.texts().last().copied(),
        Some("Second turn streams its answer in deltas.")
    );
    insta::assert_snapshot!(
        "recorded-reconnect-last-event-id-turn2",
        render(harness.snapshot())
    );
}

#[test]
fn recorded_history_pages_and_snapshot_items_project_identically() {
    let session = recorded_snapshot();
    assert_eq!(
        history_rows(&recorded_pages()).expect("pages"),
        history_rows(&session.items).expect("snapshot")
    );
    let header = header_from_snapshot(&session, None).expect("header");
    let snapshot = history_snapshot(&session, &session.items, header).expect("history");
    insta::assert_snapshot!("recorded-session-history", render(&snapshot));
}

#[test]
fn recorded_live_turns_reconcile_with_history_without_duplicates() {
    let session = recorded_snapshot();
    let history = history_rows(&session.items).expect("history");
    let mut sync = ConversationSync::new(SESSION);
    let request = sync.open_stream();
    for event in sse_data("recorded-turn-text-tool-completion.jsonl")
        .into_iter()
        .chain(sse_data("recorded-reconnect-last-event-id-turn2.jsonl"))
    {
        sync.handle_event(event).expect("event applies");
    }
    assert_eq!(sync.published().unwrap().rows.len(), history.len());
    let update = sync
        .finish_hydration(&request, &session, &session.items)
        .expect("hydration");
    let rows = &sync.published().unwrap().rows;
    assert_eq!(ids(rows), ids(&history));
    assert!(!rows.iter().any(|row| row.is_streaming));
    assert!(!update.changes.is_empty());
}

#[test]
fn mid_turn_hydration_keeps_streaming_answer_below_tool_rows() {
    let events = sse_data("recorded-turn-text-tool-completion.jsonl");
    let first_delta = events
        .iter()
        .position(|event| event["type"] == "response.output_text.delta")
        .expect("text delta");
    let mut envelope = fixture("items/recorded-session-snapshot-after-turn.json");
    envelope["response"]["status"] = serde_json::json!("running");
    let session = SessionSnapshot::from_value(envelope["response"].clone()).expect("snapshot");
    let items: Vec<ConversationItem> = session.items.iter().take(3).cloned().collect();

    for split in [first_delta, first_delta + 1] {
        let mut sync = ConversationSync::new(SESSION);
        let initial = sync.open_stream();
        sync.finish_hydration(&initial, &session, &[]).unwrap();
        for event in events.iter().take(split) {
            sync.handle_event(event.clone()).unwrap();
        }
        let request = sync.request_hydration().expect("read starts");
        for event in events.iter().take(first_delta + 2).skip(split) {
            sync.handle_event(event.clone()).unwrap();
        }
        sync.finish_hydration(&request, &session, &items).unwrap();
        let rows = &sync.published().unwrap().rows;
        assert_eq!(kinds(rows), ["user", "tool", "tool", "text"]);
        assert_eq!(
            rows.last().map(|row| row.text.as_str()),
            Some("The command ")
        );
        for event in events.iter().skip(first_delta + 2) {
            sync.handle_event(event.clone()).unwrap();
        }
        let final_rows = &sync.published().unwrap().rows;
        assert_eq!(kinds(final_rows), ["user", "tool", "tool", "text"]);
        assert!(!final_rows.iter().any(|row| row.is_streaming));
    }
}
