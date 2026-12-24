//! OIDC PKCE sign-in, refresh-flight coalescing, grant persistence, and revocation tests.

use futures::executor::block_on;

use super::*;
use crate::auth::testing::{
    FixedEntropy, GatedTransport, MemoryStore, ScriptedTransport, body_text, header, join2,
    poll_once,
};

const NOW: u64 = 1_700_000_000_000;
const SERVER: &str = "http://localhost:6767/omnigent/";
const HOST: &str = "localhost:6767";

fn server() -> OidcServer {
    OidcServer::new(SERVER).unwrap()
}

fn credentials() -> OidcCredentials<ScriptedTransport, MemoryStore> {
    OidcCredentials::new(ScriptedTransport::new(), MemoryStore::default())
}

fn attempt() -> OidcSignInAttempt {
    begin_sign_in(
        &server(),
        IOS_NATIVE_REDIRECT_URI,
        &FixedEntropy::counting(),
    )
    .unwrap()
}

fn query_of(url: &str) -> Vec<(String, String)> {
    Url::parse(url)
        .unwrap()
        .query_pairs()
        .into_owned()
        .collect()
}

fn state_of(attempt: &OidcSignInAttempt) -> String {
    query_of(attempt.authorize_url())
        .into_iter()
        .find(|(name, _)| name == "native_state")
        .map(|(_, value)| value)
        .unwrap()
}

fn callback(items: &[(&str, &str)]) -> String {
    let mut url = Url::parse("ai.omnigent.ios:/oauth/callback").unwrap();
    if !items.is_empty() {
        url.query_pairs_mut().extend_pairs(items);
    }
    url.into()
}

fn good_callback(attempt: &OidcSignInAttempt) -> String {
    callback(&[("code", "the-code"), ("state", &state_of(attempt))])
}

fn form(request: &HttpRequest) -> Vec<(String, String)> {
    url::form_urlencoded::parse(body_text(request).as_bytes())
        .into_owned()
        .collect()
}

fn grant(token: &str, user: Option<&str>) -> OidcGrant {
    OidcGrant {
        refresh_token: SecretString::new(token),
        user_id: user.map(str::to_owned),
    }
}

fn stored(credentials: &OidcCredentials<impl HttpTransport, MemoryStore>) -> Option<OidcGrant> {
    credentials
        .store()
        .value(&server().grant_key())
        .map(|bytes| OidcGrant::from_record(&bytes).unwrap())
}

fn store_grant(credentials: &OidcCredentials<impl HttpTransport, MemoryStore>, grant: &OidcGrant) {
    credentials
        .store()
        .insert(&server().grant_key(), &grant.to_record());
}

