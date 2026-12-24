//! List-row edits end to end over a scripted transport: optimistic display, intent-lane ordering,
//! link-loss replay, refusals, deletes, pin moves, and mute reindex holds.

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
        message: "Could not connect to the server.".into(),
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
    let fmt = |ev| match ev {
        ClientEvent::SessionsChanged { sessions } => {
            Some(sessions.iter().map(label).collect::<Vec<_>>().join(", "))
        }
        ClientEvent::SessionsRemoved { ids } => Some(format!("removed {}", ids.join(", "))),
        ClientEvent::IntentTimerRequested { timer } => Some(format!("{:?} timer", timer.kind)),
        _ => None,
    };
    let parts: Vec<_> = rec.take().into_iter().filter_map(fmt).collect();
    parts.join(" | ")
}

fn timer(rec: &Recorder) -> IntentTimer {
    let get = |e: &ClientEvent| match e {
        ClientEvent::IntentTimerRequested { timer } => Some(*timer),
        _ => None,
    };
    rec.events
        .lock()
        .unwrap()
        .iter()
        .rev()
        .find_map(get)
        .unwrap()
}

fn clean(core: &ClientCore<RouteTransport>) -> bool {
    lock(&core.state).intents.is_empty()
}

#[test]
fn optimistic_edit_holds_settles_expires_and_reverts_on_refusal_or_drop() {
    let (core, rec) = with_row();
    let q = [row("conv_a", "New"), row("conv_a", "Server's")];
    core.transport().queue_ok("PATCH", PATH, q);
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
    let ans = run(core.edit_session("conv_a", rename("Ignored"))).unwrap();
    assert!(ans.title == "Server's" && clean(&core));
    rec.take();
    core.transport().on("PATCH", PATH, 403, "{}");
    let err = run(core.edit_session("conv_a", rename("New")));
    assert!(err == Err(ReadOnly) && clean(&core));
    assert_eq!(told(&rec), "conv_a:New | conv_a:Server's");
    let _gate = core.transport().gate("PATCH", PATH);
    {
        let mut dropped = pin!(core.edit_session("conv_a", rename("New")));
        assert!(still_pending(dropped.as_mut()));
    }
    assert!(told(&rec) == "conv_a:New | conv_a:Server's" && clean(&core));
}

#[test]
fn link_loss_replays_once_or_reverts_on_unclear_timer_and_non_replayable() {
    let (core, rec) = with_row();
    let live = ConnectionState::Live;
    let q = vec![
        Reply::Fail(offline()),
        Reply::json(200, row("conv_a", "New")),
    ];
    core.transport().enqueue("PATCH", PATH, q);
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
    // AtMostOnce writes never replay even on link loss.
    let p = SessionPatch::Title("Once".into());
    let step = core.begin(&mut lock(&core.state), "conv_a", p, WritePolicy::AtMostOnce);
    let Ok(Step::Send(mut lane)) = step else {
        panic!("recorded")
    };
    let lost = |_| async {
        Err::<(), _>(FailedWrite {
            error: Offline,
            link_lost: true,
        })
    };
    assert!(matches!(run(lane.send(lost)), Err(Offline)));
}

