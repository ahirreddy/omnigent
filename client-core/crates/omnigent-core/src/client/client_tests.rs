//! Session client REST tests: changed files, message/reply/interrupt/upload/decision wire
//! contracts, pagination, auth revocation, readiness, bearer rotation, and `/v1/info` coalescing.

use std::pin::pin;

use futures::executor::block_on;
use omnigent_protocol::{ConversationItem, ItemData};
use serde_json::{Value, json};

use super::events::{ChangedFile, ChangedFilesUpdate};
use super::sessions::{SessionChange, SummaryStatus};
use super::test_support::{
    MOUNT, Reply, RouteTransport, body_json, cache_row, connected, connected_hosted, core,
    envelopes, header, lines_after_connect, live, path_of, record, still_pending,
};
use super::{ClientEvent, SessionError};
use crate::attachments::UploadFile;
use crate::decisions::DecisionResponse;
use crate::http::TransportError;
use crate::realtime::WatchSet;

const SESSIONS: &str = "sessions/LocalServerSessionClient--";
const WRITABLE_ROW: &str = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4}"#;

fn item_text(item: &ConversationItem) -> String {
    match &item.data {
        ItemData::Message(message) => message.visible_text(),
        other => format!("{other:?}"),
    }
}

fn never_connected() -> TransportError {
    TransportError::Offline {
        message: "Could not connect to the server.".into(),
    }
}

fn timed_out() -> TransportError {
    TransportError::Timeout {
        message: "The request timed out.".into(),
    }
}

fn notes(name: &str) -> UploadFile {
    UploadFile::new(name, Some("text/plain"), b"notes".to_vec()).unwrap()
}

fn upload_stub() -> RouteTransport {
    let transport = RouteTransport::local();
    transport.ok("/v1/sessions/conv_a/events", r#"{"queued":true}"#);
    transport.respond(
        Some("POST"),
        "/v1/sessions/conv_a/resources/files",
        None,
        Reply::json(201, r#"{"id":"file_1","session_id":"conv_a"}"#),
    );
    transport
}

fn failing_send(failure: TransportError) -> crate::ClientCore<RouteTransport> {
    let transport = upload_stub();
    transport.enqueue(
        "POST",
        "/v1/sessions/conv_a/events",
        vec![Reply::Fail(failure)],
    );
    let core = live(transport);
    core.update_composer("conv_a", "Hello").unwrap();
    let item = core.add_attachment("conv_a", notes("plan.txt")).unwrap();
    block_on(core.upload_attachment("conv_a", item, "boundary-1")).unwrap();
    core
}

#[test]
fn changed_files_invalidation_loads_repeats_and_reports_unavailable() {
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}ChangedFilesInvalidationFetchesSessionScopedDetailsWithoutPolling.json"
    ));
    let core = live(transport);
    let recorder = record(&core);
    block_on(core.invalidate_changed_files("other", "default"));
    assert_eq!(core.transport().taken().len(), 2);
    block_on(core.invalidate_changed_files("conv_a", "default"));
    assert_eq!(
        recorder.take(),
        vec![ClientEvent::ChangedFiles {
            session_id: "conv_a".into(),
            environment_id: "default".into(),
            update: ChangedFilesUpdate::Loaded(vec![ChangedFile {
                path: "Sources/App.swift".into(),
                status: "modified".into(),
            }]),
        }]
    );

    // Coalesces an invalidation during an in-flight read and repeats once.
    let changes = "/v1/sessions/conv_a/resources/environments/default/changes";
    let transport = RouteTransport::local();
    transport.ok(changes, r#"{"data":[{"path":"a.rs","status":"modified"}]}"#);
    let gate = transport.gate("GET", changes);
    let core = live(transport);
    let recorder = record(&core);
    let mut first = pin!(core.invalidate_changed_files("conv_a", "default"));
    assert!(still_pending(first.as_mut()));
    block_on(core.invalidate_changed_files("conv_a", "default"));
    gate.open();
    block_on(first);
    assert_eq!(
        core.transport()
            .taken()
            .iter()
            .filter(|r| path_of(r) == changes)
            .count(),
        2
    );
    assert_eq!(recorder.take().len(), 1);

    // Malformed body publishes Unavailable.
    let bad = RouteTransport::local();
    bad.ok(changes, "[7]");
    let core = live(bad);
    let recorder = record(&core);
    block_on(core.invalidate_changed_files("conv_a", "default"));
    assert!(matches!(
        recorder.take().as_slice(),
        [ClientEvent::ChangedFiles {
            update: ChangedFilesUpdate::Unavailable(_),
            ..
        }]
    ));
}

