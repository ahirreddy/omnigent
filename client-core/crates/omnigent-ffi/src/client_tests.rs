//! Sign-in, accounts, composer, attachments, demo upload, and paired-workspace FFI tests.

#![allow(
    clippy::too_many_lines,
    reason = "end-to-end journeys verify multi-step state transitions in one flow"
)]

use std::sync::Arc;
use std::sync::atomic::Ordering;

use omnigent_core::auth::SecretString;

use super::*;
use crate::connection::UrlPolicy;
use crate::errors::AuthErrorKind;
use crate::events::{AuthenticationMode, SignInMethod};
use crate::host::{HttpHeader, HttpRequest, HttpResponse, TransportError};
use crate::test_support::{
    FakeHttp, Harness, connected, connection_errors, json, last_phase, locked, phases,
};

const SERVER: &str = "http://127.0.0.1:6797";
const REDIRECT: &str = "http://127.0.0.1:50000/oauth/callback";
const SESSION: &str = "session_a";

fn timed_out() -> TransportError {
    TransportError::Timeout {
        message: "no answer".into(),
    }
}

fn route_oidc_tokens(harness: &Harness, access: &str, expires_in: u64) {
    harness.http.route(
        "/auth/native-token",
        json(
            200,
            &serde_json::json!({
                "token": access, "refresh_token": "grant-1", "user_id": "ada", "expires_in": expires_in
            })
            .to_string(),
        ),
    );
    harness.http.route(
        "/oauth/token",
        json(
            200,
            &serde_json::json!({"access_token": access, "expires_in": expires_in}).to_string(),
        ),
    );
}