#[test]
fn sign_in_builds_pkce_url_exchanges_code_and_supports_loopback_redirects() {
    let credentials = credentials();
    credentials.transport().json(
        200,
        r#"{"token":"session-1","user_id":"u1","expires_in":3600,"refresh_token":"r1"}"#,
    );
    let attempt = attempt();
    let query = query_of(attempt.authorize_url());
    assert_eq!(query[0].1, IOS_NATIVE_REDIRECT_URI);
    assert_eq!(query[3].1, "S256");
    let state = &query[1].1;
    let challenge = query[2].1.clone();
    assert!(!format!("{attempt:?}").contains(state));

    let signed_in = block_on(credentials.complete_sign_in(
        &attempt,
        &callback(&[("code", "the-code"), ("state", state)]),
        NOW,
    ))
    .unwrap();
    assert_eq!(signed_in.session.token.expose(), "session-1");
    assert_eq!(signed_in.session.expires_at_ms, Some(NOW + 3_600_000));
    assert_eq!(signed_in.user_id.as_deref(), Some("u1"));

    let exchange = credentials.transport().take().remove(0);
    assert_eq!(
        exchange.url,
        "http://localhost:6767/omnigent/auth/native-token"
    );
    assert_eq!(
        header(&exchange, "Content-Type"),
        Some("application/x-www-form-urlencoded")
    );
    let pairs = form(&exchange);
    assert_eq!(pairs[0], ("code".into(), "the-code".into()));
    assert_eq!(pkce::code_challenge_s256(&pairs[1].1), challenge);
    assert_eq!(stored(&credentials), Some(grant("r1", Some("u1"))));
    assert_eq!(block_on(credentials.has_stored_grant(&server())), Ok(true));

    // Loopback desktop redirect validates exact port; bad redirects and schemes fail closed.
    let redirect = "http://127.0.0.1:53682/callback";
    let desktop = begin_sign_in(&server(), redirect, &FixedEntropy::counting()).unwrap();
    let d_state = state_of(&desktop);
    assert_eq!(
        desktop
            .authorization_code(&format!("{redirect}?code=c1&state={d_state}"))
            .unwrap()
            .expose(),
        "c1"
    );
    assert!(
        desktop
            .authorization_code(&format!(
                "http://127.0.0.1:1/callback?code=c1&state={d_state}"
            ))
            .is_err()
    );
    for bad in [
        "https://example.com/cb",
        "http://localhost:53682/cb",
        "nodots:/cb",
    ] {
        assert_eq!(
            begin_sign_in(&server(), bad, &FixedEntropy::counting()),
            Err(OidcError::RedirectNotAccepted { host: HOST.into() })
        );
    }
    assert_eq!(
        begin_sign_in(&server(), IOS_NATIVE_REDIRECT_URI, &FixedEntropy::failing()),
        Err(OidcError::BrowserUnavailable { host: HOST.into() })
    );
    assert_eq!(
        OidcServer::from_url(Url::parse("ftp://example.com").unwrap()),
        Err(OidcError::InvalidServerUrl)
    );
}

#[test]
fn invalid_callbacks_and_form_decoding_never_exchange() {
    let credentials = credentials();
    let attempt = attempt();
    let state = state_of(&attempt);
    let invalid = OidcError::InvalidCallback { host: HOST.into() };
    for (url, expected) in [
        (
            callback(&[("code", "c"), ("state", "other")]),
            invalid.clone(),
        ),
        (callback(&[("code", "c")]), invalid.clone()),
        (callback(&[("state", &state)]), invalid.clone()),
        (
            callback(&[("code", "a"), ("code", "b"), ("state", &state)]),
            invalid.clone(),
        ),
        (
            format!("ai.omnigent.ios://evil/oauth/callback?code=c&state={state}"),
            invalid.clone(),
        ),
        (
            format!("omnigent:/oauth/callback?code=c&state={state}"),
            invalid.clone(),
        ),
        (
            callback(&[
                ("error", "access_denied"),
                ("error_description", "denied"),
                ("state", &state),
            ]),
            OidcError::SignInRefused {
                host: HOST.into(),
                description: Some("denied".into()),
            },
        ),
        (callback(&[("error", "access_denied")]), invalid),
    ] {
        assert_eq!(
            block_on(credentials.complete_sign_in(&attempt, &url, NOW)),
            Err(expected),
            "{url}"
        );
    }
    assert_eq!(credentials.transport().take(), []);

    // Form decoding distinguishes `+` (space) from `%2B` and rejects bad percent-escapes.
    let mut custom = begin_sign_in(
        &server(),
        IOS_NATIVE_REDIRECT_URI,
        &FixedEntropy::counting(),
    )
    .unwrap();
    custom.state = SecretString::new("a+b");
    assert!(
        custom
            .authorization_code("ai.omnigent.ios:/oauth/callback?code=c&state=a+b")
            .is_err()
    );
    assert_eq!(
        custom
            .authorization_code("ai.omnigent.ios:/oauth/callback?code=c%2B1&state=a%2Bb")
            .unwrap()
            .expose(),
        "c+1"
    );
    assert_eq!(form_items(Some("code=%zz")), None);
    assert_eq!(form_items(Some("code=%C3")), None);
}

