//! List-row edits: optimistic display, intent-lane ordering, link-loss replay, refusals,
//! deletes, pin moves, and mute reindex holds.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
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
use crate::testing::{asserts, chk, eqs};
use std::pin::pin;
use std::sync::Arc;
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
    format!(
        "{}:{}{}{}",
        s.id,
        s.title,
        s.pin_stamp
            .as_ref()
            .map_or_else(String::new, |v| format!(" pin={v}")),
        if s.is_archived { " archived" } else { "" }
    )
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
    let t1 = told(&rec);
    drop(planned);
    let t2 = told(&rec);
    let mut edit = pin!(core.edit_session("conv_a", rename("New")));
    let (p1, t3) = (still_pending(edit.as_mut()), told(&rec));
    gate.open();
    let title = run(edit).unwrap().title;
    let hold = timer(&rec);
    let t4 = told(&rec);
    cache_row(&core, &wire("conv_a", "Old", Some("7"), false));
    let t5 = told(&rec);
    core.intent_timer_elapsed(hold);
    let (t6, cl1) = (told(&rec), clean(&core));
    rec.take();
    core.transport().on("PATCH", PATH, 403, "{}");
    let (r403, cl2) = (run(core.edit_session("conv_a", rename("X"))), clean(&core));
    let _gate = core.transport().gate("PATCH", PATH);
    {
        let mut dropped = pin!(core.edit_session("conv_a", rename("New")));
        assert!(still_pending(dropped.as_mut()));
    }
    asserts! { p1; cl1; cl2; clean(&core); }
    eqs! {
        (t1.as_str(), t2.as_str(), t3.as_str(), title.as_str()) => ("conv_a:Draft", "conv_a:Old", "conv_a:New", "New");
        (hold.kind, t4.as_str(), t5.as_str(), t6.as_str(), r403) => (Hold, "Hold timer | conv_a:New", "conv_a:New pin=7", "conv_a:Old pin=7", Err(ReadOnly));
    }
}

