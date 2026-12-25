//! Databricks sign-in, renewal, cancellation, sign-out race, and slice routing tests.

use super::*;
use crate::connection::UrlPolicy;
use crate::engine::lock;
use crate::events::CoreEvent;
use crate::host::SocketEnd;
use crate::test_support::{
    Harness, connection_errors, databricks, json, last_phase, locked, offline, offline_failure,
    phases, route_databricks, workspace_host,
};

const TOKEN: &str = "/oidc/v1/token";

fn connect(h: &mut Harness) -> Result<ConnectionPhase, CoreError> {
    h.connect_to(&format!("{}/?o=42", workspace_host()))
}

fn signing_in() -> (Harness, DatabricksChallenge) {
    let mut h = databricks();
    route_databricks(&h, "access-1", 3_600);
    connect(&mut h).unwrap();
    let ch = h.core.begin_databricks_sign_in(None).unwrap();
    (h, ch)
}

fn complete(h: &mut Harness, ch: &DatabricksChallenge) -> Result<ConnectedServer, CoreError> {
    let state = Url::parse(&ch.authorize_url)
        .unwrap()
        .query_pairs()
        .find(|(k, _)| k == "state")
        .map(|(_, v)| v.into_owned())
        .unwrap();
    let (attempt, cb) = (
        ch.attempt_id,
        format!("https://login.databricks.com/mobile-redirect?state={state}&code=abc"),
    );
    h.call(|c| async move { c.complete_databricks_sign_in(attempt, cb).await })
}

#[test]
fn validation_cancel_and_exchange_or_save_failures() {
    let mut bad = Harness::with_databricks(
        UrlPolicy::Release,
        Some(DatabricksOAuthSettings {
            client_id: "bad id!".into(),
            redirect_url: "https://login.databricks.com/mobile-redirect".into(),
        }),
    );
    assert!(matches!(
        connect(&mut bad).unwrap_err(),
        CoreError::Databricks { .. }
    ));

    let (mut h, ch) = signing_in();
    h.core.cancel_databricks_sign_in(ch.attempt_id);
    h.pump();
    assert!(matches!(
        last_phase(&h),
        ConnectionPhase::SignInRequired { reason: None, .. }
    ));
    assert!(matches!(
        complete(&mut h, &ch).unwrap_err(),
        CoreError::InvalidState { .. }
    ));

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
fn offline_refresh_renewal_sign_out_race_and_slice_routing() {
    let (mut h, ch) = signing_in();
    complete(&mut h, &ch).unwrap();
    h.core.disconnect();
    h.pump();
    h.advance(4_000_000);
    h.http.fail_next(TOKEN, offline());
    assert!(!connect(&mut h).unwrap_err().requires_sign_in());
    route_databricks(&h, "access-2", 3_600);
    assert!(matches!(
        connect(&mut h),
        Ok(ConnectionPhase::Connected { .. })
    ));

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

    let gate = h.http.hold(TOKEN);
    route_databricks(&h, "access-4", 3_600);
    h.advance(3_600_000);
    h.call(|c| async move { c.sign_out().await }).unwrap();
    gate.send(()).unwrap();
    h.pump();
    assert!(lock(&h.store.items).is_empty());

    let (mut sh, sch) = signing_in();
    sh.http.ok(
        "/api/2.0/omnigent/v1/sessions",
        r#"{"object":"list","data":[{"id":"conv_a","status":"idle","title":"A","created_at":1,"updated_at":1,"permission_level":4,"host_id":"host_a"}],"has_more":false}"#,
    );
    complete(&mut sh, &sch).unwrap();
    sh.sockets.last().1.ended(SocketEnd::Failed {
        failure: offline_failure(),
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
