//! OIDC PKCE sign-in, refresh-flight coalescing, grant persistence, and revocation tests.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use std::rc::Rc;

use futures::executor::block_on;

use super::*;
use crate::auth::testing::{
    FixedEntropy, GatedTransport, MemoryStore, ScriptedTransport, body_text, header, join2,
    poll_once,
};

type Creds = OidcCredentials<ScriptedTransport, MemoryStore>;
type OidcRes<T> = Result<T, OidcError>;
type OErr = OidcError;

const NOW: u64 = 1_700_000_000_000;
const SERVER: &str = "http://localhost:6767/omnigent/";
const HOST: &str = "localhost:6767";
const CB: &str = "ai.omnigent.ios:/oauth/callback";

fn srv() -> OidcServer {
    OidcServer::new(SERVER).unwrap()
}
fn new_creds() -> Creds {
    OidcCredentials::new(ScriptedTransport::new(), MemoryStore::default())
}
fn attempt() -> OidcSignInAttempt {
    begin_sign_in(&srv(), IOS_NATIVE_REDIRECT_URI, &FixedEntropy::counting()).unwrap()
}
fn state_of(att: &OidcSignInAttempt) -> String {
    Url::parse(att.authorize_url())
        .unwrap()
        .query_pairs()
        .find(|(k, _)| k == "native_state")
        .unwrap()
        .1
        .into_owned()
}
fn tx(creds: &Creds, status: u16, body: &str) {
    creds.transport().json(status, body);
}
fn resp(status: u16, loc: &str, body: &[u8]) -> HttpResponse {
    HttpResponse {
        status,
        headers: vec![HttpHeader::new("Location", loc)],
        body: body.to_vec(),
    }
}
fn done(creds: &Creds, att: &OidcSignInAttempt, url: Option<&str>) -> OidcRes<SignedIn> {
    let fallback = format!("{CB}?code=the-code&state={}", state_of(att));
    block_on(creds.complete_sign_in(att, url.unwrap_or(&fallback), NOW))
}
fn refresh(creds: &Creds) -> OidcRes<OidcSession> {
    block_on(creds.refresh(&srv(), NOW))
}
fn grant(tok: &str, user: Option<&str>) -> OidcGrant {
    OidcGrant {
        refresh_token: SecretString::new(tok),
        user_id: user.map(str::to_owned),
    }
}
fn stored(creds: &OidcCredentials<impl HttpTransport, MemoryStore>) -> Option<OidcGrant> {
    Some(OidcGrant::from_record(&creds.store().value(&srv().grant_key())?).unwrap())
}
fn put(creds: &OidcCredentials<impl HttpTransport, MemoryStore>, tok: &str, user: Option<&str>) {
    creds
        .store()
        .insert(&srv().grant_key(), &grant(tok, user).to_record());
}
fn gated(bodies: &[&str]) -> OidcCredentials<GatedTransport, MemoryStore> {
    let creds = OidcCredentials::new(GatedTransport::new("/oauth/token"), MemoryStore::default());
    put(&creds, "r1", None);
    for body in bodies {
        creds.transport().inner.json(200, body);
    }
    creds
}

