//! Databricks sign-in and renewal through the real core: a host error or a user action at each
//! await.

use std::sync::Arc;

use super::*;
use crate::connection::UrlPolicy;
use crate::engine::lock;
use crate::test_support::{Harness, databricks, json, phases, route_databricks, workspace_host};

const TOKEN: &str = "/oidc/v1/token";

fn offline() -> crate::http::TransportError {
    crate::http::TransportError::Offline {
        message: "no route".into(),
    }
}

fn locked() -> crate::host::SecureStoreError {
    crate::host::SecureStoreError::Unavailable {
        message: "device locked".into(),
    }
}

fn connect(harness: &mut Harness) -> Result<ConnectionPhase, CoreError> {
    let core = Arc::clone(&harness.core);
    harness.run(async move {
        core.connect(format!("{}/?o=42", workspace_host()), None)
            .await
    })
}

fn callback_for(challenge: &DatabricksChallenge) -> String {
    let state = Url::parse(&challenge.authorize_url)
        .unwrap()
        .query_pairs()
        .find(|(name, _)| name == "state")
        .map(|(_, value)| value.into_owned())
        .unwrap();
    format!("https://login.databricks.com/mobile-redirect?state={state}&code=abc")
}

/// A harness on the sign-in screen of a workspace, the login started.
fn signing_in() -> (Harness, DatabricksChallenge) {
    let mut harness = databricks();
    route_databricks(&harness, "access-1", 3_600);
    connect(&mut harness).unwrap();
    let challenge = harness.core.begin_databricks_sign_in(None).unwrap();
    (harness, challenge)
}

fn complete(
    harness: &mut Harness,
    challenge: &DatabricksChallenge,
) -> Result<ConnectedServer, CoreError> {
    let core = Arc::clone(&harness.core);
    let attempt = challenge.attempt_id;
    let callback = callback_for(challenge);
    harness.run(async move { core.complete_databricks_sign_in(attempt, callback).await })
}

fn signed_in() -> Harness {
    let (mut harness, challenge) = signing_in();
    complete(&mut harness, &challenge).unwrap();
    harness.events.take();
    harness
}

fn last_phase(harness: &Harness) -> ConnectionPhase {
    phases(&harness.events.all()).pop().unwrap()
}

fn connection_errors(events: &[CoreEvent]) -> Vec<CoreError> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::Error {
                scope: ErrorScope::Connection,
                error,
            } => Some(error.clone()),
            _ => None,
        })
        .collect()
}

fn token_error(status: u16, code: &str) -> crate::http::HttpResponse {
    json(status, &serde_json::json!({ "error": code }).to_string())
}

#[test]
fn the_build_client_is_checked_when_a_workspace_is_used() {
    let mut harness = Harness::with_databricks(
        UrlPolicy::Release,
        Some(DatabricksOAuthSettings {
            client_id: "not a client id!".into(),
            redirect_url: "https://login.databricks.com/mobile-redirect".into(),
        }),
    );
    let error = connect(&mut harness).unwrap_err();
    assert!(matches!(error, CoreError::Databricks { .. }), "{error:?}");
    assert!(matches!(
        last_phase(&harness),
        ConnectionPhase::Failed { .. }
    ));
    assert_eq!(
        format!(
            "{:?}",
            DatabricksAuth::new(&DatabricksOAuthSettings {
                client_id: "omnigent-app".into(),
                redirect_url: "https://login.databricks.com/mobile-redirect".into(),
            })
        ),
        "DatabricksAuth { configured: true, .. }"
    );
}

#[test]
fn cancelling_a_login_returns_to_sign_in_once() {
    let (mut harness, challenge) = signing_in();
    harness.pump();
    harness.core.cancel_databricks_sign_in(challenge.attempt_id);
    harness.pump();
    assert!(matches!(
        last_phase(&harness),
        ConnectionPhase::SignInRequired { reason: None, .. }
    ));
    harness.events.take();
    // The same attempt again, or one that never existed, changes nothing.
    harness.core.cancel_databricks_sign_in(challenge.attempt_id);
    harness.core.cancel_databricks_sign_in(999);
    harness.pump();
    assert_eq!(harness.events.take(), []);
    let error = complete(&mut harness, &challenge).unwrap_err();
    assert!(matches!(error, CoreError::InvalidState { .. }), "{error:?}");

    // A core with no build client has nothing to cancel.
    let mut plain = Harness::new(UrlPolicy::Development);
    plain.core.cancel_databricks_sign_in(1);
    plain.pump();
    assert_eq!(plain.events.take(), []);
}