#[test]
fn submit_message_reply_and_interrupt_wire_contracts() {
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}SubmitUsesRealMessageWireAndRetainsAcceptedQueueIdentity.jsonl"
    ));
    let core = live(transport);
    let sent = block_on(core.send_message("conv_a", " Exact draft\n")).unwrap();
    assert!(sent.submission.queued);
    assert_eq!(sent.submission.item_id.as_deref(), Some("item1"));
    assert_eq!(sent.submission.pending_id.as_deref(), Some("pending1"));
    assert_eq!(
        lines_after_connect(&core),
        ["POST /v1/sessions/conv_a/events"]
    );
    let post = &core.transport().writes()[0];
    assert_eq!(
        body_json(post),
        json!({"type": "message", "data": {"role": "user", "content": [
            {"type": "input_text", "text": " Exact draft\n"}
        ]}})
    );
    assert_eq!(header(post, "Content-Type"), Some("application/json"));

    // Reply works without a live stream and preserves the composer and staged files.
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}SubmitUsesRealMessageWireAndRetainsAcceptedQueueIdentity.jsonl"
    ));
    let core = connected(transport);
    core.update_composer("conv_a", "Unsent draft").unwrap();
    core.add_attachment("conv_a", notes("draft.txt")).unwrap();
    assert!(
        block_on(core.send_reply("conv_a", "Quick reply"))
            .unwrap()
            .submission
            .queued
    );
    assert_eq!(core.composer_text("conv_a").unwrap(), "Unsent draft");
    assert_eq!(
        block_on(core.send_reply("conv_a", "  ")),
        Err(SessionError::EmptyMessage)
    );

    // Interrupt posts `{"type":"interrupt","data":{}}` and validates identifiers.
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}InterruptUsesInterruptNotOwnerStopSession.json"
    ));
    let core = connected(transport);
    block_on(core.interrupt("conv_a")).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        vec![json!({"type": "interrupt", "data": {}})]
    );
    assert!(matches!(
        block_on(core.interrupt("a/b")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
}

#[test]
fn send_requires_live_stream_and_distinguishes_uncertain_denied_and_offline() {
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}SendRequiresHydratedLiveStreamAndDoesNotRetryUncertainPOST.jsonl"
    ));
    let core = connected(transport);
    assert_eq!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::StreamNotReady)
    );
    core.set_live_session("conv_a", true);
    assert!(matches!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert!(matches!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::Ledger(_))
    ));
    assert_eq!(core.acknowledge_uncertain_send("conv_a"), Ok(true));
    assert_eq!(core.is_send_blocked("conv_a"), Ok(false));

    // Denied and malformed acknowledgements preserve composer.
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}DeniedAndMalformedAcknowledgementsAreNotSuccess.jsonl"
    ));
    let core = live(transport);
    core.update_composer("conv_a", "Hello").unwrap();
    assert_eq!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::MessageDenied { reason: None })
    );
    assert!(matches!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert_eq!(core.composer_text("conv_a").unwrap(), "Hello");

    // Offline keeps uploaded draft ready for immediate resend; timeout holds send for review.
    let offline_core = failing_send(never_connected());
    assert_eq!(
        block_on(offline_core.send_message("conv_a", "Hello")),
        Err(SessionError::Transport(never_connected()))
    );
    assert_eq!(offline_core.is_send_blocked("conv_a"), Ok(false));
    assert_eq!(
        block_on(offline_core.send_message("conv_a", "Hello"))
            .unwrap()
            .draft,
        ""
    );

    let timeout_core = failing_send(timed_out());
    assert!(matches!(
        block_on(timeout_core.send_message("conv_a", "Hello")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert_eq!(timeout_core.is_send_blocked("conv_a"), Ok(true));
}

#[test]
fn refused_archived_and_offline_host_send_guards() {
    for (status, expected) in [
        (403, SessionError::ReadOnly),
        (
            404,
            SessionError::SessionNotFound {
                session_id: "conv_a".into(),
            },
        ),
    ] {
        let transport = RouteTransport::local();
        transport.respond(
            Some("POST"),
            "/v1/sessions/conv_a/events",
            None,
            Reply::json(status, r#"{"detail":"no"}"#),
        );
        let core = live(transport);
        assert_eq!(
            block_on(core.send_message("conv_a", "Hello")),
            Err(expected.clone())
        );
        assert_eq!(core.is_send_blocked("conv_a"), Ok(false));
        assert_eq!(block_on(core.interrupt("conv_a")), Err(expected));
    }

    // Archived cached row refuses locally; offline host row lets server decide wakeability.
    let transport = RouteTransport::local();
    transport.respond(
        Some("POST"),
        "/v1/sessions/conv_a/events",
        None,
        Reply::json(
            503,
            r#"{"error":{"code":"host_offline","message":"asleep"}}"#,
        ),
    );
    let core = live(transport);
    cache_row(
        &core,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"archived":true}"#,
    );
    assert_eq!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::Archived)
    );
    assert_eq!(lines_after_connect(&core), Vec::<String>::new());

    cache_row(
        &core,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"host_id":"mac","host_online":false,"runner_online":false}"#,
    );
    assert!(matches!(
        block_on(core.send_message("conv_a", "Wake")),
        Err(SessionError::HostOffline { .. })
    ));
}

