use serde_json::Value;

use super::BatchRoute::{CarriedBy, Refused, Send};
use super::*;
use crate::client::pin_order::PinStamp;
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
fn family_changed_by_and_batch_routes() {
    let (lead, peer) = (member("lead", "lead"), member("peer", "lead"));
    let solo = SessionSummary::new("solo", "solo", "");
    let pin = SessionChange::Pinned {
        pinned: true,
        at_ms: 5,
    };
    let reord = SessionChange::PinnedAt(PinStamp::new(3.0).unwrap());
    let proj = SessionChange::Project(Some("p".into()));
    let arch = SessionChange::Archived {
        archived: true,
        delete_worktree: false,
    };
    let by = |c: &SessionChange, s: &SessionSummary| family_changed_by(c, Some(s));
    for c in [&pin, &reord, &proj] {
        assert!(by(c, &lead).as_deref() == Some("lead") && by(c, &peer).is_none());
    }
    assert_eq!(by(&arch, &peer).as_deref(), Some("lead"));
    let title = SessionChange::Title("New".into());
    assert!(by(&title, &lead).is_none() && by(&arch, &solo).is_none());
    let rows = [lead, peer, member("other_peer", "other")];
    let cached = |id: &str| rows.iter().find(|r| r.id == id).cloned();
    let rt = |xs: &[(&str, &SessionChange)]| {
        let v: Vec<_> = xs.iter().map(|&(i, c)| (i.into(), c.clone())).collect();
        batch_routes(&v, cached)
    };
    let r1 = rt(&[("peer", &proj), ("lead", &proj), ("solo", &proj)]);
    let r2 = rt(&[("other_peer", &proj), ("solo", &proj), ("lead", &arch)]);
    let r3 = rt(&[("peer", &arch), ("lead", &proj)]);
    assert_eq!(r1, [CarriedBy(1), Send, Send]);
    assert_eq!(r2, [Refused, Refused, Send]);
    assert_eq!(r3, [Send, Send]);
}

#[test]
fn refresh_family_updates_peers_drops_404_keeps_500_and_skips_solo() {
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let peer = frow("peer", "peer", Some("Promoted")).to_string();
    let nf = r#"{"error":{"code":"not_found","message":"gone"}}"#;
    api.ok("/v1/sessions/peer", peer);
    api.on("GET", "/v1/sessions/gone", 404, nf)
        .on("GET", "/v1/sessions/broken", 500, "{}");
    let solo = json_str(r#"{"id":"solo","status":"idle","created_at":1}"#);
    let mut seed: Vec<_> = ["lead", "peer", "gone", "broken"]
        .map(|i| frow(i, "lead", None))
        .into();
    seed.push(solo);
    core.apply_session_rows(seed).unwrap();
    let events = record(&core);
    let refreshed = run(core.refresh_family("lead", "lead"));
    core.dispatch();
    let keys: Vec<_> = refreshed.keys().collect();
    assert_eq!(keys, ["peer"]);
    assert!(refreshed["peer"].title == "Promoted" && !refreshed["peer"].is_nested_member());
    assert!(core.cached_summary("gone").is_none() && core.cached_summary("broken").is_some());
    let evs = events.take();
    let rm = ClientEvent::SessionsRemoved {
        ids: vec!["gone".into()],
    };
    let ch = ClientEvent::SessionsChanged {
        sessions: vec![refreshed["peer"].clone()],
    };
    assert!(evs.contains(&rm) && evs.contains(&ch));
    assert!(evs.contains(&ClientEvent::InventoryInvalidated));
    let keep = api
        .lines()
        .iter()
        .all(|l| !l.ends_with("/lead") && !l.ends_with("/solo"));
    assert!(keep);
    assert_eq!(run(core.refresh_family("solo", "solo")).len(), 0);
}
