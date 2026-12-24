//! OIDC PKCE sign-in, refresh-flight coalescing, grant persistence, and revocation tests.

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
    let url = Url::parse(att.authorize_url()).unwrap();
    let mut query = url.query_pairs();
    let (_, value) = query.find(|(key, _)| key == "native_state").unwrap();
    value.into_owned()
}

fn tx(creds: &Creds, status: u16, body: &str) {
    creds.transport().json(status, body);
}

fn resp(status: u16, loc: &str, body: &[u8]) -> HttpResponse {
    let (headers, body) = (vec![HttpHeader::new("Location", loc)], body.to_vec());
    HttpResponse {
        status,
        headers,
        body,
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
    let (refresh_token, user_id) = (SecretString::new(tok), user.map(str::to_owned));
    OidcGrant {
        refresh_token,
        user_id,
    }
}

fn stored(creds: &OidcCredentials<impl HttpTransport, MemoryStore>) -> Option<OidcGrant> {
    let bytes = creds.store().value(&srv().grant_key())?;
    Some(OidcGrant::from_record(&bytes).unwrap())
}

fn put(creds: &OidcCredentials<impl HttpTransport, MemoryStore>, tok: &str, user: Option<&str>) {
    let rec = grant(tok, user).to_record();
    creds.store().insert(&srv().grant_key(), &rec);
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
fn sign_in_pkce_loopback_invalid_callbacks_and_form_decoding() {
    let creds = new_creds();
    let tok = r#"{"token":"session-1","user_id":"u1","expires_in":3600,"refresh_token":"r1"}"#;
    tx(&creds, 200, tok);
    let att = attempt();
    let parsed = Url::parse(att.authorize_url()).unwrap();
    let query: Vec<_> = parsed.query_pairs().into_owned().collect();
    let (state, challenge) = (&query[1].1, &query[2].1);
    assert!(query[0].1 == IOS_NATIVE_REDIRECT_URI && query[3].1 == "S256");
    assert!(!format!("{att:?}").contains(state));
    let url = format!("{CB}?code=the-code&state={state}");
    let signed = done(&creds, &att, Some(&url)).unwrap();
    assert_eq!(signed.session.token.expose(), "session-1");
    assert_eq!(signed.user_id.as_deref(), Some("u1"));
    assert_eq!(signed.session.expires_at_ms, Some(NOW + 3_600_000));
    let ex = creds.transport().take().remove(0);
    let raw_body = body_text(&ex);
    let pairs: Vec<_> = url::form_urlencoded::parse(raw_body.as_bytes()).collect();
    assert_eq!(ex.url, "http://localhost:6767/omnigent/auth/native-token");
    assert_eq!(
        header(&ex, "Content-Type"),
        Some("application/x-www-form-urlencoded")
    );
    assert!(pairs[0].0 == "code" && pairs[0].1 == "the-code");
    assert_eq!(pkce::code_challenge_s256(&pairs[1].1), *challenge);
    assert_eq!(stored(&creds), Some(grant("r1", Some("u1"))));
    assert_eq!(block_on(creds.has_stored_grant(&srv())), Ok(true));
    let redir = "http://127.0.0.1:53682/callback";
    let desk = begin_sign_in(&srv(), redir, &FixedEntropy::counting()).unwrap();
    let dst = state_of(&desk);
    let ok_cb = format!("{redir}?code=c1&state={dst}");
    let bad_cb = format!("http://127.0.0.1:1/callback?code=c1&state={dst}");
    assert_eq!(desk.authorization_code(&ok_cb).unwrap().expose(), "c1");
    assert!(desk.authorization_code(&bad_cb).is_err());
    let rejected = Err(OErr::RedirectNotAccepted { host: HOST.into() });
    let rng = FixedEntropy::counting();
    for bad in "https://example.com/cb http://localhost:53682/cb nodots:/cb".split(' ') {
        assert_eq!(begin_sign_in(&srv(), bad, &rng), rejected);
    }
    let no_rng = Err(OErr::BrowserUnavailable { host: HOST.into() });
    assert_eq!(
        begin_sign_in(&srv(), IOS_NATIVE_REDIRECT_URI, &FixedEntropy::failing()),
        no_rng
    );
    let ftp = Url::parse("ftp://example.com").unwrap();
    assert_eq!(OidcServer::from_url(ftp), Err(OErr::InvalidServerUrl));

    let invalid = Err(OErr::InvalidCallback { host: HOST.into() });
    let bad_pats = "C?code=c&state=other C?code=c C?state=S C?code=a&code=b&state=S C?error=access_denied ai.omnigent.ios://evil/oauth/callback?code=c&state=S omnigent:/oauth/callback?code=c&state=S";
    for pat in bad_pats.split(' ') {
        let cb_url = pat.replace('C', CB).replace('S', state);
        assert_eq!(done(&creds, &att, Some(&cb_url)), invalid, "{cb_url}");
    }
    let refused_url = format!("{CB}?error=access_denied&error_description=denied&state={state}");
    let description = Some("denied".into());
    let refused = OErr::SignInRefused {
        host: HOST.into(),
        description,
    };
    assert_eq!(done(&creds, &att, Some(&refused_url)), Err(refused));
    assert_eq!(creds.transport().take(), []);
    let mut custom = attempt();
    custom.state = SecretString::new("a+b");
    let raw_plus = format!("{CB}?code=c&state=a+b");
    let enc_plus = format!("{CB}?code=c%2B1&state=a%2Bb");
    assert!(custom.authorization_code(&raw_plus).is_err());
    assert_eq!(
        custom.authorization_code(&enc_plus).unwrap().expose(),
        "c+1"
    );
    assert!(form_items(Some("code=%zz")).is_none() && form_items(Some("code=%C3")).is_none());
}

#[test]
fn exchange_caps_store_failures_unsafe_tokens_and_redirects() {
    let creds = new_creds();
    let att = attempt();
    put(&creds, "stale", None);
    let cap = r#"{"token":"session-1","expires_in":20000000000}"#;
    tx(&creds, 200, cap);
    let signed = done(&creds, &att, None).unwrap();
    assert_eq!(
        signed.session.expires_at_ms,
        Some(NOW + MAX_SESSION_LIFETIME_MS)
    );
    assert_eq!(stored(&creds), None);
    put(&creds, "stale", None);
    creds.store().fail_delete.set(true);
    let zero = r#"{"token":"session-1","expires_in":0}"#;
    tx(&creds, 200, zero);
    let signed = done(&creds, &att, None).unwrap();
    assert!(signed.session.expires_at_ms.is_none() && signed.stale_grant_error.is_some());
    let fail = new_creds();
    fail.store().fail_set.set(true);
    let save_body = r#"{"token":"session-1","refresh_token":"r1"}"#;
    tx(&fail, 200, save_body);
    tx(&fail, 200, "{}");
    let err = done(&fail, &att, None).unwrap_err();
    let OErr::GrantNotSaved { revocation, .. } = err else {
        panic!("expected GrantNotSaved, got {err:?}");
    };
    assert_eq!(revocation, RevokeOutcome::Revoked);
    let rev = &fail.transport().take()[1];
    assert_eq!(rev.url, "http://localhost:6767/omnigent/oauth/revoke");
    assert_eq!(body_text(rev), "refresh_token=r1");

    let creds = new_creds();
    let kept = grant("r1", None);
    let net = |cause| {
        Err(OErr::Network {
            host: HOST.into(),
            cause,
        })
    };
    let cause = ExchangeFailure::InvalidToken;
    let bad_ex = Err(OErr::ExchangeFailed {
        host: HOST.into(),
        cause,
    });
    for tok in ["", "a b", "a;b", "a\nb", "caf\u{E9}"] {
        put(&creds, "r1", None);
        let sign_body = json!({"token": tok, "refresh_token": "r2"}).to_string();
        tx(&creds, 200, &sign_body);
        assert_eq!(done(&creds, &att, None), bad_ex);
        let ref_body = json!({"access_token": tok}).to_string();
        tx(&creds, 200, &ref_body);
        assert_eq!(refresh(&creds), net(NetworkCause::InvalidToken));
        assert_eq!(stored(&creds), Some(kept.clone()));
    }
    assert!(is_header_safe_token("eyJhbGciOiJIUzI1NiJ9.e30.sig-_~"));
    let redir = || Ok(resp(302, "/omnigent/leak", &[]));
    creds.transport().push(redir()).push(redir());
    let bad_grant = r#"{"error":"invalid_grant"}"#;
    tx(&creds, 400, bad_grant);
    let is_st = |res: OidcRes<SignedIn>, code: u16| matches!(res, Err(OErr::ExchangeFailed { cause: ExchangeFailure::Status { status, .. }, .. }) if status == code);
    assert!(is_st(done(&creds, &att, None), 302));
    assert_eq!(refresh(&creds), net(NetworkCause::Status(302)));
    assert!(is_st(done(&creds, &att, None), 400) && stored(&creds) == Some(kept));
}

#[test]
fn refresh_rotation_dead_grants_coalescing_and_handover() {
    let creds = new_creds();
    let missing = OErr::NoStoredGrant { host: HOST.into() };
    assert_eq!(refresh(&creds), Err(missing.clone()));
    let v2 = br#"{"version":2,"refreshToken":"r"}"#;
    creds.store().insert(&srv().grant_key(), v2);
    assert!(refresh(&creds) == Err(missing.clone()) && creds.transport().take().is_empty());
    put(&creds, "r1", Some("u1"));
    let ok = r#"{"access_token":"session-2","refresh_token":"r2","expires_in":600}"#;
    tx(&creds, 200, ok);
    let sess = refresh(&creds).unwrap();
    let rot = Some(grant("r2", Some("u1")));
    assert!(sess.renewal_delay_ms(NOW) == Some(540_000) && stored(&creds) == rot);
    let srv_err = r#"{"error":"server_error"}"#;
    tx(&creds, 500, srv_err);
    assert!(matches!(refresh(&creds), Err(OErr::Network { .. })) && stored(&creds) == rot);
    let rej = OErr::GrantRejected { host: HOST.into() };
    let exp = OErr::GrantExpired { host: HOST.into() };
    for (status, body, want) in [
        (400, r#"{"error":"invalid_grant"}"#, rej),
        (400, r#"{"error":"expired_token"}"#, exp),
        (404, r#"{"detail":"Not Found"}"#, missing),
    ] {
        put(&creds, "r2", None);
        tx(&creds, status, body);
        assert!(refresh(&creds) == Err(want) && stored(&creds).is_none());
    }

    let creds = gated(&[r#"{"access_token":"session-2"}"#]);
    let gate = Rc::clone(&creds.transport().gate);
    let server = srv();
    let other = OidcServer::new("http://LOCALHOST:6767/").unwrap();
    let both = join2(creds.refresh(&server, NOW), creds.refresh(&other, NOW));
    let ((first, second), ()) = block_on(join2(both, async { gate.open() }));
    assert_eq!(first.unwrap().token.expose(), "session-2");
    assert_eq!(second.unwrap().token.expose(), "session-2");
    assert_eq!(creds.transport().inner.take().len(), 1);
    let bodies = [
        r#"{"access_token":"never-read"}"#,
        r#"{"access_token":"session-3"}"#,
    ];
    let creds = gated(&bodies);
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
}

#[test]
fn sign_out_is_accepted_and_grant_record_codec() {
    let tok = r#"{"access_token":"session-2","refresh_token":"r2"}"#;
    let creds = gated(&[tok, r#"{"revoked":true}"#]);
    let gate = Rc::clone(&creds.transport().gate);
    let (in_flight, (report, after)) = block_on(join2(creds.refresh(&srv(), NOW), async {
        let report = creds.sign_out(&srv()).await;
        let after = creds.refresh(&srv(), NOW).await;
        gate.open();
        (report, after)
    }));
    assert!(report.revocation == Some(RevokeOutcome::Revoked) && report.is_complete());
    assert!(in_flight == Err(OErr::Cancelled) && stored(&creds).is_none());
    assert_eq!(after, Err(OErr::NoStoredGrant { host: HOST.into() }));
    let creds = new_creds();
    put(&creds, "r1", None);
    tx(&creds, 500, "{}");
    assert!(block_on(creds.sign_out(&srv())).is_complete() && stored(&creds).is_none());
    let key = srv().grant_key();
    creds.store().insert(&key, b"not a grant");
    let bad = block_on(creds.forget_grant(&srv()));
    assert_eq!(
        bad.load_error,
        Some(OErr::InvalidGrantRecord { host: HOST.into() })
    );
    assert_eq!(creds.store().value(&key), None);
    put(&creds, "r3", None);
    creds.store().fail_delete.set(true);
    tx(&creds, 200, "{}");
    assert!(!block_on(creds.sign_out(&srv())).is_complete());

    let creds = new_creds();
    let sess = SecretString::new("session-1");
    let cookie = SessionPresentation::Cookie("ap_session");
    let idp = "https://idp.example.com/login";
    for (status, ok) in [(200, true), (401, false), (302, false)] {
        creds.transport().push(Ok(resp(status, idp, b"{}")));
        assert_eq!(block_on(creds.is_accepted(&srv(), &sess, cookie)), Ok(ok));
    }
    assert_eq!(
        header(&creds.transport().take()[0], "Cookie"),
        Some("ap_session=session-1")
    );
    let bad = SecretString::new("bad token");
    let res = block_on(creds.is_accepted(&srv(), &bad, SessionPresentation::Bearer));
    assert_eq!(res, Err(OErr::SessionRejected { host: HOST.into() }));
    let orig = grant("refresh-1", Some("user-1"));
    assert_eq!(OidcGrant::from_record(&orig.to_record()), Some(orig));
    let null_uid = br#"{"version":1,"refreshToken":"r","userID":null}"#;
    assert_eq!(OidcGrant::from_record(null_uid), Some(grant("r", None)));
    let bads = r#"not-json|{"version":2,"refreshToken":"r"}|{"version":1,"refreshToken":""}"#;
    for raw in bads.split('|') {
        assert_eq!(OidcGrant::from_record(raw.as_bytes()), None);
    }
}