#[test]
fn inventory_pagination_conversation_page_and_input_validation() {
    let transport = RouteTransport::local();
    let prefix =
        format!("{SESSIONS}InventoryFollowsLaterPageAndWatchesPendingSessionOutsideVisiblePage--");
    transport.load(&format!("{prefix}pages.jsonl"));
    transport.load(&format!("{prefix}conv-later.json"));
    transport.load(
        "items/LocalServerSessionClient--InventoryFollowsLaterPageAndWatchesPendingSessionOutsideVisiblePage--conv-later-items.json",
    );
    let core = connected(transport);
    let visible = block_on(core.session_page(None, 50)).unwrap();
    assert_eq!(visible.sessions.len(), 50);
    let inventory = block_on(core.session_inventory()).unwrap();
    assert_eq!(inventory.len(), 51);
    assert_eq!(inventory[50].id, "conv_later");
    assert_eq!(inventory[50].status, SummaryStatus::NeedsResponse);
    assert!(
        WatchSet::new(inventory.iter().map(|s| s.id.clone()))
            .unwrap()
            .contains("conv_later")
    );

    let recorder = record(&core);
    let frame = &super::test_support::fixture_lines(&format!("{prefix}ws.jsonl"))[0];
    let changed = core
        .apply_session_rows(frame["message"]["items"].as_array().unwrap().clone())
        .unwrap();
    assert_eq!(changed[0].status, SummaryStatus::Idle);
    assert_eq!(recorder.take()[1], ClientEvent::InventoryInvalidated);

    // Conversation page loads metadata, latest history, decisions, and increments revisions.
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}ConversationPageLoadsMetadataAndLatestHistoryWithIncreasingRevisions--session.json"
    ));
    transport.load(
        "items/LocalServerSessionClient--ConversationPageLoadsMetadataAndLatestHistoryWithIncreasingRevisions--items.json",
    );
    let core = connected(transport);
    let first = block_on(core.conversation_page("conv_a", 1)).unwrap();
    let second = block_on(core.conversation_snapshot("conv_a")).unwrap();
    assert_eq!(
        first.items.iter().map(item_text).collect::<Vec<_>>(),
        ["Ready"]
    );
    assert_eq!(first.decisions[0].id, "pending_1");
    assert!(second.revision > first.revision);

    // Invalid cursors, identifiers, limits, and disconnected calls fail before HTTP.
    let disconnected = core_disconnected();
    assert_eq!(
        block_on(disconnected.sessions()),
        Err(SessionError::NotConnected)
    );
    for id in ["", "../info", "a/b", "a?token=x"] {
        assert!(matches!(
            block_on(core.conversation_snapshot(id)),
            Err(SessionError::InvalidIdentifier { .. })
        ));
    }
    assert_eq!(
        block_on(core.session_page(None, 0)),
        Err(SessionError::InvalidPageLimit { limit: 0 })
    );
    assert_eq!(
        block_on(core.session_page(Some(""), 50)),
        Err(SessionError::InvalidPagination)
    );
    for envelope in envelopes(&format!(
        "{SESSIONS}InvalidAndRepeatedPaginationCursorsFail.jsonl"
    )) {
        let t = RouteTransport::local();
        t.respond(None, &envelope.path, None, envelope.reply.clone());
        assert_eq!(
            block_on(connected(t).session_page(Some("same"), 50)),
            Err(SessionError::InvalidPagination)
        );
    }
}