#[test]
fn exchange_handles_missing_refresh_expires_cap_and_store_failures() {
    let creds = credentials();
    store_grant(&creds, &grant("stale", None));
    creds
        .transport()
        .json(200, r#"{"token":"session-1","expires_in":20000000000}"#);
    let attempt = attempt();
    let signed_in =
        block_on(creds.complete_sign_in(&attempt, &good_callback(&attempt), NOW)).unwrap();
    assert_eq!(
        signed_in.session.expires_at_ms,
        Some(NOW + MAX_SESSION_LIFETIME_MS)
    );
    assert_eq!(stored(&creds), None);

    // Non-positive or non-numeric expires_in becomes session-only; delete error is surfaced.
    store_grant(&creds, &grant("stale", None));
    creds.store().fail_delete.set(true);
    creds
        .transport()
        .json(200, r#"{"token":"session-1","expires_in":0}"#);
    let signed_in =
        block_on(creds.complete_sign_in(&attempt, &good_callback(&attempt), NOW)).unwrap();
    assert_eq!(signed_in.session.expires_at_ms, None);
    assert!(signed_in.stale_grant_error.is_some());

    // Unsavable refresh grant is immediately revoked on the server.
    let creds = credentials();
    creds.store().fail_set.set(true);
    creds
        .transport()
        .json(200, r#"{"token":"session-1","refresh_token":"r1"}"#)
        .json(200, "{}");
    let err =
        block_on(creds.complete_sign_in(&attempt, &good_callback(&attempt), NOW)).unwrap_err();
    assert!(matches!(
        err,
        OidcError::GrantNotSaved {
            revocation: RevokeOutcome::Revoked,
            ..
        }
    ));
    let revoke = &creds.transport().take()[1];
    assert_eq!(revoke.url, "http://localhost:6767/omnigent/oauth/revoke");
    assert_eq!(
        form(revoke),
        [("refresh_token".to_owned(), "r1".to_owned())]
    );
}

#[test]
fn unsafe_tokens_redirects_and_rejected_exchanges_protect_grant() {
    let credentials = credentials();
    let attempt = attempt();
    let kept = grant("r1", None);
    for token in ["", "a b", "a;b", "a\nb", "caf\u{E9}"] {
        store_grant(&credentials, &kept);
        credentials.transport().json(
            200,
            &json!({"token": token, "refresh_token": "r2"}).to_string(),
        );
        assert_eq!(
            block_on(credentials.complete_sign_in(&attempt, &good_callback(&attempt), NOW)),
            Err(OidcError::ExchangeFailed {
                host: HOST.into(),
                cause: ExchangeFailure::InvalidToken
            })
        );
        credentials
            .transport()
            .json(200, &json!({"access_token": token}).to_string());
        assert_eq!(
            block_on(credentials.refresh(&server(), NOW)),
            Err(OidcError::Network {
                host: HOST.into(),
                cause: NetworkCause::InvalidToken
            })
        );
        assert_eq!(stored(&credentials), Some(kept.clone()));
    }
    assert!(is_header_safe_token("eyJhbGciOiJIUzI1NiJ9.e30.sig-_~"));

    // 302 redirects are never followed and 400 exchange keeps existing grant.
    let redirect = || HttpResponse {
        status: 302,
        headers: vec![HttpHeader::new("Location", "/omnigent/leak")],
        body: Vec::new(),
    };
    credentials.transport().push(Ok(redirect()));
    assert!(matches!(
        block_on(credentials.complete_sign_in(&attempt, &good_callback(&attempt), NOW)),
        Err(OidcError::ExchangeFailed {
            cause: ExchangeFailure::Status { status: 302, .. },
            ..
        })
    ));
    credentials.transport().push(Ok(redirect()));
    assert_eq!(
        block_on(credentials.refresh(&server(), NOW)),
        Err(OidcError::Network {
            host: HOST.into(),
            cause: NetworkCause::Status(302)
        })
    );
    credentials
        .transport()
        .json(400, r#"{"error":"invalid_grant"}"#);
    assert!(matches!(
        block_on(credentials.complete_sign_in(&attempt, &good_callback(&attempt), NOW)),
        Err(OidcError::ExchangeFailed {
            cause: ExchangeFailure::Status { status: 400, .. },
            ..
        })
    ));
    assert_eq!(stored(&credentials), Some(kept));
}

#[test]
fn refresh_mints_rotates_clears_dead_grants_and_preserves_on_network_error() {
    let credentials = credentials();
    // Missing or corrupt record sends no HTTP.
    assert_eq!(
        block_on(credentials.refresh(&server(), NOW)),
        Err(OidcError::NoStoredGrant { host: HOST.into() })
    );
    credentials.store().insert(
        &server().grant_key(),
        br#"{"version":2,"refreshToken":"r"}"#,
    );
    assert_eq!(
        block_on(credentials.refresh(&server(), NOW)),
        Err(OidcError::NoStoredGrant { host: HOST.into() })
    );
    assert_eq!(credentials.transport().take(), []);

    // Mint + rotate refresh token.
    store_grant(&credentials, &grant("r1", Some("u1")));
    credentials.transport().json(
        200,
        r#"{"access_token":"session-2","refresh_token":"r2","expires_in":600}"#,
    );
    let session = block_on(credentials.refresh(&server(), NOW)).unwrap();
    assert_eq!(session.renewal_delay_ms(NOW), Some(540_000));
    assert_eq!(stored(&credentials), Some(grant("r2", Some("u1"))));

    // Transient 500 / Offline preserves stored grant.
    credentials
        .transport()
        .json(500, r#"{"error":"server_error"}"#);
    assert!(matches!(
        block_on(credentials.refresh(&server(), NOW)),
        Err(OidcError::Network { .. })
    ));
    assert_eq!(stored(&credentials), Some(grant("r2", Some("u1"))));

    // Dead grants are forgotten.
    for (status, body, expected) in [
        (
            400,
            r#"{"error":"invalid_grant"}"#,
            OidcError::GrantRejected { host: HOST.into() },
        ),
        (
            400,
            r#"{"error":"expired_token"}"#,
            OidcError::GrantExpired { host: HOST.into() },
        ),
        (
            404,
            r#"{"detail":"Not Found"}"#,
            OidcError::NoStoredGrant { host: HOST.into() },
        ),
    ] {
        store_grant(&credentials, &grant("r2", None));
        credentials.transport().json(status, body);
        assert_eq!(block_on(credentials.refresh(&server(), NOW)), Err(expected));
        assert_eq!(stored(&credentials), None);
    }
}

#[test]
fn concurrent_and_abandoned_refreshes_coalesce_and_hand_over() {
    let credentials =
        OidcCredentials::new(GatedTransport::new("/oauth/token"), MemoryStore::default());
    store_grant(&credentials, &grant("r1", None));
    credentials
        .transport()
        .inner
        .json(200, r#"{"access_token":"session-2"}"#);
    let gate = std::rc::Rc::clone(&credentials.transport().gate);
    let other_spelling = OidcServer::new("http://LOCALHOST:6767/").unwrap();
    let ((first, second), ()) = block_on(join2(
        join2(
            credentials.refresh(&server(), NOW),
            credentials.refresh(&other_spelling, NOW),
        ),
        async { gate.open() },
    ));
    assert_eq!(first.unwrap().token.expose(), "session-2");
    assert_eq!(second.unwrap().token.expose(), "session-2");
    assert_eq!(credentials.transport().inner.take().len(), 1);

    // Dropping the leader hands execution over to the joiner.
    let credentials =
        OidcCredentials::new(GatedTransport::new("/oauth/token"), MemoryStore::default());
    store_grant(&credentials, &grant("r1", None));
    credentials
        .transport()
        .inner
        .json(200, r#"{"access_token":"never-read"}"#)
        .json(200, r#"{"access_token":"session-3"}"#);
    let gate = std::rc::Rc::clone(&credentials.transport().gate);
    let srv = server();
    let result = block_on(async {
        let mut leader = Box::pin(credentials.refresh(&srv, NOW));
        assert!(poll_once(leader.as_mut()).await.is_pending());
        let mut joiner = Box::pin(credentials.refresh(&srv, NOW));
        assert!(poll_once(joiner.as_mut()).await.is_pending());
        drop(leader);
        gate.open();
        joiner.await
    });
    assert_eq!(result.unwrap().token.expose(), "session-3");
}

#[test]
fn sign_out_forgets_revokes_cancels_in_flight_refresh_and_survives_errors() {
    let gated = OidcCredentials::new(GatedTransport::new("/oauth/token"), MemoryStore::default());
    store_grant(&gated, &grant("r1", None));
    gated
        .transport()
        .inner
        .json(200, r#"{"access_token":"session-2","refresh_token":"r2"}"#)
        .json(200, r#"{"revoked":true}"#);
    let gate = std::rc::Rc::clone(&gated.transport().gate);
    let (in_flight, (report, after)) = block_on(join2(gated.refresh(&server(), NOW), async {
        let report = gated.sign_out(&server()).await;
        let after = gated.refresh(&server(), NOW).await;
        gate.open();
        (report, after)
    }));
    assert_eq!(report.revocation, Some(RevokeOutcome::Revoked));
    assert!(report.is_complete());
    assert_eq!(in_flight, Err(OidcError::Cancelled));
    assert_eq!(after, Err(OidcError::NoStoredGrant { host: HOST.into() }));
    assert_eq!(stored(&gated), None);

    // Revoke failure still clears grant; delete failure reports incomplete; corrupt grant deleted.
    let creds = credentials();
    store_grant(&creds, &grant("r1", None));
    creds.transport().json(500, "{}");
    let failed_revoke = block_on(creds.sign_out(&server()));
    assert!(failed_revoke.is_complete() && stored(&creds).is_none());

    creds.store().insert(&server().grant_key(), b"not a grant");
    let bad = block_on(creds.forget_grant(&server()));
    assert_eq!(
        bad.load_error,
        Some(OidcError::InvalidGrantRecord { host: HOST.into() })
    );
    assert_eq!(creds.store().value(&server().grant_key()), None);

    store_grant(&creds, &grant("r3", None));
    creds.store().fail_delete.set(true);
    creds.transport().json(200, "{}");
    assert!(!block_on(creds.sign_out(&server())).is_complete());
}

#[test]
fn is_accepted_and_grant_record_codec_enforce_protocol_contracts() {
    let credentials = credentials();
    let token = SecretString::new("session-1");
    for (status, accepted) in [(200, true), (401, false), (302, false)] {
        credentials.transport().push(Ok(HttpResponse {
            status,
            headers: vec![HttpHeader::new("Location", "https://idp.example.com/login")],
            body: b"{}".to_vec(),
        }));
        assert_eq!(
            block_on(credentials.is_accepted(
                &server(),
                &token,
                SessionPresentation::Cookie("ap_session")
            )),
            Ok(accepted)
        );
    }
    assert_eq!(
        header(&credentials.transport().take()[0], "Cookie"),
        Some("ap_session=session-1")
    );
    assert_eq!(
        block_on(credentials.is_accepted(
            &server(),
            &SecretString::new("bad token"),
            SessionPresentation::Bearer
        )),
        Err(OidcError::SessionRejected { host: HOST.into() })
    );

    let original = grant("refresh-1", Some("user-1"));
    assert_eq!(
        OidcGrant::from_record(&original.to_record()),
        Some(original)
    );
    assert_eq!(
        OidcGrant::from_record(br#"{"version":1,"refreshToken":"r","userID":null}"#),
        Some(grant("r", None))
    );
    for bad in [
        &b"not-json"[..],
        br#"{"version":2,"refreshToken":"r"}"#,
        br#"{"version":1,"refreshToken":""}"#,
    ] {
        assert_eq!(OidcGrant::from_record(bad), None);
    }
}
