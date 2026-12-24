//! Databricks sign-in, renewal, cancellation, sign-out race, and slice routing tests.

#![allow(
    clippy::too_many_lines,
    reason = "end-to-end Databricks sign-in and renewal lifecycle checks"
)]

use super::*;
use crate::connection::UrlPolicy;
use crate::engine::lock;
use crate::host::{ConnectionFailure, SocketEnd};
use crate::test_support::{
    Harness, connection_errors, databricks, json, last_phase, locked, offline, phases,
    route_databricks, workspace_host,
};

const TOKEN: &str = "/oidc/v1/token";

fn connect(harness: &mut Harness) -> Result<ConnectionPhase, CoreError> {
    harness.connect_to(&format!("{}/?o=42", workspace_host()))
}

fn signing_in() -> (Harness, DatabricksChallenge) {
    let mut h = databricks();
    route_databricks(&h, "access-1", 3_600);
    connect(&mut h).unwrap();
    let challenge = h.core.begin_databricks_sign_in(None).unwrap();
    (h, challenge)
}

fn complete(
    h: &mut Harness,
    challenge: &DatabricksChallenge,
) -> Result<ConnectedServer, CoreError> {
    let state = Url::parse(&challenge.authorize_url)
        .unwrap()
        .query_pairs()
        .find(|(k, _)| k == "state")
        .map(|(_, v)| v.into_owned())
        .unwrap();
    let attempt = challenge.attempt_id;
    let callback = format!("https://login.databricks.com/mobile-redirect?state={state}&code=abc");
    h.call(|c| async move { c.complete_databricks_sign_in(attempt, callback).await })
}

#[test]
fn build_client_validation_cancellation_and_exchange_or_save_failures() {
    let mut bad = Harness::with_databricks(
        UrlPolicy::Release,
        Some(DatabricksOAuthSettings {
            client_id: "not a client id!".into(),
            redirect_url: "https://login.databricks.com/mobile-redirect".into(),
        }),
    );
    assert!(matches!(
        connect(&mut bad).unwrap_err(),
        CoreError::Databricks { .. }
    ));
    assert!(matches!(last_phase(&bad), ConnectionPhase::Failed { .. }));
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

    // Cancel returns to SignInRequired once and invalidates the attempt.
    let (mut h, ch) = signing_in();
    h.pump();
    h.core.cancel_databricks_sign_in(ch.attempt_id);
    h.pump();
    assert!(matches!(
        last_phase(&h),
        ConnectionPhase::SignInRequired { reason: None, .. }
    ));
    h.events.take();
    h.core.cancel_databricks_sign_in(ch.attempt_id);
    h.core.cancel_databricks_sign_in(999);
    h.pump();
    assert_eq!(h.events.take(), []);
    assert!(matches!(
        complete(&mut h, &ch).unwrap_err(),
        CoreError::InvalidState { .. }
    ));
    let mut plain = Harness::new(UrlPolicy::Development);
    plain.core.cancel_databricks_sign_in(1);
    plain.pump();
    assert_eq!(plain.events.take(), []);

    // Refused exchange and store save error both return to SignInRequired with reason.
    for fail_store in [false, true] {
        let (mut h, ch) = signing_in();
        if fail_store {
            *lock(&h.store.set_failure) = Some(locked());
        } else {
            h.http
                .route(TOKEN, json(400, r#"{"error":"invalid_grant"}"#));
        }
        assert!(matches!(
            complete(&mut h, &ch).unwrap_err(),
            CoreError::Databricks { .. }
        ));
        assert!(matches!(
            last_phase(&h),
            ConnectionPhase::SignInRequired {
                reason: Some(_),
                ..
            }
        ));
    }
}

#[test]
fn offline_refresh_renewal_retry_sign_out_race_and_slice_routing() {
    // Sign in, then verify offline connect keeps grant and succeeds once back online.
    let (mut h, ch) = signing_in();
    complete(&mut h, &ch).unwrap();
    h.core.disconnect();
    h.pump();
    h.advance(4_000_000);
    h.http.fail_next(TOKEN, offline());
    assert!(!connect(&mut h).unwrap_err().requires_sign_in());
    assert!(matches!(last_phase(&h), ConnectionPhase::Failed { .. }));
    route_databricks(&h, "access-2", 3_600);
    assert!(matches!(
        connect(&mut h),
        Ok(ConnectionPhase::Connected { .. })
    ));

    // Transient renewal error emits event and retries after RENEWAL_RETRY_MS.
    h.events.take();
    h.http.fail_next(TOKEN, offline());
    h.advance(3_600_000);
    let ev = h.events.take();
    assert_eq!((connection_errors(&ev).len(), phases(&ev).len()), (1, 0));
    route_databricks(&h, "access-3", 3_600);
    h.advance(RENEWAL_RETRY_MS);
    assert!(
        h.events
            .take()
            .iter()
            .any(|e| matches!(e, CoreEvent::CredentialRotated { .. }))
    );

    // Sign-out during an in-flight refresh discards its rotated grant.
    let gate = h.http.hold(TOKEN);
    route_databricks(&h, "access-4", 3_600);
    h.advance(3_600_000);
    h.call(|c| async move { c.sign_out().await }).unwrap();
    assert_eq!(lock(&h.store.items).len(), 0);
    gate.send(()).unwrap();
    h.pump();
    assert_eq!(lock(&h.store.items).len(), 0);

    // Slice key propagates to redialed updates socket and session stream header.
    let (mut sh, sch) = signing_in();
    sh.http.route(
        "/api/2.0/omnigent/v1/sessions",
        json(200, r#"{"object":"list","data":[{"id":"conv_a","status":"idle","title":"A","created_at":1,"updated_at":1,"permission_level":4,"host_id":"host_a"}],"has_more":false}"#),
    );
    complete(&mut sh, &sch).unwrap();
    sh.pump();
    sh.sockets.last().1.ended(SocketEnd::Failed {
        failure: ConnectionFailure::Offline {
            message: "gone".into(),
        },
    });
    sh.pump();
    sh.advance(60_000);
    assert!(
        sh.sockets
            .last()
            .0
            .url
            .contains("omnigent_slice_key=host_a")
    );
    sh.core.open_session("conv_a".into());
    sh.pump();
    assert!(
        sh.streams
            .last()
            .2
            .headers
            .iter()
            .any(|hdr| hdr.name == omnigent_core::SLICE_KEY_HEADER && hdr.value == "host_a")
    );
}