fn core_disconnected() -> crate::ClientCore<RouteTransport> {
    core(RouteTransport::local())
}

#[test]
fn status_redirects_transport_auth_loss_and_disconnect_races() {
    for (status, expected) in [
        (301, SessionError::RedirectNotAllowed { status: 301 }),
        (307, SessionError::RedirectNotAllowed { status: 307 }),
        (401, SessionError::Unauthorized { reason: None }),
        (403, SessionError::Forbidden),
        (500, SessionError::HttpStatus { status: 500 }),
    ] {
        let transport = RouteTransport::local();
        transport.respond(None, "/v1/sessions", None, Reply::json(status, "{}"));
        assert_eq!(
            block_on(connected(transport).sessions()),
            Err(expected),
            "{status}"
        );
    }

    // Transport failures keep the connection; 401 revokes it until reconnect.
    let transport = RouteTransport::local();
    transport.respond(
        None,
        "/v1/sessions",
        None,
        Reply::Fail(TransportError::Cancelled),
    );
    let core = connected(transport);
    assert_eq!(block_on(core.sessions()), Err(SessionError::Cancelled));
    assert!(core.is_connected());

    core.transport()
        .respond(None, "/v1/sessions", None, Reply::json(401, "{}"));
    let recorder = record(&core);
    assert_eq!(
        block_on(core.sessions()),
        Err(SessionError::Unauthorized { reason: None })
    );
    assert_eq!(block_on(core.sessions()), Err(SessionError::NotConnected));
    assert_eq!(
        recorder.take(),
        vec![ClientEvent::ConnectionChanged { connected: false }]
    );
    core.transport()
        .ok("/v1/sessions", r#"{"data":[],"has_more":false}"#);
    block_on(core.reconnect()).unwrap();
    assert_eq!(block_on(core.sessions()), Ok(Vec::new()));

    // Disconnect wins over in-flight connect and in-flight inventory fetch.
    let transport = RouteTransport::local();
    let gate = transport.gate("GET", "/v1/info");
    let c = core_disconnected_with(transport);
    let endpoint = crate::auth::endpoint::ServerEndpoint::new(super::test_support::LOCAL).unwrap();
    let mut connecting = pin!(c.connect(endpoint, None, None));
    assert!(still_pending(connecting.as_mut()));
    c.disconnect();
    gate.open();
    assert_eq!(
        block_on(connecting).map(|_| ()),
        Err(SessionError::NotConnected)
    );

    let transport = RouteTransport::with_prefix(MOUNT, false);
    let path = format!("{MOUNT}/v1/sessions");
    transport.load("sessions/HostedServerAuthentication--DisconnectDiscardsInFlightInventory.json");
    let gate = transport.gate("GET", &path);
    let hosted = connected_hosted(transport);
    let mut op = pin!(hosted.sessions());
    assert!(still_pending(op.as_mut()));
    hosted.disconnect();
    gate.open();
    assert_eq!(block_on(op), Err(SessionError::NotConnected));
    assert_eq!(hosted.cached_summaries(), []);
}

fn core_disconnected_with(transport: RouteTransport) -> crate::ClientCore<RouteTransport> {
    core(transport)
}

#[test]
fn read_only_and_permission_tiers_guard_mutations() {
    let fixture = format!("{SESSIONS}ReadOnlyPermissionPreventsMutationRequests.json");
    let transport = RouteTransport::local();
    transport.load(&fixture);
    let core = live(transport);
    let Reply::Response { body, .. } = &envelopes(&fixture)[0].reply else {
        panic!("expected response");
    };
    cache_row(&core, body);
    assert_eq!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(
        block_on(core.interrupt("conv_a")),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(
        block_on(core.resolve_decision("conv_a", "d", &DecisionResponse::Approve)),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(
        block_on(core.edit_session("conv_a", SessionChange::Title("Changed".into()))),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(core.transport().writes(), []);

    for (needed, change) in [
        (2_i64, SessionChange::Title("Renamed".into())),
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
                delete_worktree: false,
            },
        ),
        (4, SessionChange::Project(None)),
    ] {
        let row = |level: i64| {
            format!(
                r#"{{"id":"conv_a","status":"idle","created_at":1,"permission_level":{level}}}"#
            )
        };
        let t = RouteTransport::local();
        t.respond(
            Some("PATCH"),
            "/v1/sessions/conv_a",
            None,
            Reply::json(200, row(needed)),
        );
        let c = connected(t);
        cache_row(&c, &row(needed - 1));
        assert_eq!(
            block_on(c.edit_session("conv_a", change.clone())),
            Err(SessionError::ReadOnly)
        );
        cache_row(&c, &row(needed));
        block_on(c.edit_session("conv_a", change)).unwrap();
    }

    // Project 404 preserves server detail instead of remapping to SessionNotFound.
    let t = RouteTransport::local();
    t.respond(
        Some("PATCH"),
        "/v1/sessions/conv_a",
        None,
        Reply::json(404, r#"{"detail":"Project not found"}"#),
    );
    assert_eq!(
        block_on(connected(t).edit_session("conv_a", SessionChange::Project(Some("p1".into())))),
        Err(SessionError::Rejected {
            status: 404,
            message: "Project not found".into()
        })
    );
}

#[test]
fn execution_readiness_allows_wakeable_or_provisioning_and_blocks_unavailable() {
    let all = envelopes(
        "sessions/SessionExecutionReadiness--ConnectedHostAndWakeableHostAllowStoppedRunnerSubmissions.jsonl",
    );
    for pair in all.chunks(2) {
        let transport = RouteTransport::local();
        transport.respond(None, &pair[0].path, None, pair[0].reply.clone());
        transport.ok(
            "/v1/sessions/conv_a/items",
            r#"{"data":[],"has_more":false}"#,
        );
        transport.respond(Some("POST"), &pair[1].path, None, pair[1].reply.clone());
        let core = live(transport);
        block_on(core.conversation_snapshot("conv_a")).unwrap();
        assert!(
            block_on(core.send_message("conv_a", "Wake"))
                .unwrap()
                .submission
                .queued
        );
    }

    // Provisioning sandbox defers to server even with no host or runner yet.
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/sessions/conv_a",
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,
            "harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null,
            "sandbox_status":{"stage":"provisioning","provider":"daytona"}}"#,
    );
    transport.ok(
        "/v1/sessions/conv_a/items",
        r#"{"data":[],"has_more":false}"#,
    );
    transport.ok("/v1/sessions/conv_a/events", r#"{"queued":true}"#);
    let core = live(transport);
    block_on(core.conversation_snapshot("conv_a")).unwrap();
    assert!(
        block_on(core.send_message("conv_a", "Starting"))
            .unwrap()
            .submission
            .queued
    );

    // Unavailable sessions block text and attachments locally without posting.
    for envelope in envelopes(
        "sessions/SessionExecutionReadiness--UnavailableSessionNeverPostsTextOrAttachmentMessage.jsonl",
    ) {
        let transport = RouteTransport::local();
        transport.respond(None, &envelope.path, None, envelope.reply.clone());
        transport.ok(
            "/v1/sessions/conv_a/items",
            r#"{"data":[],"has_more":false}"#,
        );
        let core = live(transport);
        block_on(core.conversation_snapshot("conv_a")).unwrap();
        let Reply::Response { body, .. } = &envelope.reply else {
            panic!("expected response");
        };
        let fields: Value = serde_json::from_str(body).unwrap();
        let reason = super::sessions::test_support::summary_of(&fields, None, true)
            .configuration
            .unwrap()
            .execution_unavailable_reason()
            .unwrap()
            .to_owned();
        assert_eq!(
            block_on(core.send_message("conv_a", "Keep")),
            Err(SessionError::ExecutionUnavailable { reason })
        );
        assert_eq!(core.transport().writes(), []);
    }
}

#[test]
fn edits_format_titles_pins_and_archive_worktree_flags() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("PATCH"),
        "/v1/sessions/conv_a",
        None,
        Reply::json(200, WRITABLE_ROW),
    );
    let core = connected(transport);
    block_on(core.edit_session("conv_a", SessionChange::Title("  Renamed  ".into()))).unwrap();
    block_on(core.edit_session(
        "conv_a",
        SessionChange::Pinned {
            pinned: true,
            at_ms: 42,
        },
    ))
    .unwrap();
    block_on(core.edit_session(
        "conv_a",
        SessionChange::Pinned {
            pinned: false,
            at_ms: 43,
        },
    ))
    .unwrap();
    block_on(core.edit_session(
        "conv_a",
        SessionChange::Archived {
            archived: true,
            delete_worktree: true,
        },
    ))
    .unwrap();
    block_on(core.edit_session(
        "conv_a",
        SessionChange::Archived {
            archived: false,
            delete_worktree: true,
        },
    ))
    .unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        vec![
            json!({"title": "Renamed"}),
            json!({"labels": {"omnigent.pinned": "42"}}),
            json!({"labels": {"omnigent.pinned": ""}}),
            json!({"archived": true, "delete_worktree": true}),
            json!({"archived": false}),
        ]
    );
    for title in [" \n ".to_owned(), "x".repeat(121)] {
        assert_eq!(
            block_on(core.edit_session("conv_a", SessionChange::Title(title))),
            Err(SessionError::InvalidTitle)
        );
    }
}

