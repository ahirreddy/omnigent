//! List-row edits end to end over a scripted transport: optimistic display, intent-lane ordering,
//! link-loss replay, refusals, deletes, pin moves, and mute reindex holds.

use std::pin::pin;

use futures::executor::block_on;
use serde_json::json;

use super::super::requests::FailedWrite;
use super::super::sessions::SessionChange;
use super::super::test_support::{
    LOCAL, Recorder, Reply, RouteTransport, cache_row, connected, lines_after_connect, record,
    still_pending,
};
use super::super::{ClientCore, ClientEvent, SessionError, lock};
use super::Step;
use crate::auth::endpoint::ServerEndpoint;
use crate::http::TransportError;
use crate::intents::{IntentTimer, IntentTimerKind, SessionPatch, WritePolicy};
use crate::realtime::{ConnectionState, LinkError};
use crate::sessions::SessionSummary;

const PATH: &str = "/v1/sessions/conv_a";
const PATCH: &str = "PATCH /v1/sessions/conv_a";

fn wire(id: &str, title: &str, pin: Option<&str>, archived: bool) -> String {
    let labels = pin.map_or_else(|| json!({}), |stamp| json!({"omnigent.pinned": stamp}));
    json!({
        "id": id, "title": title, "status": "idle", "created_at": 1,
        "permission_level": 4, "labels": labels, "archived": archived,
    })
    .to_string()
}

fn row(id: &str, title: &str) -> String {
    wire(id, title, None, false)
}

fn ok(body: String) -> Reply {
    Reply::json(200, body)
}

fn refusal() -> Reply {
    Reply::json(403, "{}")
}

fn offline() -> TransportError {
    TransportError::Offline {
        message: "Could not connect to the server.".into(),
    }
}

fn rename(title: &str) -> SessionChange {
    SessionChange::Title(title.to_owned())
}

fn archive(archived: bool) -> SessionChange {
    SessionChange::Archived {
        archived,
        delete_worktree: false,
    }
}

fn pin(at_ms: u64) -> SessionChange {
    SessionChange::Pinned {
        pinned: true,
        at_ms,
    }
}

fn reconnecting(failures: u32) -> ConnectionState {
    ConnectionState::Reconnecting {
        reason: LinkError::EndOfStream,
        failures,
        delay_ms: 0,
    }
}

fn with_row(transport: RouteTransport) -> (ClientCore<RouteTransport>, std::sync::Arc<Recorder>) {
    let core = connected(transport);
    cache_row(&core, &row("conv_a", "Old"));
    let recorder = record(&core);
    (core, recorder)
}

fn label(row: &SessionSummary) -> String {
    let pin = row
        .pin_stamp
        .as_ref()
        .map_or_else(String::new, |stamp| format!(" pin={stamp}"));
    let archived = if row.is_archived { " archived" } else { "" };
    format!("{}:{}{pin}{archived}", row.id, row.title)
}

fn told(recorder: &Recorder) -> Vec<String> {
    recorder
        .take()
        .into_iter()
        .filter_map(|event| match event {
            ClientEvent::SessionsChanged { sessions } => {
                Some(sessions.iter().map(label).collect::<Vec<_>>().join(", "))
            }
            ClientEvent::SessionsRemoved { ids } => Some(format!("removed {}", ids.join(", "))),
            ClientEvent::IntentTimerRequested { timer } => Some(format!("{:?} timer", timer.kind)),
            _ => None,
        })
        .collect()
}

fn requested_timer(recorder: &Recorder) -> IntentTimer {
    recorder
        .events
        .lock()
        .unwrap()
        .iter()
        .rev()
        .find_map(|event| match event {
            ClientEvent::IntentTimerRequested { timer } => Some(*timer),
            _ => None,
        })
        .unwrap()
}

fn nothing_pending(core: &ClientCore<RouteTransport>) -> bool {
    lock(&core.state).intents.is_empty()
}