#[test]
fn link_loss_replay_non_replayable_and_lane_serialization() {
    let live = ConnectionState::Live;
    let (c1, r1) = with_row();
    c1.transport().enqueue(
        "PATCH",
        PATH,
        vec![
            Reply::Fail(offline()),
            Reply::json(200, row("conv_a", "New")),
        ],
    );
    c1.updates_link_changed(&live);
    let mut edit = pin!(c1.edit_session("conv_a", rename("New")));
    assert!(still_pending(edit.as_mut()) && timer(&r1).kind == Unclear);
    c1.updates_link_changed(&live);
    let t_new = run(edit).unwrap().title;
    let (c2, r2) = with_row();
    c2.transport()
        .enqueue("PATCH", PATH, vec![Reply::Fail(offline())]);
    c2.updates_link_changed(&live);
    let mut stuck = pin!(c2.edit_session("conv_a", rename("New")));
    assert!(still_pending(stuck.as_mut()));
    c2.intent_timer_elapsed(timer(&r2));
    let (r_stuck, cl2) = (run(stuck), clean(&c2));
    let Ok(Step::Send(mut lane)) = c2.begin(
        &mut lock(&c2.state),
        "conv_a",
        SessionPatch::Title("Once".into()),
        WritePolicy::AtMostOnce,
    ) else {
        panic!()
    };
    let once_res = run(lane.send(|_| async {
        Err::<(), _>(FailedWrite {
            error: Offline,
            link_lost: true,
        })
    }));
    let (c3, _) = with_row();
    let api = c3.transport();
    api.queue_ok(
        "PATCH",
        PATH,
        [row("conv_a", "One"), row("conv_a", "Three")],
    );
    let gate = api.gate("PATCH", PATH);
    let (mut f1, mut f2, mut f3) = (
        pin!(c3.edit_session("conv_a", rename("One"))),
        pin!(c3.edit_session("conv_a", rename("Two"))),
        pin!(c3.edit_session("conv_a", rename("Three"))),
    );
    asserts! { still_pending(f1.as_mut()); still_pending(f2.as_mut()); still_pending(f3.as_mut()); }
    let t_f2 = run(f2).unwrap().title;
    let mut arch = pin!(c3.edit_session("conv_a", archive(true)));
    assert!(still_pending(arch.as_mut()));
    let (a_off, a_done) = (
        run(c3.edit_session("conv_a", archive(false)))
            .unwrap()
            .is_archived,
        run(arch).unwrap().is_archived,
    );
    gate.open();
    run(f1).unwrap();
    asserts! { cl2; !a_off; !a_done; }
    chk! { once_res => Err(Offline); }
    eqs! {
        (t_new.as_str(), lines_after_connect(&c1), r_stuck) => ("New", vec![PATCH.to_owned(), PATCH.to_owned()], Err(Transport(offline())));
        (t_f2.as_str(), run(f3).unwrap().title.as_str(), api.write_bodies()) => ("Three", "Three", vec![json_str(r#"{"title":"One"}"#), json_str(r#"{"title":"Three"}"#)]);
    }
}

#[test]
fn link_down_disconnect_removal_delete_pin_move_and_mute_hold() {
    let (c1, _) = with_row();
    c1.updates_link_changed(&ConnectionState::Reconnecting {
        reason: LinkError::EndOfStream,
        failures: 1,
        delay_ms: 0,
    });
    let off_err = run(c1.edit_session("conv_a", rename("New")));
    c1.updates_link_changed(&ConnectionState::Live);
    run(c1.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    cache_row(&c1, &row("conv_a", "Old"));
    let gate = c1.transport().gate("PATCH", PATH);
    let (mut in_flight, mut queued) = (
        pin!(c1.edit_session("conv_a", rename("New"))),
        pin!(c1.edit_session("conv_a", pin_at(5))),
    );
    asserts! { still_pending(in_flight.as_mut()); still_pending(queued.as_mut()); }
    c1.disconnect();
    gate.open();
    let (r_inf, r_q) = (run(in_flight), run(queued));
    let (c2, _) = with_row();
    let g2 = c2.transport().gate("PATCH", PATH);
    let mut edit = pin!(c2.edit_session("conv_a", rename("New")));
    assert!(still_pending(edit.as_mut()));
    c2.remove_sessions(&["conv_a".into()]);
    g2.open();
    let (c3, r3) = with_row();
    c3.transport().enqueue(
        "DELETE",
        PATH,
        vec![Reply::Fail(offline()), Reply::json(404, "{}")],
    );
    c3.updates_link_changed(&ConnectionState::Live);
    let mut del = pin!(c3.delete_session("conv_a"));
    assert!(still_pending(del.as_mut()) && told(&r3) == "removed conv_a | Unclear timer");
    c3.updates_link_changed(&ConnectionState::Live);
    run(del).unwrap();
    let cm = connected(RouteTransport::local());
    let (m_on, m_off) = (
        r#"{"id":"conv_a","title":"Old","status":"idle","created_at":1,"permission_level":1,"labels":{"omnigent.muted":"1"}}"#,
        r#"{"id":"conv_a","title":"Old","status":"idle","created_at":1,"permission_level":1,"labels":{}}"#,
    );
    cm.transport().on_ok("PATCH", PATH, m_on);
    cache_row(&cm, m_off);
    let rm = record(&cm);
    let muted1 = run(cm.edit_session("conv_a", SessionChange::Muted(true)))
        .unwrap()
        .is_muted;
    let hold = timer(&rm);
    rm.take();
    cache_row(&cm, m_off);
    let muted2 = cm.shown_summaries(&["conv_a".into()])[0].is_muted;
    cm.intent_timer_elapsed(hold);
    asserts! { muted1; muted2; rm.take().iter().any(|e| matches!(e, ClientEvent::InventoryInvalidated)); }
    chk! { r_inf => Err(DeliveryUncertain { .. }); run(edit) => Err(SessionNotFound { .. }); }
    eqs! { (off_err, r_q, c3.cached_summary("conv_a"), hold.kind) => (Err(Offline), Err(NotConnected), None, ReindexHold); }
}