#[test]
fn hosted_bearer_rotation_org_header_and_declared_terminals() {
    let transport = RouteTransport::with_prefix(MOUNT, false);
    transport.ok(
        &format!("{MOUNT}/v1/sessions"),
        r#"{"data":[],"has_more":false}"#,
    );
    let core = connected_hosted(transport);
    core.set_live_session("conv_a", true);
    let recorder = record(&core);
    let before = core.transport().taken().len();
    core.rotate_bearer(crate::auth::SecretString::new("renewed-token"))
        .unwrap();
    block_on(core.sessions()).unwrap();
    let requests = core.transport().taken();
    assert_eq!(requests.len(), before + 1);
    assert_eq!(
        header(&requests[before], "Authorization"),
        Some("Bearer renewed-token")
    );
    assert_eq!(header(&requests[before], "Cookie"), None);
    assert!(core.is_live_session("conv_a"));
    assert_eq!(recorder.take(), []);
    assert!(matches!(
        core.rotate_bearer(crate::auth::SecretString::new("not a token")),
        Err(SessionError::Auth(_))
    ));
    core.disconnect();
    assert_eq!(
        core.rotate_bearer(crate::auth::SecretString::new("later")),
        Err(SessionError::NotConnected)
    );

    // Databricks workspace upload carries X-Databricks-Org-Id.
    let transport = upload_stub();
    transport.ok(
        "/v1/info",
        r#"{"single_user":false,"accounts_enabled":false,"login_url":"/auth/login"}"#,
    );
    let ws_core = core_disconnected_with(transport);
    let ws_url = format!(
        "https://w.cloud.{}/?o=123",
        crate::auth::testing::WORKSPACE_DOMAIN
    );
    block_on(ws_core.connect(
        crate::auth::endpoint::ServerEndpoint::new(&ws_url).unwrap(),
        Some(crate::auth::SecretString::new("workspace-token")),
        None,
    ))
    .unwrap();
    ws_core.set_live_session("conv_a", true);
    let item = ws_core.add_attachment("conv_a", notes("plan.txt")).unwrap();
    block_on(ws_core.upload_attachment("conv_a", item, "boundary-1")).unwrap();
    assert_eq!(
        header(
            ws_core.transport().writes().last().unwrap(),
            "X-Databricks-Org-Id"
        ),
        Some("123")
    );

    // Declared terminal names: present, absent, malformed, 404.
    let agent = "/v1/sessions/conv_a/agent";
    for (body, expected) in [
        (
            r#"{"id":"agent_1","terminals":["zsh","bash"]}"#,
            Ok(Some(vec!["zsh".to_owned(), "bash".to_owned()])),
        ),
        (r#"{"id":"agent_1"}"#, Ok(None)),
        (
            r#"{"id":"agent_1","terminals":[""]}"#,
            Err(SessionError::MalformedResponse {
                detail: format!("{agent}: `terminals` is not a list of terminal names"),
            }),
        ),
    ] {
        let t = RouteTransport::local();
        t.ok(agent, body);
        assert_eq!(
            block_on(connected(t).declared_terminal_names("conv_a")),
            expected
        );
    }
}

#[test]
fn attachments_upload_skill_guard_boundary_auth_and_disconnect() {
    let core = live(upload_stub());
    let item = core.add_attachment("conv_a", notes("plan.txt")).unwrap();
    block_on(core.upload_attachment("conv_a", item, "boundary-1")).unwrap();
    // Commands cannot carry staged files.
    assert_eq!(
        block_on(core.send_command("conv_a", "", super::events::SendPayload::Compact)),
        Err(SessionError::Draft(
            crate::attachments::DraftError::NotReady
        ))
    );
    block_on(core.send_message("conv_a", "with a file")).unwrap();
    let body = body_json(core.transport().writes().last().unwrap());
    assert_eq!(
        body["data"]["content"][0],
        json!({"type": "input_file", "file_id": "file_1", "filename": "plan.txt"})
    );
    assert!(!core.attachment_draft("conv_a").unwrap().has_attachments());

    // First upload works without live stream; boundary collision retries with new boundary.
    let core = connected(upload_stub());
    let file = UploadFile::new("a.txt", Some("text/plain"), b"x--boundary-1y".to_vec()).unwrap();
    let item = core.add_attachment("conv_a", file).unwrap();
    assert_eq!(
        block_on(core.upload_attachment("conv_a", item, "boundary-1")),
        Err(SessionError::StreamNotReady)
    );
    assert_eq!(
        block_on(core.upload_first_attachment("conv_a", item, "boundary-1")),
        Err(SessionError::Upload(
            crate::attachments::UploadError::BoundaryInBody
        ))
    );
    assert_eq!(
        block_on(core.upload_first_attachment("conv_a", item, "boundary-2"))
            .unwrap()
            .id,
        "file_1"
    );

    // 401 on hosted upload revokes connection; disconnect mid-upload is Uncertain.
    let transport = RouteTransport::with_prefix(MOUNT, false);
    transport.respond(
        Some("POST"),
        &format!("{MOUNT}/v1/sessions/conv_a/resources/files"),
        None,
        Reply::json(401, "{}"),
    );
    let hosted = connected_hosted(transport);
    hosted.set_live_session("conv_a", true);
    let item = hosted.add_attachment("conv_a", notes("plan.txt")).unwrap();
    assert_eq!(
        block_on(hosted.upload_attachment("conv_a", item, "boundary-1")),
        Err(SessionError::Upload(
            crate::attachments::UploadError::Unauthorized
        ))
    );
    assert!(!hosted.is_connected());

    let transport = upload_stub();
    let gate = transport.gate("POST", "/v1/sessions/conv_a/resources/files");
    let core = live(transport);
    let item = core.add_attachment("conv_a", notes("plan.txt")).unwrap();
    let mut upload = pin!(core.upload_attachment("conv_a", item, "boundary-1"));
    assert!(still_pending(upload.as_mut()));
    core.disconnect();
    gate.open();
    assert!(matches!(
        block_on(upload),
        Err(SessionError::Upload(
            crate::attachments::UploadError::Uncertain(_)
        ))
    ));
}

#[test]
fn mirrored_decision_posts_to_child_and_maps_refusals() {
    let transport = RouteTransport::local();
    transport.writable_session(
        r#"[{"elicitation_id":"ask1","params":{"target_session_id":"child1","message":"Approve?"}}]"#,
    );
    let resolve = "/v1/sessions/child1/elicitations/ask1/resolve";
    transport.ok(resolve, "{}");
    let core = connected(transport);
    assert!(matches!(
        block_on(core.resolve_decision("conv_a", "gone", &DecisionResponse::Approve)),
        Err(SessionError::Decision(
            crate::decisions::DecisionError::NotFound { .. }
        ))
    ));
    block_on(core.resolve_decision("conv_a", "ask1", &DecisionResponse::Approve)).unwrap();

    for (status, expected) in [
        (403, SessionError::ReadOnly),
        (
            404,
            SessionError::SessionNotFound {
                session_id: "child1".into(),
            },
        ),
    ] {
        core.transport()
            .respond(Some("POST"), resolve, None, Reply::json(status, "{}"));
        assert_eq!(
            block_on(core.resolve_decision("conv_a", "ask1", &DecisionResponse::Approve)),
            Err(expected)
        );
    }
    cache_row(
        &core,
        r#"{"id":"child1","status":"idle","created_at":1,"permission_level":1}"#,
    );
    assert_eq!(
        block_on(core.resolve_decision("conv_a", "ask1", &DecisionResponse::Approve)),
        Err(SessionError::ReadOnly)
    );
}

#[test]
fn server_info_coalesces_refreshes_and_retries_after_cancel_or_error() {
    let core = connected(RouteTransport::local());
    core.transport().ok(
        "/v1/info",
        r#"{"remote_browser":true,"session_event_types":["clear"]}"#,
    );
    let gate = core.transport().gate("GET", "/v1/info");
    let mut remote = pin!(core.remote_browsers_offered());
    let mut commands = pin!(core.slash_options());
    assert!(still_pending(remote.as_mut()));
    assert!(still_pending(commands.as_mut()));
    assert_eq!(lines_after_connect(&core), ["GET /v1/info"]);
    // Explicit refresh starts a new read for later consumers.
    core.transport().ok("/v1/info", "{}");
    let mut refresh = pin!(core.server_pages_and_branding());
    let mut later = pin!(core.remote_browsers_offered());
    assert!(still_pending(refresh.as_mut()));
    assert!(still_pending(later.as_mut()));
    assert_eq!(lines_after_connect(&core), ["GET /v1/info"; 2]);
    gate.open();
    assert_eq!(block_on(remote), Ok(true));
    assert!(block_on(commands).unwrap().server_clears);
    assert!(block_on(refresh).is_ok());
    assert_eq!(block_on(later), Ok(false));

    // Dropped leader and 503 failure allow clean retry.
    let core = connected(RouteTransport::local());
    let gate = core.transport().gate("GET", "/v1/info");
    let mut abandoned = Box::pin(core.remote_browsers_offered());
    let mut waiter = pin!(core.slash_options());
    assert!(still_pending(abandoned.as_mut()));
    assert!(still_pending(waiter.as_mut()));
    drop(abandoned);
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(503, "{}")]);
    assert!(still_pending(waiter.as_mut()));
    gate.open();
    assert_eq!(
        block_on(waiter),
        Err(SessionError::HttpStatus { status: 503 })
    );
    core.transport()
        .ok("/v1/info", r#"{"remote_browser":true}"#);
    assert_eq!(block_on(core.remote_browsers_offered()), Ok(true));
}

