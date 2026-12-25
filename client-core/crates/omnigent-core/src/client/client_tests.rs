//! Session client REST tests: changed files, message/reply/interrupt/upload/decision wire
//! contracts, pagination, auth revocation, readiness, bearer rotation, and `/v1/info` coalescing.

use std::pin::pin;

use omnigent_protocol::ItemData;
use serde_json::Value;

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
    let f1 = r#"{"id":"file_1","session_id":"conv_a"}"#;
    t.ok(EV, r#"{"queued":true}"#).on("POST", FILES, 201, f1);
    t
}
fn upload_plan(c: &Core, b: &str) -> Result<UploadedAttachment, E> {
    let item = c.add_attachment("conv_a", notes("plan.txt")).unwrap();
    run(c.upload_attachment("conv_a", item, b))
}

#[test]
fn changed_files_and_submit_interrupt_wire_contracts() {
    let f = "ChangedFilesInvalidationFetchesSessionScopedDetailsWithoutPolling.json";
    let c = live(load(f));
    let rec = record(&c);
    run(c.invalidate_changed_files("conv_a", "default"));
    let file = ChangedFile {
        path: "Sources/App.swift".into(),
        status: "modified".into(),
    };
    assert_eq!(
        rec.take(),
        [ClientEvent::ChangedFiles {
            session_id: "conv_a".into(),
            environment_id: "default".into(),
            update: ChangedFilesUpdate::Loaded(vec![file]),
        }]
    );
    let t = RouteTransport::local_ok(CHANGES, r#"{"data":[{"path":"a.rs","status":"modified"}]}"#);
    let gate = t.gate("GET", CHANGES);
    let c = live(t);
    let rec = record(&c);
    let mut first = pin!(c.invalidate_changed_files("conv_a", "default"));
    assert!(still_pending(first.as_mut()));
    run(c.invalidate_changed_files("conv_a", "default"));
    gate.open();
    run(first);
    let hits = c
        .transport()
        .taken()
        .iter()
        .filter(|r| path_of(r) == CHANGES)
        .count();
    assert_eq!((hits, rec.take().len()), (2, 1));

    let fix = "SubmitUsesRealMessageWireAndRetainsAcceptedQueueIdentity.jsonl";
    let c = live(load(fix));
    let s = run(c.send_message("conv_a", " Exact draft\n"))
        .unwrap()
        .submission;
    assert!(s.queued && s.item_id.as_deref() == Some("item1"));
    let post = &c.transport().writes()[0];
    let want = r#"{"type":"message","data":{"role":"user","content":[{"type":"input_text","text":" Exact draft\n"}]}}"#;
    assert_eq!(body_json(post), json_str(want));
    let c = connected(load(fix));
    c.update_composer("conv_a", "Unsent").unwrap();
    assert!(run(c.send_reply("conv_a", "Hi")).unwrap().submission.queued);
    assert_eq!(c.composer_text("conv_a").unwrap(), "Unsent");
    let c = connected(load("InterruptUsesInterruptNotOwnerStopSession.json"));
    run(c.interrupt("conv_a")).unwrap();
    assert_eq!(
        c.transport().last_body(),
        json_str(r#"{"type":"interrupt","data":{}}"#)
    );
}

#[test]
fn send_guards_uncertain_denied_archived_and_offline_host() {
    let f = "SendRequiresHydratedLiveStreamAndDoesNotRetryUncertainPOST.jsonl";
    let c = connected(load(f));
    assert_eq!(send_err(&c, "Hello"), E::StreamNotReady);
    c.set_live_session("conv_a", true);
    assert!(matches!(send_err(&c, "Hello"), E::DeliveryUncertain { .. }));
    assert!(matches!(send_err(&c, "Hello"), E::Ledger(_)));
    assert_eq!(c.acknowledge_uncertain_send("conv_a"), Ok(true));
    assert_eq!(c.is_send_blocked("conv_a"), Ok(false));

    let c = live(load(
        "DeniedAndMalformedAcknowledgementsAreNotSuccess.jsonl",
    ));
    c.update_composer("conv_a", "Hello").unwrap();
    assert_eq!(send_err(&c, "Hello"), E::MessageDenied { reason: None });
    assert!(matches!(send_err(&c, "Hello"), E::DeliveryUncertain { .. }));
    assert_eq!(c.composer_text("conv_a").unwrap(), "Hello");

    let off = TransportError::Offline {
        message: "off".into(),
    };
    let to = TransportError::Timeout {
        message: "slow".into(),
    };
    let t = upload_stub();
    t.enqueue("POST", EV, vec![Reply::Fail(off.clone()), Reply::Fail(to)]);
    let c = live(t);
    assert_eq!(send_err(&c, "Hello"), E::Transport(off));
    assert_eq!(c.is_send_blocked("conv_a"), Ok(false));
    assert!(matches!(send_err(&c, "Hello"), E::DeliveryUncertain { .. }));
    assert_eq!(c.is_send_blocked("conv_a"), Ok(true));

    let t = RouteTransport::local();
    t.on(
        "POST",
        EV,
        503,
        r#"{"error":{"code":"host_offline","message":"asleep"}}"#,
    );
    let c = live(t);
    let arch =
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"archived":true}"#;
    cache_row(&c, arch);
    assert_eq!(send_err(&c, "Hi"), E::Archived);
    assert_eq!(lines_after_connect(&c).len(), 0);
    let off_h = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"host_id":"mac","host_online":false,"runner_online":false}"#;
    cache_row(&c, off_h);
    assert!(matches!(send_err(&c, "Wake"), E::HostOffline { .. }));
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
    assert!(inv.len() == 51 && inv[50].status == SummaryStatus::NeedsResponse);
    assert!(
        WatchSet::new(inv.iter().map(|s| s.id.clone()))
            .unwrap()
            .contains("conv_later")
    );
    let rec = record(&c);
    let rows = fixture_lines(&format!("{pfx}ws.jsonl"))[0]["message"]["items"]
        .as_array()
        .unwrap()
        .clone();
    assert_eq!(
        c.apply_session_rows(rows).unwrap()[0].status,
        SummaryStatus::Idle
    );
    assert_eq!(rec.take()[1], ClientEvent::InventoryInvalidated);

    let t =
        load("ConversationPageLoadsMetadataAndLatestHistoryWithIncreasingRevisions--session.json");
    t.load("items/LocalServerSessionClient--ConversationPageLoadsMetadataAndLatestHistoryWithIncreasingRevisions--items.json");
    let c = connected(t);
    let first = run(c.conversation_page("conv_a", 1)).unwrap();
    let second = run(c.conversation_snapshot("conv_a")).unwrap();
    let txt = match &first.items[0].data {
        ItemData::Message(m) => m.visible_text(),
        _ => panic!(),
    };
    assert!(
        txt == "Ready" && first.decisions[0].id == "pending_1" && second.revision > first.revision
    );
    assert_eq!(
        run(core(RouteTransport::local()).sessions()),
        Err(E::NotConnected)
    );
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

    let t = RouteTransport::local();
    t.respond(None, "/v1/sessions", None, Reply::json(401, "{}"));
    let c = connected(t);
    let rec = record(&c);
    assert_eq!(run(c.sessions()), Err(E::Unauthorized { reason: None }));
    assert_eq!(run(c.sessions()), Err(E::NotConnected));
    assert_eq!(
        rec.take(),
        [ClientEvent::ConnectionChanged { connected: false }]
    );
    c.transport().ok("/v1/sessions", EMPTY);
    run(c.reconnect()).unwrap();
    assert_eq!(run(c.sessions()), Ok(Vec::new()));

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
fn permission_tiers_and_execution_readiness() {
    let fix = format!("{SESSIONS}ReadOnlyPermissionPreventsMutationRequests.json");
    let t = RouteTransport::local();
    t.load(&fix);
    let c = live(t);
    let Reply::Response { body, .. } = &envelopes(&fix)[0].reply else {
        panic!()
    };
    cache_row(&c, body);
    assert_eq!(send_err(&c, "Hi"), E::ReadOnly);
    assert_eq!(edit(&c, SessionChange::Title("X".into())), Err(E::ReadOnly));
    assert_eq!(c.transport().writes(), []);

    let t = RouteTransport::local();
    t.on_ok("PATCH", SESS, row_of("conv_a", 4));
    let c = connected(t);
    let tiers = [
        (2_i64, SessionChange::Title("  Renamed  ".into())),
        (
            1,
            SessionChange::Pinned {
                pinned: true,
                at_ms: 42,
            },
        ),
        (
            4,
            SessionChange::Archived {
                archived: true,
                delete_worktree: true,
            },
        ),
    ];
    for (needed, ch) in tiers {
        cache_row(&c, &row_of("conv_a", needed - 1));
        assert_eq!(edit(&c, ch.clone()), Err(E::ReadOnly));
        cache_row(&c, &row_of("conv_a", needed));
        edit(&c, ch).unwrap();
    }
    let want = r#"[{"title":"Renamed"},{"labels":{"omnigent.pinned":"42"}},{"archived":true,"delete_worktree":true}]"#;
    assert_eq!(Value::Array(c.transport().write_bodies()), json_str(want));
    assert_eq!(
        edit(&c, SessionChange::Title(" ".into())),
        Err(E::InvalidTitle)
    );

    let wake = "sessions/SessionExecutionReadiness--ConnectedHostAndWakeableHostAllowStoppedRunnerSubmissions.jsonl";
    for pair in envelopes(wake).chunks(2) {
        let t = RouteTransport::local();
        t.respond(None, &pair[0].path, None, pair[0].reply.clone())
            .ok(ITEMS, EMPTY);
        t.respond(Some("POST"), &pair[1].path, None, pair[1].reply.clone());
        let c = live(t);
        run(c.conversation_snapshot("conv_a")).unwrap();
        assert!(
            run(c.send_message("conv_a", "Wake"))
                .unwrap()
                .submission
                .queued
        );
    }
    let unavail = "sessions/SessionExecutionReadiness--UnavailableSessionNeverPostsTextOrAttachmentMessage.jsonl";
    for env in envelopes(unavail) {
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
        assert_eq!(c.transport().writes(), []);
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
    assert_eq!(
        header(&c.transport().taken()[before], "Authorization"),
        Some("Bearer renewed-token")
    );

    let c = live(upload_stub());
    upload_plan(&c, "boundary-1").unwrap();
    assert_eq!(
        run(c.send_command("conv_a", "", SendPayload::Compact)),
        Err(E::Draft(DraftError::NotReady))
    );
    run(c.send_message("conv_a", "with a file")).unwrap();
    let f_want = json_str(r#"{"type":"input_file","file_id":"file_1","filename":"plan.txt"}"#);
    assert_eq!(c.transport().last_body()["data"]["content"][0], f_want);
    let c = connected(upload_stub());
    let f = UploadFile::new("a.txt", Some("text/plain"), b"x--boundary-1y".to_vec()).unwrap();
    let item = c.add_attachment("conv_a", f).unwrap();
    assert_eq!(
        run(c.upload_first_attachment("conv_a", item, "boundary-1")),
        Err(E::Upload(UploadError::BoundaryInBody))
    );
    assert_eq!(
        run(c.upload_first_attachment("conv_a", item, "boundary-2"))
            .unwrap()
            .id,
        "file_1"
    );

    let resolve = "/v1/sessions/child1/elicitations/ask1/resolve";
    let t = RouteTransport::local();
    let pend = r#"[{"elicitation_id":"ask1","params":{"target_session_id":"child1","message":"Approve?"}}]"#;
    t.writable_session(pend).ok(resolve, "{}");
    let c = connected(t);
    let dec = |id| run(c.resolve_decision("conv_a", id, &DecisionResponse::Approve));
    assert!(matches!(
        dec("gone"),
        Err(E::Decision(DecisionError::NotFound { .. }))
    ));
    dec("ask1").unwrap();
    cache_row(&c, &row_of("child1", 1));
    assert_eq!(dec("ask1"), Err(E::ReadOnly));

    let c = connected(RouteTransport::local());
    let tr = c.transport();
    tr.ok(
        "/v1/info",
        r#"{"remote_browser":true,"session_event_types":["clear"]}"#,
    );
    let gate = tr.gate("GET", "/v1/info");
    let (mut remote, mut cmds) = (pin!(c.remote_browsers_offered()), pin!(c.slash_options()));
    assert!(still_pending(remote.as_mut()) && still_pending(cmds.as_mut()));
    assert_eq!(lines_after_connect(&c), ["GET /v1/info"]);
    gate.open();
    assert!(run(remote) == Ok(true) && run(cmds).unwrap().server_clears);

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
}