#[test]
fn sign_in_pkce_loopback_and_callback_validation() {
    let creds = new_creds();
    tx(
        &creds,
        200,
        r#"{"token":"session-1","user_id":"u1","expires_in":3600,"refresh_token":"r1"}"#,
    );
    let att = attempt();
    let parsed = Url::parse(att.authorize_url()).unwrap();
    let q: Vec<_> = parsed.query_pairs().into_owned().collect();
    let (state, challenge) = (&q[1].1, &q[2].1);
    assert!(!format!("{att:?}").contains(state));
    let signed = done(
        &creds,
        &att,
        Some(&format!("{CB}?code=the-code&state={state}")),
    )
    .unwrap();
    assert_eq!(signed.session.token.expose(), "session-1");
    assert_eq!(signed.session.expires_at_ms, Some(NOW + 3_600_000));
    let ex = creds.transport().take().remove(0);
    let body = body_text(&ex);
    let pairs: Vec<_> = url::form_urlencoded::parse(body.as_bytes()).collect();
    assert_eq!(ex.url, "http://localhost:6767/omnigent/auth/native-token");
    assert_eq!(pkce::code_challenge_s256(&pairs[1].1), *challenge);
    assert_eq!(stored(&creds), Some(grant("r1", Some("u1"))));

    let desk = begin_sign_in(
        &srv(),
        "http://127.0.0.1:53682/callback",
        &FixedEntropy::counting(),
    )
    .unwrap();
    let dst = state_of(&desk);
    assert_eq!(
        desk.authorization_code(&format!(
            "http://127.0.0.1:53682/callback?code=c1&state={dst}"
        ))
        .unwrap()
        .expose(),
        "c1"
    );
    assert!(
        desk.authorization_code(&format!("http://127.0.0.1:1/callback?code=c1&state={dst}"))
            .is_err()
    );
    let rng = FixedEntropy::counting();
    for bad in [
        "https://example.com/cb",
        "http://localhost:53682/cb",
        "nodots:/cb",
    ] {
        assert_eq!(
            begin_sign_in(&srv(), bad, &rng),
            Err(OErr::RedirectNotAccepted { host: HOST.into() })
        );
    }
    assert_eq!(
        begin_sign_in(&srv(), IOS_NATIVE_REDIRECT_URI, &FixedEntropy::failing()),
        Err(OErr::BrowserUnavailable { host: HOST.into() })
    );

    let invalid = Err(OErr::InvalidCallback { host: HOST.into() });
    for pat in [
        "C?code=c&state=other",
        "C?code=a&code=b&state=S",
        "ai.omnigent.ios://evil/oauth/callback?code=c&state=S",
    ] {
        assert_eq!(
            done(
                &creds,
                &att,
                Some(&pat.replace('C', CB).replace('S', state))
            ),
            invalid
        );
    }
    let refused_url = format!("{CB}?error=access_denied&error_description=denied&state={state}");
    assert_eq!(
        done(&creds, &att, Some(&refused_url)),
        Err(OErr::SignInRefused {
            host: HOST.into(),
            description: Some("denied".into())
        })
    );
    assert!(form_items(Some("code=%zz")).is_none());
}

