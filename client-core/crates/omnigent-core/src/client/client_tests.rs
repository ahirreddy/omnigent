//! Session client REST tests: changed files, message/reply/interrupt/upload/decision wire
//! contracts, pagination, auth revocation, readiness, bearer rotation, and `/v1/info` coalescing.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::events::{ChangedFile, ChangedFilesUpdate, SendPayload};
use super::sessions::{SessionChange, SessionSummary, SummaryStatus};
use super::test_support::{
    MOUNT, Reply, RouteTransport, body_json, cache_row, connected, connected_hosted, core,
    envelopes, fixture_lines, header, json_str, lines_after_connect, live, path_of, record, run,
    still_pending,
};
use super::{ClientCore, ClientEvent, SessionError as E};
use crate::attachments::{DraftError, UploadError, UploadFile, UploadedAttachment};
use crate::auth::SecretString;
use crate::decisions::{DecisionError, DecisionResponse};
use crate::http::TransportError;
use crate::realtime::WatchSet;
use crate::testing::{asserts, chk, eqs, for_cases};
use omnigent_protocol::ItemData;
use serde_json::Value;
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
fn load(name: &str) -> RouteTransport {
    let t = RouteTransport::local();
    t.load(&format!("{SESSIONS}{name}"));
    t
}
fn row_of(id: &str, lvl: i64) -> String {
    format!(r#"{{"id":"{id}","status":"idle","created_at":1,"permission_level":{lvl}}}"#)
}
fn send_err(c: &Core, msg: &str) -> E {
    run(c.send_message("conv_a", msg)).unwrap_err()
}
fn edit(c: &Core, ch: SessionChange) -> Result<SessionSummary, E> {
    run(c.edit_session("conv_a", ch))
}
fn upload_stub() -> RouteTransport {
    let t = RouteTransport::local();
    t.ok(EV, r#"{"queued":true}"#).on(
        "POST",
        FILES,
        201,
        r#"{"id":"file_1","session_id":"conv_a"}"#,
    );
    t
}
fn upload_plan(c: &Core, b: &str) -> Result<UploadedAttachment, E> {
    let item = c.add_attachment("conv_a", notes("plan.txt")).unwrap();
    run(c.upload_attachment("conv_a", item, b))
}

#[test]
fn changed_files_and_submit_interrupt_wire_contracts() {
    let c = live(load(
        "ChangedFilesInvalidationFetchesSessionScopedDetailsWithoutPolling.json",
    ));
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
    let hits = c2
        .transport()
        .taken()
        .iter()
        .filter(|r| path_of(r) == CHANGES)
        .count();
    let fix = "SubmitUsesRealMessageWireAndRetainsAcceptedQueueIdentity.jsonl";
    let c3 = live(load(fix));
    let s = run(c3.send_message("conv_a", " Exact draft\n"))
        .unwrap()
        .submission;
    let c4 = connected(load(fix));
    c4.update_composer("conv_a", "Unsent").unwrap();
    let c5 = connected(load("InterruptUsesInterruptNotOwnerStopSession.json"));
    run(c5.interrupt("conv_a")).unwrap();
    asserts! { s.queued; run(c4.send_reply("conv_a", "Hi")).unwrap().submission.queued; }
    eqs! {
        ev1 => [ClientEvent::ChangedFiles { session_id: "conv_a".into(), environment_id: "default".into(), update: ChangedFilesUpdate::Loaded(vec![ChangedFile { path: "Sources/App.swift".into(), status: "modified".into() }]) }];
        (hits, rec2.take().len(), s.item_id.as_deref()) => (2, 1, Some("item1"));
        body_json(&c3.transport().writes()[0]) => json_str(r#"{"type":"message","data":{"role":"user","content":[{"type":"input_text","text":" Exact draft\n"}]}}"#);
        (c4.composer_text("conv_a").unwrap(), c5.transport().last_body()) => ("Unsent".to_owned(), json_str(r#"{"type":"interrupt","data":{}}"#));
    }
}

#[test]
fn send_guards_uncertain_denied_archived_and_offline_host() {
    let c = connected(load(
        "SendRequiresHydratedLiveStreamAndDoesNotRetryUncertainPOST.jsonl",
    ));
    let not_ready = send_err(&c, "Hello");
    c.set_live_session("conv_a", true);
    let (unc1, led1) = (send_err(&c, "Hello"), send_err(&c, "Hello"));
    let (ack1, blk1) = (
        c.acknowledge_uncertain_send("conv_a"),
        c.is_send_blocked("conv_a"),
    );
    let c2 = live(load(
        "DeniedAndMalformedAcknowledgementsAreNotSuccess.jsonl",
    ));
    c2.update_composer("conv_a", "Hello").unwrap();
    let (den, unc2) = (send_err(&c2, "Hello"), send_err(&c2, "Hello"));
    let (off, to) = (
        TransportError::Offline {
            message: "off".into(),
        },
        TransportError::Timeout {
            message: "slow".into(),
        },
    );
    let t = upload_stub();
    t.enqueue("POST", EV, vec![Reply::Fail(off.clone()), Reply::Fail(to)]);
    let c3 = live(t);
    let (err_off, blk_off, err_to, blk_to) = (
        send_err(&c3, "Hello"),
        c3.is_send_blocked("conv_a"),
        send_err(&c3, "Hello"),
        c3.is_send_blocked("conv_a"),
    );
    let t4 = RouteTransport::local();
    t4.on(
        "POST",
        EV,
        503,
        r#"{"error":{"code":"host_offline","message":"asleep"}}"#,
    );
    let c4 = live(t4);
    cache_row(
        &c4,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"archived":true}"#,
    );
    let arch_err = send_err(&c4, "Hi");
    assert_eq!(lines_after_connect(&c4).len(), 0);
    cache_row(
        &c4,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"host_id":"mac","host_online":false,"runner_online":false}"#,
    );
    chk! { unc1 => E::DeliveryUncertain { .. }; led1 => E::Ledger(_); unc2 => E::DeliveryUncertain { .. }; err_to => E::DeliveryUncertain { .. }; send_err(&c4, "Wake") => E::HostOffline { .. }; }
    eqs! {
        (not_ready, ack1, blk1) => (E::StreamNotReady, Ok(true), Ok(false));
        (den, c2.composer_text("conv_a").unwrap()) => (E::MessageDenied { reason: None }, "Hello".to_owned());
        (err_off, blk_off, blk_to, arch_err) => (E::Transport(off), Ok(false), Ok(true), E::Archived);
    }
}

#[test]
fn pagination_conversation_page_and_auth_disconnect_races() {
    let pfx =
        format!("{SESSIONS}InventoryFollowsLaterPageAndWatchesPendingSessionOutsideVisiblePage--");
    let t = RouteTransport::local();
    t.load(&format!("{pfx}pages.jsonl"));
    t.load(&format!("{pfx}conv-later.json"));
    t.load("items/LocalServerSessionClient--InventoryFollowsLaterPageAndWatchesPendingSessionOutsideVisiblePage--conv-later-items.json");
    let c = connected(t);
    let inv = run(c.session_inventory()).unwrap();
    let rec = record(&c);
    let rows = fixture_lines(&format!("{pfx}ws.jsonl"))[0]["message"]["items"]
        .as_array()
        .unwrap()
        .clone();
    let applied = c.apply_session_rows(rows).unwrap()[0].status;
    let ev_inv = rec.take()[1].clone();
    let t2 =
        load("ConversationPageLoadsMetadataAndLatestHistoryWithIncreasingRevisions--session.json");
    t2.load("items/LocalServerSessionClient--ConversationPageLoadsMetadataAndLatestHistoryWithIncreasingRevisions--items.json");
    let c2 = connected(t2);
    let (first, second) = (
        run(c2.conversation_page("conv_a", 1)).unwrap(),
        run(c2.conversation_snapshot("conv_a")).unwrap(),
    );
    let ItemData::Message(m) = &first.items[0].data else {
        panic!()
    };
    for env in envelopes(&format!(
        "{SESSIONS}InvalidAndRepeatedPaginationCursorsFail.jsonl"
    )) {
        let t = RouteTransport::local();
        t.respond(None, &env.path, None, env.reply);
        assert_eq!(
            run(connected(t).session_page(Some("same"), 50)),
            Err(E::InvalidPagination)
        );
    }
    let t3 = RouteTransport::local();
    t3.respond(None, "/v1/sessions", None, Reply::json(401, "{}"));
    let c3 = connected(t3);
    let rec3 = record(&c3);
    let (u1, u2, ev3) = (run(c3.sessions()), run(c3.sessions()), rec3.take());
    c3.transport().ok("/v1/sessions", EMPTY);
    run(c3.reconnect()).unwrap();
    let th = RouteTransport::with_prefix(MOUNT, false);
    th.load("sessions/HostedServerAuthentication--DisconnectDiscardsInFlightInventory.json");
    let gate = th.gate("GET", &format!("{MOUNT}/v1/sessions"));
    let hosted = connected_hosted(th);
    let mut op = pin!(hosted.sessions());
    assert!(still_pending(op.as_mut()));
    hosted.disconnect();
    gate.open();
    asserts! {
        inv.len() == 51; inv[50].status == SummaryStatus::NeedsResponse;
        WatchSet::new(inv.iter().map(|s| s.id.clone())).unwrap().contains("conv_later");
        m.visible_text() == "Ready"; first.decisions[0].id == "pending_1"; second.revision > first.revision;
        hosted.cached_summaries().is_empty();
    }
    eqs! {
        (applied, ev_inv) => (SummaryStatus::Idle, ClientEvent::InventoryInvalidated);
        run(core(RouteTransport::local()).sessions()) => Err(E::NotConnected);
        (u1, u2, ev3) => (Err(E::Unauthorized { reason: None }), Err(E::NotConnected), vec![ClientEvent::ConnectionChanged { connected: false }]);
        (run(c3.sessions()), run(op)) => (Ok(Vec::new()), Err(E::NotConnected));
    }
}

#[test]
fn permission_tiers_and_execution_readiness() {
    let fix = format!("{SESSIONS}ReadOnlyPermissionPreventsMutationRequests.json");
    let t = RouteTransport::local();
    t.load(&fix);
    let c = live(t);
    let Reply::Response { body, .. } = &envelopes(&fix)[0].reply else {
        panic!()
    };
    cache_row(&c, body);
    let (ro_send, ro_edit) = (
        send_err(&c, "Hi"),
        edit(&c, SessionChange::Title("X".into())),
    );
    assert_eq!(c.transport().writes().len(), 0);
    let t2 = RouteTransport::local();
    t2.on_ok("PATCH", SESS, row_of("conv_a", 4));
    let c2 = connected(t2);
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
        assert!(run(c.send_message("conv_a", "Wake")).unwrap().submission.queued);
    }
    for env in envelopes(
        "sessions/SessionExecutionReadiness--UnavailableSessionNeverPostsTextOrAttachmentMessage.jsonl",
    ) {
        let t = RouteTransport::local();
        t.respond(None, &env.path, None, env.reply.clone())
            .ok(ITEMS, EMPTY);
        let c = live(t);
        run(c.conversation_snapshot("conv_a")).unwrap();
        let Reply::Response { body, .. } = &env.reply else {
            panic!()
        };
        let sum = super::sessions::test_support::summary_of(&json_str(body), None, true);
        let reason = sum
            .configuration
            .unwrap()
            .execution_unavailable_reason()
            .unwrap()
            .to_owned();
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
    run(c.sessions()).unwrap();
    let c2 = live(upload_stub());
    upload_plan(&c2, "boundary-1").unwrap();
    let cmd_err = run(c2.send_command("conv_a", "", SendPayload::Compact));
    run(c2.send_message("conv_a", "with a file")).unwrap();
    let c3 = connected(upload_stub());
    let item = c3
        .add_attachment(
            "conv_a",
            UploadFile::new("a.txt", Some("text/plain"), b"x--boundary-1y".to_vec()).unwrap(),
        )
        .unwrap();
    let (b_err, b_ok) = (
        run(c3.upload_first_attachment("conv_a", item, "boundary-1")),
        run(c3.upload_first_attachment("conv_a", item, "boundary-2"))
            .unwrap()
            .id,
    );
    let td = RouteTransport::local();
    td.writable_session(r#"[{"elicitation_id":"ask1","params":{"target_session_id":"child1","message":"Approve?"}}]"#).ok("/v1/sessions/child1/elicitations/ask1/resolve", "{}");
    let cd = connected(td);
    let dec = |id| run(cd.resolve_decision("conv_a", id, &DecisionResponse::Approve));
    let gone = dec("gone");
    dec("ask1").unwrap();
    cache_row(&cd, &row_of("child1", 1));
    let ci = connected(RouteTransport::local());
    ci.transport().ok(
        "/v1/info",
        r#"{"remote_browser":true,"session_event_types":["clear"]}"#,
    );
    let gate = ci.transport().gate("GET", "/v1/info");
    let (mut remote, mut cmds) = (pin!(ci.remote_browsers_offered()), pin!(ci.slash_options()));
    asserts! { still_pending(remote.as_mut()); still_pending(cmds.as_mut()); }
    let info_lines = lines_after_connect(&ci);
    gate.open();
    let ch = connected_hosted(RouteTransport::with_prefix(MOUNT, false));
    let path = format!("{MOUNT}/v1/info");
    let gate2 = ch.transport().gate("GET", &path);
    ch.transport().queue("GET", &path, [(401, "{}")]);
    let mut expired = pin!(ch.remote_browsers_offered());
    assert!(still_pending(expired.as_mut()));
    ch.rotate_bearer(SecretString::new("renewed-token"))
        .unwrap();
    ch.transport().ok(&path, r#"{"remote_browser":true}"#);
    let mut renewed = pin!(ch.remote_browsers_offered());
    assert!(still_pending(renewed.as_mut()));
    gate2.open();
    chk! { gone => Err(E::Decision(DecisionError::NotFound { .. })); }
    asserts! { run(cmds).unwrap().server_clears; ch.is_connected(); }
    eqs! {
        header(&c.transport().taken()[before], "Authorization") => Some("Bearer renewed-token");
        (cmd_err, c2.transport().last_body()["data"]["content"][0].clone()) => (Err(E::Draft(DraftError::NotReady)), json_str(r#"{"type":"input_file","file_id":"file_1","filename":"plan.txt"}"#));
        (b_err, b_ok.as_str(), dec("ask1")) => (Err(E::Upload(UploadError::BoundaryInBody)), "file_1", Err(E::ReadOnly));
        (info_lines, run(remote), run(renewed), run(expired)) => (vec!["GET /v1/info".to_owned()], Ok(true), Ok(true), Err(E::NotConnected));
    }
}