#[test]
fn a_refused_exchange_or_a_failed_save_returns_to_sign_in_with_the_reason() {
    let (mut harness, challenge) = signing_in();
    harness.http.route(TOKEN, token_error(400, "invalid_grant"));
    let error = complete(&mut harness, &challenge).unwrap_err();
    assert!(matches!(error, CoreError::Databricks { .. }), "{error:?}");
    assert!(matches!(
        last_phase(&harness),
        ConnectionPhase::SignInRequired {
            reason: Some(_),
            ..
        }
    ));

    let (mut harness, challenge) = signing_in();
    *lock(&harness.store.set_failure) = Some(locked());
    let error = complete(&mut harness, &challenge).unwrap_err();
    assert!(matches!(error, CoreError::Databricks { .. }), "{error:?}");
    assert!(matches!(
        last_phase(&harness),
        ConnectionPhase::SignInRequired {
            reason: Some(_),
            ..
        }
    ));
}

/// Offline at launch with a good grant: the app must offer Retry, not throw the user at a browser.
#[test]
fn a_network_failure_refreshing_the_saved_grant_is_not_a_sign_in_prompt() {
    let mut harness = signed_in();
    harness.core.disconnect();
    harness.pump();
    harness.advance(4_000_000);
    harness.http.fail_next(TOKEN, offline());
    let error = connect(&mut harness).unwrap_err();
    assert!(!error.requires_sign_in(), "{error:?}");
    assert!(
        matches!(last_phase(&harness), ConnectionPhase::Failed { .. }),
        "{:?}",
        last_phase(&harness)
    );
    // The grant is still there.
    route_databricks(&harness, "access-2", 3_600);
    assert!(matches!(
        connect(&mut harness),
        Ok(ConnectionPhase::Connected { .. })
    ));
}

#[test]
fn a_network_failure_at_renewal_keeps_the_connection_and_retries() {
    let mut harness = signed_in();
    harness.http.fail_next(TOKEN, offline());
    harness.advance(3_600_000);
    let events = harness.events.take();
    assert_eq!(connection_errors(&events).len(), 1, "{events:#?}");
    assert_eq!(phases(&events), []);

    route_databricks(&harness, "access-2", 3_600);
    harness.advance(RENEWAL_RETRY_MS);
    let events = harness.events.take();
    assert!(
        events
            .iter()
            .any(|event| matches!(event, CoreEvent::CredentialRotated { .. })),
        "{events:#?}"
    );
}

/// Signing out while a refresh is out: the rotated grant must not come back.
#[test]
fn signing_out_during_a_refresh_discards_its_result() {
    let mut harness = signed_in();
    let gate = harness.http.hold(TOKEN);
    route_databricks(&harness, "access-2", 3_600);
    harness.advance(3_600_000);
    let core = Arc::clone(&harness.core);
    harness.run(async move { core.sign_out().await }).unwrap();
    assert!(lock(&harness.store.items).is_empty());
    gate.send(()).unwrap();
    harness.pump();
    assert!(lock(&harness.store.items).is_empty(), "no grant comes back");
}

#[test]
fn a_session_on_a_known_host_and_the_updates_socket_carry_the_routing_key() {
    let (mut harness, challenge) = signing_in();
    harness.http.route(
        "/api/2.0/omnigent/v1/sessions",
        json(
            200,
            r#"{"object":"list","data":[{"id":"conv_a","status":"idle","title":"A","created_at":1,"updated_at":1,"permission_level":4,"host_id":"host_a"}],"has_more":false}"#,
        ),
    );
    complete(&mut harness, &challenge).unwrap();
    harness.pump();
    // The first socket opens before the first list names any host; the next one knows.
    let (_, first_socket, _) = harness.sockets.last();
    first_socket.ended(crate::host::SocketEnd::Failed {
        failure: crate::host::ConnectionFailure::Offline {
            message: "gone".into(),
        },
    });
    harness.pump();
    harness.advance(60_000);
    let (socket_request, _, _) = harness.sockets.last();
    assert!(
        socket_request.url.contains("omnigent_slice_key=host_a"),
        "{}",
        socket_request.url
    );
    harness.core.open_session("conv_a".into());
    harness.pump();
    let (_, _, stream_request) = harness.streams.last();
    assert!(
        stream_request.headers.iter().any(
            |header| header.name == omnigent_core::SLICE_KEY_HEADER && header.value == "host_a"
        ),
        "{stream_request:?}"
    );
}
