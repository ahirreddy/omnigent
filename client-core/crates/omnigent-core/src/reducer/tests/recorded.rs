//! `insta` snapshots and mid-turn reconciliation regressions on recorded server fixtures.

use super::{Harness, decode_items, fixture, render, sse_data};
use crate::reconcile::{ConversationSync, header_from_snapshot, history_rows, history_snapshot};
use crate::reducer::{ActivityKind, ChangeSet, Row, RowRole, TurnStatus};
use crate::testing::{asserts, eqs};
use omnigent_protocol::{ConversationItem, FromWire, SessionSnapshot};
const SESSION: &str = "facbcc05b00f4321b98b1929d217abc5";
fn recorded_snapshot() -> SessionSnapshot {
    SessionSnapshot::from_value(
        fixture("items/recorded-session-snapshot-after-turn.json")["response"].clone(),
    )
    .expect("snapshot decodes")
}
fn kinds(rows: &[Row]) -> Vec<&'static str> {
    rows.iter()
        .map(|r| match (r.role, r.activity_kind()) {
            (RowRole::User, _) => "user",
            (_, Some(ActivityKind::ToolCall | ActivityKind::ToolResult)) => "tool",
            (RowRole::Assistant, None) => "text",
            _ => "other",
        })
        .collect()
}
fn replay_sse(name: &str) -> Harness {
    let mut h = Harness::new(SESSION);
    h.send_all(&sse_data(name));
    h
}

#[test]
fn recorded_turn_with_tool_call_folds_into_rows() {
    let h = replay_sse("recorded-turn-text-tool-completion.jsonl");
    asserts! { h.status() == TurnStatus::Idle; !h.any_streaming(); }
    insta::assert_snapshot!("recorded-turn-text-tool-completion", render(h.snapshot()));
}

#[test]
fn recorded_reconnect_turn_folds_into_a_fresh_reducer() {
    let h = replay_sse("recorded-reconnect-last-event-id-turn2.jsonl");
    assert_eq!(h.last().text, "Second turn streams its answer in deltas.");
    insta::assert_snapshot!(
        "recorded-reconnect-last-event-id-turn2",
        render(h.snapshot())
    );
}

#[test]
fn recorded_history_pages_and_snapshot_items_project_identically() {
    let session = recorded_snapshot();
    let pages: Vec<ConversationItem> = (1..=3)
        .flat_map(|p| {
            decode_items(
                fixture(&format!("items/recorded-items-page-{p}.json"))["response"]["data"]
                    .as_array()
                    .unwrap(),
            )
        })
        .collect();
    assert_eq!(
        history_rows(&pages).unwrap(),
        history_rows(&session.items).unwrap()
    );
    let snap = history_snapshot(
        &session,
        &session.items,
        header_from_snapshot(&session, None).unwrap(),
    )
    .unwrap();
    insta::assert_snapshot!("recorded-session-history", render(&snap));
}

#[test]
fn recorded_live_turns_reconcile_with_history_without_duplicates() {
    fn ids(rows: &[Row]) -> Vec<&str> {
        rows.iter().map(|r| r.id.as_str()).collect()
    }
    let session = recorded_snapshot();
    let history = history_rows(&session.items).unwrap();
    let mut sync = ConversationSync::new(SESSION);
    let req = sync.open_stream();
    for name in [
        "recorded-turn-text-tool-completion.jsonl",
        "recorded-reconnect-last-event-id-turn2.jsonl",
    ] {
        for ev in sse_data(name) {
            sync.handle_event(ev).unwrap();
        }
    }
    let pre_len = sync.published().unwrap().rows.len();
    let upd = sync
        .finish_hydration_page(&req, &session, &session.items, None)
        .unwrap();
    let rows = &sync.published().unwrap().rows;
    eqs! { pre_len => history.len(); ids(rows) => ids(&history); }
    asserts! { !rows.iter().any(|r| r.is_streaming); upd.changes != ChangeSet::default(); }
}

#[test]
fn mid_turn_hydration_keeps_streaming_answer_below_tool_rows() {
    let events = sse_data("recorded-turn-text-tool-completion.jsonl");
    let first = events
        .iter()
        .position(|e| e["type"] == "response.output_text.delta")
        .unwrap();
    let mut env = fixture("items/recorded-session-snapshot-after-turn.json");
    env["response"]["status"] = serde_json::json!("running");
    let session = SessionSnapshot::from_value(env["response"].clone()).unwrap();
    let items: Vec<ConversationItem> = session.items.iter().take(3).cloned().collect();
    let feed = |s: &mut ConversationSync, xs: &[serde_json::Value]| {
        for ev in xs {
            s.handle_event(ev.clone()).unwrap();
        }
    };
    for split in [first, first + 1] {
        let mut sync = ConversationSync::new(SESSION);
        let init = sync.open_stream();
        sync.finish_hydration_page(&init, &session, &[], None)
            .unwrap();
        feed(&mut sync, &events[..split]);
        let req = sync.request_hydration().unwrap();
        feed(&mut sync, &events[split..first + 2]);
        sync.finish_hydration_page(&req, &session, &items, None)
            .unwrap();
        let rows = &sync.published().unwrap().rows;
        eqs! { kinds(rows) => ["user", "tool", "tool", "text"]; rows.last().unwrap().text => "The command "; }
        feed(&mut sync, &events[first + 2..]);
        let fin = &sync.published().unwrap().rows;
        eqs! { kinds(fin) => ["user", "tool", "tool", "text"]; fin.iter().any(|r| r.is_streaming) => false; }
    }
}
