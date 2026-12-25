//! Sign-in, accounts, composer, attachments, demo upload, and paired-workspace FFI tests.

#![allow(
    clippy::too_many_lines,
    reason = "end-to-end journeys verify multi-step state transitions in one flow"
)]

use std::sync::Arc;
use std::sync::atomic::Ordering;

use omnigent_core::auth::SecretString;
use serde_json::json as jv;

use super::*;
use crate::connection::UrlPolicy;
use crate::events::{AuthenticationMode, SignInMethod};
use crate::host::{HttpRequest, HttpResponse, TransportError};
use crate::test_support::{
    FakeHttp, Harness, connected, connection_errors, hdr, json, last_phase, locked, phases,
};

const SERVER: &str = "http://127.0.0.1:6797";
const REDIRECT: &str = "http://127.0.0.1:50000/oauth/callback";
const SESSION: &str = "session_a";

fn timed_out() -> TransportError {
    TransportError::Timeout {
        message: "no answer".into(),
    }
}

fn route_oidc(h: &Harness, access: &str) {
    h.http.route("/auth/native-token", json(200, &jv!({"token": access, "refresh_token": "grant-1", "user_id": "ada", "expires_in": 3_600}).to_string()));
    h.http.route(
        "/oauth/token",
        json(
            200,
            &jv!({"access_token": access, "expires_in": 3_600}).to_string(),
        ),
    );
}

