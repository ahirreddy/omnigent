//! Family writes: refused member edits, representative pin/move, bulk moves, promotion,
//! pin order, project rename/delete, and nest moves.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::super::SessionError::{self, InvalidInput, ReadOnly, SessionNotFound};
use super::super::pin_order::PinStamp;
use super::super::projects::{ProjectSummary, REPRESENTATIVE_UNAVAILABLE};
use super::super::sessions::SessionChange::{Archived, Pinned, PinnedAt, Project, Title};
use super::super::sessions::{SessionChange, SessionSummary, edit_request};
use super::super::test_support::{
    Recorder, RouteTransport, body_json, connected, json_str, lines_after_connect, merge, path_of,
    record, run,
};
use super::super::{ClientCore, ClientEvent};
use crate::intents::SessionPatch;
use crate::session_families::{NESTED_MEMBER_EDIT_REFUSAL, SessionFamily, shows_pinned};
use crate::testing::{asserts, eqs};
use serde_json::{Value, json};
use std::sync::Arc;
type Core = ClientCore<RouteTransport>;
const GONE: &str = r#"{"error":{"code":"not_found","message":"gone"}}"#;
fn frow(id: &str, rep: &str, extra: &str) -> Value {
    merge(
        json_str(&format!(
            r#"{{"id":"{id}","status":"idle","created_at":1,"updated_at":2,"permission_level":4,"project_id":"p_old","labels":{{}},"family":{{"id":"lead","representative_id":"{rep}","pinned":false}}}}"#
        )),
        &json_str(extra),
    )
}
fn srow(extra: &str) -> Value {
    merge(
        json_str(
            r#"{"id":"solo","status":"idle","created_at":1,"updated_at":2,"permission_level":4,"labels":{}}"#,
        ),
        &json_str(extra),
    )
}
fn ok_f(api: &RouteTransport, method: &str, id: &str, rep: &str, extra: &str) {
    api.on_ok(
        method,
        &format!("/v1/sessions/{id}"),
        frow(id, rep, extra).to_string(),
    );
}
fn line_str(core: &Core) -> String {
    lines_after_connect(core)
        .join(", ")
        .replace("/v1/sessions/", "")
}
fn family_core() -> (Core, Arc<Recorder>) {
    let core = connected(RouteTransport::local());
    core.apply_session_rows(vec![
        frow("lead", "lead", "{}"),
        frow("peer", "lead", "{}"),
        srow("{}"),
    ])
    .unwrap();
    let rec = record(&core);
    (core, rec)
}
fn refusal() -> SessionError {
    InvalidInput {
        reason: NESTED_MEMBER_EDIT_REFUSAL.to_owned(),
    }
}
fn proj(id: &str) -> SessionChange {
    Project(Some(id.to_owned()))
}
fn changed_rows(rec: &Recorder) -> Vec<Vec<SessionSummary>> {
    rec.take()
        .into_iter()
        .filter_map(|e| match e {
            ClientEvent::SessionsChanged { sessions } => Some(sessions),
            _ => None,
        })
        .collect()
}
fn project_of(rows: &[SessionSummary], id: &str) -> Option<String> {
    rows.iter()
        .find(|r| r.id == id)
        .and_then(|r| r.project_id.clone())
}