fn oidc_server() -> Harness {
    let harness = Harness::new(UrlPolicy::Development);
    harness.http.route(
        "/.well-known/omnigent.json",
        json(
            200,
            r#"{"manifest_version":1,"server_name":"Lab","auth":{"mode":"oidc","native_redirect_uris":["ai.omnigent.ios:/callback"]}}"#,
        ),
    );
    harness.http.route(
        "/v1/info",
        json(
            200,
            r#"{"single_user":false,"accounts_enabled":false,"login_url":"/auth/login"}"#,
        ),
    );
    harness
        .http
        .route("/v1/me", json(200, r#"{"user_id":"ada"}"#));
    harness.http.route(
        "/v1/sessions",
        json(200, r#"{"object":"list","data":[],"has_more":false}"#),
    );
    harness.http.route("/oauth/revoke", json(200, "{}"));
    route_oidc_tokens(&harness, "token-1", 3_600);
    harness
}

fn accounts_server(needs_setup: bool) -> Harness {
    let harness = Harness::new(UrlPolicy::Development);
    harness.http.route(
        "/.well-known/omnigent.json",
        json(200, r#"{"manifest_version":1,"auth":{"mode":"accounts"}}"#),
    );
    harness.http.route(
        "/v1/info",
        json(
            200,
            &serde_json::json!({"single_user": false, "accounts_enabled": true, "needs_setup": needs_setup, "login_url": "/login"}).to_string(),
        ),
    );
    harness.http.route(
        "/auth/login",
        json(
            200,
            r#"{"token":"tok-1","expires_in":3600,"user":{"id":"u1"}}"#,
        ),
    );
    harness
        .http
        .route("/v1/me", json(200, r#"{"user_id":"u1"}"#));
    harness.http.route(
        "/v1/sessions",
        json(200, r#"{"object":"list","data":[],"has_more":false}"#),
    );
    harness
}

fn connect(harness: &mut Harness) -> Result<ConnectionPhase, CoreError> {
    harness.connect_to(SERVER)
}

fn sign_in_oidc(harness: &mut Harness) -> ConnectedServer {
    connect(harness).unwrap();
    let challenge = harness.core.begin_oidc_sign_in(REDIRECT.into()).unwrap();
    let state = url::Url::parse(&challenge.authorize_url)
        .unwrap()
        .query_pairs()
        .find(|(k, _)| k == "native_state")
        .map(|(_, v)| v.into_owned())
        .unwrap();
    let callback = format!("{}?state={state}&code=abc", challenge.redirect_uri);
    harness
        .call(|core| async move {
            core.complete_oidc_sign_in(challenge.attempt_id, callback)
                .await
        })
        .unwrap()
}

#[test]
fn oidc_discovery_sign_in_renewal_restore_sign_out_and_drop() {
    let mut harness = oidc_server();
    let discovery = harness
        .call(|core| async move { core.discover_server(SERVER.into()).await })
        .unwrap();
    assert_eq!(discovery.auth_mode, Some(AuthMode::Oidc));
    assert_eq!(
        discovery.native_redirect_uris,
        ["ai.omnigent.ios:/callback"]
    );
    assert!(matches!(
        harness
            .call(|core| async move { core.discover_server("::not a url::".into()).await })
            .unwrap_err(),
        CoreError::InvalidUrl { .. }
    ));

    let ConnectionPhase::SignInRequired {
        methods,
        mode,
        reason,
        server_name,
        ..
    } = connect(&mut harness).unwrap()
    else {
        panic!("expected sign-in required");
    };
    assert_eq!(
        (mode, reason, server_name.as_deref()),
        (AuthenticationMode::Oidc, None, Some("Lab"))
    );
    assert_eq!(
        methods,
        [
            SignInMethod::LoopbackBrowser {
                path: "/oauth/callback".into()
            },
            SignInMethod::BrowserTicket
        ]
    );

    let server = sign_in_oidc(&mut harness);
    assert_eq!(
        (server.user_id.as_str(), server.mode),
        ("ada", AuthenticationMode::Oidc)
    );
    assert_eq!(lock(&harness.store.items).len(), 1);

    // Renewal rotates bearer in place without reconnecting.
    route_oidc_tokens(&harness, "token-2", 3_600);
    harness.events.take();
    harness.advance(3_600_000);
    let events = harness.events.take();
    assert!(
        events
            .iter()
            .any(|e| matches!(e, CoreEvent::CredentialRotated { .. }))
    );
    assert_eq!(phases(&events), []);
    harness.core.refresh_sessions();
    harness.pump();
    let auth = lock(&harness.http.requests)
        .iter()
        .rev()
        .find(|r| url::Url::parse(&r.url).unwrap().path() == "/v1/sessions")
        .and_then(|r| {
            r.headers
                .iter()
                .find(|h| h.name == "Authorization")
                .map(|h| h.value.clone())
        });
    assert_eq!(auth.as_deref(), Some("Bearer token-2"));

    // Restore saved grant, then dead grant clears store and requests sign-in.
    harness.core.disconnect();
    harness.pump();
    assert!(matches!(
        connect(&mut harness).unwrap(),
        ConnectionPhase::Connected { .. }
    ));
    harness.core.disconnect();
    harness.pump();
    harness
        .http
        .route("/oauth/token", json(400, r#"{"error":"invalid_grant"}"#));
    assert!(matches!(
        connect(&mut harness).unwrap(),
        ConnectionPhase::SignInRequired {
            reason: Some(CoreError::Oidc { .. }),
            ..
        }
    ));
    assert_eq!(lock(&harness.store.items).len(), 0);

    // Sign-out revokes, tolerates revoke failure, and surfaces store delete failure.
    route_oidc_tokens(&harness, "token-1", 3_600);
    sign_in_oidc(&mut harness);
    harness
        .call(|core| async move { core.sign_out().await })
        .unwrap();
    assert_eq!(
        (
            harness.http.count("/oauth/revoke"),
            lock(&harness.store.items).len()
        ),
        (1, 0)
    );
    sign_in_oidc(&mut harness);
    harness.http.route("/oauth/revoke", json(500, "{}"));
    harness.events.take();
    harness
        .call(|core| async move { core.sign_out().await })
        .unwrap();
    assert_eq!(connection_errors(&harness.events.all()).len(), 1);
    sign_in_oidc(&mut harness);
    harness.events.take();
    *lock(&harness.store.get_failure) = Some(locked());
    *lock(&harness.store.delete_failure) = Some(locked());
    let err = harness
        .call(|core| async move { core.sign_out().await })
        .unwrap_err();
    assert!(matches!(err, CoreError::Oidc { .. }));
    assert_eq!(connection_errors(&harness.events.all()).len(), 1);

    // Dropping the core stops renewals and releases inner.
    let mut fresh = oidc_server();
    sign_in_oidc(&mut fresh);
    let weak = Arc::downgrade(&fresh.core.inner);
    fresh.core = ClientCore::new_demo(fresh.clock.clone(), fresh.scheduler.clone()).unwrap();
    fresh.pump();
    let refreshes = fresh.http.count("/oauth/token");
    fresh.advance(86_400_000);
    assert_eq!(
        (fresh.http.count("/oauth/token"), weak.strong_count()),
        (refreshes, 0)
    );
}

#[test]
fn accounts_setup_registration_mismatch_and_browser_ticket() {
    let mut harness = accounts_server(true);
    assert!(matches!(
        connect(&mut harness).unwrap(),
        ConnectionPhase::SignInRequired { .. }
    ));
    assert!(harness.core.needs_account_setup());
    harness.http.route(
        "/auth/register",
        json(400, r#"{"error":"invite invalid or expired"}"#),
    );
    let err = harness
        .call(|core| async move {
            core.register_account("tok".into(), "bob".into(), "pw".into())
                .await
        })
        .unwrap_err();
    assert!(matches!(
        err,
        CoreError::Auth { kind: AuthErrorKind::AccountRefused, detail: Some(ref d), .. }
            if d == "invite invalid or expired"
    ));
    harness.http.route(
        "/auth/setup",
        json(
            200,
            r#"{"token":"tok-admin","expires_in":3600,"user":{"id":"admin"}}"#,
        ),
    );
    harness
        .http
        .route("/v1/me", json(200, r#"{"user_id":"admin"}"#));
    let admin = harness
        .call(|core| async move { core.create_first_admin("admin".into(), "pw".into()).await })
        .unwrap();
    assert_eq!(admin.user_id, "admin");
    assert_eq!(
        invite_token_from_link("https://h.example.com/register?invite=abc").as_deref(),
        Some("abc")
    );
    assert_eq!(invite_token_from_link("no good"), None);

    // Saved account resolving to another user asks to sign in.
    let mut mismatch = accounts_server(false);
    connect(&mut mismatch).unwrap();
    mismatch
        .call(|core| async move { core.sign_in_with_password("ada".into(), "pw".into()).await })
        .unwrap();
    mismatch.core.disconnect();
    mismatch.pump();
    mismatch
        .http
        .route("/v1/me", json(200, r#"{"user_id":"other"}"#));
    let err = mismatch
        .call(|core| async move { core.connect(SERVER.into(), Some("u1".into())).await })
        .unwrap_err();
    assert!(err.requires_sign_in());
    assert!(matches!(
        last_phase(&mismatch),
        ConnectionPhase::SignInRequired {
            reason: Some(CoreError::Session { .. }),
            ..
        }
    ));

    // Browser ticket polls until approved then stops.
    let mut ticket = oidc_server();
    connect(&mut ticket).unwrap();
    ticket.http.route(
        "/auth/cli-login",
        json(200, r#"{"ticket":"t-1","login_url":"/auth/cli-consent?ticket=t-1","user_code":"ABCD-EFGH","expires_in":600}"#),
    );
    ticket.http.route("/auth/cli-poll", json(202, "{}"));
    let info = ticket
        .call(|core| async move { core.begin_browser_login().await })
        .unwrap();
    assert_eq!(info.user_code.as_deref(), Some("ABCD-EFGH"));
    ticket.advance(4_000);
    assert_eq!(ticket.http.count("/auth/cli-poll"), 2);
    ticket.http.route(
        "/auth/cli-poll",
        json(
            200,
            r#"{"token":"tok-b","expires_in":3600,"user":{"id":"ada"}}"#,
        ),
    );
    ticket.advance(2_000);
    assert!(matches!(
        last_phase(&ticket),
        ConnectionPhase::Connected { .. }
    ));
    let polls = ticket.http.count("/auth/cli-poll");
    ticket.advance(10_000);
    assert_eq!(ticket.http.count("/auth/cli-poll"), polls);
}

struct ReportingUpload(Arc<FakeHttp>);

#[async_trait::async_trait]
impl AttachmentTransport for ReportingUpload {
    async fn send_upload(
        &self,
        request: HttpRequest,
        progress: Arc<AttachmentProgress>,
    ) -> Result<HttpResponse, TransportError> {
        assert!(progress.report(0.5) && progress.report(0.2));
        self.0.send(request).await
    }
}

#[test]
fn composer_uncertain_send_attachments_previews_and_demo_upload() {
    let mut harness = connected();
    harness.writable_session(SESSION);
    let core = Arc::clone(&harness.core);
    core.update_composer(SESSION.into(), "hello".into())
        .unwrap();
    assert_eq!(core.composer_text(SESSION.into()).unwrap(), "hello");
    let sent = harness
        .call(|c| async move { c.send_message(SESSION.into(), "hello".into()).await })
        .unwrap();
    assert_eq!(
        (sent.queued, sent.item_id.as_deref(), sent.draft.as_str()),
        (true, Some("i1"), "")
    );
    harness
        .call(|c| async move {
            c.send_message_mentioning(
                SESSION.into(),
                "look".into(),
                Some("claude-code".into()),
                vec!["src/a.rs".into()],
            )
            .await
        })
        .unwrap();
    assert!(harness.last_request().1.to_string().contains("src/a.rs"));

    // Uncertain send blocks further sends until acknowledged.
    let events_path = format!("/v1/sessions/{SESSION}/events");
    harness.http.fail_next(&events_path, timed_out());
    let err = harness
        .call(|c| async move { c.send_message(SESSION.into(), "once".into()).await })
        .unwrap_err();
    assert!(matches!(
        err,
        CoreError::Session {
            delivery_uncertain: true,
            ..
        }
    ));
    assert!(core.is_send_blocked(SESSION.into()).unwrap());
    assert!(
        harness
            .call(|c| async move { c.send_message(SESSION.into(), "twice".into()).await })
            .is_err()
    );
    assert!(core.acknowledge_uncertain_send(SESSION.into()).unwrap());
    assert!(!core.is_send_blocked(SESSION.into()).unwrap());

    // Attachment staging, failure, uncertain, upload, progress, RNG error, and preview validation.
    let id = core
        .add_attachment(
            SESSION.into(),
            "notes.txt".into(),
            Some("text/plain".into()),
            b"notes".to_vec(),
        )
        .unwrap();
    assert_eq!(
        core.attachment_draft(SESSION.into()).unwrap().items[0].status,
        UploadStatus::Staged
    );
    assert!(core.remove_attachment(SESSION.into(), id + 1).is_err());
    let files = format!("/v1/sessions/{SESSION}/resources/files");
    harness
        .http
        .route(&files, json(400, r#"{"detail":"refused"}"#));
    assert!(
        harness
            .call(|c| async move { c.upload_first_attachment(SESSION.into(), id).await })
            .is_err()
    );
    assert!(matches!(
        core.attachment_draft(SESSION.into()).unwrap().items[0].status,
        UploadStatus::Failed { .. }
    ));
    let gate = harness.http.hold(&files);
    let transport = Arc::new(ReportingUpload(Arc::clone(&harness.http)));
    let transfer = harness.start({
        let c = Arc::clone(&core);
        async move {
            c.transfer_attachment(SESSION.into(), id, false, transport)
                .await
        }
    });
    assert_eq!(
        core.attachment_draft(SESSION.into()).unwrap().items[0].status,
        UploadStatus::Uploading { progress: 0.5 }
    );
    gate.send(()).unwrap();
    harness.pump();
    assert!(transfer.borrow_mut().take().unwrap().is_err());
    harness.http.fail_next(&files, timed_out());
    assert!(
        harness
            .call(|c| async move { c.upload_attachment(SESSION.into(), id).await })
            .is_err()
    );
    assert!(matches!(
        core.attachment_draft(SESSION.into()).unwrap().items[0].status,
        UploadStatus::Uncertain { .. }
    ));
    core.remove_attachment(SESSION.into(), id).unwrap();
    let id = core
        .add_attachment(SESSION.into(), "a.txt".into(), None, b"a".to_vec())
        .unwrap();
    harness.http.route(
        &files,
        json(201, &serde_json::json!({"id": "file_1", "metadata": {"filename": "a.txt"}, "session_id": SESSION, "media_type": "text/plain", "size_bytes": 1}).to_string()),
    );
    harness
        .call(|c| async move { c.upload_attachment(SESSION.into(), id).await })
        .unwrap();
    assert_eq!(
        core.attachment_draft(SESSION.into()).unwrap().items[0].status,
        UploadStatus::Uploaded {
            file_id: "file_1".into()
        }
    );
    let id2 = core
        .add_attachment(SESSION.into(), "b.txt".into(), None, b"b".to_vec())
        .unwrap();
    harness.entropy.failing.store(true, Ordering::SeqCst);
    assert!(
        harness
            .call(|c| async move { c.upload_attachment(SESSION.into(), id2).await })
            .is_err()
    );

    let png = |body: Vec<u8>| HttpResponse {
        status: 200,
        headers: vec![HttpHeader {
            name: "Content-Type".into(),
            value: "image/png".into(),
        }],
        body,
    };
    harness.http.route(
        &format!("/v1/sessions/{SESSION}/resources/files/file_1/content"),
        png(vec![1, 2, 3]),
    );
    harness.http.route(
        &format!("/v1/sessions/{SESSION}/items/message_a/images/2"),
        png(vec![4, 5]),
    );
    let p = harness
        .call(|c| async move { c.attachment_preview(SESSION.into(), "file_1".into()).await })
        .unwrap();
    assert_eq!((p.data, p.file_extension.as_str()), (vec![1, 2, 3], "png"));
    assert_eq!(
        harness
            .call(|c| async move {
                c.attachment_preview(SESSION.into(), "message-image/message_a/2".into())
                    .await
            })
            .unwrap()
            .data,
        [4, 5]
    );
    for bad in [
        "message-image/../1",
        "message-image/other/2#x",
        "https://evil.example/x.png",
    ] {
        assert!(
            harness
                .call(|c| async move { c.attachment_preview(SESSION.into(), bad.into()).await })
                .is_err()
        );
    }

    // Demo uploads > 5 MiB without an entropy source.
    let mut demo = Harness::demo();
    demo.connect_to("").unwrap();
    demo.core.open_session("demo-design".into());
    demo.pump();
    let item = demo
        .core
        .add_attachment(
            "demo-design".into(),
            "screen.png".into(),
            Some("image/png".into()),
            vec![0; 5 * 1024 * 1024 + 1],
        )
        .unwrap();
    assert!(
        demo.call(|c| async move { c.upload_attachment("demo-design".into(), item).await })
            .is_ok()
    );
}

#[test]
fn paired_workspace_phone_attachment_and_mac_request_authorization() {
    use PairedRequestKind::{EventStream, Http, WebSocket};

    // Phone side confirms identity without touching secure store or /auth/.
    let mut phone = oidc_server();
    let root = "https://workspace.example.test";
    let server = ConnectedServer {
        base_url: root.into(),
        account_id: format!("{root}\nada"),
        server_name: Some("Workspace".into()),
        user_id: "ada".into(),
        mode: AuthenticationMode::Oidc,
    };
    *lock(&phone.store.get_failure) = Some(locked());
    assert_eq!(
        phone
            .call({
                let s = server.clone();
                |c| async move { c.connect_paired_workspace(s).await }
            })
            .unwrap(),
        server
    );
    assert!(
        phone
            .core
            .paired_workspace_generation(server.account_id.clone())
            .is_err()
    );
    assert_eq!(
        phone.sockets.last().0.url,
        "wss://workspace.example.test/v1/sessions/updates"
    );
    assert_eq!(phone.call(|c| async move { c.sign_out().await }), Ok(()));
    assert!(connect(&mut phone).is_err());
    phone
        .http
        .route("/v1/me", json(200, r#"{"user_id":"different"}"#));
    assert!(
        phone
            .call(|c| async move { c.connect_paired_workspace(server).await })
            .is_err()
    );
    assert!(
        lock(&phone.http.requests)
            .iter()
            .all(|r| !r.url.contains("/auth/"))
    );

    // Mac side authorizes only scoped operations for the active generation.
    let mut mac = oidc_server();
    let mac_server = sign_in_oidc(&mut mac);
    let generation = mac
        .core
        .paired_workspace_generation(mac_server.account_id.clone())
        .unwrap();
    mac.core
        .inner
        .sessions
        .rotate_bearer(SecretString::new("renewed"))
        .unwrap();
    let prepare = |core: &ClientCore, acct: &str, kind, base: &str, method: &str, route: &str| {
        core.prepare_paired_workspace_request(
            acct.to_owned(),
            generation,
            kind,
            HttpRequest {
                url: format!("{base}{route}"),
                method: method.into(),
                body: None,
                headers: vec![
                    HttpHeader {
                        name: "Authorization".into(),
                        value: "untrusted".into(),
                    },
                    HttpHeader {
                        name: "Cookie".into(),
                        value: "untrusted".into(),
                    },
                    HttpHeader {
                        name: "Accept".into(),
                        value: "application/json".into(),
                    },
                    HttpHeader {
                        name: "X-Forwarded-Email".into(),
                        value: "untrusted".into(),
                    },
                ],
            },
        )
    };
    let acct = &mac_server.account_id;
    let ws = SERVER.replace("http:", "ws:");
    for (kind, base, method, route) in [
        (Http, SERVER, "GET", "/v1/sidebar?folder=work"),
        (Http, SERVER, "POST", "/v1/sessions/conv_a/events"),
        (Http, SERVER, "GET", "/v1/inbox/items"),
        (EventStream, SERVER, "GET", "/v1/sessions/conv_a/stream"),
        (WebSocket, &ws, "GET", "/v1/sessions/updates"),
        (
            WebSocket,
            &ws,
            "GET",
            "/v1/sessions/conv_a/resources/terminals/term_a/attach",
        ),
    ] {
        let signed = prepare(&mac.core, acct, kind, base, method, route).unwrap();
        assert_eq!(signed.headers.len(), 3);
        assert!(
            signed
                .headers
                .iter()
                .any(|h| h.name == "Authorization" && h.value == "Bearer renewed")
        );
        assert!(
            signed
                .headers
                .iter()
                .any(|h| h.name == "Cookie"
                    && h.value == core::auth::endpoint::ADMIN_VIEW_OFF_COOKIE)
        );
    }
    for (kind, base, method, route) in [
        (Http, SERVER, "GET", "/v1/admin"),
        (Http, SERVER, "POST", "/auth/login"),
        (
            Http,
            SERVER,
            "GET",
            "/v1/sessions/conv_a/resources/environments/default/filesystem/%2e%2e",
        ),
        (Http, "https://different.example.test", "GET", "/v1/sidebar"),
        (WebSocket, &ws, "GET", "/v1/sessions/conv_a/stream"),
        (EventStream, SERVER, "GET", "/v1/sidebar"),
    ] {
        assert!(
            prepare(&mac.core, acct, kind, base, method, route).is_err(),
            "{route}"
        );
    }
    mac.core.disconnect();
    assert!(prepare(&mac.core, acct, Http, SERVER, "GET", "/v1/sidebar").is_err());
}
