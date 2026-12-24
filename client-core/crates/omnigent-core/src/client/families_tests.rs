use futures::executor::block_on;
use serde_json::{Value, json};

use super::*;
use crate::client::pin_order::PinStamp;
use crate::client::test_support::{Reply, RouteTransport, connected, record};
use crate::session_families::SessionFamily;

fn member(id: &str, representative: &str) -> SessionSummary {
    SessionSummary {
        family: Some(SessionFamily {
            id: "lead".into(),
            representative_id: Some(representative.into()),
            representative_title: None,
            pinned: false,
            pinned_at: None,
        }),
        ..SessionSummary::new(id, id, "")
    }
}

fn family_row(id: &str, representative: &str, title: Option<&str>) -> Value {
    let mut row = json!({"id": id, "status": "idle", "created_at": 1, "updated_at": 2,
        "permission_level": 4, "family": {"id": "lead", "representative_id": representative, "pinned": false}});
    if let Some(title) = title {
        row["title"] = json!(title);
    }
    row
}

#[test]
fn family_changed_by_and_batch_routes() {
    let lead = member("lead", "lead");
    let peer = member("peer", "lead");
    let solo = SessionSummary::new("solo", "solo", "");
    let pin = SessionChange::Pinned {
        pinned: true,
        at_ms: 5,
    };
    let reorder = SessionChange::PinnedAt(PinStamp::new(3.0).unwrap());
    let project = SessionChange::Project(Some("p".into()));
    let archive = SessionChange::Archived {
        archived: true,
        delete_worktree: false,
    };
    for change in [&pin, &reorder, &project] {
        assert_eq!(
            family_changed_by(change, Some(&lead)).as_deref(),
            Some("lead")
        );
        assert_eq!(family_changed_by(change, Some(&peer)), None);
    }
    assert_eq!(
        family_changed_by(&archive, Some(&peer)).as_deref(),
        Some("lead")
    );
    assert_eq!(
        family_changed_by(&SessionChange::Title("New".into()), Some(&lead)),
        None
    );
    assert_eq!(family_changed_by(&archive, Some(&solo)), None);

    let rows = [lead, peer, member("other_peer", "other")];
    let cached = |id: &str| rows.iter().find(|r| r.id == id).cloned();
    assert_eq!(
        batch_routes(
            &[
                ("peer".into(), project.clone()),
                ("lead".into(), project.clone()),
                ("solo".into(), project.clone())
            ],
            cached
        ),
        [BatchRoute::CarriedBy(1), BatchRoute::Send, BatchRoute::Send]
    );
    assert_eq!(
        batch_routes(
            &[
                ("other_peer".into(), project.clone()),
                ("solo".into(), project.clone()),
                ("lead".into(), archive.clone())
            ],
            cached
        ),
        [BatchRoute::Refused, BatchRoute::Refused, BatchRoute::Send]
    );
    assert_eq!(
        batch_routes(
            &[("peer".into(), archive), ("lead".into(), project)],
            cached
        ),
        [BatchRoute::Send, BatchRoute::Send]
    );
}

#[test]
fn refresh_family_updates_peers_drops_404_keeps_500_and_skips_solo() {
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/sessions/peer",
        family_row("peer", "peer", Some("Promoted")).to_string(),
    );
    transport.respond(
        None,
        "/v1/sessions/gone",
        None,
        Reply::json(404, r#"{"error":{"code":"not_found","message":"gone"}}"#),
    );
    transport.respond(None, "/v1/sessions/broken", None, Reply::json(500, "{}"));
    let core = connected(transport);
    core.apply_session_rows(vec![
        family_row("lead", "lead", None),
        family_row("peer", "lead", None),
        family_row("gone", "lead", None),
        family_row("broken", "lead", None),
        json!({"id": "solo", "status": "idle", "created_at": 1}),
    ])
    .unwrap();
    let events = record(&core);
    let refreshed = block_on(core.refresh_family("lead", "lead"));
    core.dispatch();
    assert_eq!(refreshed.keys().collect::<Vec<_>>(), ["peer"]);
    assert!(refreshed["peer"].title == "Promoted" && !refreshed["peer"].is_nested_member());
    assert!(core.cached_summary("gone").is_none() && core.cached_summary("broken").is_some());
    let emitted = events.take();
    assert!(emitted.contains(&ClientEvent::SessionsRemoved {
        ids: vec!["gone".into()]
    }));
    assert!(emitted.contains(&ClientEvent::SessionsChanged {
        sessions: vec![refreshed["peer"].clone()]
    }));
    assert!(emitted.contains(&ClientEvent::InventoryInvalidated));
    assert!(
        core.transport()
            .lines()
            .iter()
            .all(|l| !l.ends_with("/lead") && !l.ends_with("/solo"))
    );
    assert!(block_on(core.refresh_family("solo", "solo")).is_empty());
}
