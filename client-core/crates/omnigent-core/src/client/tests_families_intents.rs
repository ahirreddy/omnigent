//! Session families, family edits, pin ordering, and optimistic intent-lane tests.

use super::families::{BatchRoute::{CarriedBy, Refused, Send}, batch_routes, family_changed_by};
use super::intent_lanes::Step;
use super::lock;
use super::pin_order::{PinOrderWrite, PinStamp, compare, pin_order_writes, pin_sequence_writes, pin_stamp};
use super::projects::{ProjectSummary, REPRESENTATIVE_UNAVAILABLE};
use super::pull_requests::PullRequestStatus;
use super::requests::FailedWrite;
use super::session_search::SearchScope;
use super::sessions::SessionChange::{Archived, Pinned, PinnedAt, Project, Title};
use super::sessions::test_support::summary_of;
use super::sessions::{ListedSessions, SessionChange, SessionSummary, edit_request};
use super::test_support::prelude::*;
use crate::auth::endpoint::ServerEndpoint;
use crate::http::TransportError;
use crate::intents::IntentTimerKind::{Hold, ReindexHold, Unclear};
use crate::intents::{IntentTimer, SessionPatch, WritePolicy};
use crate::realtime::{ConnectionState, LinkError};
use crate::session_families::{NESTED_MEMBER_EDIT_REFUSAL, SessionFamily, shows_pinned};
use crate::session_query::{self, SessionFilter};
use SessionError as E;
use std::pin::pin;
use std::sync::Arc;

type Core = ClientCore<RouteTransport>;
const GONE: &str = r#"{"error":{"code":"not_found","message":"gone"}}"#;
const PIN_NOW: u64 = 1_791_337_307_018;
const CONV_A: &str = "/v1/sessions/conv_a";
const PATCH_A: &str = "PATCH /v1/sessions/conv_a";