#[test]
fn optimistic_edit_holds_over_stale_rows_and_settles_or_expires() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "PATCH",
        PATH,
        vec![ok(row("conv_a", "New")), ok(row("conv_a", "Server's"))],
    );
    let gate = transport.gate("PATCH", PATH);
    let (core, recorder) = with_row(transport);

    // Dropping an unsent plan restores the original row.
    let planned = core.plan_edits(vec![("conv_a".to_owned(), rename("  Draft  "))]);
    assert_eq!(told(&recorder), ["conv_a:Draft"]);
    drop(planned);
    assert_eq!(told(&recorder), ["conv_a:Old"]);

    let mut edit = pin!(core.edit_session("conv_a", rename("New")));
    assert!(still_pending(edit.as_mut()));
    assert_eq!(told(&recorder), ["conv_a:New"]);
    gate.open();
    assert_eq!(block_on(edit).unwrap().title, "New");
    let hold = requested_timer(&recorder);
    assert_eq!(hold.kind, IntentTimerKind::Hold);
    assert_eq!(told(&recorder), ["Hold timer", "conv_a:New"]);

    // Lagging list row is masked while other fields pass through; timer ends hold.
    cache_row(&core, &wire("conv_a", "Old", Some("7"), false));
    assert_eq!(told(&recorder), ["conv_a:New pin=7"]);
    core.intent_timer_elapsed(hold);
    assert_eq!(told(&recorder), ["conv_a:Old pin=7"]);
    assert!(nothing_pending(&core));

    // Server disagreeing with our patch displays immediately with no hold.
    let answered = block_on(core.edit_session("conv_a", rename("Ignored"))).unwrap();
    assert_eq!(answered.title, "Server's");
    assert!(nothing_pending(&core));
}

#[test]
fn refused_or_dropped_edit_reverts_the_row() {
    let transport = RouteTransport::local();
    transport.respond(Some("PATCH"), PATH, None, refusal());
    let (core, recorder) = with_row(transport);
    assert_eq!(
        block_on(core.edit_session("conv_a", rename("New"))),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(told(&recorder), ["conv_a:New", "conv_a:Old"]);
    assert!(nothing_pending(&core));

    let transport = RouteTransport::local();
    let _gate = transport.gate("PATCH", PATH);
    let (core, recorder) = with_row(transport);
    {
        let mut edit = pin!(core.edit_session("conv_a", rename("New")));
        assert!(still_pending(edit.as_mut()));
    }
    assert_eq!(told(&recorder), ["conv_a:New", "conv_a:Old"]);
    assert!(nothing_pending(&core));
}

#[test]
fn link_loss_replays_once_or_reverts_on_unclear_timer_and_non_replayable() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "PATCH",
        PATH,
        vec![Reply::Fail(offline()), ok(row("conv_a", "New"))],
    );
    let (core, recorder) = with_row(transport);
    core.updates_link_changed(&ConnectionState::Live);

    let mut edit = pin!(core.edit_session("conv_a", rename("New")));
    assert!(still_pending(edit.as_mut()));
    assert_eq!(requested_timer(&recorder).kind, IntentTimerKind::Unclear);
    core.updates_link_changed(&ConnectionState::Live);
    assert_eq!(block_on(edit).unwrap().title, "New");
    assert_eq!(lines_after_connect(&core), [PATCH; 2]);

    // Link stays down -> unclear timer gives up and reverts.
    let transport = RouteTransport::local();
    transport.enqueue("PATCH", PATH, vec![Reply::Fail(offline())]);
    let (core, recorder) = with_row(transport);
    core.updates_link_changed(&ConnectionState::Live);
    let mut stuck = pin!(core.edit_session("conv_a", rename("New")));
    assert!(still_pending(stuck.as_mut()));
    core.intent_timer_elapsed(requested_timer(&recorder));
    assert_eq!(block_on(stuck), Err(SessionError::Transport(offline())));
    assert!(nothing_pending(&core));

    // AtMostOnce writes never replay even on link loss.
    let step = {
        let mut state = lock(&core.state);
        core.begin(
            &mut state,
            "conv_a",
            SessionPatch::Title("Once".into()),
            WritePolicy::AtMostOnce,
        )
    };
    let Ok(Step::Send(mut lane)) = step else {
        panic!("recorded");
    };
    let lost = |_retried: bool| async {
        Err::<(), _>(FailedWrite {
            error: SessionError::Offline,
            link_lost: true,
        })
    };
    assert!(matches!(
        block_on(lane.send(lost)),
        Err(SessionError::Offline)
    ));
}

