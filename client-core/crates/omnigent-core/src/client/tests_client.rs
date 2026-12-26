//! Core REST client, server discovery, request helpers, session actions, share, and recovery tests.

use super::events::{
    ChangedFile, ChangedFilesUpdate, SendPayload, add_connection_headers, malformed_answer,
};
use super::requests::{connected_base_url, encoded_body};
use super::sessions::{
    DEFAULT_PAGE_LIMIT, ListedSessions, SessionChange, SessionSummary, SummaryStatus,
};
use super::test_support::prelude::*;
use super::{CoreConfig, remote_browsers, terminals};
use crate::AuthMode;
use crate::attachments::{DraftError, UploadError, UploadFile, UploadedAttachment};
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::hosted::HostedConnection;
use crate::decisions::{DecisionError, DecisionResponse, ResolveError};
use crate::http::{HttpHeader, HttpRequest, HttpResponse, HttpTransport, TransportError};
use crate::recovery::FailureRecovery::{Continue, Resume};
use crate::remote_browser::{BrowserBackend, RemoteBrowserError};
use crate::terminal::TerminalError;
use crate::{CoreError, ServerDiscovery};
use SessionError as E;
use omnigent_protocol::ItemData;
use std::cell::RefCell;
use std::future::{Future, ready};
use std::pin::pin;

type Core = ClientCore<RouteTransport>;
const SESSIONS: &str = "sessions/LocalServerSessionClient--";
const SESS: &str = "/v1/sessions/conv_a";
const EV: &str = "/v1/sessions/conv_a/events";
const FILES: &str = "/v1/sessions/conv_a/resources/files";
const ITEMS: &str = "/v1/sessions/conv_a/items";
const CHANGES: &str = "/v1/sessions/conv_a/resources/environments/default/changes";
const EMPTY: &str = r#"{"data":[],"has_more":false}"#;

