//! Family writes end to end over a scripted transport: refused member edits, representative
//! pin/move with optimistic list updates, bulk moves, promotion after archive/delete, pin order,
//! project rename/delete, and nest moves.

use std::sync::Arc;

use serde_json::{Value, json};

use super::super::SessionError::{
    self, InvalidIdentifier, InvalidInput, ReadOnly, SessionNotFound,
};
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
    let get = |e| match e {
        ClientEvent::SessionsChanged { sessions } => Some(sessions),
        _ => None,
    };
    rec.take().into_iter().filter_map(get).collect()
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
    let peer = core.cached_summary("peer");
    assert_eq!(run(core.move_pin("peer", "solo", 9)), Err(refusal()));
    assert!(edit_request("peer", Title("Renamed".into()), peer.as_ref()).is_ok());
    core.apply_session_rows(vec![srow(r#"{"permission_level":1}"#)])
        .unwrap();
    assert_eq!(run(core.move_to_nest("solo", Some("lead"))), Err(ReadOnly));
    let bad = run(core.move_to_nest("bad id", None));
    assert!(matches!(bad, Err(InvalidIdentifier { .. })));
    assert_eq!(lines_after_connect(&core).len(), 0);
    let (core, rec) = family_core();
    let api = core.transport();
    let pinned = r#"{"id":"lead","representative_id":"lead","pinned":true,"pinned_at":"5"}"#;
    let lead_ex = format!(r#"{{"labels":{{"omnigent.pinned":"5"}},"family":{pinned}}}"#);
    let peer_ex = format!(r#"{{"family":{pinned}}}"#);
    ok_f(api, "PATCH", "lead", "lead", &lead_ex);
    ok_f(api, "GET", "peer", "lead", &peer_ex);
    let peer_before = core.cached_summary("peer").unwrap();
    let ch = Pinned {
        pinned: true,
        at_ms: 5,
    };
    assert!(run(core.edit_session("lead", ch)).unwrap().is_pinned);
    let shown = &changed_rows(&rec)[0][0];
    assert!(shown.is_pinned && shown.family.as_ref().unwrap().pinned);
    let was = peer_before.family.as_ref().unwrap().pinned;
    assert!(!was && shows_pinned(&peer_before, Some(shown)));
    assert_eq!(line_str(&core), "PATCH lead, GET peer");
    let peer = core.cached_summary("peer").unwrap();
    assert!(peer.family.unwrap().pinned && !peer.is_pinned);
    let fam = SessionFamily {
        id: "lead".into(),
        representative_id: Some("lead".into()),
        representative_title: None,
        pinned: false,
        pinned_at: None,
    };
    let mut rep = SessionSummary::new("lead", "Lead", "");
    rep.family = Some(fam);
    let mut row = rep.clone();
    SessionPatch::Pin(Some("7".into())).apply(&mut row);
    assert!(row.is_pinned && row.family.as_ref().unwrap().pinned);
    SessionPatch::Pin(None).apply(&mut row);
    assert!(!row.is_pinned && !row.family.unwrap().pinned);
    let mut member = SessionSummary {
        id: "peer".into(),
        ..rep
    };
    SessionPatch::Pin(Some("7".into())).apply(&mut member);
    assert!(!member.family.unwrap().pinned);
}

#[test]
fn moving_and_bulk_moving_reconcile_dedup_and_roll_back() {
    let moved = r#"{"project_id":"p_new"}"#;
    let (core, rec) = family_core();
    let api = core.transport();
    ok_f(api, "PATCH", "lead", "lead", moved);
    ok_f(api, "GET", "peer", "lead", moved);
    api.on("GET", "/v1/sessions/gone", 404, GONE)
        .on("GET", "/v1/sessions/broken", 500, "{}");
    core.apply_session_rows(vec![
        frow("gone", "lead", "{}"),
        frow("broken", "lead", "{}"),
    ])
    .unwrap();
    rec.take();
    run(core.edit_session("lead", proj("p_new"))).unwrap();
    let ch = changed_rows(&rec);
    for id in ["lead", "peer", "gone", "broken"] {
        assert_eq!(project_of(&ch[0], id).as_deref(), Some("p_new"), "{id}");
    }
    assert_eq!(
        core.cached_summary("peer").unwrap().project_id.as_deref(),
        Some("p_new")
    );
    assert!(core.cached_summary("gone").is_none());
    let broken = ch.iter().rev().find_map(|r| project_of(r, "broken"));
    assert_eq!(broken.as_deref(), Some("p_new"));
    let (core, rec) = family_core();
    let conflict = r#"{"error":{"code":"conflict","message":"Session family changed"}}"#;
    core.transport()
        .on("PATCH", "/v1/sessions/lead", 409, conflict);
    assert!(run(core.edit_session("lead", proj("p_new"))).is_err());
    let ch = changed_rows(&rec);
    assert_eq!(project_of(&ch[0], "peer").as_deref(), Some("p_new"));
    let rev = ch.iter().rev().find_map(|r| project_of(r, "peer"));
    assert!(rev.as_deref() == Some("p_old") && !line_str(&core).contains("GET peer"));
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
        api.write_paths().join(" "),
        "/v1/sessions/lead /v1/sessions/solo"
    );
    let before = api.taken().len();
    let denied = run(core.edit_sessions(batch(&["peer", "solo"], "p_other")));
    assert!(denied == [Err(refusal()), Err(refusal())] && api.taken().len() == before);
    let (core, _) = family_core();
    let api = core.transport();
    let q = [
        (500, "{}".into()),
        (200, frow("lead", "lead", moved).to_string()),
    ];
    api.queue("PATCH", "/v1/sessions/lead", q)
        .on("GET", "/v1/sessions/peer", 404, GONE);
    let failed = run(core.edit_sessions(batch(&["peer", "lead"], "p_new")));
    assert!(failed[1].is_err() && failed[0] == failed[1]);
    let gone = run(core.edit_sessions(batch(&["peer", "lead"], "p_new")));
    let nf = SessionNotFound {
        session_id: "peer".into(),
    };
    assert!(gone[1].is_ok() && gone[0] == Err(nf));
}

#[test]
fn archive_delete_pin_order_and_nest_moves_reconcile_family_state() {
    let (core, _) = family_core();
    let api = core.transport();
    ok_f(api, "PATCH", "lead", "peer", r#"{"archived":true}"#);
    ok_f(api, "GET", "peer", "peer", "{}");
    api.on_ok("DELETE", "/v1/sessions/lead", "{}")
        .on_ok("DELETE", "/v1/sessions/solo", "{}");
    let arch = Archived {
        archived: true,
        delete_worktree: false,
    };
    let archived = run(core.edit_session("lead", arch)).unwrap();
    assert!(archived.is_nested_member());
    assert!(!core.cached_summary("peer").unwrap().is_nested_member());
    run(core.delete_session("lead")).unwrap();
    run(core.delete_session("solo")).unwrap();
    let want = "PATCH lead, GET peer, DELETE lead, GET peer, DELETE solo";
    assert_eq!(line_str(&core), want);
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let p19 = r#"{"labels":{"omnigent.pinned":"19"}}"#;
    ok_f(api, "PATCH", "lead", "lead", p19);
    ok_f(api, "GET", "peer", "lead", "{}");
    let pf = r#"{"id":"lead","representative_id":"lead","pinned":true,"pinned_at":"30"}"#;
    let ex = |p| format!(r#"{{"labels":{{"omnigent.pinned":"{p}"}},"family":{pf}}}"#);
    let r3 = srow(r#"{"labels":{"omnigent.pinned":"20"}}"#);
    let seed = vec![
        frow("lead", "lead", &ex("30")),
        frow("peer", "lead", &ex("15")),
        r3,
    ];
    core.apply_session_rows(seed).unwrap();
    run(core.set_pin_order(&["lead".into(), "solo".into()], 99)).unwrap();
    assert_eq!(line_str(&core), "PATCH lead, GET peer");
    assert_eq!(api.last_body(), json_str(p19));
    let (core, _) = family_core();
    let api = core.transport();
    ok_f(api, "PATCH", "solo", "lead", "{}");
    ok_f(api, "GET", "lead", "lead", "{}");
    ok_f(api, "GET", "peer", "lead", "{}");
    let joined = run(core.move_to_nest("solo", Some("lead"))).unwrap();
    assert_eq!(joined.family.unwrap().id, "lead");
    let mut lines = lines_after_connect(&core);
    lines.sort();
    let joined = lines.join(", ").replace("/v1/sessions/", "");
    assert_eq!(joined, "GET lead, GET peer, PATCH solo");
    let b = json_str(r#"{"nest_source_id":"lead"}"#);
    assert_eq!(api.write_bodies(), [b]);
    let (core, _) = family_core();
    let api = core.transport();
    let left_row = srow(r#"{"id":"peer","family":null}"#).to_string();
    api.on_ok("PATCH", "/v1/sessions/peer", left_row);
    ok_f(api, "GET", "lead", "lead", "{}");
    let left = run(core.move_to_nest("peer", None)).unwrap();
    assert!(left.family.is_none());
    assert_eq!(line_str(&core), "PATCH peer, GET lead");
    assert_eq!(api.write_bodies(), [json_str(r#"{"nest_source_id":null}"#)]);
}

#[test]
fn project_rename_and_delete_preserve_family_ordering() {
    let folder = ProjectSummary {
        id: Some("p_old".into()),
        name: "Work".into(),
        icon: None,
        muted: false,
    };
    let page = |rows: &[Value]| json!({"data": rows, "has_more": false}).to_string();
    let f0 = |id, r| frow(id, r, "{}");
    let (core, _) = family_core();
    let api = core.transport();
    api.ok("/v1/projects/p_old", r#"{"id":"p_old","name":"Renamed"}"#);
    api.ok(
        "/v1/sessions",
        page(&[f0("lead", "lead"), f0("peer", "lead"), srow("{}")]),
    );
    ok_f(api, "PATCH", "lead", "lead", "{}");
    api.on_ok("PATCH", "/v1/sessions/solo", srow("{}").to_string());
    ok_f(api, "GET", "peer", "lead", "{}");
    run(core.rename_project(&folder, "Renamed")).unwrap();
    let got: Vec<_> = lines_after_connect(&core)
        .into_iter()
        .filter(|l| l != "GET /v1/sessions")
        .collect();
    let clean = got.join(", ").replace("/v1/sessions/", "");
    assert_eq!(
        clean,
        "PATCH /v1/projects/p_old, PATCH lead, GET peer, PATCH solo"
    );
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let list = [
        f0("peer", "lead"),
        f0("lead", "lead"),
        f0("orphan", "elsewhere"),
        srow("{}"),
    ];
    api.ok("/v1/sessions", page(&list));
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
    let arch = json_str(r#"{"archived":true}"#);
    let want = [
        ("/v1/sessions/lead".into(), unfile.clone()),
        ("/v1/sessions/solo".into(), unfile),
        ("/v1/sessions/peer".into(), arch),
    ];
    assert_eq!(sent, want);
    let core = connected(RouteTransport::local());
    core.transport()
        .ok("/v1/sessions", page(&[f0("orphan", "elsewhere")]));
    let reason = REPRESENTATIVE_UNAVAILABLE.to_owned();
    assert_eq!(
        run(core.delete_project(&folder)),
        Err(InvalidInput { reason })
    );
    assert_eq!(core.transport().writes(), []);
}
