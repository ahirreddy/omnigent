use serde_json::Value;

use super::BatchRoute::{CarriedBy, Refused, Send};
use super::*;
use crate::client::test_support::{RouteTransport, connected, json_str, record, run};
use crate::session_families::SessionFamily;

fn member(id: &str, rep: &str) -> SessionSummary {
    let mut s = SessionSummary::new(id, id, "");
    s.family = Some(SessionFamily {
        id: "lead".into(),
        representative_id: Some(rep.into()),
        representative_title: None,
        pinned: false,
        pinned_at: None,
    });
    s
}
fn frow(id: &str, rep: &str, title: Option<&str>) -> Value {
    let extra = title.map_or_else(String::new, |t| format!(r#","title":"{t}""#));
    let raw = format!(
        r#"{{"id":"{id}","status":"idle","created_at":1,"updated_at":2,"permission_level":4,"family":{{"id":"lead","representative_id":"{rep}","pinned":false}}{extra}}}"#
    );
    json_str(&raw)
}

#[test]
fn family_changed_by_batch_routes_and_refresh_family() {
    let (lead, peer) = (member("lead", "lead"), member("peer", "lead"));
    let proj = SessionChange::Project(Some("p".into()));
    let arch = SessionChange::Archived {
        archived: true,
        delete_worktree: false,
    };
    assert_eq!(
        family_changed_by(&proj, Some(&lead)).as_deref(),
        Some("lead")
    );
    assert!(family_changed_by(&proj, Some(&peer)).is_none());
    assert_eq!(
        family_changed_by(&arch, Some(&peer)).as_deref(),
        Some("lead")
    );
    let rows = [lead, peer, member("other_peer", "other")];
    let cached = |id: &str| rows.iter().find(|r| r.id == id).cloned();
    let rt = |xs: &[(&str, &SessionChange)]| {
        let v: Vec<_> = xs.iter().map(|&(i, c)| (i.into(), c.clone())).collect();
        batch_routes(&v, cached)
    };
    assert_eq!(
        rt(&[("peer", &proj), ("lead", &proj), ("solo", &proj)]),
        [CarriedBy(1), Send, Send]
    );
    assert_eq!(
        rt(&[("other_peer", &proj), ("solo", &proj), ("lead", &arch)]),
        [Refused, Refused, Send]
    );

    let core = connected(RouteTransport::local());
    let api = core.transport();
    api.ok(
        "/v1/sessions/peer",
        frow("peer", "peer", Some("Promoted")).to_string(),
    );
    api.on(
        "GET",
        "/v1/sessions/gone",
        404,
        r#"{"error":{"code":"not_found"}}"#,
    )
    .on("GET", "/v1/sessions/broken", 500, "{}");
    let mut seed: Vec<_> = ["lead", "peer", "gone", "broken"]
        .map(|i| frow(i, "lead", None))
        .into();
    seed.push(json_str(r#"{"id":"solo","status":"idle","created_at":1}"#));
    core.apply_session_rows(seed).unwrap();
    let events = record(&core);
    let refreshed = run(core.refresh_family("lead", "lead"));
    core.dispatch();
    assert!(refreshed.len() == 1 && refreshed["peer"].title == "Promoted");
    assert!(core.cached_summary("gone").is_none() && core.cached_summary("broken").is_some());
    let evs = events.take();
    assert!(evs.contains(&ClientEvent::SessionsRemoved {
        ids: vec!["gone".into()]
    }));
    assert!(evs.contains(&ClientEvent::InventoryInvalidated));
    assert!(run(core.refresh_family("solo", "solo")).is_empty());
}