fn oidc_server() -> Harness {
    let h = Harness::new(UrlPolicy::Development);
    h.http.route("/.well-known/omnigent.json", json(200, r#"{"manifest_version":1,"server_name":"Lab","auth":{"mode":"oidc","native_redirect_uris":["ai.omnigent.ios:/callback"]}}"#));
    h.http.route(
        "/v1/info",
        json(
            200,
            r#"{"single_user":false,"accounts_enabled":false,"login_url":"/auth/login"}"#,
        ),
    );
    h.http.route("/v1/me", json(200, r#"{"user_id":"ada"}"#));
    h.http.route(
        "/v1/sessions",
        json(200, r#"{"object":"list","data":[],"has_more":false}"#),
    );
    h.http.route("/oauth/revoke", json(200, "{}"));
    route_oidc(&h, "token-1");
    h
}

fn sign_in_oidc(h: &mut Harness) -> ConnectedServer {
    h.connect_to(SERVER).unwrap();
    let ch = h.core.begin_oidc_sign_in(REDIRECT.into()).unwrap();
    let state = url::Url::parse(&ch.authorize_url)
        .unwrap()
        .query_pairs()
        .find(|(k, _)| k == "native_state")
        .map(|(_, v)| v.into_owned())
        .unwrap();
    let cb = format!("{}?state={state}&code=abc", ch.redirect_uri);
    h.call(|c| async move { c.complete_oidc_sign_in(ch.attempt_id, cb).await })
        .unwrap()
}

#[test]
fn oidc_sign_in_renewal_sign_out_and_drop() {
    let mut h = oidc_server();
    let d = h
        .call(|c| async move { c.discover_server(SERVER.into()).await })
        .unwrap();
    assert_eq!(d.auth_mode, Some(AuthMode::Oidc));
    let ConnectionPhase::SignInRequired {
        methods,
        mode,
        server_name,
        ..
    } = h.connect_to(SERVER).unwrap()
    else {
        panic!("expected sign-in required");
    };
    assert_eq!(
        (mode, server_name.as_deref()),
        (AuthenticationMode::Oidc, Some("Lab"))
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

    let server = sign_in_oidc(&mut h);
    assert_eq!(
        (server.user_id.as_str(), lock(&h.store.items).len()),
        ("ada", 1)
    );

    route_oidc(&h, "token-2");
    h.events.take();
    h.advance(3_600_000);
    let ev = h.events.take();
    assert!(
        ev.iter()
            .any(|e| matches!(e, CoreEvent::CredentialRotated { .. }))
            && phases(&ev).is_empty()
    );

    h.core.disconnect();
    h.pump();
    assert!(matches!(
        h.connect_to(SERVER).unwrap(),
        ConnectionPhase::Connected { .. }
    ));
    h.core.disconnect();
    h.pump();
    h.http
        .route("/oauth/token", json(400, r#"{"error":"invalid_grant"}"#));
    assert!(matches!(
        h.connect_to(SERVER).unwrap(),
        ConnectionPhase::SignInRequired {
            reason: Some(CoreError::Oidc { .. }),
            ..
        }
    ));
    assert!(lock(&h.store.items).is_empty());

    route_oidc(&h, "token-1");
    sign_in_oidc(&mut h);
    h.http.route("/oauth/revoke", json(500, "{}"));
    h.events.take();
    h.call(|c| async move { c.sign_out().await }).unwrap();
    assert_eq!(
        (
            h.http.count("/oauth/revoke"),
            lock(&h.store.items).len(),
            connection_errors(&h.events.all()).len()
        ),
        (1, 0, 1)
    );

    let weak = Arc::downgrade(&h.core.inner);
    h.core = ClientCore::new_demo(h.clock.clone(), h.scheduler.clone()).unwrap();
    h.pump();
    assert_eq!(weak.strong_count(), 0);
}

#[test]
fn accounts_setup_mismatch_and_browser_ticket() {
    let mut h = Harness::new(UrlPolicy::Development);
    h.http.route(
        "/.well-known/omnigent.json",
        json(200, r#"{"manifest_version":1,"auth":{"mode":"accounts"}}"#),
    );
    h.http.route("/v1/info", json(200, r#"{"single_user":false,"accounts_enabled":true,"needs_setup":true,"login_url":"/login"}"#));
    h.http.route(
        "/auth/setup",
        json(
            200,
            r#"{"token":"tok-admin","expires_in":3600,"user":{"id":"admin"}}"#,
        ),
    );
    h.http.route("/v1/me", json(200, r#"{"user_id":"admin"}"#));
    h.http.route(
        "/v1/sessions",
        json(200, r#"{"object":"list","data":[],"has_more":false}"#),
    );
    assert!(
        matches!(
            h.connect_to(SERVER).unwrap(),
            ConnectionPhase::SignInRequired { .. }
        ) && h.core.needs_account_setup()
    );
    assert_eq!(
        h.call(|c| async move { c.create_first_admin("admin".into(), "pw".into()).await })
            .unwrap()
            .user_id,
        "admin"
    );
    h.core.disconnect();
    h.pump();
    h.http.route("/v1/me", json(200, r#"{"user_id":"other"}"#));
    let err = h
        .call(|c| async move { c.connect(SERVER.into(), Some("admin".into())).await })
        .unwrap_err();
    assert!(
        err.requires_sign_in()
            && matches!(
                last_phase(&h),
                ConnectionPhase::SignInRequired {
                    reason: Some(CoreError::Session { .. }),
                    ..
                }
            )
    );

    let mut ticket = oidc_server();
    ticket.connect_to(SERVER).unwrap();
    ticket.http.route("/auth/cli-login", json(200, r#"{"ticket":"t-1","login_url":"/auth/cli-consent?ticket=t-1","user_code":"ABCD-EFGH","expires_in":600}"#));
    ticket.http.route("/auth/cli-poll", json(202, "{}"));
    let info = ticket
        .call(|c| async move { c.begin_browser_login().await })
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
        req: HttpRequest,
        progress: Arc<AttachmentProgress>,
    ) -> Result<HttpResponse, TransportError> {
        assert!(progress.report(0.5) && progress.report(0.2));
        self.0.send(req).await
    }
}

#[test]
fn composer_uncertain_send_attachments_previews_and_demo_upload() {
    let mut h = connected();
    h.writable_session(SESSION);
    let core = Arc::clone(&h.core);
    core.update_composer(SESSION.into(), "hello".into())
        .unwrap();
    assert_eq!(core.composer_text(SESSION.into()).unwrap(), "hello");
    let sent = h
        .call(|c| async move { c.send_message(SESSION.into(), "hello".into()).await })
        .unwrap();
    assert_eq!(
        (sent.queued, sent.item_id.as_deref(), sent.draft.as_str()),
        (true, Some("i1"), "")
    );

    h.http
        .fail_next(&format!("/v1/sessions/{SESSION}/events"), timed_out());
    assert!(matches!(
        h.call(|c| async move { c.send_message(SESSION.into(), "once".into()).await })
            .unwrap_err(),
        CoreError::Session {
            delivery_uncertain: true,
            ..
        }
    ));
    assert!(core.is_send_blocked(SESSION.into()).unwrap());
    assert!(
        core.acknowledge_uncertain_send(SESSION.into()).unwrap()
            && !core.is_send_blocked(SESSION.into()).unwrap()
    );

    let id = core
        .add_attachment(
            SESSION.into(),
            "a.txt".into(),
            Some("text/plain".into()),
            b"a".to_vec(),
        )
        .unwrap();
    let files = format!("/v1/sessions/{SESSION}/resources/files");
    h.http.route(&files, json(201, &jv!({"id": "file_1", "metadata": {"filename": "a.txt"}, "session_id": SESSION, "media_type": "text/plain", "size_bytes": 1}).to_string()));
    let gate = h.http.hold(&files);
    let transport = Arc::new(ReportingUpload(Arc::clone(&h.http)));
    let transfer = h.start({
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
    h.pump();
    assert!(transfer.borrow_mut().take().unwrap().is_ok());
    assert_eq!(
        core.attachment_draft(SESSION.into()).unwrap().items[0].status,
        UploadStatus::Uploaded {
            file_id: "file_1".into()
        }
    );
    let id2 = core
        .add_attachment(SESSION.into(), "b.txt".into(), None, b"b".to_vec())
        .unwrap();
    h.entropy.failing.store(true, Ordering::SeqCst);
    assert!(
        h.call(|c| async move { c.upload_attachment(SESSION.into(), id2).await })
            .is_err()
    );

    h.http.route(
        &format!("/v1/sessions/{SESSION}/resources/files/file_1/content"),
        HttpResponse {
            status: 200,
            headers: vec![hdr("Content-Type", "image/png")],
            body: vec![1, 2, 3],
        },
    );
    let p = h
        .call(|c| async move { c.attachment_preview(SESSION.into(), "file_1".into()).await })
        .unwrap();
    assert_eq!((p.data, p.file_extension.as_str()), (vec![1, 2, 3], "png"));
    assert!(
        h.call(|c| async move {
            c.attachment_preview(SESSION.into(), "message-image/../1".into())
                .await
        })
        .is_err()
    );

    let mut demo = Harness::demo();
    demo.connect_to("").unwrap();
    demo.core.open_session("demo-design".into());
    demo.pump();
    let item = demo
        .core
        .add_attachment(
            "demo-design".into(),
            "s.png".into(),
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
fn paired_workspace_phone_and_mac_authorization() {
    use PairedRequestKind::{EventStream, Http, WebSocket};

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
    assert_eq!(
        phone.sockets.last().0.url,
        "wss://workspace.example.test/v1/sessions/updates"
    );
    assert_eq!(phone.call(|c| async move { c.sign_out().await }), Ok(()));
    assert!(phone.connect_to(SERVER).is_err());
    assert!(
        lock(&phone.http.requests)
            .iter()
            .all(|r| !r.url.contains("/auth/"))
    );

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
    let prepare = |core: &ClientCore, kind, base: &str, method: &str, route: &str| {
        core.prepare_paired_workspace_request(
            mac_server.account_id.clone(),
            generation,
            kind,
            HttpRequest {
                url: format!("{base}{route}"),
                method: method.into(),
                body: None,
                headers: vec![
                    hdr("Authorization", "x"),
                    hdr("Cookie", "x"),
                    hdr("Accept", "application/json"),
                ],
            },
        )
    };
    let ws = SERVER.replace("http:", "ws:");
    for (kind, base, method, route) in [
        (Http, SERVER, "GET", "/v1/sidebar?folder=work"),
        (EventStream, SERVER, "GET", "/v1/sessions/conv_a/stream"),
        (WebSocket, &ws, "GET", "/v1/sessions/updates"),
    ] {
        let signed = prepare(&mac.core, kind, base, method, route).unwrap();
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
        (Http, "https://different.example.test", "GET", "/v1/sidebar"),
        (WebSocket, &ws, "GET", "/v1/sessions/conv_a/stream"),
    ] {
        assert!(
            prepare(&mac.core, kind, base, method, route).is_err(),
            "{route}"
        );
    }
    mac.core.disconnect();
    assert!(prepare(&mac.core, Http, SERVER, "GET", "/v1/sidebar").is_err());
}