fn frow(id: &str, rep: &str, extra: &str) -> Value {
    merge(
        json_str(&format!(
            r#"{{"id":"{id}","status":"idle","created_at":1,"updated_at":2,"permission_level":4,"project_id":"p_old","labels":{{}},"family":{{"id":"lead","representative_id":"{rep}","pinned":false}}}}"#
        )),
        &json_str(extra),
    )
}
fn srow(extra: &str) -> Value {
    merge(json_str(r#"{"id":"solo","status":"idle","created_at":1,"updated_at":2,"permission_level":4,"labels":{}}"#), &json_str(extra))
}
fn ok_f(api: &RouteTransport, method: &str, id: &str, rep: &str, extra: &str) {
    api.on_ok(method, &format!("/v1/sessions/{id}"), frow(id, rep, extra).to_string());
}
fn line_str(core: &Core) -> String { lines_after_connect(core).join(", ").replace("/v1/sessions/", "") }
fn family_core() -> (Core, Arc<Recorder>) {
    let core = core_local();
    core.apply_session_rows(vec![frow("lead", "lead", "{}"), frow("peer", "lead", "{}"), srow("{}")]).unwrap();
    let rec = record(&core);
    (core, rec)
}
fn refusal() -> E { E::InvalidInput { reason: NESTED_MEMBER_EDIT_REFUSAL.to_owned() } }
fn proj(id: &str) -> SessionChange { Project(Some(id.to_owned())) }
fn changed_rows(rec: &Recorder) -> Vec<Vec<SessionSummary>> {
    rec.take().into_iter().filter_map(|e| match e { ClientEvent::SessionsChanged { sessions } => Some(sessions), _ => None }).collect()
}
fn project_of(rows: &[SessionSummary], id: &str) -> Option<String> {
    rows.iter().find(|r| r.id == id).and_then(|r| r.project_id.clone())
}

#[test]
fn expanded_pages_and_family_metadata_updates() {
    const FAMILY_PAGES: &str = "sessions/SessionFamilies--ExpandedPagesAppendMembersAfterTheirBoundary.jsonl";
    const UPDATE_ROWS: &str = "sessions/SessionFamilies--UpdatesRowsReportFamilyOrNull.jsonl";
    let ids = |sessions: &[SessionSummary]| sessions.iter().map(|s| s.id.as_str()).collect::<Vec<_>>().join(" ");
    let update_row = |frame: usize| fixture_lines(UPDATE_ROWS)[frame]["message"]["items"][0].clone();
    let core = core_local();
    core.transport().load(FAMILY_PAGES);
    let first = run(core.listed_page(None, 2, ListedSessions::WithArchived)).unwrap();
    let [solo, lead, peer] = first.sessions.as_slice() else { panic!() };
    let second = run(core.listed_page(Some("conv_lead"), 50, ListedSessions::WithArchived)).unwrap();
    let peer_t = core.cached_summary("conv_peer").unwrap().title;
    let reqs = core.transport().taken();
    let reads: Vec<_> = reqs.iter().filter(|r| path_of(r) == "/v1/sessions").collect();
    let bar = core_ok("/v1/sessions", r#"{"data":[],"has_more":false}"#);
    run(bar.search_sessions("plan", SearchScope::Title, 10)).unwrap();
    let search_exp = query_value(&bar.transport().taken().into_iter().rfind(|r| path_of(r) == "/v1/sessions").unwrap(), "expand_families");
    let apply = |row| core.apply_session_rows(vec![row]).unwrap().pop().unwrap();
    let member = summary_of(&json!({"id": "peer", "family": {"id": "lead", "representative_id": "lead", "pinned": true, "pinned_at": "9"}}), None, true);
    let kept = summary_of(&json!({"id": "peer"}), Some(&member), true);
    let gone = summary_of(&json!({"id": "peer", "family": null}), Some(&member), true);
    let mut row = update_row(0);
    (row["pull_request"], row["labels"]) = (
        json_str(r#"{"url":"https://example.com/acme/app/pull/212","provider":"github","repository":"acme/app","number":212,"state":"MERGED","state_checked_at":1700000000.5,"title":"Ship","provider_display":{"number_prefix":"!","request_name":"merge request"}}"#),
        json!({"omnigent.scheduled_task_origin": "t1", "omnigent.scheduled_task_initial_run": "r1"}),
    );
    let listed = apply(row.clone());
    let pr = listed.pull_request.as_ref().unwrap();
    (row["pull_request"], row["labels"]) = (Value::Null, json!({"omnigent.scheduled_task_origin": "t1"}));
    let cleared = apply(row);
    asserts! {
        first.selected_rows == 2 && first.next_cursor.as_deref() == Some("conv_lead");
        solo.family.is_none() && !lead.is_nested_member() && lead.is_pinned && peer.is_nested_member() && !peer.is_pinned && peer.family == lead.family;
        reads.len() == 2 && reads.iter().all(|r| query_value(r, "expand_families").as_deref() == Some("true"));
        apply(update_row(0)).is_nested_member() && apply(update_row(1)).family.is_none() && kept.family == member.family && gone.family.is_none();
        pr.number == 212 && pr.status == PullRequestStatus::Merged && pr.number_prefix == "!" && listed.is_automation_run;
        cleared.pull_request.is_none() && !cleared.is_automation_run;
    }
    eqs! {
        (ids(&first.sessions).as_str(), ids(&second.sessions).as_str(), peer_t.as_str()) => ("conv_solo conv_lead conv_peer", "conv_peer conv_old conv_lead", "Implementation v2");
        search_exp => None;
    }
}

#[test]
fn family_changed_by_batch_routes_and_refresh_family() {
    let member = |id: &str, rep: &str| {
        let mut s = SessionSummary::new(id, id, "");
        s.family = Some(SessionFamily { id: "lead".into(), representative_id: Some(rep.into()), representative_title: None, pinned: false, pinned_at: None });
        s
    };
    let (lead, peer) = (member("lead", "lead"), member("peer", "lead"));
    let p_ch = proj("p");
    let arch = Archived { archived: true, delete_worktree: false };
    let rows = [lead.clone(), peer.clone(), member("other_peer", "other")];
    let rt = |xs: &[(&str, &SessionChange)]| {
        let v: Vec<_> = xs.iter().map(|&(i, c)| (i.into(), c.clone())).collect();
        batch_routes(&v, |id| rows.iter().find(|r| r.id == id).cloned())
    };
    let core = core_ok("/v1/sessions/peer", frow("peer", "peer", r#"{"title":"Promoted"}"#).to_string());
    core.transport()
        .on("GET", "/v1/sessions/gone", 404, r#"{"error":{"code":"not_found"}}"#)
        .on("GET", "/v1/sessions/broken", 500, "{}");
    let mut seed: Vec<_> = ["lead", "peer", "gone", "broken"].map(|i| frow(i, "lead", "{}")).into();
    seed.push(json!({"id": "solo", "status": "idle", "created_at": 1}));
    core.apply_session_rows(seed).unwrap();
    let events = record(&core);
    let refreshed = run(core.refresh_family("lead", "lead"));
    core.dispatch();
    let evs = events.take();
    asserts! {
        refreshed.len() == 1 && refreshed["peer"].title == "Promoted";
        core.cached_summary("gone").is_none() && core.cached_summary("broken").is_some();
        evs.contains(&ClientEvent::SessionsRemoved { ids: vec!["gone".into()] }) && evs.contains(&ClientEvent::InventoryInvalidated);
        run(core.refresh_family("solo", "solo")).is_empty();
    }
    eqs! {
        (family_changed_by(&p_ch, Some(&lead)).as_deref(), family_changed_by(&p_ch, Some(&peer)), family_changed_by(&arch, Some(&peer)).as_deref()) => (Some("lead"), None, Some("lead"));
        (rt(&[("peer", &p_ch), ("lead", &p_ch), ("solo", &p_ch)]), rt(&[("other_peer", &p_ch), ("solo", &p_ch), ("lead", &arch)])) => (vec![CarriedBy(1), Send, Send], vec![Refused, Refused, Send]);
    }
}

#[test]
fn nested_member_guards_and_pinning_reconciliation() {
    let (core, _) = family_core();
    for change in [Pinned { pinned: true, at_ms: 5 }, PinnedAt(PinStamp::new(5.0).unwrap()), proj("p_new"), Project(None)] {
        assert_eq!(run(core.edit_session("peer", change)), Err(refusal()));
    }
    let mv_pin = run(core.move_pin("peer", "solo", 9));
    let peer = core.cached_summary("peer");
    core.apply_session_rows(vec![srow(r#"{"permission_level":1}"#)]).unwrap();
    let (c2, rec) = family_core();
    let pinned = r#"{"id":"lead","representative_id":"lead","pinned":true,"pinned_at":"5"}"#;
    ok_f(c2.transport(), "PATCH", "lead", "lead", &format!(r#"{{"labels":{{"omnigent.pinned":"5"}},"family":{pinned}}}"#));
    ok_f(c2.transport(), "GET", "peer", "lead", &format!(r#"{{"family":{pinned}}}"#));
    let peer_before = c2.cached_summary("peer").unwrap();
    let lead_pin = run(c2.edit_session("lead", Pinned { pinned: true, at_ms: 5 })).unwrap().is_pinned;
    let shown = &changed_rows(&rec)[0][0];
    let mut row = SessionSummary::new("lead", "Lead", "");
    row.family = Some(SessionFamily { id: "lead".into(), representative_id: Some("lead".into()), representative_title: None, pinned: false, pinned_at: None });
    SessionPatch::Pin(Some("7".into())).apply(&mut row);
    let (p_on, f_on) = (row.is_pinned, row.family.as_ref().unwrap().pinned);
    SessionPatch::Pin(None).apply(&mut row);
    asserts! {
        edit_request("peer", Title("Renamed".into()), peer.as_ref()).is_ok();
        lead_pin; shown.is_pinned; shows_pinned(&peer_before, Some(shown));
        c2.cached_summary("peer").unwrap().family.unwrap().pinned; p_on; f_on; !row.is_pinned; !row.family.unwrap().pinned;
    }
    eqs! {
        (mv_pin, run(core.move_to_nest("solo", Some("lead")))) => (Err(refusal()), Err(E::ReadOnly));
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
    c1.apply_session_rows(vec![frow("gone", "lead", "{}")]).unwrap();
    r1.take();
    run(c1.edit_session("lead", proj("p_new"))).unwrap();
    let ch1 = changed_rows(&r1);
    let (c2, r2) = family_core();
    c2.transport().on("PATCH", "/v1/sessions/lead", 409, r#"{"error":{"code":"conflict","message":"changed"}}"#);
    let err409 = run(c2.edit_session("lead", proj("p_new")));
    let ch2 = changed_rows(&r2);
    let (c3, _) = family_core();
    ok_f(c3.transport(), "PATCH", "lead", "lead", moved);
    c3.transport().on_ok("PATCH", "/v1/sessions/solo", srow(moved).to_string());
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
        (run(c3.edit_sessions(batch(&["peer", "solo"], "p_other"))), gone[0].clone()) => (vec![Err(refusal()), Err(refusal())], Err(E::SessionNotFound { session_id: "peer".into() }));
    }
}

#[test]
fn archive_delete_pin_order_nest_and_project_ops() {
    let (c1, _) = family_core();
    ok_f(c1.transport(), "PATCH", "lead", "peer", r#"{"archived":true}"#);
    ok_f(c1.transport(), "GET", "peer", "peer", "{}");
    c1.transport().on_ok("DELETE", "/v1/sessions/lead", "{}");
    let arch_nested = run(c1.edit_session("lead", Archived { archived: true, delete_worktree: false })).unwrap().is_nested_member();
    let peer_nested = c1.cached_summary("peer").unwrap().is_nested_member();
    run(c1.delete_session("lead")).unwrap();
    let (c2, _) = family_core();
    ok_f(c2.transport(), "PATCH", "solo", "lead", "{}");
    ok_f(c2.transport(), "GET", "lead", "lead", "{}");
    ok_f(c2.transport(), "GET", "peer", "lead", "{}");
    let nested_id = run(c2.move_to_nest("solo", Some("lead"))).unwrap().family.unwrap().id;
    let folder = ProjectSummary { id: Some("p_old".into()), name: "Work".into(), icon: None, muted: false };
    let page = |rows: &[Value]| json!({"data": rows, "has_more": false}).to_string();
    let c3 = core_ok("/v1/sessions", page(&[frow("peer", "lead", "{}"), frow("lead", "lead", "{}"), srow("{}")]));
    let api3 = c3.transport();
    ok_f(api3, "PATCH", "lead", "lead", r#"{"archived":true}"#);
    ok_f(api3, "PATCH", "peer", "lead", r#"{"archived":true}"#);
    api3.on("PATCH", "/v1/sessions/solo", 403, "{}");
    let del_err = run(c3.delete_project(&folder));
    let unfile = json_str(r#"{"archived":true,"project_id":"","labels":{"omni_project":""}}"#);
    let sent: Vec<_> = api3.writes().iter().map(|r| (path_of(r), body_json(r))).collect();
    let c4 = core_ok("/v1/sessions", page(&[frow("orphan", "elsewhere", "{}")]));
    asserts! { arch_nested; !peer_nested; del_err.is_err(); }
    eqs! {
        (line_str(&c1).as_str(), nested_id.as_str(), c2.transport().write_bodies()) => ("PATCH lead, GET peer, DELETE lead, GET peer", "lead", vec![json_str(r#"{"nest_source_id":"lead"}"#)]);
        sent => [("/v1/sessions/lead".into(), unfile.clone()), ("/v1/sessions/solo".into(), unfile), ("/v1/sessions/peer".into(), json_str(r#"{"archived":true}"#))];
        run(c4.delete_project(&folder)) => Err(E::InvalidInput { reason: REPRESENTATIVE_UNAVAILABLE.to_owned() });
    }
}

fn pins(values: &[Option<f64>]) -> Vec<SessionSummary> {
    values.iter().enumerate().map(|(i, v)| {
        let mut s = SessionSummary::new(format!("conv_{i}"), "", "");
        (s.is_pinned, s.pin_stamp) = (true, v.as_ref().map(ToString::to_string));
        s
    }).collect()
}
fn id_name(tok: &str) -> String {
    if tok.chars().all(|c| c.is_ascii_digit()) { format!("conv_{tok}") } else { tok.to_owned() }
}
fn want_writes(spec: &str) -> Vec<PinOrderWrite> {
    spec.split(',').filter(|p| !p.is_empty()).map(|p| {
        let (id, k) = p.split_once('=').unwrap();
        PinOrderWrite { session_id: id_name(id), key: k.parse().unwrap() }
    }).collect()
}
fn pin_order(spec: &str) -> Vec<String> { spec.split(',').map(id_name).collect() }

#[test]
fn pin_order_sequence_and_hostile_keys() {
    let t3 = pins(&[Some(1000.0), Some(2000.0), Some(3000.0)]);
    let mv = |rows: &[SessionSummary], f, t, w| assert_eq!(pin_order_writes(rows, &id_name(f), &id_name(t), PIN_NOW), want_writes(w));
    for_cases! { (f, t, w) in { ("2", "1", "2=1500"); ("2", "0", "2=999"); ("0", "2", "0=3001"); ("0", "0", ""); } { mv(&t3, f, t, w); }}
    let n = 1_791_337_307_018.0;
    mv(&pins(&[Some(1000.0); 3]), "2", "1", "2=1001,1=1002");
    mv(&pins(&[Some(1000.0), None, None]), "0", "1", "1=1000,0=1001,2=1002");
    mv(&pins(&[Some(n), Some(n + 2f64.powi(-12)), Some(5e12)]), "2", "1", &format!("2={},1={}", n + 1.0, n + 2.0));
    let t4 = pins(&[Some(1000.0), Some(2000.0), Some(3000.0), Some(4000.0)]);
    eqs! {
        pin_sequence_writes(&t4, &pin_order("0,3,2,1"), PIN_NOW) => want_writes("3=1001,2=1002,1=1003");
        pin_sequence_writes(&t4, &pin_order("3,2,0"), PIN_NOW) => want_writes("3=1000,1=1001,2=1002,0=1003");
        pin_sequence_writes(&t4, &pin_order("loose,3,3,0"), PIN_NOW) => pin_sequence_writes(&t4, &pin_order("3,0"), PIN_NOW);
    }
    let hostile = [Some(f64::INFINITY), Some(f64::NAN), Some(f64::MAX), Some(-1e308), None];
    for a in hostile {
        for b in hostile {
            let ws = pin_order_writes(&pins(&[a, b, Some(0.0)]), "conv_2", "conv_1", u64::MAX);
            assert!(ws.iter().all(|w| PinStamp::new(w.key).is_some()));
        }
    }
}

#[test]
fn list_order_stamps_and_http_patches() {
    let mut rows = pins(&[Some(1000.0), Some(2000.0), Some(3000.0), Some(4000.0)]);
    for w in pin_order_writes(&rows, "conv_3", "conv_1", PIN_NOW) {
        let row = rows.iter_mut().find(|r| r.id == w.session_id).unwrap();
        row.pin_stamp = PinStamp::new(w.key).map(|s| s.label().to_owned());
    }
    let mut odd = SessionSummary::new("odd", "", "");
    (odd.is_pinned, odd.pin_stamp) = (true, Some("soon".into()));
    let mut loose = SessionSummary::new("loose", "", "");
    loose.updated_at = 100;
    rows.extend([odd, loose]);
    let ids: Vec<_> = session_query::matching(&rows, "", SessionFilter::All).into_iter().map(|r| r.id).collect();
    let seed = |spec: &str| {
        let core = core_local();
        for entry in spec.split(' ') {
            let (id, pin) = entry.split_once('=').unwrap();
            let lbl = if pin.is_empty() { "{}".into() } else { format!(r#"{{"omnigent.pinned":"{pin}"}}"#) };
            let r = format!(r#"{{"id":"{id}","status":"idle","created_at":1,"permission_level":4,"labels":{lbl}}}"#);
            core.transport().on_ok("PATCH", &format!("/v1/sessions/{id}"), r.clone());
            cache_row(&core, &r);
        }
        core
    };
    let body = |k: &str| json!({"labels": {"omnigent.pinned": k}});
    let c1 = seed("p0=1000 p1=2000 loose=");
    run(c1.move_pin("p1", "p0", PIN_NOW)).unwrap();
    run(c1.move_pin("loose", "p1", PIN_NOW)).unwrap();
    let c2 = seed("p0=1000 p1=2000 p2=3000");
    run(c2.set_pin_order(&pin_order("p2,p1,p0"), PIN_NOW)).unwrap();
    let lines = lines_after_connect(&c2).join(" ").replace("PATCH /v1/sessions/", "");
    asserts! { compare(&rows[0], &rows[4]).is_lt(); }
    chk! { pin_stamp(f64::NAN) => Err(E::DeliveryUncertain { .. }); }
    eqs! {
        (ids.join(" ").as_str(), pin_stamp(2.5).unwrap().label(), lines.as_str()) => ("conv_0 conv_3 conv_1 conv_2 odd loose", "2.5", "p2 p1 p0");
        (c1.transport().write_bodies(), c2.transport().write_bodies()) => (vec![body("999"), body("1500")], vec![body("1000"), body("1001"), body("1002")]);
    }
}

fn intent_wire(id: &str, title: &str, pin_at: Option<&str>, archived: bool) -> String {
    let lbl = pin_at.map_or_else(|| "{}".into(), |s| format!(r#"{{"omnigent.pinned":"{s}"}}"#));
    format!(r#"{{"id":"{id}","title":"{title}","status":"idle","created_at":1,"permission_level":4,"labels":{lbl},"archived":{archived}}}"#)
}
fn intent_row(id: &str, title: &str) -> String { intent_wire(id, title, None, false) }
fn offline() -> TransportError { TransportError::Offline { message: "offline".into() } }
fn rename(title: &str) -> SessionChange { Title(title.to_owned()) }
fn with_row() -> (Core, Arc<Recorder>) {
    let core = core_local();
    cache_row(&core, &intent_row("conv_a", "Old"));
    let rec = record(&core);
    (core, rec)
}
fn row_label(s: &SessionSummary) -> String {
    format!("{}:{}{}{}", s.id, s.title, s.pin_stamp.as_ref().map_or_else(String::new, |v| format!(" pin={v}")), if s.is_archived { " archived" } else { "" })
}
fn told(rec: &Recorder) -> String {
    rec.take().into_iter().filter_map(|ev| match ev {
        ClientEvent::SessionsChanged { sessions } => Some(sessions.iter().map(row_label).collect::<Vec<_>>().join(", ")),
        ClientEvent::SessionsRemoved { ids } => Some(format!("removed {}", ids.join(", "))),
        ClientEvent::IntentTimerRequested { timer } => Some(format!("{:?} timer", timer.kind)),
        _ => None,
    }).collect::<Vec<_>>().join(" | ")
}
fn last_timer(rec: &Recorder) -> IntentTimer {
    rec.events.lock().unwrap().iter().rev().find_map(|e| match e { ClientEvent::IntentTimerRequested { timer } => Some(*timer), _ => None }).unwrap()
}
fn intents_clean(core: &Core) -> bool { lock(&core.state).intents.is_empty() }

#[test]
fn optimistic_edit_holds_expires_and_reverts() {
    let (core, rec) = with_row();
    core.transport().queue_ok("PATCH", CONV_A, [intent_row("conv_a", "New"), intent_row("conv_a", "Server's")]);
    let gate = core.transport().gate("PATCH", CONV_A);
    let planned = core.plan_edits(vec![("conv_a".into(), rename("  Draft  "))]);
    let t1 = told(&rec);
    drop(planned);
    let t2 = told(&rec);
    let mut edit = pin!(core.edit_session("conv_a", rename("New")));
    let (p1, t3) = (still_pending(edit.as_mut()), told(&rec));
    gate.open();
    let title = run(edit).unwrap().title;
    let hold = last_timer(&rec);
    let t4 = told(&rec);
    cache_row(&core, &intent_wire("conv_a", "Old", Some("7"), false));
    let t5 = told(&rec);
    core.intent_timer_elapsed(hold);
    let (t6, cl1) = (told(&rec), intents_clean(&core));
    rec.take();
    core.transport().on("PATCH", CONV_A, 403, "{}");
    let (r403, cl2) = (run(core.edit_session("conv_a", rename("X"))), intents_clean(&core));
    let _gate = core.transport().gate("PATCH", CONV_A);
    {
        let mut dropped = pin!(core.edit_session("conv_a", rename("New")));
        assert!(still_pending(dropped.as_mut()));
    }
    asserts! { p1; cl1; cl2; intents_clean(&core); }
    eqs! {
        (t1.as_str(), t2.as_str(), t3.as_str(), title.as_str()) => ("conv_a:Draft", "conv_a:Old", "conv_a:New", "New");
        (hold.kind, t4.as_str(), t5.as_str(), t6.as_str(), r403) => (Hold, "Hold timer | conv_a:New", "conv_a:New pin=7", "conv_a:Old pin=7", Err(E::ReadOnly));
    }
}

#[test]
fn link_loss_replay_non_replayable_and_lane_serialization() {
    let live = ConnectionState::Live;
    let (c1, r1) = with_row();
    c1.transport().enqueue("PATCH", CONV_A, vec![Reply::Fail(offline()), Reply::json(200, intent_row("conv_a", "New"))]);
    c1.updates_link_changed(&live);
    let mut edit = pin!(c1.edit_session("conv_a", rename("New")));
    assert!(still_pending(edit.as_mut()) && last_timer(&r1).kind == Unclear);
    c1.updates_link_changed(&live);
    let t_new = run(edit).unwrap().title;
    let (c2, r2) = with_row();
    c2.transport().enqueue("PATCH", CONV_A, vec![Reply::Fail(offline())]);
    c2.updates_link_changed(&live);
    let mut stuck = pin!(c2.edit_session("conv_a", rename("New")));
    assert!(still_pending(stuck.as_mut()));
    c2.intent_timer_elapsed(last_timer(&r2));
    let (r_stuck, cl2) = (run(stuck), intents_clean(&c2));
    let Ok(Step::Send(mut lane)) = c2.begin(&mut lock(&c2.state), "conv_a", SessionPatch::Title("Once".into()), WritePolicy::AtMostOnce) else { panic!() };
    let once_res = run(lane.send(|_| async { Err::<(), _>(FailedWrite { error: E::Offline, link_lost: true }) }));
    let (c3, _) = with_row();
    let api = c3.transport();
    api.queue_ok("PATCH", CONV_A, [intent_row("conv_a", "One"), intent_row("conv_a", "Three")]);
    let gate = api.gate("PATCH", CONV_A);
    let (mut f1, mut f2, mut f3) = (
        pin!(c3.edit_session("conv_a", rename("One"))),
        pin!(c3.edit_session("conv_a", rename("Two"))),
        pin!(c3.edit_session("conv_a", rename("Three"))),
    );
    asserts! { still_pending(f1.as_mut()); still_pending(f2.as_mut()); still_pending(f3.as_mut()); }
    let t_f2 = run(f2).unwrap().title;
    let mut arch = pin!(c3.edit_session("conv_a", Archived { archived: true, delete_worktree: false }));
    assert!(still_pending(arch.as_mut()));
    let (a_off, a_done) = (
        run(c3.edit_session("conv_a", Archived { archived: false, delete_worktree: false })).unwrap().is_archived,
        run(arch).unwrap().is_archived,
    );
    gate.open();
    run(f1).unwrap();
    asserts! { cl2; !a_off; !a_done; }
    chk! { once_res => Err(E::Offline); }
    eqs! {
        (t_new.as_str(), lines_after_connect(&c1), r_stuck) => ("New", vec![PATCH_A.to_owned(), PATCH_A.to_owned()], Err(E::Transport(offline())));
        (t_f2.as_str(), run(f3).unwrap().title.as_str(), api.write_bodies()) => ("Three", "Three", vec![json_str(r#"{"title":"One"}"#), json_str(r#"{"title":"Three"}"#)]);
    }
}

#[test]
fn link_down_disconnect_removal_delete_pin_move_and_mute_hold() {
    let (c1, _) = with_row();
    c1.updates_link_changed(&ConnectionState::Reconnecting { reason: LinkError::EndOfStream, failures: 1, delay_ms: 0 });
    let off_err = run(c1.edit_session("conv_a", rename("New")));
    c1.updates_link_changed(&ConnectionState::Live);
    run(c1.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    cache_row(&c1, &intent_row("conv_a", "Old"));
    let gate = c1.transport().gate("PATCH", CONV_A);
    let (mut in_flight, mut queued) = (
        pin!(c1.edit_session("conv_a", rename("New"))),
        pin!(c1.edit_session("conv_a", Pinned { pinned: true, at_ms: 5 })),
    );
    asserts! { still_pending(in_flight.as_mut()); still_pending(queued.as_mut()); }
    c1.disconnect();
    gate.open();
    let (r_inf, r_q) = (run(in_flight), run(queued));
    let (c2, _) = with_row();
    let g2 = c2.transport().gate("PATCH", CONV_A);
    let mut edit = pin!(c2.edit_session("conv_a", rename("New")));
    assert!(still_pending(edit.as_mut()));
    c2.remove_sessions(&["conv_a".into()]);
    g2.open();
    let (c3, r3) = with_row();
    c3.transport().enqueue("DELETE", CONV_A, vec![Reply::Fail(offline()), Reply::json(404, "{}")]);
    c3.updates_link_changed(&ConnectionState::Live);
    let mut del = pin!(c3.delete_session("conv_a"));
    assert!(still_pending(del.as_mut()) && told(&r3) == "removed conv_a | Unclear timer");
    c3.updates_link_changed(&ConnectionState::Live);
    run(del).unwrap();
    let cm = core_local();
    let (m_on, m_off) = (
        r#"{"id":"conv_a","title":"Old","status":"idle","created_at":1,"permission_level":1,"labels":{"omnigent.muted":"1"}}"#,
        r#"{"id":"conv_a","title":"Old","status":"idle","created_at":1,"permission_level":1,"labels":{}}"#,
    );
    cm.transport().on_ok("PATCH", CONV_A, m_on);
    cache_row(&cm, m_off);
    let rm = record(&cm);
    let muted1 = run(cm.edit_session("conv_a", SessionChange::Muted(true))).unwrap().is_muted;
    let hold = last_timer(&rm);
    rm.take();
    cache_row(&cm, m_off);
    let muted2 = cm.shown_summaries(&["conv_a".into()])[0].is_muted;
    cm.intent_timer_elapsed(hold);
    asserts! { muted1; muted2; rm.take().iter().any(|e| matches!(e, ClientEvent::InventoryInvalidated)); }
    chk! { r_inf => Err(E::DeliveryUncertain { .. }); run(edit) => Err(E::SessionNotFound { .. }); }
    eqs! { (off_err, r_q, c3.cached_summary("conv_a"), hold.kind) => (Err(E::Offline), Err(E::NotConnected), None, ReindexHold); }
}
