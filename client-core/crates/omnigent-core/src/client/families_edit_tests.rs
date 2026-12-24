//! Family writes end to end over a scripted transport: refused member edits, representative
//! pin/move with optimistic list updates, bulk moves, promotion after archive/delete, pin order,
//! project rename/delete, and nest moves.

use std::sync::Arc;

use futures::executor::block_on;
use serde_json::{Value, json};

use super::super::pin_order::PinStamp;
use super::super::projects::{ProjectSummary, REPRESENTATIVE_UNAVAILABLE};
use super::super::sessions::{SessionChange, SessionSummary, edit_request};
use super::super::test_support::{
    Recorder, Reply, RouteTransport, body_json, connected, lines_after_connect, path_of, record,
};
use super::super::{ClientCore, ClientEvent, SessionError};
use crate::intents::SessionPatch;
use crate::session_families::{NESTED_MEMBER_EDIT_REFUSAL, SessionFamily, shows_pinned};

type Core = ClientCore<RouteTransport>;

fn merge_extra(mut row: Value, extra: &Value) -> Value {
    for (k, v) in extra.as_object().unwrap() {
        row[k] = v.clone();
    }
    row
}

fn family_row(id: &str, rep: &str, extra: &Value) -> Value {
    merge_extra(
        json!({"id": id, "status": "idle", "created_at": 1, "updated_at": 2, "permission_level": 4, "project_id": "p_old", "labels": {}, "family": {"id": "lead", "representative_id": rep, "pinned": false}}),
        extra,
    )
}

fn solo_row(extra: &Value) -> Value {
    merge_extra(
        json!({"id": "solo", "status": "idle", "created_at": 1, "updated_at": 2, "permission_level": 4, "labels": {}}),
        extra,
    )
}

fn ok(row: &Value) -> Reply {
    Reply::json(200, row.to_string())
}