fn notes(name: &str) -> UploadFile {
    UploadFile::new(name, Some("text/plain"), b"notes".to_vec()).unwrap()
}
fn load_sess(name: &str) -> RouteTransport {
    let t = RouteTransport::local();
    t.load(&format!("{SESSIONS}{name}"));
    t
}
fn row_of(id: &str, lvl: i64) -> String {
    format!(r#"{{"id":"{id}","status":"idle","created_at":1,"permission_level":{lvl}}}"#)
}
fn send_err(c: &Core, msg: &str) -> E {
    run(c.send_command("conv_a", msg, SendPayload::Message)).unwrap_err()
}
fn edit(c: &Core, ch: SessionChange) -> Result<SessionSummary, E> {
    run(c.edit_session("conv_a", ch))
}
fn upload_stub() -> RouteTransport {
    let t = RouteTransport::local();
    t.ok(EV, r#"{"queued":true}"#).on("POST", FILES, 201, r#"{"id":"file_1","session_id":"conv_a"}"#);
    t
}
fn upload_plan(c: &Core, b: &str) -> Result<UploadedAttachment, E> {
    let item = c.add_attachment("conv_a", notes("plan.txt")).unwrap();
    run(c.upload_attachment("conv_a", item, b))
}

#[test]
fn changed_files_and_submit_interrupt_wire_contracts() {
    let c = live(load_sess("ChangedFilesInvalidationFetchesSessionScopedDetailsWithoutPolling.json"));
    let rec = record(&c);
    run(c.invalidate_changed_files("conv_a", "default"));
    let ev1 = rec.take();
    let t = RouteTransport::local_ok(CHANGES, r#"{"data":[{"path":"a.rs","status":"modified"}]}"#);
    let gate = t.gate("GET", CHANGES);
    let c2 = live(t);
    let rec2 = record(&c2);
    let mut first = pin!(c2.invalidate_changed_files("conv_a", "default"));
    assert!(still_pending(first.as_mut()));
    run(c2.invalidate_changed_files("conv_a", "default"));
    gate.open();
    run(first);
    let hits = c2.transport().taken().iter().filter(|r| path_of(r) == CHANGES).count();
    let fix = "SubmitUsesRealMessageWireAndRetainsAcceptedQueueIdentity.jsonl";
    let c3 = live(load_sess(fix));
    let s = run(c3.send_command("conv_a", " Exact draft\n", SendPayload::Message)).unwrap();
    let c4 = connected(load_sess(fix));
    c4.update_composer("conv_a", "Unsent").unwrap();
    let c5 = connected(load_sess("InterruptUsesInterruptNotOwnerStopSession.json"));
    run(c5.interrupt("conv_a")).unwrap();
    asserts! { s.queued; }
    eqs! {
        ev1 => [ClientEvent::ChangedFiles { session_id: "conv_a".into(), environment_id: "default".into(), update: ChangedFilesUpdate::Loaded(vec![ChangedFile { path: "Sources/App.swift".into(), status: "modified".into() }]) }];
        (hits, rec2.take().len(), s.item_id.as_deref()) => (2, 1, Some("item1"));
        body_json(&c3.transport().writes()[0]) => json_str(r#"{"type":"message","data":{"role":"user","content":[{"type":"input_text","text":" Exact draft\n"}]}}"#);
        (c4.composer_text("conv_a").unwrap(), c5.transport().last_body()) => ("Unsent".to_owned(), json_str(r#"{"type":"interrupt","data":{}}"#));
    }
}

#[test]
fn send_guards_uncertain_denied_archived_and_offline_host() {
    let c = connected(load_sess("SendRequiresHydratedLiveStreamAndDoesNotRetryUncertainPOST.jsonl"));
    let not_ready = send_err(&c, "Hello");
    c.set_live_session("conv_a", true);
    let (unc1, led1) = (send_err(&c, "Hello"), send_err(&c, "Hello"));
    let (ack1, blk1) = (c.acknowledge_uncertain_send("conv_a"), c.is_send_blocked("conv_a"));
    let c2 = live(load_sess("DeniedAndMalformedAcknowledgementsAreNotSuccess.jsonl"));
    c2.update_composer("conv_a", "Hello").unwrap();
    let (den, unc2) = (send_err(&c2, "Hello"), send_err(&c2, "Hello"));
    let (off, to) = (
        TransportError::Offline { message: "off".into() },
        TransportError::Timeout { message: "slow".into() },
    );
    let t = upload_stub();
    t.enqueue("POST", EV, vec![Reply::Fail(off.clone()), Reply::Fail(to)]);
    let c3 = live(t);
    let (err_off, blk_off, err_to, blk_to) = (
        send_err(&c3, "Hello"), c3.is_send_blocked("conv_a"),
        send_err(&c3, "Hello"), c3.is_send_blocked("conv_a"),
    );
    let t4 = RouteTransport::local();
    t4.on("POST", EV, 503, r#"{"error":{"code":"host_offline","message":"asleep"}}"#);
    let c4 = live(t4);
    cache_row(&c4, r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"archived":true}"#);
    let arch_err = send_err(&c4, "Hi");
    assert_eq!(lines_after_connect(&c4).len(), 0);
    cache_row(&c4, r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"host_id":"mac","host_online":false,"runner_online":false}"#);
    chk! { unc1 => E::DeliveryUncertain { .. }; led1 => E::Ledger(_); unc2 => E::DeliveryUncertain { .. }; err_to => E::DeliveryUncertain { .. }; send_err(&c4, "Wake") => E::HostOffline { .. }; }
    eqs! {
        (not_ready, ack1, blk1) => (E::StreamNotReady, Ok(true), Ok(false));
        (den, c2.composer_text("conv_a").unwrap()) => (E::MessageDenied { reason: None }, "Hello".to_owned());
        (err_off, blk_off, blk_to, arch_err) => (E::Transport(off), Ok(false), Ok(true), E::Archived);
    }
}

#[test]
fn pagination_conversation_page_and_auth_disconnect_races() {
    let pfx = format!("{SESSIONS}InventoryFollowsLaterPageAndWatchesPendingSessionOutsideVisiblePage--");
    let t = RouteTransport::local();
    t.load(&format!("{pfx}pages.jsonl"));
    t.load(&format!("{pfx}conv-later.json"));
    t.load("items/LocalServerSessionClient--InventoryFollowsLaterPageAndWatchesPendingSessionOutsideVisiblePage--conv-later-items.json");
    let c = connected(t);
    let rec = record(&c);
    let rows = fixture_lines(&format!("{pfx}ws.jsonl"))[0]["message"]["items"].as_array().unwrap().clone();
    let applied = c.apply_session_rows(rows).unwrap()[0].status;
    let ev_inv = rec.take()[1].clone();
    let t2 = load_sess("ConversationPageLoadsMetadataAndLatestHistoryWithIncreasingRevisions--session.json");
    t2.load("items/LocalServerSessionClient--ConversationPageLoadsMetadataAndLatestHistoryWithIncreasingRevisions--items.json");
    let c2 = connected(t2);
    let (first, second) = (run(c2.conversation_page("conv_a", 1)).unwrap(), run(c2.conversation_snapshot("conv_a")).unwrap());
    let ItemData::Message(m) = &first.items[0].data else { panic!() };
    let list_page = |c: &Core, after| run(c.listed_page(after, DEFAULT_PAGE_LIMIT, ListedSessions::WithArchived));
    for env in envelopes(&format!("{SESSIONS}InvalidAndRepeatedPaginationCursorsFail.jsonl")) {
        let t = RouteTransport::local();
        t.respond(None, &env.path, None, env.reply);
        assert_eq!(list_page(&connected(t), Some("same")), Err(E::InvalidPagination));
    }
    let t3 = RouteTransport::local();
    t3.respond(None, "/v1/sessions", None, Reply::json(401, "{}"));
    let c3 = connected(t3);
    let rec3 = record(&c3);
    let (u1, u2, ev3) = (list_page(&c3, None).map(|p| p.sessions), list_page(&c3, None).map(|p| p.sessions), rec3.take());
    c3.transport().ok("/v1/sessions", EMPTY);
    run(c3.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    let th = RouteTransport::with_prefix(MOUNT, false);
    th.load("sessions/HostedServerAuthentication--DisconnectDiscardsInFlightInventory.json");
    let gate = th.gate("GET", &format!("{MOUNT}/v1/sessions"));
    let hosted = connected_hosted(th);
    let mut op = pin!(hosted.listed_page(None, DEFAULT_PAGE_LIMIT, ListedSessions::WithArchived));
    assert!(still_pending(op.as_mut()));
    hosted.disconnect();
    gate.open();
    asserts! {
        m.visible_text() == "Ready"; first.decisions[0].id == "pending_1"; second.revision > first.revision;
        hosted.cached_summaries().is_empty();
    }
    eqs! {
        (applied, ev_inv) => (SummaryStatus::Idle, ClientEvent::InventoryInvalidated);
        list_page(&core(RouteTransport::local()), None) => Err(E::NotConnected);
        (u1, u2, ev3) => (Err(E::Unauthorized { reason: None }), Err(E::NotConnected), vec![ClientEvent::ConnectionChanged { connected: false }]);
        (list_page(&c3, None).map(|p| p.sessions), run(op).map(|p| p.sessions)) => (Ok(Vec::new()), Err(E::NotConnected));
    }
}

#[test]
fn permission_tiers_and_execution_readiness() {
    let fix = format!("{SESSIONS}ReadOnlyPermissionPreventsMutationRequests.json");
    let t = RouteTransport::local();
    t.load(&fix);
    let c = live(t);
    let Reply::Response { body, .. } = &envelopes(&fix)[0].reply else { panic!() };
    cache_row(&c, body);
    let (ro_send, ro_edit) = (send_err(&c, "Hi"), edit(&c, SessionChange::Title("X".into())));
    assert_eq!(c.transport().writes().len(), 0);
    let c2 = core_on("PATCH", SESS, 200, row_of("conv_a", 4));
    for_cases! { (needed, ch) in {
        (2_i64, SessionChange::Title("  Renamed  ".into()));
        (1, SessionChange::Pinned { pinned: true, at_ms: 42 });
        (4, SessionChange::Archived { archived: true, delete_worktree: true });
    } {
        cache_row(&c2, &row_of("conv_a", needed - 1));
        assert_eq!(edit(&c2, ch.clone()), Err(E::ReadOnly));
        cache_row(&c2, &row_of("conv_a", needed));
        edit(&c2, ch).unwrap();
    }}
    for pair in envelopes("sessions/SessionExecutionReadiness--ConnectedHostAndWakeableHostAllowStoppedRunnerSubmissions.jsonl").chunks(2) {
        let t = RouteTransport::local();
        t.respond(None, &pair[0].path, None, pair[0].reply.clone()).ok(ITEMS, EMPTY);
        t.respond(Some("POST"), &pair[1].path, None, pair[1].reply.clone());
        let c = live(t);
        run(c.conversation_snapshot("conv_a")).unwrap();
        assert!(run(c.send_command("conv_a", "Wake", SendPayload::Message)).unwrap().queued);
    }
    for env in envelopes("sessions/SessionExecutionReadiness--UnavailableSessionNeverPostsTextOrAttachmentMessage.jsonl") {
        let t = RouteTransport::local();
        t.respond(None, &env.path, None, env.reply.clone()).ok(ITEMS, EMPTY);
        let c = live(t);
        run(c.conversation_snapshot("conv_a")).unwrap();
        let Reply::Response { body, .. } = &env.reply else { panic!() };
        let sum = super::sessions::test_support::summary_of(&json_str(body), None, true);
        let reason = sum.configuration.unwrap().execution_unavailable_reason().unwrap().to_owned();
        assert_eq!(send_err(&c, "Keep"), E::ExecutionUnavailable { reason });
        assert_eq!(c.transport().writes().len(), 0);
    }
    eqs! {
        (ro_send, ro_edit) => (E::ReadOnly, Err(E::ReadOnly));
        Value::Array(c2.transport().write_bodies()) => json_str(r#"[{"title":"Renamed"},{"labels":{"omnigent.pinned":"42"}},{"archived":true,"delete_worktree":true}]"#);
        edit(&c2, SessionChange::Title(" ".into())) => Err(E::InvalidTitle);
    }
}

#[test]
fn bearer_rotation_attachments_decisions_and_info_coalescing() {
    let t = RouteTransport::with_prefix(MOUNT, false);
    t.ok(&format!("{MOUNT}/v1/sessions"), EMPTY);
    let c = connected_hosted(t);
    let before = c.transport().taken().len();
    c.rotate_bearer(SecretString::new("renewed-token")).unwrap();
    run(c.listed_page(None, DEFAULT_PAGE_LIMIT, ListedSessions::WithArchived)).unwrap();
    let c2 = live(upload_stub());
    upload_plan(&c2, "boundary-1").unwrap();
    let cmd_err = run(c2.send_command("conv_a", "", SendPayload::Compact));
    run(c2.send_command("conv_a", "with a file", SendPayload::Message)).unwrap();
    let c3 = connected(upload_stub());
    let item = c3.add_attachment("conv_a", UploadFile::new("a.txt", Some("text/plain"), b"x--boundary-1y".to_vec()).unwrap()).unwrap();
    let (b_err, b_ok) = (
        run(c3.upload_first_attachment("conv_a", item, "boundary-1")),
        run(c3.upload_first_attachment("conv_a", item, "boundary-2")).unwrap().id,
    );
    let td = RouteTransport::local();
    td.writable_session(r#"[{"elicitation_id":"ask1","params":{"target_session_id":"child1","message":"Approve?"}}]"#)
        .ok("/v1/sessions/child1/elicitations/ask1/resolve", "{}");
    let cd = connected(td);
    let dec = |id| run(cd.resolve_decision("conv_a", id, &DecisionResponse::Approve));
    let gone = dec("gone");
    dec("ask1").unwrap();
    cache_row(&cd, &row_of("child1", 1));
    let ci = core_ok("/v1/info", r#"{"remote_browser":true,"session_event_types":["clear"]}"#);
    let gate = ci.transport().gate("GET", "/v1/info");
    let (mut remote, mut cmds) = (pin!(ci.remote_browser_backend()), pin!(ci.slash_options()));
    asserts! { still_pending(remote.as_mut()); still_pending(cmds.as_mut()); }
    let info_lines = lines_after_connect(&ci);
    gate.open();
    let ch = connected_hosted(RouteTransport::with_prefix(MOUNT, false));
    let path = format!("{MOUNT}/v1/info");
    let gate2 = ch.transport().gate("GET", &path);
    ch.transport().queue("GET", &path, [(401, "{}")]);
    let mut expired = pin!(ch.remote_browser_backend());
    assert!(still_pending(expired.as_mut()));
    ch.rotate_bearer(SecretString::new("renewed-token")).unwrap();
    ch.transport().ok(&path, r#"{"remote_browser":true}"#);
    let mut renewed = pin!(ch.remote_browser_backend());
    assert!(still_pending(renewed.as_mut()));
    gate2.open();
    chk! { gone => Err(E::Decision(DecisionError::NotFound { .. })); }
    asserts! { run(cmds).unwrap().server_clears; ch.is_connected(); }
    eqs! {
        header(&c.transport().taken()[before], "Authorization") => Some("Bearer renewed-token");
        (cmd_err, c2.transport().last_body()["data"]["content"][0].clone()) => (Err(E::Draft(DraftError::NotReady)), json_str(r#"{"type":"input_file","file_id":"file_1","filename":"plan.txt"}"#));
        (b_err, b_ok.as_str(), dec("ask1")) => (Err(E::Upload(UploadError::BoundaryInBody)), "file_1", Err(E::ReadOnly));
        (info_lines, run(remote), run(renewed), run(expired)) => (vec!["GET /v1/info".to_owned()], Ok(Some(BrowserBackend::HostedTab)), Ok(Some(BrowserBackend::HostedTab)), Err(E::NotConnected));
    }
}

struct DiscoveryTransport(Result<HttpResponse, TransportError>, RefCell<Vec<HttpRequest>>);
impl DiscoveryTransport {
    fn ok(status: u16, ct: &str, body: &[u8]) -> Self {
        Self(Ok(HttpResponse { status, headers: vec![HttpHeader::new("CONTENT-TYPE", ct)], body: body.to_vec() }), RefCell::new(Vec::new()))
    }
}
impl HttpTransport for DiscoveryTransport {
    fn send(&self, req: HttpRequest) -> impl Future<Output = Result<HttpResponse, TransportError>> {
        self.1.borrow_mut().push(req);
        ready(self.0.clone())
    }
}

#[test]
fn fetches_manifests_falls_back_and_maps_errors() {
    const REL: CoreConfig = CoreConfig { allows_insecure_http: false };
    let fx = |name: &str| fixture_text(&format!("manifest/{name}")).into_bytes();
    let disc = |t: DiscoveryTransport, cfg: CoreConfig, url: &str| -> (Result<ServerDiscovery, CoreError>, Vec<HttpRequest>) {
        let c = ClientCore::new(t, cfg);
        (run(c.discover_server(url)), c.transport.1.take())
    };
    let rel = |status, ct, body: &[u8], url| disc(DiscoveryTransport::ok(status, ct, body), REL, url).0;
    let (u, json, html) = ("https://h.example.com", "application/json", "text/html; charset=utf-8");
    let (outcome, calls) = disc(DiscoveryTransport::ok(200, "application/json; charset=utf-8", &fx("oidc.json")), DEBUG, "localhost:6767/omnigent/?o=1#chat");
    let oidc = outcome.unwrap();
    let acc = rel(200, json, &fx("accounts.json"), "omnigent.example.com").unwrap();
    let unk = rel(200, json, &fx("unknown-mode.json"), u).unwrap();
    let off = TransportError::Offline { message: "no route".into() };
    let (bad_u, bad_calls) = disc(DiscoveryTransport::ok(200, json, b"{}"), REL, "http://example.com");
    asserts! {
        acc.base_url == "https://omnigent.example.com" && acc.auth_mode == Some(AuthMode::Accounts);
        rel(404, json, br#"{"detail":"x"}"#, "https://h.example.com/").unwrap().auth_mode.is_none();
        rel(200, html, br#"{"manifest_version":1}"#, u).unwrap().auth_mode.is_none();
        bad_calls.is_empty();
    }
    chk! {
        unk.auth_mode => Some(AuthMode::Unknown { value }) if value == "saml";
        rel(500, "text/plain", b"down", u) => Err(CoreError::HttpStatus { status: 500, body }) if body == "down";
        rel(200, json, br#"{"manifest_version":"1"}"#, u) => Err(CoreError::Decode { .. });
        bad_u => Err(CoreError::InvalidUrl { .. });
    }
    eqs! {
        (calls[0].url.as_str(), oidc.auth_mode, oidc.native_redirect_uris.len()) => ("http://localhost:6767/.well-known/omnigent.json", Some(AuthMode::Oidc), 2);
        disc(DiscoveryTransport(Err(off.clone()), RefCell::new(Vec::new())), REL, u).0 => Err(CoreError::Transport(off));
    }
}

#[test]
fn encoding_url_error_and_connection_header_helpers() {
    let err = serde_json::from_str::<Value>("{").unwrap_err();
    let detail = format!("could not encode the request body: {err}");
    let resolve_err = ResolveError::Encode { message: "no".into() };
    let req = || HttpRequest { method: "POST".into(), url: "https://h/upload".into(), headers: Vec::new(), body: None };
    let (mut bare, mut authed) = (req(), req());
    add_connection_headers(None, &mut bare);
    let ep = ServerEndpoint::new("https://h/").unwrap().with_admin_view(false);
    let conn = HostedConnection::new(ep, Some(SecretString::new("token")), None).unwrap();
    add_connection_headers(Some(&conn), &mut authed);
    let has = |k, v: Option<&str>| authed.headers.iter().any(|h| h.name == k && v.is_none_or(|x| h.value == x));
    asserts! { has("Authorization", None); has("Cookie", Some("omnigent_admin_view=off")); }
    chk! { connected_base_url("not a url") => Err(E::MalformedResponse { detail }) if detail.starts_with("connected base URL"); }
    eqs! {
        (encoded_body(Err(err)), encoded_body(Ok(vec![1]))) => (Err(E::MalformedResponse { detail }), Ok(vec![1]));
        (connected_base_url("https://h/").unwrap().as_str(), malformed_answer(&resolve_err)) => ("https://h/", E::MalformedResponse { detail: resolve_err.to_string() });
        (terminals::invalid_request("no".into()), remote_browsers::invalid_request("no".into()), bare.headers) => (TerminalError::InvalidRequest { detail: "no".into() }, RemoteBrowserError::InvalidRequest { detail: "no".into() }, Vec::new());
    }
}

#[test]
fn stop_leave_and_delete_session_requests_and_guards() {
    const OWNED: &str = r#"{"id":"conv_a","status":"running","created_at":1,"permission_level":4,"host_id":"host-1","runner_id":"runner-1"}"#;
    let t = RouteTransport::local();
    t.on("POST", EV, 202, "{}").on("DELETE", "/v1/sessions/conv_a/permissions/local", 204, "");
    let c = connected(t);
    let rec = record(&c);
    run(c.stop_session("conv_a")).unwrap();
    let stop_b = c.transport().last_body();
    run(c.leave_session("conv_a")).unwrap();
    let t2 = RouteTransport::local();
    t2.on("POST", EV, 409, r#"{"error":{"message":"runner offline"}}"#)
        .queue("DELETE", SESS, [(204, "{}"), (200, "{}"), (200, "{}")]);
    let c2 = connected(t2);
    cache_row(&c2, OWNED);
    let rec2 = record(&c2);
    run(c2.delete_session("conv_a")).unwrap();
    let del_lines = lines_after_connect(&c2);
    let (ev2, gone) = (rec2.take(), c2.cached_summary("conv_a"));
    run(c2.delete_session("conv_a")).unwrap();
    run(c2.delete_session_with_branch("conv_a", true)).unwrap();
    let writes = c2.transport().writes();
    for (lvl, delete) in [(1, false), (2, true)] {
        let g = core_local();
        cache_row(&g, &format!(r#"{{"id":"conv_a","status":"running","created_at":1,"permission_level":{lvl}}}"#));
        let res = if delete { run(g.delete_session("conv_a")) } else { run(g.stop_session("conv_a")) };
        assert_eq!((res, lines_after_connect(&g).len()), (Err(E::ReadOnly), 0));
    }
    asserts! {
        rec.take().iter().any(|e| matches!(e, ClientEvent::SessionsRemoved { .. }));
        ev2.iter().any(|e| matches!(e, ClientEvent::SessionsRemoved { ids } if *ids == ["conv_a"]));
    }
    eqs! {
        (stop_b, del_lines, gone) => (json!({"type": "stop_session", "data": {}}), vec![format!("POST {EV}"), format!("DELETE {SESS}")], None);
        (query_value(&writes[2], "delete_branch"), query_value(&writes[3], "delete_branch").as_deref()) => (None, Some("true"));
    }
}

#[test]
fn permissions_pagination_and_workspace_sharing() {
    const SESSION: &str = "fedcba9876543210fedcba9876543210";
    let base = format!("/v1/sessions/{SESSION}");
    let row = |x| format!(r#"{{"id":"{SESSION}","status":"idle","created_at":1,"workspace":"/work"{x}}}"#);
    let c = core_queue_ok(
        "GET", &format!("{base}/permissions"),
        [
            r#"{"permissions":[{"user_id":"ada","level":4}],"managed_by_automation":{"id":"t1","name":"Nightly triage"},"next_cursor":"c1"}"#,
            r#"{"permissions":[{"user_id":"bob","level":1}],"next_cursor":null}"#,
            r#"{"permissions":[],"managed_by_automation":null}"#,
        ],
    );
    c.transport().on_ok("GET", &base, row("")).on_ok("PATCH", &base, row(r#","share_workspace_files":true"#));
    let p = run(c.session_permissions(SESSION)).unwrap();
    let auto = p.managed_by.unwrap();
    let (read, enabled) = (
        run(c.workspace_sharing(SESSION)).unwrap(),
        run(c.set_workspace_sharing(SESSION, true)).unwrap().enabled,
    );
    asserts! { !read.enabled && enabled; }
    eqs! {
        (p.grants.iter().map(|g| g.user_id.as_str()).collect::<Vec<_>>(), auto.id.as_str(), auto.name.as_str()) => (vec!["ada", "bob"], "t1", "Nightly triage");
        (run(c.session_permissions(SESSION)).unwrap().managed_by, read.workspace.as_deref(), c.transport().last_body()) => (None, Some("/work"), json!({"share_workspace_files": true}));
    }
}

#[test]
fn recovery_events_decode_results_and_respect_read_only_guard() {
    let c = core_queue_ok(
        "POST", EV,
        [r#"{"queued":true,"item_id":"i"}"#, r#"{"queued":false,"recovered":false}"#, r#"{"queued":true,"denied":true,"reason":"policy"}"#, "5"],
    );
    let go = |mode| run(c.recover_turn("conv_a", mode));
    let (r1, r2, r3, r4) = (go(Continue), go(Resume), go(Continue), go(Resume));
    let sent = c.transport().taken().len();
    cache_row(&c, r#"{"id":"conv_a","status":"failed","created_at":1,"permission_level":1}"#);
    let (ro1, ro2) = (go(Continue), go(Resume));
    chk! { r4 => Err(E::DeliveryUncertain { detail }) if detail.contains("acknowledgement"); }
    eqs! {
        (r1, r2, r3) => (Ok(true), Ok(false), Err(E::MessageDenied { reason: Some("policy".into()) }));
        (ro1, ro2, c.transport().taken().len()) => (Err(E::ReadOnly), Err(E::ReadOnly), sent);
        c.transport().write_bodies()[..2] => [json!({"type":"message","data":{"role":"user","content":[{"type":"input_text","text":"Please continue from where you left off."}]}}), json!({"type":"retry_session","data":{}})];
    }
}