#[test]
fn lane_serializes_supersedes_cancels_and_batches_edits() {
    let (core, _rec) = with_row();
    let api = core.transport();
    let q = [row("conv_a", "One"), row("conv_a", "Three")];
    api.queue_ok("PATCH", PATH, q);
    let gate = api.gate("PATCH", PATH);
    let mut f1 = pin!(core.edit_session("conv_a", rename("One")));
    let mut f2 = pin!(core.edit_session("conv_a", rename("Two")));
    let mut f3 = pin!(core.edit_session("conv_a", rename("Three")));
    assert!(still_pending(f1.as_mut()) && still_pending(f2.as_mut()));
    assert!(still_pending(f3.as_mut()) && run(f2).unwrap().title == "Three");
    let mut arch = pin!(core.edit_session("conv_a", archive(true)));
    assert!(still_pending(arch.as_mut()));
    let un = run(core.edit_session("conv_a", archive(false))).unwrap();
    assert!(!un.is_archived && !run(arch).unwrap().is_archived);
    gate.open();
    run(f1).unwrap();
    let want = [
        json_str(r#"{"title":"One"}"#),
        json_str(r#"{"title":"Three"}"#),
    ];
    assert!(run(f3).unwrap().title == "Three" && api.write_bodies() == want);
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let (pa, pb) = ("/v1/sessions/a", "/v1/sessions/b");
    api.on_ok("PATCH", pa, wire("a", "A", None, true))
        .on("PATCH", pb, 403, "{}");
    let (g_a, g_b) = (api.gate("PATCH", pa), api.gate("PATCH", pb));
    cache_row(&core, &row("a", "A"));
    cache_row(&core, &row("b", "B"));
    let ro = r#"{"id":"d","title":"D","status":"idle","created_at":1,"permission_level":1}"#;
    cache_row(&core, ro);
    let rec = record(&core);
    let edits = ["a", "b", "d"]
        .map(|id| (id.to_owned(), archive(true)))
        .to_vec();
    let mut batch = pin!(core.edit_sessions(edits));
    assert!(still_pending(batch.as_mut()) && told(&rec) == "a:A archived, b:B archived");
    g_a.open();
    g_b.open();
    let res = run(batch);
    assert!(res[0].as_ref().is_ok_and(|r| r.is_archived));
    assert!(res[1] == Err(ReadOnly) && res[2] == Err(ReadOnly));
    assert_eq!(told(&rec), "Hold timer | a:A archived | b:B");
}

#[test]
fn link_down_disconnect_and_removal_end_in_flight_writes() {
    let (core, _rec) = with_row();
    core.transport().on_ok("PATCH", PATH, row("conv_a", "New"));
    let down = ConnectionState::Reconnecting {
        reason: LinkError::EndOfStream,
        failures: 1,
        delay_ms: 0,
    };
    core.updates_link_changed(&down);
    let e = run(core.edit_session("conv_a", rename("New")));
    assert!(e == Err(Offline) && run(core.delete_session("conv_a")) == Err(Offline));
    core.updates_link_changed(&ConnectionState::Live);
    run(core.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    cache_row(&core, &row("conv_a", "Old"));
    let gate = core.transport().gate("PATCH", PATH);
    let mut in_flight = pin!(core.edit_session("conv_a", rename("New")));
    let mut queued = pin!(core.edit_session("conv_a", pin_at(5)));
    assert!(still_pending(in_flight.as_mut()) && still_pending(queued.as_mut()));
    core.disconnect();
    gate.open();
    assert!(matches!(run(in_flight), Err(DeliveryUncertain { .. })));
    assert!(run(queued) == Err(NotConnected) && clean(&core));
    let (core, _rec) = with_row();
    let gate = core.transport().gate("PATCH", PATH);
    let mut edit = pin!(core.edit_session("conv_a", rename("New")));
    let mut behind = pin!(core.edit_session("conv_a", pin_at(5)));
    assert!(still_pending(edit.as_mut()) && still_pending(behind.as_mut()));
    core.remove_sessions(&["conv_a".into()]);
    assert!(matches!(run(behind), Err(SessionNotFound { .. })));
    gate.open();
    assert!(matches!(run(edit), Err(SessionNotFound { .. })));
}

#[test]
fn delete_pin_move_and_mute_reindex_hold() {
    let (core, rec) = with_row();
    let q = vec![Reply::Fail(offline()), Reply::json(404, "{}")];
    core.transport().enqueue("DELETE", PATH, q);
    core.updates_link_changed(&ConnectionState::Live);
    let mut del = pin!(core.delete_session("conv_a"));
    assert!(still_pending(del.as_mut()) && told(&rec) == "removed conv_a | Unclear timer");
    core.updates_link_changed(&ConnectionState::Live);
    run(del).unwrap();
    assert_eq!(core.cached_summary("conv_a"), None);
    let (core, rec) = with_row();
    core.transport().on("DELETE", PATH, 403, "{}");
    let err = run(core.delete_session("conv_a"));
    assert!(err == Err(ReadOnly) && told(&rec) == "removed conv_a | conv_a:Old");
    assert!(core.cached_summary("conv_a").is_some());
    let core = connected(RouteTransport::local());
    core.transport().on("PATCH", "/v1/sessions/p2", 403, "{}");
    for (id, stamp) in [("p0", "1"), ("p1", "1"), ("p2", "5")] {
        cache_row(&core, &wire(id, id, Some(stamp), false));
    }
    let rec = record(&core);
    let err = run(core.move_pin("p2", "p1", 0));
    let want = "p2:p2 pin=2, p1:p1 pin=3 | p2:p2 pin=5 | p1:p1 pin=1";
    assert!(err == Err(ReadOnly) && told(&rec) == want);
    assert_eq!(lines_after_connect(&core), ["PATCH /v1/sessions/p2"]);
    let core = connected(RouteTransport::local());
    let m_on = r#"{"id":"conv_a","title":"Old","status":"idle","created_at":1,"permission_level":1,"labels":{"omnigent.muted":"1"}}"#;
    let m_off = r#"{"id":"conv_a","title":"Old","status":"idle","created_at":1,"permission_level":1,"labels":{}}"#;
    core.transport().on_ok("PATCH", PATH, m_on);
    cache_row(&core, m_off);
    let rec = record(&core);
    let muted = run(core.edit_session("conv_a", SessionChange::Muted(true))).unwrap();
    assert!(muted.is_muted);
    let hold = timer(&rec);
    assert_eq!(hold.kind, ReindexHold);
    rec.take();
    cache_row(&core, m_on);
    cache_row(&core, m_off);
    assert!(core.shown_summaries(&["conv_a".into()])[0].is_muted);
    core.intent_timer_elapsed(hold);
    let inv = |e: &ClientEvent| matches!(e, ClientEvent::InventoryInvalidated);
    assert!(rec.take().iter().any(inv));
}
