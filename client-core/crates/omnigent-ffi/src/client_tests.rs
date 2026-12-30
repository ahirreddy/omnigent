//! Sign-in, accounts, composer, attachments, and paired-workspace FFI tests.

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
    FakeHttp, Harness, asserts, call, chk, connected, connection_errors, eqs, has_event, hdr, json,
    last_phase, locked, phases,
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
    h.http.ok(
        "/auth/native-token",
        &jv!({"token": access, "refresh_token": "grant-1", "user_id": "ada", "expires_in": 3_600})
            .to_string(),
    );
    h.http.ok(
        "/oauth/token",
        &jv!({"access_token": access, "expires_in": 3_600}).to_string(),
    );
}

fn oidc_server() -> Harness {
    let h = Harness::new(UrlPolicy::Development);
    h.http.ok_all(&[
        ("/.well-known/omnigent.json", r#"{"manifest_version":1,"server_name":"Lab","auth":{"mode":"oidc","native_redirect_uris":["ai.omnigent.ios:/callback"]}}"#),
        ("/v1/info", r#"{"single_user":false,"accounts_enabled":false,"login_url":"/auth/login"}"#),
        ("/v1/me", r#"{"user_id":"ada"}"#),
        ("/v1/sessions", r#"{"object":"list","data":[],"has_more":false}"#),
        ("/oauth/revoke", "{}"),
    ]);
    route_oidc(&h, "token-1");
    h
}

fn sign_in_oidc(h: &mut Harness) -> ConnectedServer {
    h.connect_to(SERVER).unwrap();
    let ch = h.core.begin_oidc_sign_in(REDIRECT.into()).unwrap();
    let state = url::Url::parse(&ch.authorize_url)
        .unwrap()
        .query_pairs()
        .find_map(|(k, v)| (k == "native_state").then(|| v.into_owned()))
        .unwrap();
    let cb = format!("{}?state={state}&code=abc", ch.redirect_uri);
    call! { h, c => c.complete_oidc_sign_in(ch.attempt_id, cb).await }.unwrap()
}

#[test]
fn oidc_sign_in_renewal_sign_out_and_drop() {
    let mut h = oidc_server();
    assert_eq!(
        call! { h, c => c.discover_server(SERVER.into()).await }
            .unwrap()
            .auth_mode,
        Some(AuthMode::Oidc)
    );
    let ConnectionPhase::SignInRequired {
        methods,
        mode,
        server_name,
        ..
    } = h.connect_to(SERVER).unwrap()
    else {
        panic!("expected sign-in required");
    };
    let server = sign_in_oidc(&mut h);
    eqs! {
        (mode, server_name.as_deref()) => (AuthenticationMode::Oidc, Some("Lab"));
        methods => [SignInMethod::LoopbackBrowser { path: "/oauth/callback".into() }, SignInMethod::BrowserTicket];
        (server.user_id.as_str(), lock(&h.store.items).len()) => ("ada", 1);
    }

    route_oidc(&h, "token-2");
    h.events.take();
    h.advance(3_600_000);
    let ev = h.events.take();
    asserts! { has_event! { ev, CoreEvent::CredentialRotated { .. } }; phases(&ev).is_empty(); }

    h.disconnect();
    chk! { h.connect_to(SERVER).unwrap() => ConnectionPhase::Connected { .. }; }
    h.disconnect();
    h.http
        .route("/oauth/token", json(400, r#"{"error":"invalid_grant"}"#));
    chk! { h.connect_to(SERVER).unwrap() => ConnectionPhase::SignInRequired { reason: Some(CoreError::Oidc { .. }), .. }; }
    assert!(lock(&h.store.items).is_empty());

    route_oidc(&h, "token-1");
    sign_in_oidc(&mut h);
    h.http.route("/oauth/revoke", json(500, "{}"));
    h.events.take();
    call! { h, c => c.sign_out().await }.unwrap();
    let weak = Arc::downgrade(&h.core.inner);
    h.core = Harness::new(UrlPolicy::Development).core;
    h.pump();
    eqs! {
        (h.http.count("/oauth/revoke"), lock(&h.store.items).len(), connection_errors(&h.events.all()).len()) => (1, 0, 1);
        weak.strong_count() => 0;
    }
}

#[test]
fn accounts_setup_mismatch_and_browser_ticket() {
    let mut h = Harness::new(UrlPolicy::Development);
    h.http.ok_all(&[
        ("/.well-known/omnigent.json", r#"{"manifest_version":1,"auth":{"mode":"accounts"}}"#),
        ("/v1/info", r#"{"single_user":false,"accounts_enabled":true,"needs_setup":true,"login_url":"/login"}"#),
        ("/auth/setup", r#"{"token":"tok-admin","expires_in":3600,"user":{"id":"admin"}}"#),
        ("/v1/me", r#"{"user_id":"admin"}"#),
        ("/v1/sessions", r#"{"object":"list","data":[],"has_more":false}"#),
    ]);
    chk! { h.connect_to(SERVER).unwrap() => ConnectionPhase::SignInRequired { .. }; }
    assert!(h.core.needs_account_setup());
    eqs! { call! { h, c => c.create_first_admin("admin".into(), "pw".into()).await }.unwrap().user_id => "admin"; }
    h.disconnect();
    h.http.ok("/v1/me", r#"{"user_id":"other"}"#);
    let err = call! { h, c => c.connect(SERVER.into(), Some("admin".into())).await }.unwrap_err();
    assert!(err.requires_sign_in());
    chk! { last_phase(&h) => ConnectionPhase::SignInRequired { reason: Some(CoreError::Session { .. }), .. }; }

    let mut ticket = oidc_server();
    ticket.connect_to(SERVER).unwrap();
    ticket.http.ok("/auth/cli-login", r#"{"ticket":"t-1","login_url":"/auth/cli-consent?ticket=t-1","user_code":"ABCD-EFGH","expires_in":600}"#);
    ticket.http.route("/auth/cli-poll", json(202, "{}"));
    let info = call! { ticket, c => c.begin_browser_login().await }.unwrap();
    ticket.advance(4_000);
    eqs! { info.user_code.as_deref() => Some("ABCD-EFGH"); ticket.http.count("/auth/cli-poll") => 2; }
    ticket.http.ok(
        "/auth/cli-poll",
        r#"{"token":"tok-b","expires_in":3600,"user":{"id":"ada"}}"#,
    );
    ticket.advance(2_000);
    chk! { last_phase(&ticket) => ConnectionPhase::Connected { .. }; }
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
fn composer_uncertain_send_attachments_and_previews() {
    let mut h = connected();
    h.writable_session(SESSION);
    let core = Arc::clone(&h.core);
    core.update_composer(SESSION.into(), "hello".into())
        .unwrap();
    let sent = call! { h, c => c.send_queued_message(SESSION.into(), "hello".into(), None, None, Vec::new()).await }.unwrap();
    eqs! {
        core.composer_text(SESSION.into()).unwrap() => "hello";
        (sent.queued, sent.item_id.as_deref(), sent.draft.as_str()) => (true, Some("i1"), "");
    }

    h.http
        .fail_next(&format!("/v1/sessions/{SESSION}/events"), timed_out());
    chk! {
        call! { h, c => c.send_queued_message(SESSION.into(), "once".into(), None, None, Vec::new()).await }.unwrap_err()
            => CoreError::Session { delivery_uncertain: true, .. };
    }
    asserts! {
        core.is_send_blocked(SESSION.into()).unwrap();
        core.acknowledge_uncertain_send(SESSION.into()).unwrap();
        !core.is_send_blocked(SESSION.into()).unwrap();
    }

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
    eqs! { core.attachment_draft(SESSION.into()).unwrap().items[0].status => UploadStatus::Uploading { progress: 0.5 }; }
    gate.send(()).unwrap();
    h.pump();
    assert!(transfer.borrow_mut().take().unwrap().is_ok());
    eqs! { core.attachment_draft(SESSION.into()).unwrap().items[0].status => UploadStatus::Uploaded { file_id: "file_1".into() }; }
    let id2 = core
        .add_attachment(SESSION.into(), "b.txt".into(), None, b"b".to_vec())
        .unwrap();
    h.entropy.failing.store(true, Ordering::SeqCst);
    assert!(call! { h, c => c.upload_attachment(SESSION.into(), id2).await }.is_err());

    h.http.route(
        &format!("/v1/sessions/{SESSION}/resources/files/file_1/content"),
        HttpResponse {
            status: 200,
            headers: vec![hdr("Content-Type", "image/png")],
            body: vec![1, 2, 3],
        },
    );
    let p = call! { h, c => c.attachment_preview(SESSION.into(), "file_1".into()).await }.unwrap();
    eqs! { (p.data, p.file_extension.as_str()) => (vec![1, 2, 3], "png"); }
    assert!(
        call! { h, c => c.attachment_preview(SESSION.into(), "message-image/../1".into()).await }
            .is_err()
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
    let expected = server.clone();
    eqs! {
        call! { phone, c => c.connect_paired_workspace(expected).await }.unwrap() => server;
        phone.sockets.last().0.url => "wss://workspace.example.test/v1/sessions/updates";
        call! { phone, c => c.sign_out().await } => Ok(());
    }
    asserts! {
        phone.connect_to(SERVER).is_err();
        lock(&phone.http.requests).iter().all(|r| !r.url.contains("/auth/"));
    }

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
        (Http, SERVER, "GET", "/v1/skills?session_id=conv_a"),
        (Http, SERVER, "GET", "/v1/agents/ag_1"),
        (Http, SERVER, "GET", "/v1/scheduled-tasks"),
        (Http, SERVER, "GET", "/v1/sandbox-profiles?provider=arclet&search=gpu"),
        (Http, SERVER, "GET", "/v1/sessions/conv_a/policies"),
        (Http, SERVER, "GET", "/v1/sessions/conv_a/live-mcp-servers"),
        (Http, SERVER, "GET", "/v1/sessions/conv_a/journal?kind=status&step=s1"),
        (Http, SERVER, "GET", "/v1/sessions/conv_a/resources/github?pr_url=https://github.com/org/repo/pull/1"),
        (Http, SERVER, "GET", "/v1/gadgets/shelf?cursor=abc"),
        (EventStream, SERVER, "GET", "/v1/sessions/conv_a/stream"),
        (WebSocket, &ws, "GET", "/v1/sessions/updates"),
    ] {
        let signed = prepare(&mac.core, kind, base, method, route).unwrap();
        asserts! {
            signed.headers.iter().any(|h| h.name == "Authorization" && h.value == "Bearer renewed");
            signed.headers.iter().any(|h| h.name == "Cookie" && h.value == core::auth::endpoint::ADMIN_VIEW_OFF_COOKIE);
        }
    }
    for (kind, base, method, route) in [
        (Http, SERVER, "GET", "/v1/admin"),
        (Http, SERVER, "GET", "/v1/users/u1"),
        (Http, SERVER, "POST", "/v1/runners/r1/token"),
        (Http, SERVER, "GET", "/v1/hosts/h1/tunnel"),
        (Http, SERVER, "PUT", "/v1/proactive-agent/settings/workspace"),
        (Http, SERVER, "GET", "/v1/sessions/conv_a/resources/environments/default/filesystem/a.txt?scope=host"),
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
