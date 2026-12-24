//! Session list paging: "Load more" and reloads that keep the loaded pages.

use std::sync::Arc;

use serde_json::{Value, json};

use crate::connection::UrlPolicy;
use crate::engine::lock;
use crate::events::{ConnectionPhase, CoreEvent, ErrorScope};
use crate::sessions::SessionListChange;
use crate::test_support::{Harness, envelope_response, json as respond};

/// The recorded list's rows, split into pages: rows before `split`, then the rest.
fn pages(split: usize) -> (String, String) {
    let recorded: Value =
        serde_json::from_str(&envelope_response("sessions/recorded-sessions-list.json")).unwrap();
    let rows = recorded["data"].as_array().unwrap();
    let page = |rows: &[Value], has_more: bool| {
        json!({
            "object": "list",
            "data": rows,
            "first_id": rows.first().map(|row| row["id"].clone()),
            "last_id": rows.last().map(|row| row["id"].clone()),
            "has_more": has_more,
        })
        .to_string()
    };
    (page(&rows[..split], true), page(&rows[split..], false))
}

fn connected_with_first_page() -> (Harness, String) {
    let mut harness = Harness::new(UrlPolicy::Development);
    harness.local_server();
    let (first, _) = pages(2);
    harness.http.route("/v1/sessions", respond(200, &first));
    let core = Arc::clone(&harness.core);
    let phase = harness
        .run(async move { core.connect("http://127.0.0.1:6767".into(), None).await })
        .unwrap();
    assert!(matches!(phase, ConnectionPhase::Connected { .. }));
    let cursor = serde_json::from_str::<Value>(&first).unwrap()["last_id"]
        .as_str()
        .unwrap()
        .to_owned();
    (harness, cursor)
}

fn paging(events: &[CoreEvent]) -> Vec<(bool, bool)> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::SessionListPagingChanged {
                has_more,
                is_loading,
            } => Some((*has_more, *is_loading)),
            _ => None,
        })
        .collect()
}

/// Whether `url` is the pinned read beside a reload's page.
fn is_pinned_read(url: &url::Url) -> bool {
    url.query_pairs()
        .any(|(key, value)| key == "pinned" && value == "true")
}

/// The `name` query value of every `GET /v1/sessions` page request (the pinned reads apart).
fn list_queries(harness: &Harness, name: &str) -> Vec<Option<String>> {
    lock(&harness.http.requests)
        .iter()
        .filter_map(|request| {
            let url = url::Url::parse(&request.url).unwrap();
            (url.path() == "/v1/sessions" && !is_pinned_read(&url)).then(|| {
                url.query_pairs()
                    .find(|(key, _)| key == name)
                    .map(|(_, value)| value.into_owned())
            })
        })
        .collect()
}

#[test]
fn the_first_page_reports_more_and_load_more_appends_the_next() {
    let (mut harness, cursor) = connected_with_first_page();
    assert_eq!(paging(&harness.events.take()), vec![(true, false)]);

    let (_, second) = pages(2);
    harness.http.route("/v1/sessions", respond(200, &second));
    harness.core.load_more_sessions();
    harness.pump();
    let events = harness.events.take();
    assert_eq!(paging(&events), vec![(true, true), (false, false)]);
    let upserted = events.iter().find_map(|event| match event {
        CoreEvent::SessionListChanged {
            change: SessionListChange::Upsert { sessions },
        } => Some(sessions.len()),
        _ => None,
    });
    assert_eq!(upserted, Some(1));
    assert_eq!(
        list_queries(&harness, "after").last().cloned().flatten(),
        Some(cursor)
    );

    // Every session is loaded: another Load more reads nothing.
    let requests = list_queries(&harness, "after").len();
    harness.core.load_more_sessions();
    harness.pump();
    assert_eq!(list_queries(&harness, "after").len(), requests);
}

