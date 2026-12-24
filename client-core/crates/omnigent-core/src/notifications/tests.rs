//! Ported `NativeNotificationTests`, hosted auth / Databricks routing, and `useIdleNotifications`.

use omnigent_protocol::SessionListItem;
use serde_json::{Value, json};

use super::*;
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::testing::WORKSPACE_DOMAIN;
use crate::http::{HttpRequest, HttpResponse, TransportError};

const TOKEN: &str = "fixture-token-not-a-real-credential";

fn payload(server: &str, user: &str, workspace: &str, session: &str, event: &str) -> Value {
    json!({"omnigent": {
        "version": 1, "server_url": server, "user_id": user, "workspace_id": workspace,
        "session_id": session, "event_id": event, "kind": "approval"
    }})
}

fn default_payload() -> Value {
    payload("https://example.invalid", "alice", "0", "conv_a", "event_a")
}

fn route(value: &Value) -> NotificationRoute {
    NotificationRoute::from_payload(value).unwrap()
}

#[allow(
    clippy::unnecessary_wraps,
    reason = "mappers take host transport Result"
)]
fn response(status: u16, body: &str) -> Result<HttpResponse, TransportError> {
    Ok(HttpResponse {
        status,
        headers: Vec::new(),
        body: body.as_bytes().to_vec(),
    })
}

fn header<'a>(request: &'a HttpRequest, name: &str) -> Option<&'a str> {
    request
        .headers
        .iter()
        .find(|h| h.name.eq_ignore_ascii_case(name))
        .map(|h| h.value.as_str())
}

fn row(id: &str, status: &str, extra: &Value) -> SessionListItem {
    let mut value =
        json!({"id": id, "status": status, "created_at": 1, "title": format!("Title {id}")});
    if let (Some(obj), Some(extra)) = (value.as_object_mut(), extra.as_object()) {
        obj.extend(extra.clone());
    }
    serde_json::from_value(value).unwrap()
}

fn idle_view() -> ViewContext {
    ViewContext {
        active_session_id: Some("viewed".to_owned()),
        window_focused: true,
    }
}