#[test]
fn nested_member_guards_and_pinning_reconciliation() {
    let (core, _) = family_core();
    for change in [
        Pinned {
            pinned: true,
            at_ms: 5,
        },
        PinnedAt(PinStamp::new(5.0).unwrap()),
        proj("p_new"),
        Project(None),
    ] {
        assert_eq!(run(core.edit_session("peer", change)), Err(refusal()));
    }
    let mv_pin = run(core.move_pin("peer", "solo", 9));
    let peer = core.cached_summary("peer");
    core.apply_session_rows(vec![srow(r#"{"permission_level":1}"#)])
        .unwrap();
    let (c2, rec) = family_core();
    let pinned = r#"{"id":"lead","representative_id":"lead","pinned":true,"pinned_at":"5"}"#;
    ok_f(
        c2.transport(),
        "PATCH",
        "lead",
        "lead",
        &format!(r#"{{"labels":{{"omnigent.pinned":"5"}},"family":{pinned}}}"#),
    );
    ok_f(
        c2.transport(),
        "GET",
        "peer",
        "lead",
        &format!(r#"{{"family":{pinned}}}"#),
    );
    let peer_before = c2.cached_summary("peer").unwrap();
    let lead_pin = run(c2.edit_session(
        "lead",
        Pinned {
            pinned: true,
            at_ms: 5,
        },
    ))
    .unwrap()
    .is_pinned;
    let shown = &changed_rows(&rec)[0][0];
    let mut row = SessionSummary::new("lead", "Lead", "");
    row.family = Some(SessionFamily {
        id: "lead".into(),
        representative_id: Some("lead".into()),
        representative_title: None,
        pinned: false,
        pinned_at: None,
    });
    SessionPatch::Pin(Some("7".into())).apply(&mut row);
    let (p_on, f_on) = (row.is_pinned, row.family.as_ref().unwrap().pinned);
    SessionPatch::Pin(None).apply(&mut row);
    asserts! {
        edit_request("peer", Title("Renamed".into()), peer.as_ref()).is_ok();
        lead_pin; shown.is_pinned; shows_pinned(&peer_before, Some(shown));
        c2.cached_summary("peer").unwrap().family.unwrap().pinned; p_on; f_on; !row.is_pinned; !row.family.unwrap().pinned;
    }
    eqs! {
        (mv_pin, run(core.move_to_nest("solo", Some("lead")))) => (Err(refusal()), Err(ReadOnly));
        line_str(&c2) => "PATCH lead, GET peer";
    }
}

#[test]
fn moving_and_bulk_moving_reconcile_dedup_and_roll_back() {
    let moved = r#"{"project_id":"p_new"}"#;
    let (c1, r1) = family_core();
    ok_f(c1.transport(), "PATCH", "lead", "lead", moved);
    ok_f(c1.transport(), "GET", "peer", "lead", moved);
    c1.transport().on("GET", "/v1/sessions/gone", 404, GONE);
    c1.apply_session_rows(vec![frow("gone", "lead", "{}")])
        .unwrap();
    r1.take();
    run(c1.edit_session("lead", proj("p_new"))).unwrap();
    let ch1 = changed_rows(&r1);
    let (c2, r2) = family_core();
    c2.transport().on(
        "PATCH",
        "/v1/sessions/lead",
        409,
        r#"{"error":{"code":"conflict","message":"changed"}}"#,
    );
    let err409 = run(c2.edit_session("lead", proj("p_new")));
    let ch2 = changed_rows(&r2);
    let (c3, _) = family_core();
    ok_f(c3.transport(), "PATCH", "lead", "lead", moved);
    c3.transport()
        .on_ok("PATCH", "/v1/sessions/solo", srow(moved).to_string());
    ok_f(c3.transport(), "GET", "peer", "lead", moved);
    let batch = |ids: &[&str], p: &str| ids.iter().map(|&id| (id.into(), proj(p))).collect();
    let res = run(c3.edit_sessions(batch(&["peer", "lead", "solo"], "p_new")));
    let (c4, _) = family_core();
    ok_f(c4.transport(), "PATCH", "lead", "lead", moved);
    c4.transport().on("GET", "/v1/sessions/peer", 404, GONE);
    let gone = run(c4.edit_sessions(batch(&["peer", "lead"], "p_new")));
    asserts! { c1.cached_summary("gone").is_none(); err409.is_err(); res.iter().all(|r| r.as_ref().unwrap().project_id.as_deref() == Some("p_new")); gone[1].is_ok(); }
    eqs! {
        (project_of(&ch1[0], "peer").as_deref(), ch2.iter().rev().find_map(|r| project_of(r, "peer")).as_deref()) => (Some("p_new"), Some("p_old"));
        c3.transport().write_paths() => ["/v1/sessions/lead", "/v1/sessions/solo"];
        (run(c3.edit_sessions(batch(&["peer", "solo"], "p_other"))), gone[0].clone()) => (vec![Err(refusal()), Err(refusal())], Err(SessionNotFound { session_id: "peer".into() }));
    }
}

#[test]
fn archive_delete_pin_order_nest_and_project_ops() {
    let (c1, _) = family_core();
    ok_f(
        c1.transport(),
        "PATCH",
        "lead",
        "peer",
        r#"{"archived":true}"#,
    );
    ok_f(c1.transport(), "GET", "peer", "peer", "{}");
    c1.transport().on_ok("DELETE", "/v1/sessions/lead", "{}");
    let arch_nested = run(c1.edit_session(
        "lead",
        Archived {
            archived: true,
            delete_worktree: false,
        },
    ))
    .unwrap()
    .is_nested_member();
    let peer_nested = c1.cached_summary("peer").unwrap().is_nested_member();
    run(c1.delete_session("lead")).unwrap();
    let (c2, _) = family_core();
    ok_f(c2.transport(), "PATCH", "solo", "lead", "{}");
    ok_f(c2.transport(), "GET", "lead", "lead", "{}");
    ok_f(c2.transport(), "GET", "peer", "lead", "{}");
    let nested_id = run(c2.move_to_nest("solo", Some("lead")))
        .unwrap()
        .family
        .unwrap()
        .id;
    let folder = ProjectSummary {
        id: Some("p_old".into()),
        name: "Work".into(),
        icon: None,
        muted: false,
    };
    let page = |rows: &[Value]| json!({"data": rows, "has_more": false}).to_string();
    let c3 = connected(RouteTransport::local());
    let api3 = c3.transport();
    api3.ok(
        "/v1/sessions",
        page(&[
            frow("peer", "lead", "{}"),
            frow("lead", "lead", "{}"),
            srow("{}"),
        ]),
    );
    ok_f(api3, "PATCH", "lead", "lead", r#"{"archived":true}"#);
    ok_f(api3, "PATCH", "peer", "lead", r#"{"archived":true}"#);
    api3.on("PATCH", "/v1/sessions/solo", 403, "{}");
    let del_err = run(c3.delete_project(&folder));
    let unfile = json_str(r#"{"archived":true,"project_id":"","labels":{"omni_project":""}}"#);
    let sent: Vec<_> = api3
        .writes()
        .iter()
        .map(|r| (path_of(r), body_json(r)))
        .collect();
    let c4 = connected(RouteTransport::local());
    c4.transport()
        .ok("/v1/sessions", page(&[frow("orphan", "elsewhere", "{}")]));
    asserts! { arch_nested; !peer_nested; del_err.is_err(); }
    eqs! {
        (line_str(&c1).as_str(), nested_id.as_str(), c2.transport().write_bodies()) => ("PATCH lead, GET peer, DELETE lead, GET peer", "lead", vec![json_str(r#"{"nest_source_id":"lead"}"#)]);
        sent => [("/v1/sessions/lead".into(), unfile.clone()), ("/v1/sessions/solo".into(), unfile), ("/v1/sessions/peer".into(), json_str(r#"{"archived":true}"#))];
        run(c4.delete_project(&folder)) => Err(InvalidInput { reason: REPRESENTATIVE_UNAVAILABLE.to_owned() });
    }
}
