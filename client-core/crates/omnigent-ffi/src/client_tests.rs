//! Sign-in lifecycles through the real core: OIDC, browser tickets, passwords and sign-out, with
//! every await a place a user can cancel, reconnect or lose the network.

#![allow(
    clippy::too_many_lines,
    reason = "each test walks one sign-in journey end to end"
)]

use std::sync::Arc;

use omnigent_core::auth::SecretString;

use super::*;
use crate::connection::UrlPolicy;
use crate::events::{AuthenticationMode, SignInMethod};
use crate::host::SecureStoreError;
use crate::http::TransportError;
use crate::test_support::{Harness, json, phases};

const SERVER: &str = "http://127.0.0.1:6797";
const REDIRECT: &str = "http://127.0.0.1:50000/oauth/callback";

/// A request that left and got no answer, so a write that failed this way may have landed.
fn timed_out() -> TransportError {
    TransportError::Timeout {
        message: "no answer".into(),
    }
}

fn locked() -> SecureStoreError {
    SecureStoreError::Unavailable {
        message: "device locked".into(),
    }
}

/// The token routes of an OIDC server; `expires_in` is the session's lifetime in seconds.
fn route_oidc_tokens(harness: &Harness, access: &str, expires_in: u64) {
    harness.http.route(
        "/auth/native-token",
        json(
            200,
            &serde_json::json!({
                "token": access,
                "refresh_token": "grant-1",
                "user_id": "ada",
                "expires_in": expires_in,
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

fn accounts_server() -> Harness {
    let harness = Harness::new(UrlPolicy::Development);
    harness.http.route(
        "/.well-known/omnigent.json",
        json(200, r#"{"manifest_version":1,"auth":{"mode":"accounts"}}"#),
    );
    harness.http.route(
        "/v1/info",
        json(
            200,
            r#"{"single_user":false,"accounts_enabled":true,"login_url":"/login"}"#,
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
    harness.call(|core| async move { core.connect(SERVER.into(), None).await })
}

/// The callback the browser delivers for `challenge`.
fn callback_for(challenge: &OidcChallenge) -> String {
    let state = url::Url::parse(&challenge.authorize_url)
        .unwrap()
        .query_pairs()
        .find(|(name, _)| name == "native_state")
        .map(|(_, value)| value.into_owned())
        .unwrap();
    format!("{}?state={state}&code=abc", challenge.redirect_uri)
}

/// Signs in through the native flow and returns once connected.
fn sign_in_oidc(harness: &mut Harness) -> ConnectedServer {
    connect(harness).unwrap();
    let challenge = harness.core.begin_oidc_sign_in(REDIRECT.into()).unwrap();
    let callback = callback_for(&challenge);
    harness
        .call(|core| async move {
            core.complete_oidc_sign_in(challenge.attempt_id, callback)
                .await
        })
        .unwrap()
}

fn last_phase(harness: &Harness) -> ConnectionPhase {
    phases(&harness.events.all()).pop().expect("a phase")
}

fn connection_errors(harness: &Harness) -> Vec<CoreError> {
    harness
        .events
        .all()
        .into_iter()
        .filter_map(|event| match event {
            CoreEvent::Error {
                scope: ErrorScope::Connection,
                error,
            } => Some(error),
            _ => None,
        })
        .collect()
}

#[test]
fn an_oidc_server_without_a_grant_offers_its_sign_in_methods() {
    let mut harness = oidc_server();
    let phase = connect(&mut harness).unwrap();
    let ConnectionPhase::SignInRequired {
        methods,
        mode,
        reason,
        server_name,
        ..
    } = phase
    else {
        panic!("{phase:?}");
    };
    assert_eq!(mode, AuthenticationMode::Oidc);
    assert_eq!(reason, None);
    assert_eq!(server_name.as_deref(), Some("Lab"));
    assert_eq!(
        methods,
        vec![
            SignInMethod::LoopbackBrowser {
                path: "/oauth/callback".into()
            },
            SignInMethod::BrowserTicket
        ]
    );
}

#[test]
fn native_oidc_signs_in_saves_the_grant_and_renews_in_place() {
    let mut harness = oidc_server();
    let server = sign_in_oidc(&mut harness);
    assert_eq!(server.user_id, "ada");
    assert_eq!(server.mode, AuthenticationMode::Oidc);
    assert!(
        phases(&harness.events.all())
            .iter()
            .any(|phase| matches!(phase, ConnectionPhase::SigningIn { .. }))
    );
    assert_eq!(lock(&harness.store.items).len(), 1);

    route_oidc_tokens(&harness, "token-2", 3_600);
    harness.events.take();
    harness.advance(3_600_000);
    let events = harness.events.take();
    assert!(
        events
            .iter()
            .any(|event| matches!(event, CoreEvent::CredentialRotated { .. })),
        "{events:#?}"
    );
    assert_eq!(phases(&events), [], "no reconnect");
    harness.core.refresh_sessions();
    harness.pump();
    let authorization = lock(&harness.http.requests)
        .iter()
        .rev()
        .find(|request| url::Url::parse(&request.url).unwrap().path() == "/v1/sessions")
        .and_then(|request| {
            request
                .headers
                .iter()
                .find(|header| header.name == "Authorization")
                .map(|header| header.value.clone())
        });
    assert_eq!(authorization.as_deref(), Some("Bearer token-2"));
}

#[test]
fn a_saved_grant_restores_the_connection_and_a_dead_one_asks_to_sign_in() {
    let mut harness = oidc_server();
    sign_in_oidc(&mut harness);
    harness.core.disconnect();
    harness.pump();

    let phase = connect(&mut harness).unwrap();
    assert!(
        matches!(phase, ConnectionPhase::Connected { .. }),
        "{phase:?}"
    );

    harness.core.disconnect();
    harness.pump();
    harness
        .http
        .route("/oauth/token", json(400, r#"{"error":"invalid_grant"}"#));
    let phase = connect(&mut harness).unwrap();
    assert!(
        matches!(
            phase,
            ConnectionPhase::SignInRequired {
                reason: Some(CoreError::Oidc { .. }),
                ..
            }
        ),
        "{phase:?}"
    );
    assert_eq!(
        lock(&harness.store.items).len(),
        0,
        "the dead grant is gone"
    );
}

#[test]
fn a_dropped_core_stops_renewing_and_is_released() {
    let mut harness = oidc_server();
    sign_in_oidc(&mut harness);
    let inner = Arc::downgrade(&harness.core.inner);
    harness.core = ClientCore::new_demo(harness.clock.clone(), harness.scheduler.clone()).unwrap();
    harness.pump();
    let refreshes = harness.http.count("/oauth/token");
    harness.advance(86_400_000);
    assert_eq!(harness.http.count("/oauth/token"), refreshes);
    assert_eq!(inner.strong_count(), 0, "nothing keeps the old core alive");
}

/// A saved account whose token now answers as somebody else can never connect again, so the user
/// has to be offered sign-in rather than a Retry that repeats the mismatch.
#[test]
fn a_saved_credential_that_resolves_to_another_user_asks_to_sign_in() {
    let mut harness = accounts_server();
    connect(&mut harness).unwrap();
    harness
        .call(|core| async move { core.sign_in_with_password("ada".into(), "pw".into()).await })
        .unwrap();
    harness.core.disconnect();
    harness.pump();
    harness
        .http
        .route("/v1/me", json(200, r#"{"user_id":"somebody-else"}"#));
    let error = harness
        .call(|core| async move { core.connect(SERVER.into(), Some("u1".into())).await })
        .unwrap_err();
    assert!(error.requires_sign_in(), "{error:?}");
    let phase = last_phase(&harness);
    assert!(
        matches!(
            phase,
            ConnectionPhase::SignInRequired {
                reason: Some(CoreError::Session { .. }),
                ..
            }
        ),
        "{phase:?}"
    );
}

fn ticket_body(expires_in: u64) -> String {
    serde_json::json!({
        "ticket": "t-1",
        "login_url": "/auth/cli-consent?ticket=t-1",
        "user_code": "ABCD-EFGH",
        "expires_in": expires_in,
    })
    .to_string()
}

fn begin_ticket(harness: &mut Harness) -> BrowserLoginInfo {
    harness
        .http
        .route("/auth/cli-login", json(200, &ticket_body(600)));
    harness.http.route("/auth/cli-poll", json(202, "{}"));
    harness
        .call(|core| async move { core.begin_browser_login().await })
        .unwrap()
}

fn approve_ticket(harness: &Harness) {
    harness.http.route(
        "/auth/cli-poll",
        json(
            200,
            r#"{"token":"tok-b","expires_in":3600,"user":{"id":"ada"}}"#,
        ),
    );
}

#[test]
fn a_browser_ticket_polls_until_approved_then_connects() {
    let mut harness = oidc_server();
    connect(&mut harness).unwrap();
    let info = begin_ticket(&mut harness);
    assert_eq!(info.user_code.as_deref(), Some("ABCD-EFGH"));
    assert!(info.login_url.contains("/auth/cli-consent"));
    assert!(matches!(
        last_phase(&harness),
        ConnectionPhase::AwaitingBrowserLogin { .. }
    ));
    harness.advance(2_000);
    harness.advance(2_000);
    assert_eq!(harness.http.count("/auth/cli-poll"), 2);
    assert!(matches!(
        last_phase(&harness),
        ConnectionPhase::AwaitingBrowserLogin { .. }
    ));

    approve_ticket(&harness);
    harness.advance(2_000);
    assert!(
        matches!(last_phase(&harness), ConnectionPhase::Connected { .. }),
        "{:?}",
        last_phase(&harness)
    );
    assert_eq!(lock(&harness.store.items).len(), 1);
    let polls = harness.http.count("/auth/cli-poll");
    harness.advance(10_000);
    assert_eq!(
        harness.http.count("/auth/cli-poll"),
        polls,
        "polling stopped"
    );
}

#[test]
fn signing_out_of_oidc_revokes_and_reports_what_failed() {
    let mut harness = oidc_server();
    sign_in_oidc(&mut harness);
    harness
        .core
        .update_composer("s1".into(), "draft".into())
        .unwrap();
    harness
        .call(|core| async move { core.sign_out().await })
        .unwrap();
    assert_eq!(harness.http.count("/oauth/revoke"), 1);
    assert_eq!(lock(&harness.store.items).len(), 0);
    assert!(matches!(
        last_phase(&harness),
        ConnectionPhase::SignInRequired { reason: None, .. }
    ));

    // The revoke fails: the local sign-out still holds.
    sign_in_oidc(&mut harness);
    harness.http.route("/oauth/revoke", json(500, "{}"));
    harness.events.take();
    harness
        .call(|core| async move { core.sign_out().await })
        .unwrap();
    assert_eq!(connection_errors(&harness).len(), 1);

    // The store cannot be read or cleared: reported, and the grant's delete failure is returned.
    sign_in_oidc(&mut harness);
    harness.events.take();
    *lock(&harness.store.get_failure) = Some(locked());
    *lock(&harness.store.delete_failure) = Some(locked());
    let error = harness
        .call(|core| async move { core.sign_out().await })
        .unwrap_err();
    assert!(matches!(error, CoreError::Oidc { .. }), "{error:?}");
    assert_eq!(connection_errors(&harness).len(), 1);
    assert!(matches!(
        last_phase(&harness),
        ConnectionPhase::SignInRequired { .. }
    ));
}

#[test]
fn discovery_reports_the_server_and_every_auth_mode() {
    let mut harness = oidc_server();
    let discovery = harness
        .call(|core| async move { core.discover_server(SERVER.into()).await })
        .unwrap();
    assert_eq!(discovery.base_url, SERVER);
    assert_eq!(discovery.server_name.as_deref(), Some("Lab"));
    assert_eq!(discovery.auth_mode, Some(AuthMode::Oidc));
    assert_eq!(
        discovery.native_redirect_uris,
        vec!["ai.omnigent.ios:/callback".to_owned()]
    );
    let error = harness
        .call(|core| async move { core.discover_server("::not a url::".into()).await })
        .unwrap_err();
    assert!(matches!(error, CoreError::InvalidUrl { .. }), "{error:?}");
}

const SESSION: &str = "session_a";

fn writable() -> Harness {
    let harness = crate::test_support::connected();
    harness.writable_session(SESSION);
    harness
}

#[test]
fn composer_text_survives_a_send_and_the_block_clears() {
    let mut harness = writable();
    let core = &harness.core;
    core.update_composer(SESSION.into(), "hello".into())
        .unwrap();
    assert_eq!(core.composer_text(SESSION.into()).unwrap(), "hello");
    assert!(!core.is_send_blocked(SESSION.into()).unwrap());
    assert!(!core.acknowledge_uncertain_send(SESSION.into()).unwrap());
    let sent = harness
        .call(|core| async move { core.send_message(SESSION.into(), "hello".into()).await })
        .unwrap();
    assert!(sent.queued);
    assert_eq!(sent.item_id.as_deref(), Some("i1"));
    assert_eq!(sent.pending_id.as_deref(), Some("p1"));
    assert_eq!(sent.draft, "");

    let sent = harness
        .call(|core| async move {
            core.send_message_mentioning(
                SESSION.into(),
                "look".into(),
                Some("claude-code".into()),
                vec!["src/a.rs".into()],
            )
            .await
        })
        .unwrap();
    assert!(sent.queued);
    let (line, body) = harness.last_request();
    assert_eq!(line, format!("POST /v1/sessions/{SESSION}/events"));
    assert!(body.to_string().contains("src/a.rs"), "{body}");
}

#[test]
fn an_unclear_send_blocks_the_next_until_it_is_acknowledged() {
    let mut harness = writable();
    let events = format!("/v1/sessions/{SESSION}/events");
    harness.http.fail_next(&events, timed_out());
    let error = harness
        .call(|core| async move { core.send_message(SESSION.into(), "once".into()).await })
        .unwrap_err();
    assert!(
        matches!(
            error,
            CoreError::Session {
                delivery_uncertain: true,
                ..
            }
        ),
        "{error:?}"
    );
    assert!(harness.core.is_send_blocked(SESSION.into()).unwrap());
    let error = harness
        .call(|core| async move { core.send_message(SESSION.into(), "twice".into()).await })
        .unwrap_err();
    assert!(matches!(error, CoreError::Session { .. }), "{error:?}");
    assert_eq!(harness.http.count(&events), 1, "never sent twice");
    assert!(
        harness
            .core
            .acknowledge_uncertain_send(SESSION.into())
            .unwrap()
    );
    assert!(!harness.core.is_send_blocked(SESSION.into()).unwrap());
}

#[test]
fn staging_uploading_and_removing_attachments() {
    let mut harness = writable();
    let core = Arc::clone(&harness.core);
    let id = core
        .add_attachment(
            SESSION.into(),
            "notes.txt".into(),
            Some("text/plain".into()),
            b"notes".to_vec(),
        )
        .unwrap();
    let draft = core.attachment_draft(SESSION.into()).unwrap();
    assert_eq!(draft.selection_error, None);
    assert_eq!(draft.items[0].filename, "notes.txt");
    assert_eq!(draft.items[0].byte_count, 5);
    assert_eq!(draft.items[0].status, UploadStatus::Staged);
    assert!(!draft.items[0].is_image);

    // An unknown item is refused before any request.
    let error = core.remove_attachment(SESSION.into(), id + 1).unwrap_err();
    assert!(matches!(error, CoreError::Session { .. }), "{error:?}");

    let files = format!("/v1/sessions/{SESSION}/resources/files");
    harness
        .http
        .route(&files, json(400, r#"{"detail":"refused"}"#));
    let upload = Arc::clone(&core);
    let error = harness
        .run(async move { upload.upload_first_attachment(SESSION.into(), id).await })
        .unwrap_err();
    assert!(matches!(error, CoreError::Session { .. }), "{error:?}");
    let draft = core.attachment_draft(SESSION.into()).unwrap();
    assert!(
        matches!(draft.items[0].status, UploadStatus::Failed { .. }),
        "{:?}",
        draft.items[0].status
    );

    // The answer never arrived, so the file may already be stored.
    harness.http.fail_next(&files, timed_out());
    let upload = Arc::clone(&core);
    harness
        .run(async move { upload.upload_attachment(SESSION.into(), id).await })
        .unwrap_err();
    let draft = core.attachment_draft(SESSION.into()).unwrap();
    assert!(
        matches!(draft.items[0].status, UploadStatus::Uncertain { .. }),
        "{:?}",
        draft.items[0].status
    );
    core.remove_attachment(SESSION.into(), id).unwrap();
    assert_eq!(
        core.attachment_draft(SESSION.into()).unwrap().items.len(),
        0
    );

    let id = core
        .add_attachment(SESSION.into(), "a.txt".into(), None, b"a".to_vec())
        .unwrap();
    harness.http.route(
        &files,
        json(
            201,
            &serde_json::json!({"id": "file_1", "metadata": {"filename": "a.txt"}, "session_id": SESSION, "media_type": "text/plain", "size_bytes": 1}).to_string(),
        ),
    );
    let upload = Arc::clone(&core);
    harness
        .run(async move { upload.upload_attachment(SESSION.into(), id).await })
        .unwrap();
    let draft = core.attachment_draft(SESSION.into()).unwrap();
    assert_eq!(
        draft.items[0].status,
        UploadStatus::Uploaded {
            file_id: "file_1".into()
        }
    );

    // A boundary needs randomness.
    let id = core
        .add_attachment(SESSION.into(), "b.txt".into(), None, b"b".to_vec())
        .unwrap();
    harness
        .entropy
        .failing
        .store(true, std::sync::atomic::Ordering::SeqCst);
    let upload = Arc::clone(&core);
    let error = harness
        .run(async move { upload.upload_attachment(SESSION.into(), id).await })
        .unwrap_err();
    assert!(!matches!(error, CoreError::Session { .. }), "{error:?}");

    let refused = core.add_attachment(SESSION.into(), String::new(), None, Vec::new());
    assert!(refused.is_err(), "{refused:?}");
}

#[test]
fn attachment_previews_fetch_only_this_sessions_files() {
    let mut harness = writable();
    let file = format!("/v1/sessions/{SESSION}/resources/files/file_1/content");
    harness.http.route(
        &file,
        crate::http::HttpResponse {
            status: 200,
            headers: vec![crate::http::HttpHeader {
                name: "Content-Type".into(),
                value: "image/png".into(),
            }],
            body: vec![1, 2, 3],
        },
    );
    let preview = harness
        .call(|core| async move {
            core.attachment_preview(SESSION.into(), "file_1".into())
                .await
        })
        .unwrap();
    assert_eq!(preview.data, vec![1, 2, 3]);
    assert_eq!(preview.file_extension, "png");
    let path = format!("/v1/sessions/{SESSION}/items/message_a/images/2");
    harness.http.route(
        &path,
        crate::http::HttpResponse {
            status: 200,
            headers: vec![crate::http::HttpHeader {
                name: "Content-Type".into(),
                value: "image/png".into(),
            }],
            body: vec![4, 5],
        },
    );
    let preview = harness
        .call(|core| async move {
            core.attachment_preview(SESSION.into(), "message-image/message_a/2".into())
                .await
        })
        .unwrap();
    assert_eq!(preview.data, [4, 5]);
    for invalid in [
        "message-image/../1",
        "message-image/other/2#fragment",
        "message-image/other/-1",
    ] {
        assert!(
            harness
                .call(|core| async move {
                    core.attachment_preview(SESSION.into(), invalid.into())
                        .await
                })
                .is_err()
        );
    }
    let error = harness
        .call(|core| async move {
            core.attachment_preview(SESSION.into(), "https://evil.example/x.png".into())
                .await
        })
        .unwrap_err();
    assert!(matches!(error, CoreError::Session { .. }), "{error:?}");
}

struct ReportingUpload(Arc<crate::test_support::FakeHttp>);

#[async_trait::async_trait]
impl crate::attachment_upload::AttachmentTransport for ReportingUpload {
    async fn send_upload(
        &self,
        request: crate::http::HttpRequest,
        progress: Arc<crate::attachment_upload::AttachmentProgress>,
    ) -> Result<crate::http::HttpResponse, TransportError> {
        assert!(progress.report(0.5));
        assert!(progress.report(0.2));
        self.0.send(request).await
    }
}

#[test]
fn a_file_on_its_way_up_says_so_in_the_draft() {
    let mut harness = writable();
    let core = Arc::clone(&harness.core);
    let id = core
        .add_attachment(
            SESSION.into(),
            "notes.txt".into(),
            Some("text/plain".into()),
            b"notes".to_vec(),
        )
        .unwrap();
    let files = format!("/v1/sessions/{SESSION}/resources/files");
    harness
        .http
        .route(&files, json(400, r#"{"detail":"refused"}"#));
    let gate = harness.http.hold(&files);
    let upload = Arc::clone(&core);
    let transport = Arc::new(ReportingUpload(Arc::clone(&harness.http)));
    let finished = harness.start(async move {
        upload
            .transfer_attachment(SESSION.into(), id, false, transport)
            .await
    });
    let draft = core.attachment_draft(SESSION.into()).unwrap();
    assert_eq!(
        draft.items[0].status,
        UploadStatus::Uploading { progress: 0.5 }
    );
    gate.send(()).unwrap();
    harness.pump();
    assert!(finished.borrow_mut().take().unwrap().is_err());
}

#[test]
fn paired_workspace_confirms_identity_and_uses_the_normal_session_drivers() {
    let mut phone = oidc_server();
    let root = "https://workspace.example.test";
    let account_id = format!("{root}\nada");
    let server = ConnectedServer {
        base_url: root.into(),
        account_id: account_id.clone(),
        server_name: Some("Workspace".into()),
        user_id: "ada".into(),
        mode: AuthenticationMode::Oidc,
    };
    *lock(&phone.store.get_failure) = Some(locked());
    *lock(&phone.store.set_failure) = Some(locked());
    *lock(&phone.store.delete_failure) = Some(locked());
    let attach = |phone: &mut Harness| {
        let server = server.clone();
        phone.call(|core| async move { core.connect_paired_workspace(server).await })
    };
    assert_eq!(attach(&mut phone).unwrap(), server);
    assert_eq!(
        last_phase(&phone),
        ConnectionPhase::Connected {
            server: server.clone()
        }
    );
    assert!(phone.core.paired_workspace_generation(account_id).is_err());
    let requests = lock(&phone.http.requests).clone();
    for path in ["/v1/info", "/v1/me", "/v1/sessions"] {
        assert!(
            requests
                .iter()
                .any(|read| read.url.split('?').next() == Some(&format!("{root}{path}"))),
            "{path}"
        );
    }
    assert!(requests.iter().all(|read| {
        read.url.starts_with(root)
            && !read
                .headers
                .iter()
                .any(|header| header.name.eq_ignore_ascii_case("Authorization"))
    }));
    let (socket, _, _) = phone.sockets.last();
    assert_eq!(
        socket.url,
        "wss://workspace.example.test/v1/sessions/updates"
    );
    assert_eq!(
        phone.call(|core| async move { core.sign_out().await }),
        Ok(())
    );
    assert_eq!(last_phase(&phone), ConnectionPhase::Disconnected);
    assert!(connect(&mut phone).is_err());
    assert!(
        phone
            .call(|core| async move {
                core.sign_in_with_password("ada".into(), "unread".into())
                    .await
            })
            .is_err()
    );
    phone
        .http
        .route("/v1/me", json(200, r#"{"user_id":"different"}"#));
    assert!(attach(&mut phone).is_err());
    assert!(matches!(last_phase(&phone), ConnectionPhase::Failed { .. }));
    assert!(
        phases(&phone.events.all())
            .iter()
            .all(|phase| !matches!(phase, ConnectionPhase::SignInRequired { .. }))
    );
    assert!(
        lock(&phone.http.requests)
            .iter()
            .all(|request| !request.url.contains("/auth/"))
    );
}

#[test]
fn paired_workspace_mac_authorizes_only_scoped_operations_for_the_live_generation() {
    use crate::http::{HttpHeader, HttpRequest};
    use crate::paired_workspace::PairedRequestKind::{EventStream, Http, WebSocket};

    let mut mac = oidc_server();
    let server = sign_in_oidc(&mut mac);
    let generation = mac
        .core
        .paired_workspace_generation(server.account_id.clone())
        .unwrap();
    let prepare =
        |core: &ClientCore, account: &str, kind, root: &str, method: &str, route: &str| {
            core.prepare_paired_workspace_request(
                account.to_owned(),
                generation,
                kind,
                HttpRequest {
                    url: format!("{root}{route}"),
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
    let account = &server.account_id;
    mac.core
        .inner
        .sessions
        .rotate_bearer(SecretString::new("renewed"))
        .unwrap();
    let socket = SERVER.replace("http:", "ws:");
    for (kind, root, method, route) in [
        (Http, SERVER, "GET", "/v1/sidebar?folder=work"),
        (Http, SERVER, "GET", "/v1/sessions/conv_a/items?limit=20"),
        (Http, SERVER, "POST", "/v1/sessions/conv_a/events"),
        (
            Http,
            SERVER,
            "POST",
            "/v1/sessions/conv_a/elicitations/el_1/resolve",
        ),
        (Http, SERVER, "GET", "/v1/inbox/items"),
        (EventStream, SERVER, "GET", "/v1/sessions/conv_a/stream"),
        (WebSocket, &socket, "GET", "/v1/sessions/updates"),
        (
            WebSocket,
            &socket,
            "GET",
            "/v1/sessions/conv_a/resources/chrome_browser/attach?read_only=true",
        ),
        (
            WebSocket,
            &socket,
            "GET",
            "/v1/sessions/conv_a/resources/terminals/term_a/attach",
        ),
    ] {
        let signed = prepare(&mac.core, account, kind, root, method, route).unwrap();
        assert_eq!(signed.url, format!("{root}{route}"));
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
    let file = "/v1/sessions/conv_a/resources/environments/default/filesystem/notes%20today.md";
    let request = prepare(&mac.core, account, Http, SERVER, "GET", file).unwrap();
    assert_eq!(request.url, format!("{SERVER}{file}?scope=workspace"));
    for (kind, root, method, path) in [
        (Http, SERVER, "GET", "/v1/admin"),
        (
            Http,
            SERVER,
            "GET",
            "/v1/sessions/conv_a/resources/chrome_browser/attach",
        ),
        (
            WebSocket,
            &socket,
            "GET",
            "/v1/sessions/conv_a/resources/chrome_browser/attach?scope=workspace",
        ),
        (Http, SERVER, "POST", "/auth/login"),
        (Http, SERVER, "GET", "/v1/sessions?o=242"),
        (
            Http,
            SERVER,
            "GET",
            "/v1/sessions/conv_a/resources/environments/default/filesystem/%2e%2e",
        ),
        (Http, "https://different.example.test", "GET", "/v1/sidebar"),
        (WebSocket, &socket, "GET", "/v1/sessions/conv_a/stream"),
        (EventStream, SERVER, "GET", "/v1/sidebar"),
    ] {
        assert!(
            prepare(&mac.core, account, kind, root, method, path).is_err(),
            "{path}"
        );
    }
    assert!(prepare(&mac.core, "other", Http, SERVER, "GET", "/v1/sidebar").is_err());
    mac.core.disconnect();
    assert!(prepare(&mac.core, account, Http, SERVER, "GET", "/v1/sidebar").is_err());
    assert!(
        matches!(connect(&mut mac).unwrap(), ConnectionPhase::Connected { server } if server.account_id == *account)
    );
    assert!(prepare(&mac.core, account, Http, SERVER, "GET", "/v1/sidebar").is_err());
}