fn gone() -> Reply {
    Reply::json(404, r#"{"error":{"code":"not_found","message":"gone"}}"#)
}

fn family_core(transport: RouteTransport) -> (Core, Arc<Recorder>) {
    let core = connected(transport);
    core.apply_session_rows(vec![
        family_row("lead", "lead", &json!({})),
        family_row("peer", "lead", &json!({})),
        solo_row(&json!({})),
    ])
    .unwrap();
    let recorder = record(&core);
    (core, recorder)
}

fn refusal() -> SessionError {
    SessionError::InvalidInput {
        reason: NESTED_MEMBER_EDIT_REFUSAL.to_owned(),
    }
}

fn project(id: &str) -> SessionChange {
    SessionChange::Project(Some(id.to_owned()))
}

fn changed_rows(recorder: &Recorder) -> Vec<Vec<SessionSummary>> {
    recorder
        .take()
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
fn nested_member_and_permission_guards_reject_before_sending() {
    let (core, _) = family_core(RouteTransport::local());
    for change in [
        SessionChange::Pinned {
            pinned: true,
            at_ms: 5,
        },
        SessionChange::PinnedAt(PinStamp::new(5.0).unwrap()),
        project("p_new"),
        SessionChange::Project(None),
    ] {
        assert_eq!(block_on(core.edit_session("peer", change)), Err(refusal()));
    }
    assert_eq!(block_on(core.move_pin("peer", "solo", 9)), Err(refusal()));
    assert!(
        edit_request(
            "peer",
            SessionChange::Title("Renamed".into()),
            core.cached_summary("peer").as_ref()
        )
        .is_ok()
    );

    core.apply_session_rows(vec![solo_row(&json!({"permission_level": 1}))])
        .unwrap();
    assert_eq!(
        block_on(core.move_to_nest("solo", Some("lead"))),
        Err(SessionError::ReadOnly)
    );
    assert!(matches!(
        block_on(core.move_to_nest("bad id", None)),
        Err(SessionError::InvalidIdentifier { .. })
    ));
    assert_eq!(lines_after_connect(&core), Vec::<String>::new());
}

#[test]
fn pinning_representative_updates_family_optimistically_and_reconciles() {
    let transport = RouteTransport::local();
    let pinned =
        json!({"id": "lead", "representative_id": "lead", "pinned": true, "pinned_at": "5"});
    transport
        .respond(
            Some("PATCH"),
            "/v1/sessions/lead",
            None,
            ok(&family_row(
                "lead",
                "lead",
                &json!({"labels": {"omnigent.pinned": "5"}, "family": pinned}),
            )),
        )
        .respond(
            Some("GET"),
            "/v1/sessions/peer",
            None,
            ok(&family_row("peer", "lead", &json!({"family": pinned}))),
        );
    let (core, recorder) = family_core(transport);
    let peer_before = core.cached_summary("peer").unwrap();

    assert!(
        block_on(core.edit_session(
            "lead",
            SessionChange::Pinned {
                pinned: true,
                at_ms: 5
            }
        ))
        .unwrap()
        .is_pinned
    );
    let shown = &changed_rows(&recorder)[0][0];
    assert!(shown.is_pinned && shown.family.as_ref().unwrap().pinned);
    assert!(
        !peer_before.family.as_ref().unwrap().pinned && shows_pinned(&peer_before, Some(shown))
    );
    assert_eq!(
        lines_after_connect(&core),
        ["PATCH /v1/sessions/lead", "GET /v1/sessions/peer"]
    );
    let peer = core.cached_summary("peer").unwrap();
    assert!(peer.family.unwrap().pinned && !peer.is_pinned);

    let rep = SessionSummary {
        family: Some(SessionFamily {
            id: "lead".into(),
            representative_id: Some("lead".into()),
            representative_title: None,
            pinned: false,
            pinned_at: None,
        }),
        ..SessionSummary::new("lead", "Lead", "")
    };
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
fn moving_representative_reconciles_members_and_rolls_back_on_conflict() {
    let transport = RouteTransport::local();
    let moved = json!({"project_id": "p_new"});
    transport
        .respond(
            Some("PATCH"),
            "/v1/sessions/lead",
            None,
            ok(&family_row("lead", "lead", &moved)),
        )
        .respond(
            Some("GET"),
            "/v1/sessions/peer",
            None,
            ok(&family_row("peer", "lead", &moved)),
        )
        .respond(None, "/v1/sessions/gone", None, gone())
        .respond(None, "/v1/sessions/broken", None, Reply::json(500, "{}"));
    let (core, recorder) = family_core(transport);
    core.apply_session_rows(vec![
        family_row("gone", "lead", &json!({})),
        family_row("broken", "lead", &json!({})),
    ])
    .unwrap();
    recorder.take();

    block_on(core.edit_session("lead", project("p_new"))).unwrap();
    let changes = changed_rows(&recorder);
    for id in ["lead", "peer", "gone", "broken"] {
        assert_eq!(
            project_of(&changes[0], id).as_deref(),
            Some("p_new"),
            "{id}"
        );
    }
    assert_eq!(
        core.cached_summary("peer").unwrap().project_id.as_deref(),
        Some("p_new")
    );
    assert!(core.cached_summary("gone").is_none());
    assert_eq!(
        changes
            .iter()
            .rev()
            .find_map(|r| project_of(r, "broken"))
            .as_deref(),
        Some("p_new")
    );

    let transport = RouteTransport::local();
    transport.respond(
        Some("PATCH"),
        "/v1/sessions/lead",
        None,
        Reply::json(
            409,
            r#"{"error":{"code":"conflict","message":"Session family changed"}}"#,
        ),
    );
    let (core, recorder) = family_core(transport);
    assert!(block_on(core.edit_session("lead", project("p_new"))).is_err());
    let changes = changed_rows(&recorder);
    assert_eq!(project_of(&changes[0], "peer").as_deref(), Some("p_new"));
    assert_eq!(
        changes
            .iter()
            .rev()
            .find_map(|r| project_of(r, "peer"))
            .as_deref(),
        Some("p_old")
    );
    assert!(!lines_after_connect(&core).contains(&"GET /v1/sessions/peer".to_owned()));
}

#[test]
fn bulk_move_dedups_representatives_and_propagates_member_outcomes() {
    let transport = RouteTransport::local();
    let moved = json!({"project_id": "p_new"});
    transport
        .respond(
            Some("PATCH"),
            "/v1/sessions/lead",
            None,
            ok(&family_row("lead", "lead", &moved)),
        )
        .respond(
            Some("PATCH"),
            "/v1/sessions/solo",
            None,
            ok(&solo_row(&moved)),
        )
        .respond(
            Some("GET"),
            "/v1/sessions/peer",
            None,
            ok(&family_row("peer", "lead", &moved)),
        );
    let (core, _) = family_core(transport);
    let results = block_on(core.edit_sessions(vec![
        ("peer".into(), project("p_new")),
        ("lead".into(), project("p_new")),
        ("solo".into(), project("p_new")),
    ]));
    assert!(
        results
            .iter()
            .all(|r| r.as_ref().unwrap().project_id.as_deref() == Some("p_new"))
    );
    assert_eq!(
        core.transport()
            .writes()
            .iter()
            .map(path_of)
            .collect::<Vec<_>>(),
        ["/v1/sessions/lead", "/v1/sessions/solo"]
    );

    let before = core.transport().taken().len();
    assert_eq!(
        block_on(core.edit_sessions(vec![
            ("peer".into(), project("p_other")),
            ("solo".into(), project("p_other"))
        ])),
        [Err(refusal()), Err(refusal())]
    );
    assert_eq!(core.transport().taken().len(), before);

    let transport = RouteTransport::local();
    transport
        .enqueue(
            "PATCH",
            "/v1/sessions/lead",
            vec![
                Reply::json(500, "{}"),
                ok(&family_row("lead", "lead", &moved)),
            ],
        )
        .respond(Some("GET"), "/v1/sessions/peer", None, gone());
    let (core, _) = family_core(transport);
    let failed = block_on(core.edit_sessions(vec![
        ("peer".into(), project("p_new")),
        ("lead".into(), project("p_new")),
    ]));
    assert!(failed[1].is_err() && failed[0] == failed[1]);
    let vanished = block_on(core.edit_sessions(vec![
        ("peer".into(), project("p_new")),
        ("lead".into(), project("p_new")),
    ]));
    assert!(vanished[1].is_ok());
    assert_eq!(
        vanished[0],
        Err(SessionError::SessionNotFound {
            session_id: "peer".into()
        })
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn archive_delete_and_pin_order_reconcile_family_state() {
    let transport = RouteTransport::local();
    transport
        .respond(
            Some("PATCH"),
            "/v1/sessions/lead",
            None,
            ok(&family_row("lead", "peer", &json!({"archived": true}))),
        )
        .respond(
            Some("GET"),
            "/v1/sessions/peer",
            None,
            ok(&family_row("peer", "peer", &json!({}))),
        )
        .respond(
            Some("DELETE"),
            "/v1/sessions/lead",
            None,
            Reply::json(200, "{}"),
        )
        .respond(
            Some("DELETE"),
            "/v1/sessions/solo",
            None,
            Reply::json(200, "{}"),
        );
    let (core, _) = family_core(transport);
    let archived = block_on(core.edit_session(
        "lead",
        SessionChange::Archived {
            archived: true,
            delete_worktree: false,
        },
    ))
    .unwrap();
    assert!(
        archived.is_nested_member() && !core.cached_summary("peer").unwrap().is_nested_member()
    );
    block_on(core.delete_session("lead")).unwrap();
    block_on(core.delete_session("solo")).unwrap();
    assert_eq!(
        lines_after_connect(&core),
        [
            "PATCH /v1/sessions/lead",
            "GET /v1/sessions/peer",
            "DELETE /v1/sessions/lead",
            "GET /v1/sessions/peer",
            "DELETE /v1/sessions/solo"
        ]
    );

    let transport = RouteTransport::local();
    transport
        .respond(
            Some("PATCH"),
            "/v1/sessions/lead",
            None,
            ok(&family_row(
                "lead",
                "lead",
                &json!({"labels": {"omnigent.pinned": "19"}}),
            )),
        )
        .respond(
            Some("GET"),
            "/v1/sessions/peer",
            None,
            ok(&family_row("peer", "lead", &json!({}))),
        );
    let core = connected(transport);
    let pf = json!({"id": "lead", "representative_id": "lead", "pinned": true, "pinned_at": "30"});
    core.apply_session_rows(vec![
        family_row(
            "lead",
            "lead",
            &json!({"labels": {"omnigent.pinned": "30"}, "family": pf}),
        ),
        family_row(
            "peer",
            "lead",
            &json!({"labels": {"omnigent.pinned": "15"}, "family": pf}),
        ),
        solo_row(&json!({"labels": {"omnigent.pinned": "20"}})),
    ])
    .unwrap();
    block_on(core.set_pin_order(&["lead".into(), "solo".into()], 99)).unwrap();
    assert_eq!(
        lines_after_connect(&core),
        ["PATCH /v1/sessions/lead", "GET /v1/sessions/peer"]
    );
    assert_eq!(
        body_json(&core.transport().writes()[0]),
        json!({"labels": {"omnigent.pinned": "19"}})
    );
}

#[test]
fn move_to_nest_joins_leaves_and_refreshes_affected_nests() {
    let transport = RouteTransport::local();
    transport
        .respond(
            Some("PATCH"),
            "/v1/sessions/solo",
            None,
            ok(&family_row("solo", "lead", &json!({}))),
        )
        .respond(
            Some("GET"),
            "/v1/sessions/lead",
            None,
            ok(&family_row("lead", "lead", &json!({}))),
        )
        .respond(
            Some("GET"),
            "/v1/sessions/peer",
            None,
            ok(&family_row("peer", "lead", &json!({}))),
        );
    let (core, _) = family_core(transport);
    assert_eq!(
        block_on(core.move_to_nest("solo", Some("lead")))
            .unwrap()
            .family
            .unwrap()
            .id,
        "lead"
    );
    let mut join_lines = lines_after_connect(&core);
    join_lines.sort();
    assert_eq!(
        join_lines,
        [
            "GET /v1/sessions/lead",
            "GET /v1/sessions/peer",
            "PATCH /v1/sessions/solo"
        ]
    );
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"nest_source_id": "lead"})]
    );

    let transport = RouteTransport::local();
    transport
        .respond(
            Some("PATCH"),
            "/v1/sessions/peer",
            None,
            ok(&solo_row(&json!({"id": "peer", "family": null}))),
        )
        .respond(
            Some("GET"),
            "/v1/sessions/lead",
            None,
            ok(&family_row("lead", "lead", &json!({}))),
        );
    let (core, _) = family_core(transport);
    assert!(
        block_on(core.move_to_nest("peer", None))
            .unwrap()
            .family
            .is_none()
    );
    assert_eq!(
        lines_after_connect(&core),
        ["PATCH /v1/sessions/peer", "GET /v1/sessions/lead"]
    );
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"nest_source_id": null})]
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn project_rename_and_delete_preserve_family_ordering() {
    let folder = ProjectSummary {
        id: Some("p_old".into()),
        name: "Work".into(),
        icon: None,
        muted: false,
    };
    let page = |rows: &[Value]| json!({"data": rows, "has_more": false}).to_string();

    let transport = RouteTransport::local();
    transport
        .ok("/v1/projects/p_old", r#"{"id":"p_old","name":"Renamed"}"#)
        .ok(
            "/v1/sessions",
            page(&[
                family_row("lead", "lead", &json!({})),
                family_row("peer", "lead", &json!({})),
                solo_row(&json!({})),
            ]),
        )
        .respond(
            Some("PATCH"),
            "/v1/sessions/lead",
            None,
            ok(&family_row("lead", "lead", &json!({}))),
        )
        .respond(
            Some("PATCH"),
            "/v1/sessions/solo",
            None,
            ok(&solo_row(&json!({}))),
        )
        .respond(
            Some("GET"),
            "/v1/sessions/peer",
            None,
            ok(&family_row("peer", "lead", &json!({}))),
        );
    let (core, _) = family_core(transport);
    block_on(core.rename_project(&folder, "Renamed")).unwrap();
    let lines: Vec<_> = lines_after_connect(&core)
        .into_iter()
        .filter(|l| l != "GET /v1/sessions")
        .collect();
    assert_eq!(
        lines,
        [
            "PATCH /v1/projects/p_old",
            "PATCH /v1/sessions/lead",
            "GET /v1/sessions/peer",
            "PATCH /v1/sessions/solo"
        ]
    );

    let transport = RouteTransport::local();
    transport
        .ok(
            "/v1/sessions",
            page(&[
                family_row("peer", "lead", &json!({})),
                family_row("lead", "lead", &json!({})),
                family_row("orphan", "elsewhere", &json!({})),
                solo_row(&json!({})),
            ]),
        )
        .respond(
            Some("PATCH"),
            "/v1/sessions/lead",
            None,
            ok(&family_row("lead", "lead", &json!({"archived": true}))),
        )
        .respond(
            Some("PATCH"),
            "/v1/sessions/peer",
            None,
            ok(&family_row("peer", "lead", &json!({"archived": true}))),
        )
        .respond(
            Some("PATCH"),
            "/v1/sessions/solo",
            None,
            Reply::json(403, "{}"),
        );
    let core = connected(transport);
    assert!(block_on(core.delete_project(&folder)).is_err());
    let unfile = json!({"archived": true, "project_id": "", "labels": {"omni_project": ""}});
    let sent: Vec<_> = core
        .transport()
        .writes()
        .iter()
        .map(|r| (path_of(r), body_json(r)))
        .collect();
    assert_eq!(
        sent,
        [
            ("/v1/sessions/lead".to_owned(), unfile.clone()),
            ("/v1/sessions/solo".to_owned(), unfile),
            ("/v1/sessions/peer".to_owned(), json!({"archived": true}))
        ]
    );

    let transport = RouteTransport::local();
    transport.ok(
        "/v1/sessions",
        page(&[family_row("orphan", "elsewhere", &json!({}))]),
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.delete_project(&folder)),
        Err(SessionError::InvalidInput {
            reason: REPRESENTATIVE_UNAVAILABLE.to_owned()
        })
    );
    assert_eq!(core.transport().writes(), []);
}