#[test]
fn a_failed_load_more_reports_it_and_can_be_asked_for_again() {
    let (mut harness, _) = connected_with_first_page();
    harness
        .http
        .route("/v1/sessions", respond(500, r#"{"detail":"boom"}"#));
    harness.events.take();
    harness.core.load_more_sessions();
    harness.pump();
    let events = harness.events.take();
    assert_eq!(paging(&events), [(true, true), (true, false)]);
    assert!(
        events.iter().any(|event| matches!(
            event,
            CoreEvent::Error {
                scope: ErrorScope::SessionList,
                ..
            }
        )),
        "{events:#?}"
    );
    let (_, rest) = pages(2);
    harness.http.route("/v1/sessions", respond(200, &rest));
    harness.core.load_more_sessions();
    harness.pump();
    assert_eq!(
        paging(&harness.events.take()),
        [(true, true), (false, false)]
    );
}

#[test]
fn the_pages_hold_archived_sessions_only_while_the_sidebar_shows_them() {
    let (mut harness, cursor) = connected_with_first_page();
    let last =
        |harness: &Harness, name: &str| list_queries(harness, name).last().cloned().flatten();
    // The web's sidebar query: archived sessions are not read to be hidden.
    assert_eq!(last(&harness, "include_archived"), None);
    assert_eq!(last(&harness, "visibility").as_deref(), Some("all"));

    harness.core.set_sidebar_shows_archived(true);
    harness.pump();
    assert_eq!(last(&harness, "include_archived").as_deref(), Some("true"));
    assert_eq!(last(&harness, "after"), None, "the first page again");
    harness.core.load_more_sessions();
    harness.pump();
    assert_eq!(last(&harness, "include_archived").as_deref(), Some("true"));
    assert_eq!(last(&harness, "after"), Some(cursor));

    let reads = harness.http.list_reads();
    harness.core.set_sidebar_shows_archived(true);
    harness.pump();
    assert_eq!(harness.http.list_reads(), reads, "no change, no read");
    harness.core.set_sidebar_shows_archived(false);
    harness.pump();
    assert_eq!(last(&harness, "include_archived"), None);
    assert_eq!(
        last(&harness, "limit").as_deref(),
        Some("50"),
        "from the first page"
    );
}

/// A list row; a pinned one carries the pin label.
fn row(id: &str, pinned: bool) -> Value {
    let mut row = json!({"id": id, "status": "idle", "created_at": 1, "updated_at": 1});
    if pinned {
        row["labels"] = json!({"omnigent.pinned": "1700000000000"});
    }
    row
}

fn list_of(rows: &[Value], has_more: bool) -> String {
    json!({
        "data": rows,
        "last_id": rows.last().map(|row| row["id"].clone()),
        "has_more": has_more,
    })
    .to_string()
}

/// Each list change as `reset a b` or `upsert c`.
fn list_changes(events: &[CoreEvent]) -> Vec<String> {
    let line = |kind: &str, sessions: &[crate::sessions::SessionSummary]| {
        let ids: Vec<&str> = sessions.iter().map(|row| row.id.as_str()).collect();
        format!("{kind} {}", ids.join(" "))
    };
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::SessionListChanged { change } => Some(match change {
                SessionListChange::Reset { sessions } => line("reset", sessions),
                SessionListChange::Upsert { sessions } => line("upsert", sessions),
                SessionListChange::Remove { ids } => format!("remove {}", ids.join(" ")),
            }),
            _ => None,
        })
        .collect()
}

/// A local server whose first page is `a`, `b` (pinned) with more after it, and whose pinned
/// read answers `pins`.
fn server_with_pins(pins: &[Value]) -> Harness {
    let harness = Harness::new(UrlPolicy::Development);
    harness.local_server();
    harness.http.route(
        "/v1/sessions",
        respond(200, &list_of(&[row("a", false), row("b", true)], true)),
    );
    harness.http.route_query(
        "/v1/sessions",
        "pinned",
        "true",
        respond(200, &list_of(pins, false)),
    );
    harness
}

fn connect_local(harness: &mut Harness) {
    let core = Arc::clone(&harness.core);
    harness
        .run(async move { core.connect("http://127.0.0.1:6767".into(), None).await })
        .unwrap();
}

#[test]
fn the_pins_are_read_beside_the_first_page_and_show_with_it() {
    let mut harness = server_with_pins(&[row("b", true), row("old", true)]);
    // The first read out is the page; the pinned read does not wait for it.
    let page = harness.http.hold("/v1/sessions");
    connect_local(&mut harness);
    harness.pump();
    let pinned: Vec<url::Url> = lock(&harness.http.requests)
        .iter()
        .map(|request| url::Url::parse(&request.url).unwrap())
        .filter(|url| url.path() == "/v1/sessions" && is_pinned_read(url))
        .collect();
    assert_eq!(
        (harness.http.list_reads(), pinned.len()),
        (1, 1),
        "both at once"
    );
    // With the pinned families, as the web's Pinned query.
    assert!(
        pinned[0]
            .query_pairs()
            .any(|(name, value)| name == "expand_families" && value == "true")
    );
    assert_eq!(list_changes(&harness.events.take()), Vec::<String>::new());
    page.send(()).unwrap();
    harness.pump();
    // A pin past the first page shows with it.
    assert_eq!(list_changes(&harness.events.take()), ["reset a b old"]);
}
