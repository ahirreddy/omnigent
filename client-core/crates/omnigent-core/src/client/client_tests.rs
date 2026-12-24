//! Session client REST tests: changed files, message/reply/interrupt/upload/decision wire
//! contracts, pagination, auth revocation, readiness, bearer rotation, and `/v1/info` coalescing.

use std::pin::pin;

use omnigent_protocol::{ConversationItem, ItemData};
use serde_json::Value;

use super::events::{ChangedFile, ChangedFilesUpdate, SendPayload};
use super::sessions::{SessionChange, SessionSummary, SummaryStatus};
use super::test_support::{
    LOCAL, MOUNT, Reply, RouteTransport, body_json, cache_row, connected, connected_hosted, core,
    core_ok, envelopes, fixture_lines, header, json_str, lines_after_connect, live, path_of,
    record, run, still_pending,
};
use super::{ClientCore, ClientEvent, SessionError as E};
use crate::attachments::{DraftError, UploadError, UploadFile, UploadedAttachment};
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::decisions::{DecisionError, DecisionResponse};
use crate::http::TransportError;
use crate::realtime::WatchSet;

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
fn load(name: &str) -> RouteTransport {
    let t = RouteTransport::local();
    t.load(&format!("{SESSIONS}{name}"));
    t
}
fn row_of(id: &str, lvl: i64) -> String {
    format!(r#"{{"id":"{id}","status":"idle","created_at":1,"permission_level":{lvl}}}"#)
}
fn not_found(id: &str) -> E {
    E::SessionNotFound {
        session_id: id.into(),
    }
}
fn send_ok(c: &Core, msg: &str) -> bool {
    run(c.send_message("conv_a", msg))
        .unwrap()
        .submission
        .queued
}
fn send_err(c: &Core, msg: &str) -> E {
    run(c.send_message("conv_a", msg)).unwrap_err()
}
fn edit(c: &Core, ch: SessionChange) -> Result<SessionSummary, E> {
    run(c.edit_session("conv_a", ch))
}
fn upload_stub() -> RouteTransport {
    let t = RouteTransport::local();
    let f1 = r#"{"id":"file_1","session_id":"conv_a"}"#;
    t.ok(EV, r#"{"queued":true}"#).on("POST", FILES, 201, f1);
    t
}
fn upload_plan(c: &Core, b: &str) -> Result<UploadedAttachment, E> {
    let item = c.add_attachment("conv_a", notes("plan.txt")).unwrap();
    run(c.upload_attachment("conv_a", item, b))
}
fn failing_send(failure: TransportError) -> Core {
    let t = upload_stub();
    t.enqueue("POST", EV, vec![Reply::Fail(failure)]);
    let c = live(t);
    c.update_composer("conv_a", "Hello").unwrap();
    upload_plan(&c, "boundary-1").unwrap();
    c
}

#[test]
fn changed_files_invalidation_loads_repeats_and_reports_unavailable() {
    let f = "ChangedFilesInvalidationFetchesSessionScopedDetailsWithoutPolling.json";
    let c = live(load(f));
    let rec = record(&c);
    run(c.invalidate_changed_files("other", "default"));
    assert_eq!(c.transport().taken().len(), 2);
    run(c.invalidate_changed_files("conv_a", "default"));
    let file = ChangedFile {
        path: "Sources/App.swift".into(),
        status: "modified".into(),
    };
    let want = ClientEvent::ChangedFiles {
        session_id: "conv_a".into(),
        environment_id: "default".into(),
        update: ChangedFilesUpdate::Loaded(vec![file]),
    };
    assert_eq!(rec.take(), [want]);
    let body = r#"{"data":[{"path":"a.rs","status":"modified"}]}"#;
    let t = RouteTransport::local_ok(CHANGES, body);
    let gate = t.gate("GET", CHANGES);
    let c = live(t);
    let rec = record(&c);
    let mut first = pin!(c.invalidate_changed_files("conv_a", "default"));
    assert!(still_pending(first.as_mut()));
    run(c.invalidate_changed_files("conv_a", "default"));
    gate.open();
    run(first);
    let taken = c.transport().taken();
    let hits = taken.iter().filter(|r| path_of(r) == CHANGES).count();
    assert_eq!((hits, rec.take().len()), (2, 1));
    let c = live(RouteTransport::local_ok(CHANGES, "[7]"));
    let rec = record(&c);
    run(c.invalidate_changed_files("conv_a", "default"));
    let unavail = |e: &ClientEvent| {
        matches!(
            e,
            ClientEvent::ChangedFiles {
                update: ChangedFilesUpdate::Unavailable(_),
                ..
            }
        )
    };
    assert!(unavail(&rec.take()[0]));
}

#[test]
fn submit_message_reply_and_interrupt_wire_contracts() {
    let fix = "SubmitUsesRealMessageWireAndRetainsAcceptedQueueIdentity.jsonl";
    let c = live(load(fix));
    let msg = run(c.send_message("conv_a", " Exact draft\n")).unwrap();
    let s = msg.submission;
    assert!(s.queued && s.item_id.as_deref() == Some("item1"));
    assert_eq!(s.pending_id.as_deref(), Some("pending1"));
    assert_eq!(lines_after_connect(&c), [format!("POST {EV}")]);
    let post = &c.transport().writes()[0];
    let want = r#"{"type":"message","data":{"role":"user","content":[{"type":"input_text","text":" Exact draft\n"}]}}"#;
    assert_eq!(body_json(post), json_str(want));
    assert_eq!(header(post, "Content-Type"), Some("application/json"));
    let c = connected(load(fix));
    c.update_composer("conv_a", "Unsent draft").unwrap();
    c.add_attachment("conv_a", notes("draft.txt")).unwrap();
    let rep = run(c.send_reply("conv_a", "Quick reply")).unwrap();
    assert!(rep.submission.queued && c.composer_text("conv_a").unwrap() == "Unsent draft");
    assert_eq!(run(c.send_reply("conv_a", "  ")), Err(E::EmptyMessage));
    let c = connected(load("InterruptUsesInterruptNotOwnerStopSession.json"));
    run(c.interrupt("conv_a")).unwrap();
    let int_b = json_str(r#"{"type":"interrupt","data":{}}"#);
    assert_eq!(c.transport().last_body(), int_b);
    let bad = run(c.interrupt("a/b"));
    assert!(matches!(bad, Err(E::InvalidIdentifier { .. })));
}

#[test]
fn send_guards_uncertain_denied_offline_refused_archived_and_offline_host() {
    let f = "SendRequiresHydratedLiveStreamAndDoesNotRetryUncertainPOST.jsonl";
    let c = connected(load(f));
    assert_eq!(send_err(&c, "Hello"), E::StreamNotReady);
    c.set_live_session("conv_a", true);
    assert!(matches!(send_err(&c, "Hello"), E::DeliveryUncertain { .. }));
    assert!(matches!(send_err(&c, "Hello"), E::Ledger(_)));
    assert_eq!(c.acknowledge_uncertain_send("conv_a"), Ok(true));
    assert_eq!(c.is_send_blocked("conv_a"), Ok(false));
    let bad_ack = "DeniedAndMalformedAcknowledgementsAreNotSuccess.jsonl";
    let c = live(load(bad_ack));
    c.update_composer("conv_a", "Hello").unwrap();
    assert_eq!(send_err(&c, "Hello"), E::MessageDenied { reason: None });
    assert!(matches!(send_err(&c, "Hello"), E::DeliveryUncertain { .. }));
    assert_eq!(c.composer_text("conv_a").unwrap(), "Hello");
    let offline = TransportError::Offline {
        message: "Could not connect to the server.".into(),
    };
    let off = failing_send(offline.clone());
    assert_eq!(send_err(&off, "Hello"), E::Transport(offline));
    assert_eq!(off.is_send_blocked("conv_a"), Ok(false));
    assert_eq!(run(off.send_message("conv_a", "Hello")).unwrap().draft, "");
    let to_err = TransportError::Timeout {
        message: "The request timed out.".into(),
    };
    let to = failing_send(to_err);
    let err = send_err(&to, "Hello");
    assert!(matches!(err, E::DeliveryUncertain { .. }));
    assert_eq!(to.is_send_blocked("conv_a"), Ok(true));
    for (status, want) in [(403, E::ReadOnly), (404, not_found("conv_a"))] {
        let t = RouteTransport::local();
        t.on("POST", EV, status, r#"{"detail":"no"}"#);
        let c = live(t);
        assert!(send_err(&c, "Hello") == want && c.is_send_blocked("conv_a") == Ok(false));
        assert_eq!(run(c.interrupt("conv_a")), Err(want));
    }
    let t = RouteTransport::local();
    let asleep = r#"{"error":{"code":"host_offline","message":"asleep"}}"#;
    t.on("POST", EV, 503, asleep);
    let c = live(t);
    let arch =
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"archived":true}"#;
    cache_row(&c, arch);
    assert_eq!(send_err(&c, "Hello"), E::Archived);
    assert_eq!(lines_after_connect(&c).len(), 0);
    let off_h = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"host_id":"mac","host_online":false,"runner_online":false}"#;
    cache_row(&c, off_h);
    assert!(matches!(send_err(&c, "Wake"), E::HostOffline { .. }));
}

#[test]
fn inventory_pagination_conversation_page_and_input_validation() {
    let pfx =
        format!("{SESSIONS}InventoryFollowsLaterPageAndWatchesPendingSessionOutsideVisiblePage--");
    let t = RouteTransport::local();
    t.load(&format!("{pfx}pages.jsonl"));
    t.load(&format!("{pfx}conv-later.json"));
    t.load("items/LocalServerSessionClient--InventoryFollowsLaterPageAndWatchesPendingSessionOutsideVisiblePage--conv-later-items.json");
    let c = connected(t);
    assert_eq!(run(c.session_page(None, 50)).unwrap().sessions.len(), 50);
    let inv = run(c.session_inventory()).unwrap();
    assert!(inv.len() == 51 && inv[50].id == "conv_later");
    assert_eq!(inv[50].status, SummaryStatus::NeedsResponse);
    let ws = WatchSet::new(inv.iter().map(|s| s.id.clone())).unwrap();
    assert!(ws.contains("conv_later"));
    let rec = record(&c);
    let frame = &fixture_lines(&format!("{pfx}ws.jsonl"))[0];
    let rows = frame["message"]["items"].as_array().unwrap().clone();
    let applied = c.apply_session_rows(rows).unwrap();
    assert!(
        applied[0].status == SummaryStatus::Idle
            && rec.take()[1] == ClientEvent::InventoryInvalidated
    );
    let s_fix =
        "ConversationPageLoadsMetadataAndLatestHistoryWithIncreasingRevisions--session.json";
    let t = load(s_fix);
    t.load("items/LocalServerSessionClient--ConversationPageLoadsMetadataAndLatestHistoryWithIncreasingRevisions--items.json");
    let c = connected(t);
    let first = run(c.conversation_page("conv_a", 1)).unwrap();
    let second = run(c.conversation_snapshot("conv_a")).unwrap();
    let txt = |i: &ConversationItem| match &i.data {
        ItemData::Message(m) => m.visible_text(),
        other => format!("{other:?}"),
    };
    let texts: Vec<_> = first.items.iter().map(txt).collect();
    assert!(texts == ["Ready"] && first.decisions[0].id == "pending_1");
    assert!(second.revision > first.revision);
    let c0 = core(RouteTransport::local());
    assert_eq!(run(c0.sessions()), Err(E::NotConnected));
    for id in ["", "../info", "a/b", "a?token=x"] {
        let r = run(c.conversation_snapshot(id));
        assert!(matches!(r, Err(E::InvalidIdentifier { .. })));
    }
    let bad_lim = Err(E::InvalidPageLimit { limit: 0 });
    assert_eq!(run(c.session_page(None, 0)), bad_lim);
    assert_eq!(run(c.session_page(Some(""), 50)), Err(E::InvalidPagination));
    let bad_cur = format!("{SESSIONS}InvalidAndRepeatedPaginationCursorsFail.jsonl");
    for env in envelopes(&bad_cur) {
        let t = RouteTransport::local();
        t.respond(None, &env.path, None, env.reply);
        let pg = run(connected(t).session_page(Some("same"), 50));
        assert_eq!(pg, Err(E::InvalidPagination));
    }
}

#[test]
fn status_redirects_transport_auth_loss_and_disconnect_races() {
    let cases = [
        (301, E::RedirectNotAllowed { status: 301 }),
        (307, E::RedirectNotAllowed { status: 307 }),
        (401, E::Unauthorized { reason: None }),
        (403, E::Forbidden),
        (500, E::HttpStatus { status: 500 }),
    ];
    for (status, want) in cases {
        let t = RouteTransport::local();
        t.respond(None, "/v1/sessions", None, Reply::json(status, "{}"));
        assert_eq!(run(connected(t).sessions()), Err(want), "{status}");
    }
    let t = RouteTransport::local();
    let cancel = Reply::Fail(TransportError::Cancelled);
    t.respond(None, "/v1/sessions", None, cancel);
    let c = connected(t);
    assert!(run(c.sessions()) == Err(E::Cancelled) && c.is_connected());
    let tr = c.transport();
    tr.respond(None, "/v1/sessions", None, Reply::json(401, "{}"));
    let rec = record(&c);
    assert_eq!(run(c.sessions()), Err(E::Unauthorized { reason: None }));
    assert_eq!(run(c.sessions()), Err(E::NotConnected));
    let off = ClientEvent::ConnectionChanged { connected: false };
    assert_eq!(rec.take(), [off]);
    tr.ok("/v1/sessions", EMPTY);
    run(c.reconnect()).unwrap();
    assert_eq!(run(c.sessions()), Ok(Vec::new()));
    let t = RouteTransport::local();
    let gate = t.gate("GET", "/v1/info");
    let c = core(t);
    let mut conn = pin!(c.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None));
    assert!(still_pending(conn.as_mut()));
    c.disconnect();
    gate.open();
    assert_eq!(run(conn).map(|_| ()), Err(E::NotConnected));
    let t = RouteTransport::with_prefix(MOUNT, false);
    t.load("sessions/HostedServerAuthentication--DisconnectDiscardsInFlightInventory.json");
    let gate = t.gate("GET", &format!("{MOUNT}/v1/sessions"));
    let hosted = connected_hosted(t);
    let mut op = pin!(hosted.sessions());
    assert!(still_pending(op.as_mut()));
    hosted.disconnect();
    gate.open();
    assert_eq!(run(op), Err(E::NotConnected));
    assert_eq!(hosted.cached_summaries(), []);
}

#[test]
fn read_only_permission_tiers_and_edit_formatting() {
    let fix = format!("{SESSIONS}ReadOnlyPermissionPreventsMutationRequests.json");
    let t = RouteTransport::local();
    t.load(&fix);
    let c = live(t);
    let Reply::Response { body, .. } = &envelopes(&fix)[0].reply else {
        panic!("no reply")
    };
    cache_row(&c, body);
    assert!(send_err(&c, "Hello") == E::ReadOnly && run(c.interrupt("conv_a")) == Err(E::ReadOnly));
    let dec = run(c.resolve_decision("conv_a", "d", &DecisionResponse::Approve));
    assert!(
        dec == Err(E::ReadOnly)
            && edit(&c, SessionChange::Title("Changed".into())) == Err(E::ReadOnly)
    );
    assert_eq!(c.transport().writes(), []);
    let pin_ch = |pinned, at_ms| SessionChange::Pinned { pinned, at_ms };
    let arc_ch = |archived, delete_worktree| SessionChange::Archived {
        archived,
        delete_worktree,
    };
    let tiers = [
        (2_i64, SessionChange::Title("Renamed".into())),
        (1, pin_ch(true, 42)),
        (4, arc_ch(true, false)),
        (4, SessionChange::Project(None)),
    ];
    for (needed, ch) in tiers {
        let t = RouteTransport::local();
        t.on_ok("PATCH", SESS, row_of("conv_a", needed));
        let c = connected(t);
        cache_row(&c, &row_of("conv_a", needed - 1));
        assert_eq!(edit(&c, ch.clone()), Err(E::ReadOnly));
        cache_row(&c, &row_of("conv_a", needed));
        edit(&c, ch).unwrap();
    }
    let t = RouteTransport::local();
    t.on("PATCH", SESS, 404, r#"{"detail":"Project not found"}"#);
    let res = edit(&connected(t), SessionChange::Project(Some("p1".into())));
    let want = E::Rejected {
        status: 404,
        message: "Project not found".into(),
    };
    assert_eq!(res, Err(want));
    let t = RouteTransport::local();
    t.on_ok("PATCH", SESS, row_of("conv_a", 4));
    let c = connected(t);
    let edits = [
        SessionChange::Title("  Renamed  ".into()),
        pin_ch(true, 42),
        pin_ch(false, 43),
        arc_ch(true, true),
        arc_ch(false, true),
    ];
    for ch in edits {
        edit(&c, ch).unwrap();
    }
    let want = r#"[{"title":"Renamed"},{"labels":{"omnigent.pinned":"42"}},{"labels":{"omnigent.pinned":""}},{"archived":true,"delete_worktree":true},{"archived":false}]"#;
    assert_eq!(Value::Array(c.transport().write_bodies()), json_str(want));
    for title in [" \n ".to_owned(), "x".repeat(121)] {
        assert_eq!(edit(&c, SessionChange::Title(title)), Err(E::InvalidTitle));
    }
}

#[test]
fn execution_readiness_allows_wakeable_or_provisioning_and_blocks_unavailable() {
    let wake = "sessions/SessionExecutionReadiness--ConnectedHostAndWakeableHostAllowStoppedRunnerSubmissions.jsonl";
    for pair in envelopes(wake).chunks(2) {
        let t = RouteTransport::local();
        t.respond(None, &pair[0].path, None, pair[0].reply.clone())
            .ok(ITEMS, EMPTY);
        t.respond(Some("POST"), &pair[1].path, None, pair[1].reply.clone());
        let c = live(t);
        run(c.conversation_snapshot("conv_a")).unwrap();
        assert!(send_ok(&c, "Wake"));
    }
    let t = RouteTransport::local();
    let prov = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null,"sandbox_status":{"stage":"provisioning","provider":"daytona"}}"#;
    t.ok(SESS, prov)
        .ok(ITEMS, EMPTY)
        .ok(EV, r#"{"queued":true}"#);
    let c = live(t);
    run(c.conversation_snapshot("conv_a")).unwrap();
    assert!(send_ok(&c, "Starting"));
    let unavail = "sessions/SessionExecutionReadiness--UnavailableSessionNeverPostsTextOrAttachmentMessage.jsonl";
    for env in envelopes(unavail) {
        let t = RouteTransport::local();
        t.respond(None, &env.path, None, env.reply.clone())
            .ok(ITEMS, EMPTY);
        let c = live(t);
        run(c.conversation_snapshot("conv_a")).unwrap();
        let Reply::Response { body, .. } = &env.reply else {
            panic!("no reply")
        };
        let sum = super::sessions::test_support::summary_of(&json_str(body), None, true);
        let reason = sum
            .configuration
            .unwrap()
            .execution_unavailable_reason()
            .unwrap()
            .to_owned();
        assert_eq!(send_err(&c, "Keep"), E::ExecutionUnavailable { reason });
        assert_eq!(c.transport().writes(), []);
    }
}

#[test]
fn hosted_bearer_rotation_org_header_and_declared_terminals() {
    let t = RouteTransport::with_prefix(MOUNT, false);
    t.ok(&format!("{MOUNT}/v1/sessions"), EMPTY);
    let c = connected_hosted(t);
    c.set_live_session("conv_a", true);
    let rec = record(&c);
    let before = c.transport().taken().len();
    c.rotate_bearer(SecretString::new("renewed-token")).unwrap();
    run(c.sessions()).unwrap();
    let reqs = c.transport().taken();
    let r = &reqs[before];
    assert_eq!(reqs.len(), before + 1);
    assert_eq!(header(r, "Authorization"), Some("Bearer renewed-token"));
    assert!(header(r, "Cookie").is_none() && c.is_live_session("conv_a"));
    assert_eq!(rec.take(), []);
    let bad_tok = c.rotate_bearer(SecretString::new("not a token"));
    assert!(matches!(bad_tok, Err(E::Auth(_))));
    c.disconnect();
    let later = c.rotate_bearer(SecretString::new("later"));
    assert_eq!(later, Err(E::NotConnected));
    let t = upload_stub();
    let info = r#"{"single_user":false,"accounts_enabled":false,"login_url":"/auth/login"}"#;
    t.ok("/v1/info", info);
    let ws = core(t);
    let dom = crate::auth::testing::WORKSPACE_DOMAIN;
    let ep = ServerEndpoint::new(&format!("https://w.cloud.{dom}/?o=123")).unwrap();
    run(ws.connect(ep, Some(SecretString::new("workspace-token")), None)).unwrap();
    ws.set_live_session("conv_a", true);
    upload_plan(&ws, "boundary-1").unwrap();
    let last = ws.transport().writes().pop().unwrap();
    assert_eq!(header(&last, "X-Databricks-Org-Id"), Some("123"));
    let agent = "/v1/sessions/conv_a/agent";
    let term = |b| run(core_ok(agent, b).declared_terminal_names("conv_a"));
    let shells = Ok(Some(vec!["zsh".into(), "bash".into()]));
    let got = term(r#"{"id":"agent_1","terminals":["zsh","bash"]}"#);
    assert!(got == shells && term(r#"{"id":"agent_1"}"#) == Ok(None));
    let detail = format!("{agent}: `terminals` is not a list of terminal names");
    let bad = term(r#"{"id":"agent_1","terminals":[""]}"#);
    assert_eq!(bad, Err(E::MalformedResponse { detail }));
}

#[test]
fn attachments_upload_and_mirrored_decisions() {
    let c = live(upload_stub());
    upload_plan(&c, "boundary-1").unwrap();
    let cmd = run(c.send_command("conv_a", "", SendPayload::Compact));
    assert_eq!(cmd, Err(E::Draft(DraftError::NotReady)));
    run(c.send_message("conv_a", "with a file")).unwrap();
    let want = json_str(r#"{"type":"input_file","file_id":"file_1","filename":"plan.txt"}"#);
    assert_eq!(c.transport().last_body()["data"]["content"][0], want);
    assert!(!c.attachment_draft("conv_a").unwrap().has_attachments());
    let c = connected(upload_stub());
    let file = UploadFile::new("a.txt", Some("text/plain"), b"x--boundary-1y".to_vec()).unwrap();
    let item = c.add_attachment("conv_a", file).unwrap();
    let res = run(c.upload_attachment("conv_a", item, "boundary-1"));
    assert_eq!(res, Err(E::StreamNotReady));
    let up1 = |b| run(c.upload_first_attachment("conv_a", item, b));
    let b_err = Err(E::Upload(UploadError::BoundaryInBody));
    assert!(up1("boundary-1") == b_err && up1("boundary-2").unwrap().id == "file_1");
    let t = RouteTransport::with_prefix(MOUNT, false);
    t.on("POST", &format!("{MOUNT}{FILES}"), 401, "{}");
    let hosted = connected_hosted(t);
    hosted.set_live_session("conv_a", true);
    let res = upload_plan(&hosted, "boundary-1");
    assert!(res == Err(E::Upload(UploadError::Unauthorized)) && !hosted.is_connected());
    let t = upload_stub();
    let gate = t.gate("POST", FILES);
    let c = live(t);
    let item = c.add_attachment("conv_a", notes("plan.txt")).unwrap();
    let mut upload = pin!(c.upload_attachment("conv_a", item, "boundary-1"));
    assert!(still_pending(upload.as_mut()));
    c.disconnect();
    gate.open();
    let res = run(upload);
    assert!(matches!(res, Err(E::Upload(UploadError::Uncertain(_)))));
    let resolve = "/v1/sessions/child1/elicitations/ask1/resolve";
    let t = RouteTransport::local();
    let pending = r#"[{"elicitation_id":"ask1","params":{"target_session_id":"child1","message":"Approve?"}}]"#;
    t.writable_session(pending).ok(resolve, "{}");
    let c = connected(t);
    let dec = |id| run(c.resolve_decision("conv_a", id, &DecisionResponse::Approve));
    let gone = dec("gone");
    assert!(matches!(
        gone,
        Err(E::Decision(DecisionError::NotFound { .. }))
    ));
    dec("ask1").unwrap();
    for (status, want) in [(403, E::ReadOnly), (404, not_found("child1"))] {
        c.transport().on("POST", resolve, status, "{}");
        assert_eq!(dec("ask1"), Err(want));
    }
    cache_row(&c, &row_of("child1", 1));
    assert_eq!(dec("ask1"), Err(E::ReadOnly));
}

#[test]
fn server_info_coalescing_retries_and_stale_waiter_invalidation() {
    let c = connected(RouteTransport::local());
    let tr = c.transport();
    let info_b = r#"{"remote_browser":true,"session_event_types":["clear"]}"#;
    tr.ok("/v1/info", info_b);
    let gate = tr.gate("GET", "/v1/info");
    let (mut remote, mut cmds) = (pin!(c.remote_browsers_offered()), pin!(c.slash_options()));
    assert!(still_pending(remote.as_mut()) && still_pending(cmds.as_mut()));
    assert_eq!(lines_after_connect(&c), ["GET /v1/info"]);
    tr.ok("/v1/info", "{}");
    let mut ref_op = pin!(c.server_pages_and_branding());
    let mut later = pin!(c.remote_browsers_offered());
    assert!(still_pending(ref_op.as_mut()) && still_pending(later.as_mut()));
    assert_eq!(lines_after_connect(&c), ["GET /v1/info"; 2]);
    gate.open();
    assert!(run(remote) == Ok(true) && run(cmds).unwrap().server_clears && run(ref_op).is_ok());
    assert_eq!(run(later), Ok(false));
    let c = connected(RouteTransport::local());
    let tr = c.transport();
    let gate = tr.gate("GET", "/v1/info");
    let mut abandoned = Box::pin(c.remote_browsers_offered());
    let mut waiter = pin!(c.slash_options());
    assert!(still_pending(abandoned.as_mut()) && still_pending(waiter.as_mut()));
    drop(abandoned);
    tr.queue("GET", "/v1/info", [(503, "{}")]);
    assert!(still_pending(waiter.as_mut()));
    gate.open();
    assert_eq!(run(waiter), Err(E::HttpStatus { status: 503 }));
    tr.ok("/v1/info", r#"{"remote_browser":true}"#);
    assert_eq!(run(c.remote_browsers_offered()), Ok(true));
    let c = connected_hosted(RouteTransport::with_prefix(MOUNT, false));
    let tr = c.transport();
    let path = format!("{MOUNT}/v1/info");
    let gate = tr.gate("GET", &path);
    tr.queue("GET", &path, [(401, "{}")]);
    let mut expired = pin!(c.remote_browsers_offered());
    assert!(still_pending(expired.as_mut()));
    c.rotate_bearer(SecretString::new("renewed-token")).unwrap();
    tr.ok(&path, r#"{"remote_browser":true}"#);
    let mut renewed = pin!(c.remote_browsers_offered());
    assert!(still_pending(renewed.as_mut()));
    gate.open();
    assert!(run(renewed) == Ok(true) && run(expired) == Err(E::NotConnected) && c.is_connected());
    let gate = tr.gate("GET", &path);
    let mut prev = pin!(c.remote_browsers_offered());
    assert!(still_pending(prev.as_mut()));
    c.disconnect();
    let info = r#"{"single_user":true,"accounts_enabled":false}"#;
    tr.ok("/v1/info", info)
        .ok("/v1/me", r#"{"user_id":"local"}"#);
    run(c.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    assert_eq!(run(c.remote_browsers_offered()), Ok(false));
    gate.open();
    assert_eq!(run(prev), Err(E::NotConnected));
}
