//! Family writes: refused member edits, representative pin/move, bulk moves, promotion,
//! pin order, project rename/delete, and nest moves.

use std::sync::Arc;

use serde_json::{Value, json};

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

type Core = ClientCore<RouteTransport>;
const GONE: &str = r#"{"error":{"code":"not_found","message":"gone"}}"#;

fn frow(id: &str, rep: &str, extra: &str) -> Value {
    let raw = format!(
        r#"{{"id":"{id}","status":"idle","created_at":1,"updated_at":2,"permission_level":4,"project_id":"p_old","labels":{{}},"family":{{"id":"lead","representative_id":"{rep}","pinned":false}}}}"#
    );
    merge(json_str(&raw), &json_str(extra))
}
fn srow(extra: &str) -> Value {
    let raw = r#"{"id":"solo","status":"idle","created_at":1,"updated_at":2,"permission_level":4,"labels":{}}"#;
    merge(json_str(raw), &json_str(extra))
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
    let rows = vec![
        frow("lead", "lead", "{}"),
        frow("peer", "lead", "{}"),
        srow("{}"),
    ];
    core.apply_session_rows(rows).unwrap();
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
    let pin = Pinned {
        pinned: true,
        at_ms: 5,
    };
    let stamped = PinnedAt(PinStamp::new(5.0).unwrap());
    for change in [pin, stamped, proj("p_new"), Project(None)] {
        assert_eq!(run(core.edit_session("peer", change)), Err(refusal()));
    }
    assert_eq!(run(core.move_pin("peer", "solo", 9)), Err(refusal()));
    let peer = core.cached_summary("peer");
    assert!(edit_request("peer", Title("Renamed".into()), peer.as_ref()).is_ok());
    core.apply_session_rows(vec![srow(r#"{"permission_level":1}"#)])
        .unwrap();
    assert_eq!(run(core.move_to_nest("solo", Some("lead"))), Err(ReadOnly));

    let (core, rec) = family_core();
    let api = core.transport();
    let pinned = r#"{"id":"lead","representative_id":"lead","pinned":true,"pinned_at":"5"}"#;
    ok_f(
        api,
        "PATCH",
        "lead",
        "lead",
        &format!(r#"{{"labels":{{"omnigent.pinned":"5"}},"family":{pinned}}}"#),
    );
    ok_f(
        api,
        "GET",
        "peer",
        "lead",
        &format!(r#"{{"family":{pinned}}}"#),
    );
    let peer_before = core.cached_summary("peer").unwrap();
    assert!(
        run(core.edit_session(
            "lead",
            Pinned {
                pinned: true,
                at_ms: 5
            }
        ))
        .unwrap()
        .is_pinned
    );
    let shown = &changed_rows(&rec)[0][0];
    assert!(shown.is_pinned && shows_pinned(&peer_before, Some(shown)));
    assert_eq!(line_str(&core), "PATCH lead, GET peer");
    assert!(core.cached_summary("peer").unwrap().family.unwrap().pinned);

    let fam = SessionFamily {
        id: "lead".into(),
        representative_id: Some("lead".into()),
        representative_title: None,
        pinned: false,
        pinned_at: None,
    };
    let mut row = SessionSummary::new("lead", "Lead", "");
    row.family = Some(fam);
    SessionPatch::Pin(Some("7".into())).apply(&mut row);
    assert!(row.is_pinned && row.family.as_ref().unwrap().pinned);
    SessionPatch::Pin(None).apply(&mut row);
    assert!(!row.is_pinned && !row.family.unwrap().pinned);
}

#[test]
fn moving_and_bulk_moving_reconcile_dedup_and_roll_back() {
    let moved = r#"{"project_id":"p_new"}"#;
    let (core, rec) = family_core();
    let api = core.transport();
    ok_f(api, "PATCH", "lead", "lead", moved);
    ok_f(api, "GET", "peer", "lead", moved);
    api.on("GET", "/v1/sessions/gone", 404, GONE);
    core.apply_session_rows(vec![frow("gone", "lead", "{}")])
        .unwrap();
    rec.take();
    run(core.edit_session("lead", proj("p_new"))).unwrap();
    let ch = changed_rows(&rec);
    assert_eq!(project_of(&ch[0], "peer").as_deref(), Some("p_new"));
    assert!(core.cached_summary("gone").is_none());

    let (core, rec) = family_core();
    core.transport().on(
        "PATCH",
        "/v1/sessions/lead",
        409,
        r#"{"error":{"code":"conflict","message":"changed"}}"#,
    );
    assert!(run(core.edit_session("lead", proj("p_new"))).is_err());
    let ch = changed_rows(&rec);
    assert_eq!(
        ch.iter()
            .rev()
            .find_map(|r| project_of(r, "peer"))
            .as_deref(),
        Some("p_old")
    );

    let (core, _) = family_core();
    let api = core.transport();
    ok_f(api, "PATCH", "lead", "lead", moved);
    api.on_ok("PATCH", "/v1/sessions/solo", srow(moved).to_string());
    ok_f(api, "GET", "peer", "lead", moved);
    let batch = |ids: &[&str], p: &str| ids.iter().map(|&id| (id.into(), proj(p))).collect();
    let res = run(core.edit_sessions(batch(&["peer", "lead", "solo"], "p_new")));
    assert!(
        res.iter()
            .all(|r| r.as_ref().unwrap().project_id.as_deref() == Some("p_new"))
    );
    assert_eq!(
        api.write_paths(),
        ["/v1/sessions/lead", "/v1/sessions/solo"]
    );
    assert_eq!(
        run(core.edit_sessions(batch(&["peer", "solo"], "p_other"))),
        [Err(refusal()), Err(refusal())]
    );

    let (core, _) = family_core();
    let api = core.transport();
    ok_f(api, "PATCH", "lead", "lead", moved);
    api.on("GET", "/v1/sessions/peer", 404, GONE);
    let gone = run(core.edit_sessions(batch(&["peer", "lead"], "p_new")));
    assert!(
        gone[1].is_ok()
            && gone[0]
                == Err(SessionNotFound {
                    session_id: "peer".into()
                })
    );
}

#[test]
fn archive_delete_pin_order_nest_and_project_ops() {
    let (core, _) = family_core();
    let api = core.transport();
    ok_f(api, "PATCH", "lead", "peer", r#"{"archived":true}"#);
    ok_f(api, "GET", "peer", "peer", "{}");
    api.on_ok("DELETE", "/v1/sessions/lead", "{}");
    let arch = Archived {
        archived: true,
        delete_worktree: false,
    };
    assert!(
        run(core.edit_session("lead", arch))
            .unwrap()
            .is_nested_member()
    );
    assert!(!core.cached_summary("peer").unwrap().is_nested_member());
    run(core.delete_session("lead")).unwrap();
    assert_eq!(
        line_str(&core),
        "PATCH lead, GET peer, DELETE lead, GET peer"
    );

    let (core, _) = family_core();
    let api = core.transport();
    ok_f(api, "PATCH", "solo", "lead", "{}");
    ok_f(api, "GET", "lead", "lead", "{}");
    ok_f(api, "GET", "peer", "lead", "{}");
    assert_eq!(
        run(core.move_to_nest("solo", Some("lead")))
            .unwrap()
            .family
            .unwrap()
            .id,
        "lead"
    );
    assert_eq!(
        api.write_bodies(),
        [json_str(r#"{"nest_source_id":"lead"}"#)]
    );

    let folder = ProjectSummary {
        id: Some("p_old".into()),
        name: "Work".into(),
        icon: None,
        muted: false,
    };
    let page = |rows: &[Value]| json!({"data": rows, "has_more": false}).to_string();
    let core = connected(RouteTransport::local());
    let api = core.transport();
    api.ok(
        "/v1/sessions",
        page(&[
            frow("peer", "lead", "{}"),
            frow("lead", "lead", "{}"),
            srow("{}"),
        ]),
    );
    ok_f(api, "PATCH", "lead", "lead", r#"{"archived":true}"#);
    ok_f(api, "PATCH", "peer", "lead", r#"{"archived":true}"#);
    api.on("PATCH", "/v1/sessions/solo", 403, "{}");
    assert!(run(core.delete_project(&folder)).is_err());
    let unfile = json_str(r#"{"archived":true,"project_id":"","labels":{"omni_project":""}}"#);
    let sent: Vec<_> = api
        .writes()
        .iter()
        .map(|r| (path_of(r), body_json(r)))
        .collect();
    assert_eq!(
        sent,
        [
            ("/v1/sessions/lead".into(), unfile.clone()),
            ("/v1/sessions/solo".into(), unfile),
            ("/v1/sessions/peer".into(), json_str(r#"{"archived":true}"#)),
        ]
    );
    let core = connected(RouteTransport::local());
    core.transport()
        .ok("/v1/sessions", page(&[frow("orphan", "elsewhere", "{}")]));
    let reason = REPRESENTATIVE_UNAVAILABLE.to_owned();
    assert_eq!(
        run(core.delete_project(&folder)),
        Err(InvalidInput { reason })
    );
}