#[test]
fn exchange_caps_store_failures_unsafe_tokens_and_redirects() {
    let creds = new_creds();
    let att = attempt();
    put(&creds, "stale", None);
    tx(
        &creds,
        200,
        r#"{"token":"session-1","expires_in":20000000000}"#,
    );
    assert_eq!(
        done(&creds, &att, None).unwrap().session.expires_at_ms,
        Some(NOW + MAX_SESSION_LIFETIME_MS)
    );
    assert_eq!(stored(&creds), None);

    let fail = new_creds();
    fail.store().fail_set.set(true);
    tx(&fail, 200, r#"{"token":"session-1","refresh_token":"r1"}"#);
    tx(&fail, 200, "{}");
    let OErr::GrantNotSaved { revocation, .. } = done(&fail, &att, None).unwrap_err() else {
        panic!()
    };
    assert_eq!(revocation, RevokeOutcome::Revoked);
    assert_eq!(body_text(&fail.transport().take()[1]), "refresh_token=r1");

    let creds = new_creds();
    let kept = grant("r1", None);
    for tok in ["", "a b", "a\nb"] {
        put(&creds, "r1", None);
        tx(
            &creds,
            200,
            &json!({"token": tok, "refresh_token": "r2"}).to_string(),
        );
        assert_eq!(
            done(&creds, &att, None),
            Err(OErr::ExchangeFailed {
                host: HOST.into(),
                cause: ExchangeFailure::InvalidToken
            })
        );
        tx(&creds, 200, &json!({"access_token": tok}).to_string());
        assert_eq!(
            refresh(&creds),
            Err(OErr::Network {
                host: HOST.into(),
                cause: NetworkCause::InvalidToken
            })
        );
        assert_eq!(stored(&creds), Some(kept.clone()));
    }
    creds.transport().push(Ok(resp(302, "/omnigent/leak", &[])));
    assert_eq!(
        refresh(&creds),
        Err(OErr::Network {
            host: HOST.into(),
            cause: NetworkCause::Status(302)
        })
    );
}

#[test]
fn refresh_rotation_coalescing_handover_and_sign_out() {
    let creds = new_creds();
    let missing = OErr::NoStoredGrant { host: HOST.into() };
    assert_eq!(refresh(&creds), Err(missing.clone()));
    put(&creds, "r1", Some("u1"));
    tx(
        &creds,
        200,
        r#"{"access_token":"session-2","refresh_token":"r2","expires_in":600}"#,
    );
    let sess = refresh(&creds).unwrap();
    assert!(
        sess.renewal_delay_ms(NOW) == Some(540_000)
            && stored(&creds) == Some(grant("r2", Some("u1")))
    );
    tx(&creds, 500, r#"{"error":"server_error"}"#);
    assert!(matches!(refresh(&creds), Err(OErr::Network { .. })) && stored(&creds).is_some());
    for (status, body, want) in [
        (
            400,
            r#"{"error":"invalid_grant"}"#,
            OErr::GrantRejected { host: HOST.into() },
        ),
        (
            400,
            r#"{"error":"expired_token"}"#,
            OErr::GrantExpired { host: HOST.into() },
        ),
        (404, r#"{"detail":"Not Found"}"#, missing.clone()),
    ] {
        put(&creds, "r2", None);
        tx(&creds, status, body);
        assert!(refresh(&creds) == Err(want) && stored(&creds).is_none());
    }

    let creds = gated(&[r#"{"access_token":"session-2"}"#]);
    let gate = Rc::clone(&creds.transport().gate);
    let (s1, s2) = (srv(), OidcServer::new("http://LOCALHOST:6767/").unwrap());
    let both = join2(creds.refresh(&s1, NOW), creds.refresh(&s2, NOW));
    let ((a, b), ()) = block_on(join2(both, async { gate.open() }));
    assert!(a.unwrap().token.expose() == "session-2" && b.unwrap().token.expose() == "session-2");
    assert_eq!(creds.transport().inner.take().len(), 1);

    let creds = gated(&[
        r#"{"access_token":"never"}"#,
        r#"{"access_token":"session-3"}"#,
    ]);
    let gate = Rc::clone(&creds.transport().gate);
    let server = srv();
    let res = block_on(async {
        let mut leader = Box::pin(creds.refresh(&server, NOW));
        assert!(poll_once(leader.as_mut()).await.is_pending());
        let mut joiner = Box::pin(creds.refresh(&server, NOW));
        assert!(poll_once(joiner.as_mut()).await.is_pending());
        drop(leader);
        gate.open();
        joiner.await
    });
    assert_eq!(res.unwrap().token.expose(), "session-3");

    let creds = gated(&[
        r#"{"access_token":"s2","refresh_token":"r2"}"#,
        r#"{"revoked":true}"#,
    ]);
    let gate = Rc::clone(&creds.transport().gate);
    let (in_flight, (report, after)) = block_on(join2(creds.refresh(&srv(), NOW), async {
        let r = creds.sign_out(&srv()).await;
        let a = creds.refresh(&srv(), NOW).await;
        gate.open();
        (r, a)
    }));
    assert!(report.is_complete() && in_flight == Err(OErr::Cancelled) && after == Err(missing));

    let creds = new_creds();
    creds
        .transport()
        .push(Ok(resp(200, "https://idp.example.com", b"{}")));
    let cookie = SessionPresentation::Cookie("ap_session");
    assert_eq!(
        block_on(creds.is_accepted(&srv(), &SecretString::new("s1"), cookie)),
        Ok(true)
    );
    assert_eq!(
        header(&creds.transport().take()[0], "Cookie"),
        Some("ap_session=s1")
    );
    assert_eq!(
        OidcGrant::from_record(br#"{"version":2,"refreshToken":"r"}"#),
        None
    );
}
