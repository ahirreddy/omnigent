//! List-row edits: optimistic display, intent-lane ordering, link-loss replay, refusals,
//! deletes, pin moves, and mute reindex holds.

use std::pin::pin;
use std::sync::Arc;

use super::super::SessionError::{
    DeliveryUncertain, NotConnected, Offline, ReadOnly, SessionNotFound, Transport,
};
use super::super::requests::FailedWrite;
use super::super::sessions::SessionChange;
use super::super::test_support::{
    LOCAL, Recorder, Reply, RouteTransport, cache_row, connected, json_str, lines_after_connect,
    record, run, still_pending,
};
use super::super::{ClientCore, ClientEvent, lock};
use super::Step;
use crate::auth::endpoint::ServerEndpoint;
use crate::http::TransportError;
use crate::intents::IntentTimerKind::{Hold, ReindexHold, Unclear};
use crate::intents::{IntentTimer, SessionPatch, WritePolicy};
use crate::realtime::{ConnectionState, LinkError};
use crate::sessions::SessionSummary;

const PATH: &str = "/v1/sessions/conv_a";
const PATCH: &str = "PATCH /v1/sessions/conv_a";

fn wire(id: &str, title: &str, pin_at: Option<&str>, archived: bool) -> String {
    let lbl = pin_at.map_or_else(
        || "{}".into(),
        |s| format!(r#"{{"omnigent.pinned":"{s}"}}"#),
    );
    format!(
        r#"{{"id":"{id}","title":"{title}","status":"idle","created_at":1,"permission_level":4,"labels":{lbl},"archived":{archived}}}"#
    )
}
fn row(id: &str, title: &str) -> String {
    wire(id, title, None, false)
}
fn offline() -> TransportError {
    TransportError::Offline {
        message: "offline".into(),
    }
}
fn rename(title: &str) -> SessionChange {
    SessionChange::Title(title.to_owned())
}
const fn archive(archived: bool) -> SessionChange {
    SessionChange::Archived {
        archived,
        delete_worktree: false,
    }
}
const fn pin_at(at_ms: u64) -> SessionChange {
    SessionChange::Pinned {
        pinned: true,
        at_ms,
    }
}
fn with_row() -> (ClientCore<RouteTransport>, Arc<Recorder>) {
    let core = connected(RouteTransport::local());
    cache_row(&core, &row("conv_a", "Old"));
    let rec = record(&core);
    (core, rec)
}
fn label(s: &SessionSummary) -> String {
    let p = s
        .pin_stamp
        .as_ref()
        .map_or_else(String::new, |v| format!(" pin={v}"));
    let a = if s.is_archived { " archived" } else { "" };
    format!("{}:{}{p}{a}", s.id, s.title)
}
fn told(rec: &Recorder) -> String {
    rec.take()
        .into_iter()
        .filter_map(|ev| match ev {
            ClientEvent::SessionsChanged { sessions } => {
                Some(sessions.iter().map(label).collect::<Vec<_>>().join(", "))
            }
            ClientEvent::SessionsRemoved { ids } => Some(format!("removed {}", ids.join(", "))),
            ClientEvent::IntentTimerRequested { timer } => Some(format!("{:?} timer", timer.kind)),
            _ => None,
        })
        .collect::<Vec<_>>()
        .join(" | ")
}
fn timer(rec: &Recorder) -> IntentTimer {
    rec.events
        .lock()
        .unwrap()
        .iter()
        .rev()
        .find_map(|e| match e {
            ClientEvent::IntentTimerRequested { timer } => Some(*timer),
            _ => None,
        })
        .unwrap()
}
fn clean(core: &ClientCore<RouteTransport>) -> bool {
    lock(&core.state).intents.is_empty()
}

#[test]
fn optimistic_edit_holds_expires_and_reverts() {
    let (core, rec) = with_row();
    core.transport().queue_ok(
        "PATCH",
        PATH,
        [row("conv_a", "New"), row("conv_a", "Server's")],
    );
    let gate = core.transport().gate("PATCH", PATH);
    let planned = core.plan_edits(vec![("conv_a".into(), rename("  Draft  "))]);
    assert_eq!(told(&rec), "conv_a:Draft");
    drop(planned);
    assert_eq!(told(&rec), "conv_a:Old");

    let mut edit = pin!(core.edit_session("conv_a", rename("New")));
    assert!(still_pending(edit.as_mut()) && told(&rec) == "conv_a:New");
    gate.open();
    assert_eq!(run(edit).unwrap().title, "New");
    let hold = timer(&rec);
    assert!(hold.kind == Hold && told(&rec) == "Hold timer | conv_a:New");
    cache_row(&core, &wire("conv_a", "Old", Some("7"), false));
    assert_eq!(told(&rec), "conv_a:New pin=7");
    core.intent_timer_elapsed(hold);
    assert!(told(&rec) == "conv_a:Old pin=7" && clean(&core));

    rec.take();
    core.transport().on("PATCH", PATH, 403, "{}");
    assert!(run(core.edit_session("conv_a", rename("X"))) == Err(ReadOnly) && clean(&core));
    let _gate = core.transport().gate("PATCH", PATH);
    {
        let mut dropped = pin!(core.edit_session("conv_a", rename("New")));
        assert!(still_pending(dropped.as_mut()));
    }
    assert!(clean(&core));
}

#[test]
fn link_loss_replay_non_replayable_and_lane_serialization() {
    let (core, rec) = with_row();
    let live = ConnectionState::Live;
    core.transport().enqueue(
        "PATCH",
        PATH,
        vec![
            Reply::Fail(offline()),
            Reply::json(200, row("conv_a", "New")),
        ],
    );
    core.updates_link_changed(&live);
    let mut edit = pin!(core.edit_session("conv_a", rename("New")));
    assert!(still_pending(edit.as_mut()) && timer(&rec).kind == Unclear);
    core.updates_link_changed(&live);
    assert!(run(edit).unwrap().title == "New" && lines_after_connect(&core) == [PATCH; 2]);

    let (core, rec) = with_row();
    core.transport()
        .enqueue("PATCH", PATH, vec![Reply::Fail(offline())]);
    core.updates_link_changed(&live);
    let mut stuck = pin!(core.edit_session("conv_a", rename("New")));
    assert!(still_pending(stuck.as_mut()));
    core.intent_timer_elapsed(timer(&rec));
    assert!(run(stuck) == Err(Transport(offline())) && clean(&core));

    let step = core.begin(
        &mut lock(&core.state),
        "conv_a",
        SessionPatch::Title("Once".into()),
        WritePolicy::AtMostOnce,
    );
    let Ok(Step::Send(mut lane)) = step else {
        panic!()
    };
    let lost = |_| async {
        Err::<(), _>(FailedWrite {
            error: Offline,
            link_lost: true,
        })
    };
    assert!(matches!(run(lane.send(lost)), Err(Offline)));

    let (core, _) = with_row();
    let api = core.transport();
    api.queue_ok(
        "PATCH",
        PATH,
        [row("conv_a", "One"), row("conv_a", "Three")],
    );
    let gate = api.gate("PATCH", PATH);
    let mut f1 = pin!(core.edit_session("conv_a", rename("One")));
    let mut f2 = pin!(core.edit_session("conv_a", rename("Two")));
    let mut f3 = pin!(core.edit_session("conv_a", rename("Three")));
    assert!(still_pending(f1.as_mut()) && still_pending(f2.as_mut()) && still_pending(f3.as_mut()));
    assert_eq!(run(f2).unwrap().title, "Three");
    let mut arch = pin!(core.edit_session("conv_a", archive(true)));
    assert!(still_pending(arch.as_mut()));
    assert!(
        !run(core.edit_session("conv_a", archive(false)))
            .unwrap()
            .is_archived
    );
    assert!(!run(arch).unwrap().is_archived);
    gate.open();
    run(f1).unwrap();
    assert_eq!(run(f3).unwrap().title, "Three");
    assert_eq!(
        api.write_bodies(),
        [
            json_str(r#"{"title":"One"}"#),
            json_str(r#"{"title":"Three"}"#)
        ]
    );
}

#[test]
fn link_down_disconnect_removal_delete_pin_move_and_mute_hold() {
    let (core, _) = with_row();
    let down = ConnectionState::Reconnecting {
        reason: LinkError::EndOfStream,
        failures: 1,
        delay_ms: 0,
    };
    core.updates_link_changed(&down);
    assert_eq!(
        run(core.edit_session("conv_a", rename("New"))),
        Err(Offline)
    );
    core.updates_link_changed(&ConnectionState::Live);
    run(core.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    cache_row(&core, &row("conv_a", "Old"));
    let gate = core.transport().gate("PATCH", PATH);
    let mut in_flight = pin!(core.edit_session("conv_a", rename("New")));
    let mut queued = pin!(core.edit_session("conv_a", pin_at(5)));
    assert!(still_pending(in_flight.as_mut()) && still_pending(queued.as_mut()));
    core.disconnect();
    gate.open();
    assert!(
        matches!(run(in_flight), Err(DeliveryUncertain { .. })) && run(queued) == Err(NotConnected)
    );

    let (core, _) = with_row();
    let gate = core.transport().gate("PATCH", PATH);
    let mut edit = pin!(core.edit_session("conv_a", rename("New")));
    assert!(still_pending(edit.as_mut()));
    core.remove_sessions(&["conv_a".into()]);
    gate.open();
    assert!(matches!(run(edit), Err(SessionNotFound { .. })));

    let (core, rec) = with_row();
    core.transport().enqueue(
        "DELETE",
        PATH,
        vec![Reply::Fail(offline()), Reply::json(404, "{}")],
    );
    core.updates_link_changed(&ConnectionState::Live);
    let mut del = pin!(core.delete_session("conv_a"));
    assert!(still_pending(del.as_mut()) && told(&rec) == "removed conv_a | Unclear timer");
    core.updates_link_changed(&ConnectionState::Live);
    run(del).unwrap();
    assert_eq!(core.cached_summary("conv_a"), None);

    let core = connected(RouteTransport::local());
    let m_on = r#"{"id":"conv_a","title":"Old","status":"idle","created_at":1,"permission_level":1,"labels":{"omnigent.muted":"1"}}"#;
    let m_off = r#"{"id":"conv_a","title":"Old","status":"idle","created_at":1,"permission_level":1,"labels":{}}"#;
    core.transport().on_ok("PATCH", PATH, m_on);
    cache_row(&core, m_off);
    let rec = record(&core);
    assert!(
        run(core.edit_session("conv_a", SessionChange::Muted(true)))
            .unwrap()
            .is_muted
    );
    let hold = timer(&rec);
    assert_eq!(hold.kind, ReindexHold);
    rec.take();
    cache_row(&core, m_off);
    assert!(core.shown_summaries(&["conv_a".into()])[0].is_muted);
    core.intent_timer_elapsed(hold);
    assert!(
        rec.take()
            .iter()
            .any(|e| matches!(e, ClientEvent::InventoryInvalidated))
    );
}