fn turns(count: u64) -> Value {
    json!({ "turns_started": count })
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn scoped_route_canonicalizes_validates_and_checks_loopback() {
    let canonical = route(&payload(
        "https://EXAMPLE.invalid:443/api/one/",
        "alice",
        "0",
        "conv_a",
        "e1",
    ));
    assert_eq!(
        canonical.scope.server_url(),
        "https://example.invalid/api/one"
    );
    assert_ne!(
        canonical.scope,
        NotificationScope::in_default_workspace("https://example.invalid/api/two", "alice")
            .unwrap()
    );
    assert_ne!(
        canonical.scope,
        NotificationScope::in_default_workspace(canonical.scope.server_url(), "bob").unwrap()
    );
    assert_ne!(
        canonical.scope,
        NotificationScope::new(canonical.scope.server_url(), "alice", "1").unwrap()
    );
    assert_eq!(
        NotificationRoute::from_payload(&json!({"navigatePath": "/s/a"})),
        Err(NotificationError::MissingPayload)
    );

    for bad_session in ["../other", "conv_a?x=1", "conv_a/other", ""] {
        assert_eq!(
            NotificationRoute::from_payload(&payload(
                "https://example.invalid",
                "alice",
                "0",
                bad_session,
                "e"
            )),
            Err(NotificationError::InvalidIdentifier {
                field: "session_id"
            })
        );
    }
    for bad_server in [
        "file:///tmp",
        "https://u:p@example.invalid",
        "https://example.invalid?q=1",
    ] {
        assert!(matches!(
            NotificationRoute::from_payload(&payload(bad_server, "alice", "0", "conv_a", "e")),
            Err(NotificationError::InvalidServerUrl(_))
        ));
    }
    let mut bad_kind = default_payload();
    bad_kind["omnigent"]["kind"] = json!("open_url");
    assert!(matches!(
        NotificationRoute::from_payload(&bad_kind),
        Err(NotificationError::UnknownKind { .. })
    ));
    let mut v2 = default_payload();
    v2["omnigent"]["version"] = json!(2);
    assert!(matches!(
        NotificationRoute::from_payload(&v2),
        Err(NotificationError::UnsupportedVersion { .. })
    ));
    assert_eq!(
        NotificationScope::new("http://127.0.0.1", "", "0"),
        Err(NotificationError::EmptyIdentity { field: "user_id" })
    );
    assert_eq!(
        NotificationScope::new("https://example.com", "u", ""),
        Err(NotificationError::EmptyIdentity {
            field: "workspace_id"
        })
    );

    assert!(
        NotificationScope::in_default_workspace("http://127.0.0.1:6767", "local")
            .unwrap()
            .is_loopback_development()
    );
    assert!(
        NotificationScope::in_default_workspace("http://[::1]:6767", "local")
            .unwrap()
            .is_loopback_development()
    );
    assert!(NotificationScope::in_default_workspace("http://localhost:6767", "local").is_err());
    assert!(
        !NotificationScope::in_default_workspace("http://127.0.0.1", "alice")
            .unwrap()
            .is_loopback_development()
    );
    assert!(
        !NotificationScope::new("http://127.0.0.1", "local", "1")
            .unwrap()
            .is_loopback_development()
    );
}

#[test]
fn ledger_dedups_persists_bounds_and_validates_saved_json() {
    let mut ledger = NotificationLedger::new();
    let first = route(&default_payload());
    assert!(ledger.insert(&first) && !ledger.insert(&first));
    let mut ledger = NotificationLedger::from_json(&ledger.to_json()).unwrap();
    assert!(!ledger.insert(&first));
    for value in [
        payload("https://other.invalid", "alice", "0", "conv_a", "event_a"),
        payload("https://example.invalid", "bob", "0", "conv_a", "event_a"),
        payload("https://example.invalid", "alice", "1", "conv_a", "event_a"),
        payload("https://example.invalid", "alice", "0", "conv_b", "event_a"),
        payload("https://example.invalid", "alice", "0", "conv_a", "event_b"),
    ] {
        assert!(ledger.insert(&route(&value)));
    }
    assert!(NotificationLedger::from_json(&json!({"version": 1, "keys": [1]})).is_err());

    let event = |i: usize| {
        route(&payload(
            "https://example.invalid",
            "alice",
            "0",
            "conv_a",
            &format!("e_{i}"),
        ))
    };
    let mut bounded = NotificationLedger::new();
    for i in 0..=MAX_LEDGER_ENTRIES {
        assert!(bounded.insert(&event(i)));
    }
    assert_eq!(bounded.len(), MAX_LEDGER_ENTRIES);
    assert!(!bounded.insert(&event(MAX_LEDGER_ENTRIES)) && bounded.insert(&event(0)));

    let keys: Vec<String> = (0..MAX_LEDGER_ENTRIES + 3)
        .map(|i| format!("key{i}"))
        .collect();
    let trimmed = NotificationLedger::from_json(&json!({"version": 1, "keys": keys}))
        .unwrap()
        .to_json();
    assert_eq!(
        (
            trimmed["keys"].as_array().unwrap().len(),
            &trimmed["keys"][0]
        ),
        (MAX_LEDGER_ENTRIES, &json!("key3"))
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn http_push_contract_databricks_routing_and_foreground_presentation() {
    let endpoint = ServerEndpoint::new("https://example.invalid").unwrap();
    let reg = PushRegistration::new(
        "install_a",
        "ab",
        "sandbox",
        "ai.test",
        ["conv_b", "conv_a", "conv_a"].map(str::to_owned),
    )
    .unwrap();
    let req = register_request(&endpoint, None, &reg).unwrap();
    let body: Value = serde_json::from_slice(req.body.as_deref().unwrap()).unwrap();
    assert_eq!(
        (
            req.method.as_str(),
            &body["session_ids"],
            body.get("user_id")
        ),
        ("PUT", &json!(["conv_a", "conv_b"]), None)
    );
    assert!(PushRegistration::new("install/a", "ab", "sandbox", "ai.test", Vec::new()).is_err());
    assert!(PushRegistration::new("install_a", "", "sandbox", "ai.test", Vec::new()).is_err());

    assert_eq!(
        mutation_response(response(204, "")),
        Ok(PushSupport::Supported(()))
    );
    assert_eq!(
        mutation_response(response(404, "")),
        Ok(PushSupport::Unsupported)
    );
    assert_eq!(
        capabilities_response(response(302, "")),
        Err(PushError::Redirect { status: 302 })
    );
    assert_eq!(
        mutation_response(response(401, "")),
        Err(PushError::Unauthorized)
    );
    assert_eq!(
        mutation_response(response(403, "")),
        Err(PushError::Forbidden)
    );
    assert!(matches!(
        mutation_response(response(500, "boom")),
        Err(PushError::HttpStatus { status: 500, .. })
    ));
    assert_eq!(
        mutation_response(Err(TransportError::Cancelled)),
        Err(PushError::Transport(TransportError::Cancelled))
    );
    assert!(capabilities_response(response(200, r#"{"available":false,"missing_configuration":["APNS"],"workspace_id":"0","local_development":null}"#)).is_ok());
    assert!(
        capabilities_response(response(200, r#"{"available":"yes","workspace_id":"0"}"#)).is_err()
    );

    let root = format!("https://fixture.cloud.{WORKSPACE_DOMAIN}/api/2.0/omnigent");
    let dbx = ServerEndpoint::new(&format!("{root}?o=123")).unwrap();
    let bearer = SecretString::new(TOKEN);
    for r in [
        unregister_request(&dbx, Some(&bearer), "install_a").unwrap(),
        register_request(&dbx, Some(&bearer), &reg).unwrap(),
        capabilities_request(&dbx, Some(&bearer)).unwrap(),
    ] {
        assert_eq!(header(&r, "X-Databricks-Org-Id"), Some("123"));
        assert_eq!(
            header(&r, "Authorization"),
            Some(format!("Bearer {TOKEN}").as_str())
        );
        assert!(!r.url.contains('?') && r.url.starts_with(&format!("{root}/v1/notifications/")));
    }
    assert!(unregister_request(&dbx, Some(&bearer), "../install").is_err());

    let pushed = route(&default_payload());
    let viewing = ViewContext {
        active_session_id: Some("conv_a".into()),
        window_focused: true,
    };
    let mut presented = NotificationLedger::new();
    assert_eq!(
        foreground_presentation(&pushed, Some(&pushed.scope), &viewing, &mut presented),
        PushPresentation::SuppressViewed
    );
    assert_eq!(
        foreground_presentation(
            &pushed,
            Some(&pushed.scope),
            &ViewContext::default(),
            &mut presented
        ),
        PushPresentation::Duplicate
    );
    assert_eq!(
        foreground_presentation(
            &pushed,
            Some(&pushed.scope),
            &ViewContext {
                window_focused: false,
                ..viewing
            },
            &mut NotificationLedger::new()
        ),
        PushPresentation::Present
    );
}

#[test]
fn attention_tracker_settles_cancels_tracks_unseen_turns_and_elicitations() {
    let view = idle_view();
    let none = json!({});
    let mut tracker = AttentionTracker::new();
    tracker.observe(&[row("a", "running", &none)], &view, 0, true);
    tracker.observe(&[row("a", "idle", &none)], &view, 1_000, true);
    assert_eq!(tracker.due(&view, 1_000 + IDLE_SETTLE_MS - 1), []);
    let fired = tracker.due(&view, 1_000 + IDLE_SETTLE_MS);
    assert_eq!(
        (fired.len(), fired[0].kind, fired[0].default_body()),
        (1, NotificationKind::Completed, IDLE_BODY)
    );

    // Second finish stays silent until viewed, then reports Failed.
    tracker.observe(&[row("a", "running", &none)], &view, 20_000, true);
    tracker.observe(&[row("a", "failed", &none)], &view, 21_000, true);
    assert_eq!(tracker.next_deadline_ms(), None);
    let viewing_a = ViewContext {
        active_session_id: Some("a".into()),
        window_focused: true,
    };
    tracker.observe(&[row("a", "failed", &none)], &viewing_a, 22_000, true);
    tracker.observe(&[row("a", "running", &none)], &view, 23_000, true);
    tracker.observe(&[row("a", "failed", &none)], &view, 24_000, true);
    assert_eq!(
        tracker.due(&view, 24_000 + IDLE_SETTLE_MS)[0].kind,
        NotificationKind::Failed
    );

    // Resuming within settle window or leaving the list cancels the cue.
    tracker.observe(&[row("b", "running", &none)], &view, 40_000, true);
    tracker.observe(&[row("b", "idle", &none)], &view, 41_000, true);
    tracker.observe(&[row("b", "running", &none)], &view, 42_000, true);
    assert_eq!(tracker.next_deadline_ms(), None);
    tracker.observe(&[row("b", "idle", &none)], &view, 43_000, true);
    tracker.observe(&[], &view, 44_000, true);
    assert_eq!(tracker.due(&view, 90_000), []);

    // Turn wholly between snapshots notifies once; viewed session advances without notifying.
    let mut unseen = AttentionTracker::new();
    unseen.observe(&[row("a", "idle", &turns(3))], &view, 0, true);
    unseen.observe(&[row("a", "idle", &turns(4))], &view, 4_000, true);
    assert_eq!(unseen.due(&view, 4_000 + IDLE_SETTLE_MS).len(), 1);
    unseen.observe(&[row("a", "idle", &turns(5))], &viewing_a, 25_000, true);
    unseen.observe(&[row("a", "idle", &turns(5))], &view, 26_000, true);
    assert_eq!(unseen.due(&view, 80_000), []);

    // New elicitation fires immediately and cancels pending turn-end settle.
    let zero = json!({"pending_elicitations_count": 0});
    let one = json!({"pending_elicitations_count": 1});
    let mut elicit = AttentionTracker::new();
    assert_eq!(
        elicit.observe(&[row("e", "running", &one)], &view, 0, true),
        []
    );
    elicit.observe(&[row("e", "running", &zero)], &view, 1_000, true);
    elicit.observe(&[row("e", "idle", &zero)], &view, 2_000, true);
    let alert = elicit.observe(&[row("e", "idle", &one)], &view, 3_000, true);
    assert_eq!(
        (alert.len(), alert[0].kind, alert[0].default_body()),
        (1, NotificationKind::Approval, ELICITATION_BODY)
    );
    assert_eq!(elicit.next_deadline_ms(), None);
}

#[test]
fn suppressed_sessions_and_unread_badge_rules() {
    let view = idle_view();
    for (id, flags, before, after, can_notify) in [
        (
            "viewed",
            json!({}),
            json!({"pending_elicitations_count": 0}),
            json!({"pending_elicitations_count": 1}),
            true,
        ),
        (
            "offline",
            json!({"runner_online": false}),
            json!({"runner_online": false, "pending_elicitations_count": 0}),
            json!({"runner_online": false, "pending_elicitations_count": 1}),
            true,
        ),
        (
            "archived",
            json!({"archived": true}),
            json!({"archived": true, "pending_elicitations_count": 0}),
            json!({"archived": true, "pending_elicitations_count": 1}),
            true,
        ),
        (
            "muted",
            json!({}),
            json!({"pending_elicitations_count": 0}),
            json!({"pending_elicitations_count": 1}),
            false,
        ),
    ] {
        let mut tracker = AttentionTracker::new();
        tracker.observe(&[row(id, "running", &before)], &view, 0, can_notify);
        tracker.observe(&[row(id, "idle", &flags)], &view, 1_000, can_notify);
        assert_eq!(tracker.due(&view, 60_000), [], "{id}");
        assert_eq!(
            tracker.observe(&[row(id, "idle", &after)], &view, 61_000, can_notify),
            [],
            "{id}"
        );
    }

    let rows = [
        row("viewed", "idle", &json!({"pending_elicitations_count": 1})),
        row("waiting", "idle", &json!({"pending_elicitations_count": 2})),
        row("unseen", "idle", &json!({})),
        row("seen", "idle", &json!({})),
        row(
            "archived",
            "idle",
            &json!({"archived": true, "pending_elicitations_count": 1}),
        ),
    ];
    let ids: Vec<_> = unread_badge_ids(&rows, &view, |r| r.id == "unseen")
        .into_iter()
        .collect();
    assert_eq!(ids, ["unseen", "waiting"]);
    assert_eq!(
        unread_badge_ids(
            &rows,
            &ViewContext {
                window_focused: false,
                ..view
            },
            |_| false
        )
        .len(),
        2
    );
}