#[test]
fn lane_serializes_supersedes_and_drops_undone_queued_edits() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "PATCH",
        PATH,
        vec![ok(row("conv_a", "One")), ok(row("conv_a", "Three"))],
    );
    let gate = transport.gate("PATCH", PATH);
    let (core, _recorder) = with_row(transport);

    let mut first = pin!(core.edit_session("conv_a", rename("One")));
    assert!(still_pending(first.as_mut()));
    let mut second = pin!(core.edit_session("conv_a", rename("Two")));
    assert!(still_pending(second.as_mut()));
    let mut third = pin!(core.edit_session("conv_a", rename("Three")));
    assert!(still_pending(third.as_mut()));
    // Superseded edit returns immediately without a request.
    assert_eq!(block_on(second).unwrap().title, "Three");

    // Archive + unarchive while queued cancel each other out.
    let mut archived = pin!(core.edit_session("conv_a", archive(true)));
    assert!(still_pending(archived.as_mut()));
    assert!(
        !block_on(core.edit_session("conv_a", archive(false)))
            .unwrap()
            .is_archived
    );
    assert!(!block_on(archived).unwrap().is_archived);

    gate.open();
    block_on(first).unwrap();
    assert_eq!(block_on(third).unwrap().title, "Three");
    assert_eq!(
        core.transport().write_bodies(),
        vec![json!({"title": "One"}), json!({"title": "Three"})]
    );
}

#[test]
fn batch_edits_publish_together_and_revert_only_refusals() {
    let transport = RouteTransport::local();
    let mut gates = Vec::new();
    for (id, reply) in [("a", ok(wire("a", "A", None, true))), ("b", refusal())] {
        let path = format!("/v1/sessions/{id}");
        transport.respond(Some("PATCH"), &path, None, reply);
        gates.push(transport.gate("PATCH", &path));
    }
    let core = connected(transport);
    cache_row(&core, &row("a", "A"));
    cache_row(&core, &row("b", "B"));
    cache_row(
        &core,
        r#"{"id":"d","title":"D","status":"idle","created_at":1,"permission_level":1}"#,
    );
    let recorder = record(&core);
    let edits = ["a", "b", "d"]
        .map(|id| (id.to_owned(), archive(true)))
        .to_vec();

    let mut batch = pin!(core.edit_sessions(edits));
    assert!(still_pending(batch.as_mut()));
    assert_eq!(told(&recorder), ["a:A archived, b:B archived"]);
    for gate in &gates {
        gate.open();
    }
    let results = block_on(batch);
    assert!(results[0].as_ref().is_ok_and(|r| r.is_archived));
    assert_eq!(results[1], Err(SessionError::ReadOnly));
    assert_eq!(results[2], Err(SessionError::ReadOnly));
    assert_eq!(told(&recorder), ["Hold timer", "a:A archived", "b:B"]);
}