#[test]
fn server_info_drops_stale_bearer_and_prior_connection_waiters() {
    let core = connected_hosted(RouteTransport::with_prefix(MOUNT, false));
    let path = format!("{MOUNT}/v1/info");
    let gate = core.transport().gate("GET", &path);
    core.transport()
        .enqueue("GET", &path, vec![Reply::json(401, "{}")]);
    let mut expired = pin!(core.remote_browsers_offered());
    assert!(still_pending(expired.as_mut()));
    core.rotate_bearer(crate::auth::SecretString::new("renewed-token"))
        .unwrap();
    core.transport().ok(&path, r#"{"remote_browser":true}"#);
    let mut renewed = pin!(core.remote_browsers_offered());
    assert!(still_pending(renewed.as_mut()));
    gate.open();
    assert_eq!(block_on(renewed), Ok(true));
    assert_eq!(block_on(expired), Err(SessionError::NotConnected));
    assert!(core.is_connected());

    // Disconnect invalidates waiters even after connecting to another server.
    let gate = core.transport().gate("GET", &path);
    let mut previous = pin!(core.remote_browsers_offered());
    assert!(still_pending(previous.as_mut()));
    core.disconnect();
    core.transport().ok(
        "/v1/info",
        r#"{"single_user":true,"accounts_enabled":false}"#,
    );
    core.transport().ok("/v1/me", r#"{"user_id":"local"}"#);
    block_on(core.connect(
        crate::auth::endpoint::ServerEndpoint::new(super::test_support::LOCAL).unwrap(),
        None,
        None,
    ))
    .unwrap();
    assert_eq!(block_on(core.remote_browsers_offered()), Ok(false));
    gate.open();
    assert_eq!(block_on(previous), Err(SessionError::NotConnected));
}
