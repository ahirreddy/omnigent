use super::BatchRoute::{CarriedBy, Refused, Send};
use super::*;
use crate::client::test_support::prelude::*;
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
    let mut v = json!({"id": id, "status": "idle", "created_at": 1, "updated_at": 2, "permission_level": 4, "family": {"id": "lead", "representative_id": rep, "pinned": false}});
    if let Some(t) = title {
        v["title"] = json!(t);
    }
    v
}

#[test]
fn family_changed_by_batch_routes_and_refresh_family() {
    let (lead, peer) = (member("lead", "lead"), member("peer", "lead"));
    let proj = SessionChange::Project(Some("p".into()));
    let arch = SessionChange::Archived {
        archived: true,
        delete_worktree: false,
    };
    let rows = [lead.clone(), peer.clone(), member("other_peer", "other")];
    let rt = |xs: &[(&str, &SessionChange)]| {
        let v: Vec<_> = xs.iter().map(|&(i, c)| (i.into(), c.clone())).collect();
        batch_routes(&v, |id| rows.iter().find(|r| r.id == id).cloned())
    };
    let core = core_ok(
        "/v1/sessions/peer",
        frow("peer", "peer", Some("Promoted")).to_string(),
    );
    core.transport()
        .on(
            "GET",
            "/v1/sessions/gone",
            404,
            r#"{"error":{"code":"not_found"}}"#,
        )
        .on("GET", "/v1/sessions/broken", 500, "{}");
    let mut seed: Vec<_> = ["lead", "peer", "gone", "broken"]
        .map(|i| frow(i, "lead", None))
        .into();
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
        (family_changed_by(&proj, Some(&lead)).as_deref(), family_changed_by(&proj, Some(&peer)), family_changed_by(&arch, Some(&peer)).as_deref()) => (Some("lead"), None, Some("lead"));
        (rt(&[("peer", &proj), ("lead", &proj), ("solo", &proj)]), rt(&[("other_peer", &proj), ("solo", &proj), ("lead", &arch)])) => (vec![CarriedBy(1), Send, Send], vec![Refused, Refused, Send]);
    }
}