#[test]
fn link_down_refuses_writes_and_disconnect_or_removal_ends_in_flight() {
    let transport = RouteTransport::local();
    transport.respond(Some("PATCH"), PATH, None, ok(row("conv_a", "New")));
    let (core, _recorder) = with_row(transport);
    core.updates_link_changed(&reconnecting(1));
    assert_eq!(
        block_on(core.edit_session("conv_a", rename("New"))),
        Err(SessionError::Offline)
    );
    assert_eq!(
        block_on(core.delete_session("conv_a")),
        Err(SessionError::Offline)
    );
    core.updates_link_changed(&ConnectionState::Live);

    // Reconnect resets link state; disconnect fails in-flight and queued edits.
    block_on(core.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    cache_row(&core, &row("conv_a", "Old"));
    let gate = core.transport().gate("PATCH", PATH);
    let mut in_flight = pin!(core.edit_session("conv_a", rename("New")));
    assert!(still_pending(in_flight.as_mut()));
    let mut queued = pin!(core.edit_session("conv_a", pin(5)));
    assert!(still_pending(queued.as_mut()));
    core.disconnect();
    gate.open();
    assert!(matches!(
        block_on(in_flight),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert_eq!(block_on(queued), Err(SessionError::NotConnected));
    assert!(nothing_pending(&core));

    // Removing a session cancels queued edits.
    let transport = RouteTransport::local();
    let gate = transport.gate("PATCH", PATH);
    let (core, _recorder) = with_row(transport);
    let mut edit = pin!(core.edit_session("conv_a", rename("New")));
    assert!(still_pending(edit.as_mut()));
    let mut behind = pin!(core.edit_session("conv_a", pin(5)));
    assert!(still_pending(behind.as_mut()));
    core.remove_sessions(&["conv_a".to_owned()]);
    assert!(matches!(
        block_on(behind),
        Err(SessionError::SessionNotFound { .. })
    ));
    gate.open();
    assert!(matches!(
        block_on(edit),
        Err(SessionError::SessionNotFound { .. })
    ));
}

#[test]
fn delete_hides_immediately_retries_404_as_done_and_reverts_on_refusal() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "DELETE",
        PATH,
        vec![Reply::Fail(offline()), Reply::json(404, "{}")],
    );
    let (core, recorder) = with_row(transport);
    core.updates_link_changed(&ConnectionState::Live);
    let mut deleted = pin!(core.delete_session("conv_a"));
    assert!(still_pending(deleted.as_mut()));
    assert_eq!(told(&recorder), ["removed conv_a", "Unclear timer"]);
    core.updates_link_changed(&ConnectionState::Live);
    block_on(deleted).unwrap();
    assert_eq!(core.cached_summary("conv_a"), None);

    // Refused delete restores the row.
    let transport = RouteTransport::local();
    transport.respond(Some("DELETE"), PATH, None, refusal());
    let (core, recorder) = with_row(transport);
    assert_eq!(
        block_on(core.delete_session("conv_a")),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(told(&recorder), ["removed conv_a", "conv_a:Old"]);
    assert!(core.cached_summary("conv_a").is_some());
}

#[test]
fn pin_move_and_mute_reindex_hold() {
    let transport = RouteTransport::local();
    transport.respond(Some("PATCH"), "/v1/sessions/p2", None, refusal());
    let core = connected(transport);
    for (id, stamp) in [("p0", "1"), ("p1", "1"), ("p2", "5")] {
        cache_row(&core, &wire(id, id, Some(stamp), false));
    }
    let recorder = record(&core);
    assert_eq!(
        block_on(core.move_pin("p2", "p1", 0)),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(
        told(&recorder),
        ["p2:p2 pin=2, p1:p1 pin=3", "p2:p2 pin=5", "p1:p1 pin=1"]
    );
    assert_eq!(lines_after_connect(&core), ["PATCH /v1/sessions/p2"]);

    // Mute holds across agreeing/lagging server rows and invalidates inventory on disagreement.
    let muted = |is_muted: bool| {
        let labels = if is_muted {
            json!({"omnigent.muted": "1"})
        } else {
            json!({})
        };
        json!({"id": "conv_a", "title": "Old", "status": "idle", "created_at": 1,
            "permission_level": 1, "labels": labels})
        .to_string()
    };
    let transport = RouteTransport::local();
    transport.respond(Some("PATCH"), PATH, None, ok(muted(true)));
    let core = connected(transport);
    cache_row(&core, &muted(false));
    let recorder = record(&core);
    assert!(
        block_on(core.edit_session("conv_a", SessionChange::Muted(true)))
            .unwrap()
            .is_muted
    );
    let hold = requested_timer(&recorder);
    assert_eq!(hold.kind, IntentTimerKind::ReindexHold);
    recorder.take();
    cache_row(&core, &muted(true));
    cache_row(&core, &muted(false));
    assert!(core.shown_summaries(&["conv_a".to_owned()])[0].is_muted);
    core.intent_timer_elapsed(hold);
    assert!(
        recorder
            .take()
            .iter()
            .any(|event| matches!(event, ClientEvent::InventoryInvalidated))
    );
}
