//! Session client REST tests, ported from `NativeLab`'s `LocalServerSessionClientTests`,
//! `HostedServerAuthenticationTests` (the inventory race) and `SessionExecutionReadinessTests`
//! (the submission rows).

use std::future::Future;
use std::pin::pin;

use futures::executor::block_on;
use omnigent_protocol::{ConversationItem, ItemData};
use serde_json::{Value, json};

use super::events::{ChangedFile, ChangedFilesUpdate};
use super::sessions::{SessionChange, SummaryStatus};
use super::test_support::{
    MOUNT, Reply, RouteTransport, body_json, cache_row, connected, connected_hosted, core,
    envelopes, header, lines_after_connect, live, path_of, query_value, record, still_pending,
};
use super::{ClientEvent, SessionError};
use crate::attachments::UploadFile;
use crate::decisions::DecisionResponse;
use crate::http::TransportError;
use crate::realtime::WatchSet;

const SESSIONS: &str = "sessions/LocalServerSessionClient--";

/// A list row for `conv_a` that its owner may edit.
const WRITABLE_ROW: &str = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4}"#;

fn item_text(item: &ConversationItem) -> String {
    match &item.data {
        ItemData::Message(message) => message.visible_text(),
        other => format!("{other:?}"),
    }
}

#[test]
fn changed_files_invalidation_fetches_session_scoped_details_without_polling() {
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}ChangedFilesInvalidationFetchesSessionScopedDetailsWithoutPolling.json"
    ));
    let core = live(transport);
    let recorder = record(&core);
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
    let lines = core.transport().lines();
    assert_eq!(
        lines
            .iter()
            .filter(|line| line.ends_with("/changes"))
            .count(),
        1
    );
    assert_eq!(core.transport().writes(), []);
}

#[test]
fn changed_files_failure_is_visible_and_wrong_session_never_fetches() {
    let core = live(RouteTransport::local());
    block_on(core.invalidate_changed_files("other", "default"));
    assert_eq!(core.transport().taken().len(), 2);
    let recorder = record(&core);
    block_on(core.invalidate_changed_files("conv_a", "default"));
    let events = recorder.take();
    let [ClientEvent::ChangedFiles { update, .. }] = events.as_slice() else {
        panic!("expected one changed-files event: {events:?}");
    };
    let ChangedFilesUpdate::Unavailable(message) = update else {
        panic!("expected unavailable: {update:?}");
    };
    assert!(message.contains("unavailable"), "{message}");
}

#[test]
fn submit_uses_real_message_wire_and_retains_accepted_queue_identity() {
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}SubmitUsesRealMessageWireAndRetainsAcceptedQueueIdentity.jsonl"
    ));
    let core = live(transport);
    let sent = block_on(core.send_message("conv_a", " Exact draft\n")).unwrap();
    assert!(sent.submission.queued);
    assert_eq!(sent.submission.item_id.as_deref(), Some("item1"));
    assert_eq!(sent.submission.pending_id.as_deref(), Some("pending1"));
    assert_eq!(sent.draft, "");
    // The message is the only request: the session is not read first.
    assert_eq!(
        lines_after_connect(&core),
        ["POST /v1/sessions/conv_a/events"]
    );
    let posts = core.transport().writes();
    assert_eq!(
        body_json(&posts[0]),
        json!({"type": "message", "data": {"role": "user", "content": [
            {"type": "input_text", "text": " Exact draft\n"}
        ]}})
    );
    assert_eq!(header(&posts[0], "Authorization"), None);
    assert_eq!(header(&posts[0], "Cookie"), None);
    assert_eq!(header(&posts[0], "Content-Type"), Some("application/json"));
}

#[test]
fn reply_sends_text_alone_without_an_open_stream_and_keeps_the_composer() {
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}SubmitUsesRealMessageWireAndRetainsAcceptedQueueIdentity.jsonl"
    ));
    let core = connected(transport);
    core.update_composer("conv_a", "Unsent draft").unwrap();
    // A staged, unuploaded file would hold a composer send; the reply leaves it alone.
    let file = UploadFile::new("draft.txt", Some("text/plain"), b"draft".to_vec()).unwrap();
    core.add_attachment("conv_a", file).unwrap();
    let sent = block_on(core.send_reply("conv_a", " Exact draft\n")).unwrap();
    assert!(sent.submission.queued);
    assert_eq!(core.composer_text("conv_a").unwrap(), "Unsent draft");
    let posts = core.transport().writes();
    assert_eq!(
        body_json(&posts[posts.len() - 1]),
        json!({"type": "message", "data": {"role": "user", "content": [
            {"type": "input_text", "text": " Exact draft\n"}
        ]}})
    );
    assert_eq!(
        block_on(core.send_reply("conv_a", "  ")),
        Err(SessionError::EmptyMessage)
    );
    assert_eq!(
        lines_after_connect(&core),
        ["POST /v1/sessions/conv_a/events"]
    );
}

#[test]
fn send_requires_hydrated_live_stream_and_does_not_retry_uncertain_post() {
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}SendRequiresHydratedLiveStreamAndDoesNotRetryUncertainPOST.jsonl"
    ));
    let core = connected(transport);
    assert_eq!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::StreamNotReady)
    );
    assert_eq!(lines_after_connect(&core), Vec::<String>::new());
    assert_eq!(core.is_send_blocked("conv_a"), Ok(false));
    core.set_live_session("conv_a", true);
    assert!(matches!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert_eq!(core.transport().writes().len(), 1);
    // The uncertain send blocks the next one until the user reviews it; nothing is re-posted.
    assert!(matches!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::Ledger(_))
    ));
    assert_eq!(
        lines_after_connect(&core),
        ["POST /v1/sessions/conv_a/events"]
    );
    assert_eq!(core.acknowledge_uncertain_send("conv_a"), Ok(true));
    assert_eq!(core.is_send_blocked("conv_a"), Ok(false));
}

#[test]
fn denied_and_malformed_acknowledgements_are_not_success() {
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}DeniedAndMalformedAcknowledgementsAreNotSuccess.jsonl"
    ));
    let core = live(transport);
    assert_eq!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::MessageDenied { reason: None })
    );
    core.update_composer("conv_a", "Hello").unwrap();
    assert_eq!(core.composer_text("conv_a").unwrap(), "Hello");
    assert!(matches!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert_eq!(core.composer_text("conv_a").unwrap(), "Hello");
    assert_eq!(
        lines_after_connect(&core),
        ["POST /v1/sessions/conv_a/events"; 2]
    );
}

#[test]
fn interrupt_uses_interrupt_not_owner_stop_session() {
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}InterruptUsesInterruptNotOwnerStopSession.json"
    ));
    let core = connected(transport);
    // With no cached row and with one that allows edits, the interrupt is the only request.
    block_on(core.interrupt("conv_a")).unwrap();
    cache_row(&core, WRITABLE_ROW);
    block_on(core.interrupt("conv_a")).unwrap();
    assert_eq!(
        lines_after_connect(&core),
        ["POST /v1/sessions/conv_a/events"; 2]
    );
    assert_eq!(
        core.transport().write_bodies(),
        vec![json!({"type": "interrupt", "data": {}}); 2]
    );
    assert!(matches!(
        block_on(core.interrupt("a/b")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
}

#[test]
fn a_refused_send_or_interrupt_reads_as_the_removed_check_did() {
    let gone = SessionError::SessionNotFound {
        session_id: "conv_a".into(),
    };
    for (status, expected) in [(403, SessionError::ReadOnly), (404, gone)] {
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
        // A refusal is a definite answer: the next send is not held for review.
        assert_eq!(core.is_send_blocked("conv_a"), Ok(false));
        assert_eq!(
            block_on(core.send_reply("conv_a", "Hello")),
            Err(expected.clone())
        );
        assert_eq!(block_on(core.interrupt("conv_a")), Err(expected));
        assert_eq!(
            lines_after_connect(&core),
            ["POST /v1/sessions/conv_a/events"; 3]
        );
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

/// A `conv_a` with an uploaded file whose first message post fails below HTTP with `failure`.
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

const UPLOAD_THEN_SEND: [&str; 2] = [
    "POST /v1/sessions/conv_a/resources/files",
    "POST /v1/sessions/conv_a/events",
];

#[test]
fn a_send_that_made_no_connection_keeps_the_draft_and_the_next_one_goes_out() {
    let core = failing_send(never_connected());
    assert_eq!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::Transport(never_connected()))
    );
    assert_eq!(lines_after_connect(&core), UPLOAD_THEN_SEND);
    // Nothing was sent, so nothing waits for review: the text and the file are still the draft.
    assert_eq!(core.is_send_blocked("conv_a"), Ok(false));
    assert_eq!(core.composer_text("conv_a").unwrap(), "Hello");
    let draft = core.attachment_draft("conv_a").unwrap();
    assert!(matches!(
        draft.items()[0].state(),
        crate::attachments::UploadState::Uploaded(uploaded) if uploaded.id == "file_1"
    ));

    let sent = block_on(core.send_message("conv_a", "Hello")).unwrap();
    assert_eq!(sent.draft, "");
    assert_eq!(
        lines_after_connect(&core),
        [&UPLOAD_THEN_SEND[..], &UPLOAD_THEN_SEND[1..]].concat()
    );
    let body = body_json(core.transport().writes().last().unwrap());
    assert_eq!(body["data"]["content"][0]["file_id"], "file_1");
    assert!(!core.attachment_draft("conv_a").unwrap().has_attachments());
}

#[test]
fn a_send_that_got_no_answer_is_uncertain_and_holds_the_next_one() {
    let core = failing_send(timed_out());
    assert_eq!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::DeliveryUncertain {
            detail: timed_out().to_string()
        })
    );
    assert_eq!(core.is_send_blocked("conv_a"), Ok(true));
    // The file went with the unreviewed send, so its draft refuses the next one first.
    assert_eq!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::Draft(
            crate::attachments::DraftError::NotReady
        ))
    );
    assert_eq!(lines_after_connect(&core), UPLOAD_THEN_SEND);
    assert_eq!(core.composer_text("conv_a").unwrap(), "Hello");
}

#[test]
fn an_edit_a_stop_and_a_delete_tell_a_connection_never_made_from_an_answer_never_read() {
    let uncertain = SessionError::DeliveryUncertain {
        detail: timed_out().to_string(),
    };
    for (failure, expected) in [
        (
            never_connected(),
            SessionError::Transport(never_connected()),
        ),
        (timed_out(), uncertain),
    ] {
        let transport = RouteTransport::local();
        for (method, path) in [
            ("PATCH", "/v1/sessions/conv_a"),
            ("POST", "/v1/sessions/conv_a/events"),
            ("DELETE", "/v1/sessions/conv_a"),
        ] {
            transport.respond(Some(method), path, None, Reply::Fail(failure.clone()));
        }
        let core = live(transport);
        assert_eq!(
            block_on(core.edit_session("conv_a", SessionChange::Title("Renamed".into()))),
            Err(expected.clone())
        );
        assert_eq!(block_on(core.stop_session("conv_a")), Err(expected.clone()));
        assert_eq!(
            block_on(core.delete_session("conv_a")),
            Err(expected.clone())
        );
        // Each is its one request, and none of them holds the session's next message.
        let failed = [
            "PATCH /v1/sessions/conv_a",
            "POST /v1/sessions/conv_a/events",
            "DELETE /v1/sessions/conv_a",
        ];
        assert_eq!(lines_after_connect(&core), failed, "{expected:?}");
        assert_eq!(core.is_send_blocked("conv_a"), Ok(false));
        core.transport().respond(
            Some("POST"),
            "/v1/sessions/conv_a/events",
            None,
            Reply::json(200, r#"{"queued":true}"#),
        );
        block_on(core.send_message("conv_a", "Hello")).unwrap();
        assert_eq!(
            lines_after_connect(&core),
            [&failed[..], &failed[1..2]].concat()
        );
    }
}

#[test]
fn an_upload_that_made_no_connection_fails_the_file_and_can_be_tried_again() {
    let transport = upload_stub();
    transport.enqueue(
        "POST",
        "/v1/sessions/conv_a/resources/files",
        vec![Reply::Fail(never_connected())],
    );
    let core = live(transport);
    let item = core.add_attachment("conv_a", notes("plan.txt")).unwrap();
    assert_eq!(
        block_on(core.upload_attachment("conv_a", item, "boundary-1")),
        Err(SessionError::Transport(never_connected()))
    );
    let draft = core.attachment_draft("conv_a").unwrap();
    assert_eq!(
        draft.items()[0].state(),
        &crate::attachments::UploadState::Failed(crate::attachments::UploadError::Unreachable(
            never_connected()
        ))
    );
    // Nothing was stored, so the same file uploads on the next try.
    let uploaded = block_on(core.upload_attachment("conv_a", item, "boundary-1")).unwrap();
    assert_eq!(uploaded.id, "file_1");
    assert_eq!(
        lines_after_connect(&core),
        ["POST /v1/sessions/conv_a/resources/files"; 2]
    );
}

#[test]
fn an_archived_cached_row_refuses_a_send_without_a_request() {
    let core = live(RouteTransport::local());
    cache_row(
        &core,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"archived":true}"#,
    );
    assert_eq!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::Archived)
    );
    assert_eq!(lines_after_connect(&core), Vec::<String>::new());
}

#[test]
fn an_offline_host_the_row_cannot_say_is_wakeable_is_left_to_the_server() {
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
    // A list row never says whether the host can be woken, so the message goes out.
    cache_row(
        &core,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"host_id":"mac","host_online":false,"runner_online":false}"#,
    );
    assert!(matches!(
        block_on(core.send_message("conv_a", "Wake this session")),
        Err(SessionError::HostOffline { .. })
    ));
    assert_eq!(
        lines_after_connect(&core),
        ["POST /v1/sessions/conv_a/events"]
    );
}

#[test]
fn inventory_follows_later_page_and_watches_pending_session_outside_visible_page() {
    let transport = RouteTransport::local();
    let prefix =
        format!("{SESSIONS}InventoryFollowsLaterPageAndWatchesPendingSessionOutsideVisiblePage--");
    transport.load(&format!("{prefix}pages.jsonl"));
    transport.load(&format!("{prefix}conv-later.json"));
    transport.load(
        "items/LocalServerSessionClient--InventoryFollowsLaterPageAndWatchesPendingSessionOutsideVisiblePage--conv-later-items.json",
    );
    let core = connected(transport);
    let first_page: Vec<String> = (1..=50).map(|n| format!("conv_{n}")).collect();
    let visible = block_on(core.session_page(None, 50)).unwrap();
    assert_eq!(
        visible
            .sessions
            .iter()
            .map(|s| s.id.clone())
            .collect::<Vec<_>>(),
        first_page
    );
    assert!(
        visible
            .sessions
            .iter()
            .all(|s| s.status != SummaryStatus::NeedsResponse)
    );
    let inventory = block_on(core.session_inventory()).unwrap();
    let mut expected = first_page;
    expected.push("conv_later".into());
    assert_eq!(
        inventory.iter().map(|s| s.id.clone()).collect::<Vec<_>>(),
        expected
    );
    let pending: Vec<_> = inventory
        .iter()
        .filter(|s| s.status == SummaryStatus::NeedsResponse)
        .collect();
    assert_eq!(pending.len(), 1);
    assert_eq!(pending[0].id, "conv_later");
    assert!(pending[0].is_archived);

    let lists: Vec<_> = core
        .transport()
        .taken()
        .into_iter()
        .filter(|request| path_of(request) == "/v1/sessions")
        .collect();
    assert_eq!(lists.len(), 3);
    assert_eq!(query_value(&lists[1], "after"), None);
    assert_eq!(query_value(&lists[2], "after").as_deref(), Some("conv_50"));
    for request in &lists[1..] {
        assert_eq!(query_value(request, "limit").as_deref(), Some("500"));
        assert_eq!(query_value(request, "kind").as_deref(), Some("any"));
        assert_eq!(
            query_value(request, "include_archived").as_deref(),
            Some("true")
        );
        assert_eq!(query_value(request, "visibility").as_deref(), Some("all"));
    }

    let watch = WatchSet::new(inventory.iter().map(|s| s.id.clone())).unwrap();
    assert!(watch.contains("conv_later"));
    assert_eq!(watch.ids().len(), 51);
    let conversation = block_on(core.conversation_page(&pending[0].id, 50)).unwrap();
    assert_eq!(conversation.decisions.len(), 1);
    assert_eq!(conversation.decisions[0].id, "later_approval");
    assert_eq!(conversation.decisions[0].target_session_id, "conv_later");

    let recorder = record(&core);
    let frame = &super::test_support::fixture_lines(&format!("{prefix}ws.jsonl"))[0];
    let rows = frame["message"]["items"].as_array().unwrap().clone();
    let changed = core.apply_session_rows(rows).unwrap();
    assert_eq!(changed.len(), 1);
    assert_eq!(changed[0].id, "conv_later");
    assert_eq!(changed[0].status, SummaryStatus::Idle);
    let events = recorder.take();
    assert!(
        matches!(&events[0], ClientEvent::SessionsChanged { sessions } if sessions[0].id == "conv_later")
    );
    assert_eq!(events[1], ClientEvent::InventoryInvalidated);
}

/// A blocking HTTP/1.1 transport over a TCP socket, only for the opt-in live-server smoke test.
struct LoopbackTransport;

impl crate::http::HttpTransport for LoopbackTransport {
    fn send(
        &self,
        request: crate::http::HttpRequest,
    ) -> impl Future<Output = Result<crate::http::HttpResponse, TransportError>> {
        use std::io::{Read as _, Write as _};
        let result = (|| {
            let url = url::Url::parse(&request.url).map_err(|e| e.to_string())?;
            let address = format!(
                "{}:{}",
                url.host_str().unwrap_or_default(),
                url.port_or_known_default().unwrap_or(80)
            );
            let mut stream = std::net::TcpStream::connect(address).map_err(|e| e.to_string())?;
            let target = url.query().map_or_else(
                || url.path().to_owned(),
                |query| format!("{}?{query}", url.path()),
            );
            write!(
                stream,
                "{} {target} HTTP/1.1\r\nHost: {}\r\nAccept: application/json\r\nConnection: close\r\n\r\n",
                request.method,
                url.host_str().unwrap_or_default()
            )
            .map_err(|e| e.to_string())?;
            let mut raw = Vec::new();
            stream.read_to_end(&mut raw).map_err(|e| e.to_string())?;
            let text = String::from_utf8_lossy(&raw).into_owned();
            let (head, body) = text.split_once("\r\n\r\n").ok_or("no header end")?;
            let status = head
                .split(' ')
                .nth(1)
                .and_then(|status| status.parse().ok())
                .ok_or("no status")?;
            assert!(
                !head.to_ascii_lowercase().contains("transfer-encoding: chunked"),
                "the smoke transport does not decode chunked bodies"
            );
            Ok(crate::http::HttpResponse {
                status,
                headers: vec![crate::http::HttpHeader::new("Content-Type", "application/json")],
                body: body.as_bytes().to_vec(),
            })
        })()
        .map_err(|message: String| TransportError::Other { message });
        std::future::ready(result)
    }
}

#[test]
#[ignore = "needs a seeded local server; run with OMNI_LOCAL_API_TESTS=1"]
fn opt_in_local_server_fixture_smoke() {
    if std::env::var("OMNI_LOCAL_API_TESTS").as_deref() != Ok("1") {
        return;
    }
    let core = super::ClientCore::new(LoopbackTransport, super::test_support::DEBUG);
    let server = block_on(core.connect(
        crate::auth::endpoint::ServerEndpoint::new("http://127.0.0.1:6767").unwrap(),
        None,
        None,
    ))
    .unwrap();
    assert_eq!(server.user_id, "local");
    let mut page = block_on(core.session_page(None, 2)).unwrap();
    assert_eq!(page.sessions.len(), 2);
    let mut sessions = page.sessions.clone();
    let mut cursors = std::collections::BTreeSet::new();
    while let Some(after) = page.next_cursor.clone() {
        assert!(cursors.insert(after.clone()));
        page = block_on(core.session_page(Some(&after), 2)).unwrap();
        sessions.extend(page.sessions.clone());
    }
    assert!(sessions.len() >= 3);
    let fixture = "f1000000000000000000000000000001";
    assert_eq!(
        sessions.iter().find(|s| s.id == fixture).unwrap().title,
        "Local API validation"
    );
    let latest = block_on(core.conversation_page(fixture, 50)).unwrap();
    assert!(!latest.summary.is_read_only);
    assert_eq!(latest.decisions, []);
    let older = block_on(core.history_page(fixture, latest.next_cursor.as_deref(), 50)).unwrap();
    assert_eq!(older.next_cursor, None);
    let texts: Vec<String> = older
        .items
        .iter()
        .chain(&latest.items)
        .map(item_text)
        .collect();
    assert_eq!(
        texts,
        (1..=60)
            .map(|n| format!("Local API fixture message {n:02}."))
            .collect::<Vec<_>>()
    );
}

#[test]
fn reads_require_successful_connect() {
    let core = core(RouteTransport::local());
    assert_eq!(block_on(core.sessions()), Err(SessionError::NotConnected));
    assert_eq!(
        block_on(core.conversation_snapshot("conv_a")).unwrap_err(),
        SessionError::NotConnected
    );
    assert_eq!(
        block_on(core.history_page("conv_a", None, 50)),
        Err(SessionError::NotConnected)
    );
    assert_eq!(core.transport().taken(), []);
}

#[test]
fn session_pages_preserve_order_and_read_only_metadata() {
    let transport = RouteTransport::local();
    transport.load(&format!(
        "{SESSIONS}SessionPagesPreserveOrderAndReadOnlyMetadata--page1.json"
    ));
    let core = connected(transport);
    let page = block_on(core.session_page(Some("conv_before"), 2)).unwrap();
    let ids: Vec<&str> = page.sessions.iter().map(|s| s.id.as_str()).collect();
    assert_eq!(ids, ["conv_new", "conv_old"]);
    assert_eq!(page.next_cursor.as_deref(), Some("conv_old"));
    let (newest, oldest) = (&page.sessions[0], &page.sessions[1]);
    assert!(!newest.is_read_only);
    assert!(oldest.is_read_only);
    assert!(newest.is_pinned);
    assert_eq!(newest.status, SummaryStatus::Running);
    assert_eq!(newest.updated_at, 30);
    assert_eq!(newest.workspace, "/workspace");
    assert!(oldest.is_archived);
    assert_eq!(oldest.status, SummaryStatus::NeedsResponse);
    assert_eq!(oldest.title, "Untitled session");
    let request = core.transport().taken().pop().unwrap();
    for (name, value) in [
        ("order", "desc"),
        ("sort_by", "updated_at"),
        ("limit", "2"),
        ("after", "conv_before"),
        ("include_archived", "true"),
        ("visibility", "all"),
    ] {
        assert_eq!(
            query_value(&request, name).as_deref(),
            Some(value),
            "{name}"
        );
    }
}

#[test]
fn conversation_page_loads_metadata_and_latest_history_with_increasing_revisions() {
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
    assert_eq!(first.next_cursor.as_deref(), Some("msg_1"));
    assert_eq!(
        first.items.iter().map(item_text).collect::<Vec<_>>(),
        ["Ready"]
    );
    assert_eq!(first.summary.status, SummaryStatus::NeedsResponse);
    assert!(first.summary.is_read_only);
    assert_eq!(
        first
            .decisions
            .iter()
            .map(|d| d.id.as_str())
            .collect::<Vec<_>>(),
        ["pending_1"]
    );
    assert!(second.revision > first.revision);
    let snapshot_request = core
        .transport()
        .taken()
        .into_iter()
        .find(|request| path_of(request) == "/v1/sessions/conv_a")
        .unwrap();
    assert_eq!(
        query_value(&snapshot_request, "include_items").as_deref(),
        Some("false")
    );
}

#[test]
fn invalid_and_repeated_pagination_cursors_fail() {
    for envelope in envelopes(&format!(
        "{SESSIONS}InvalidAndRepeatedPaginationCursorsFail.jsonl"
    )) {
        let transport = RouteTransport::local();
        transport.respond(None, &envelope.path, None, envelope.reply.clone());
        let core = connected(transport);
        assert_eq!(
            block_on(core.session_page(Some("same"), 50)),
            Err(SessionError::InvalidPagination),
            "{envelope:?}"
        );
    }
}

#[test]
fn status_failures_and_redirect_responses_are_explicit() {
    for (status, expected) in [
        (301, SessionError::RedirectNotAllowed { status: 301 }),
        (302, SessionError::RedirectNotAllowed { status: 302 }),
        (401, SessionError::Unauthorized { reason: None }),
        (403, SessionError::Forbidden),
        (404, SessionError::HttpStatus { status: 404 }),
        (500, SessionError::HttpStatus { status: 500 }),
        (204, SessionError::HttpStatus { status: 204 }),
    ] {
        let transport = RouteTransport::local();
        transport.respond(None, "/v1/sessions", None, Reply::json(status, "{}"));
        let core = connected(transport);
        assert_eq!(block_on(core.sessions()), Err(expected), "{status}");
        assert_eq!(core.transport().taken().len(), 3);
    }
}

#[test]
fn response_from_different_url_is_rejected() {
    // Hosts never follow redirects (`HttpResponse` has no final URL), so a response "from a
    // different URL" can only reach the core as the redirect itself: rejected, not followed.
    let transport = RouteTransport::local();
    transport.respond(None, "/v1/sessions", None, Reply::json(307, "{}"));
    let core = connected(transport);
    assert_eq!(
        block_on(core.sessions()),
        Err(SessionError::RedirectNotAllowed { status: 307 })
    );
    assert_eq!(core.transport().taken().len(), 3);
}

#[test]
fn transport_failure_and_cancellation_are_distinct() {
    for (failure, expected) in [
        (
            TransportError::Offline {
                message: "cannotConnectToHost".into(),
            },
            SessionError::Transport(TransportError::Offline {
                message: "cannotConnectToHost".into(),
            }),
        ),
        (
            TransportError::Timeout {
                message: "timedOut".into(),
            },
            SessionError::Transport(TransportError::Timeout {
                message: "timedOut".into(),
            }),
        ),
        (TransportError::Cancelled, SessionError::Cancelled),
    ] {
        let transport = RouteTransport::local();
        transport.respond(None, "/v1/sessions", None, Reply::Fail(failure));
        let core = connected(transport);
        assert_eq!(block_on(core.sessions()), Err(expected));
        assert!(
            core.is_connected(),
            "a transport failure keeps the connection"
        );
    }
    // Connect keeps the kinds too.
    let transport = RouteTransport::local();
    transport.respond(
        None,
        "/v1/info",
        None,
        Reply::Fail(TransportError::Cancelled),
    );
    let core = core(transport);
    assert_eq!(
        block_on(core.connect(
            crate::auth::endpoint::ServerEndpoint::new("http://127.0.0.1:6767").unwrap(),
            None,
            None
        )),
        Err(SessionError::Cancelled)
    );
}

#[test]
fn authentication_loss_revokes_read_access_until_reconnected() {
    let transport = RouteTransport::local();
    transport.respond(None, "/v1/sessions", None, Reply::json(401, "{}"));
    let core = connected(transport);
    let recorder = record(&core);
    assert_eq!(
        block_on(core.sessions()),
        Err(SessionError::Unauthorized { reason: None })
    );
    assert_eq!(block_on(core.sessions()), Err(SessionError::NotConnected));
    assert_eq!(core.transport().taken().len(), 3);
    assert_eq!(
        recorder.take(),
        vec![ClientEvent::ConnectionChanged { connected: false }]
    );
    core.transport()
        .ok("/v1/sessions", r#"{"data":[],"has_more":false}"#);
    block_on(core.reconnect()).unwrap();
    assert_eq!(block_on(core.sessions()), Ok(Vec::new()));
}

#[test]
fn invalid_identifiers_and_limits_never_make_resource_requests() {
    let core = connected(RouteTransport::local());
    for id in ["", "../info", "a/b", "a?token=x", "a#fragment"] {
        assert!(
            matches!(
                block_on(core.conversation_snapshot(id)),
                Err(SessionError::InvalidIdentifier { .. })
            ),
            "{id:?}"
        );
    }
    for limit in [0, 1001] {
        let expected = SessionError::InvalidPageLimit { limit };
        assert_eq!(
            block_on(core.session_page(None, limit)),
            Err(expected.clone())
        );
        assert_eq!(
            block_on(core.history_page("conv_a", None, limit)),
            Err(expected.clone())
        );
        assert_eq!(
            block_on(core.conversation_page("conv_a", limit)).unwrap_err(),
            expected
        );
    }
    assert_eq!(
        block_on(core.session_page(Some(""), 50)),
        Err(SessionError::InvalidPagination)
    );
    assert_eq!(core.transport().taken().len(), 2);
}

#[test]
fn read_only_permission_prevents_mutation_requests() {
    let fixture = format!("{SESSIONS}ReadOnlyPermissionPreventsMutationRequests.json");
    let transport = RouteTransport::local();
    transport.load(&fixture);
    let core = live(transport);
    // The view-only row is what refuses; only a decision answer reads the session.
    let Reply::Response { body, .. } = &envelopes(&fixture)[0].reply else {
        panic!("expected a response");
    };
    cache_row(&core, body);
    assert_eq!(
        block_on(core.send_message("conv_a", "Hello")),
        Err(SessionError::ReadOnly)
    );
    let file = UploadFile::new("draft.txt", Some("text/plain"), b"draft".to_vec()).unwrap();
    let item = core.add_attachment("conv_a", file).unwrap();
    assert_eq!(
        block_on(core.upload_attachment("conv_a", item, "boundary-1")),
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
    assert_eq!(
        block_on(core.edit_session(
            "conv_a",
            SessionChange::Archived {
                archived: true,
                delete_worktree: false
            }
        )),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(
        block_on(core.edit_session("conv_a", SessionChange::Project(None))),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(lines_after_connect(&core), ["GET /v1/sessions/conv_a"]);
    // Creation needs a host and an agent; an empty selection never posts.
    assert!(matches!(
        block_on(core.create_session(&crate::creation::CreationSelection::default(), "New")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
    assert_eq!(core.transport().writes(), []);
}

#[test]
fn disconnect_discards_in_flight_inventory() {
    let transport = RouteTransport::with_prefix(MOUNT, false);
    let path = format!("{MOUNT}/v1/sessions");
    transport.load("sessions/HostedServerAuthentication--DisconnectDiscardsInFlightInventory.json");
    let gate = transport.gate("GET", &path);
    let core = connected_hosted(transport);
    let mut operation = pin!(core.sessions());
    assert!(still_pending(operation.as_mut()));
    assert!(
        core.transport()
            .lines()
            .last()
            .unwrap()
            .ends_with("/v1/sessions")
    );
    core.disconnect();
    gate.open();
    assert_eq!(block_on(operation), Err(SessionError::NotConnected));
    assert_eq!(core.cached_summaries(), []);
    let sessions_request = core.transport().taken().pop().unwrap();
    assert_eq!(
        header(&sessions_request, "Authorization"),
        Some(format!("Bearer {}", super::test_support::TOKEN).as_str())
    );
}

#[test]
fn connected_host_and_wakeable_host_allow_stopped_runner_submissions() {
    let all = envelopes(
        "sessions/SessionExecutionReadiness--ConnectedHostAndWakeableHostAllowStoppedRunnerSubmissions.jsonl",
    );
    for pair in all.chunks(2) {
        let transport = RouteTransport::local();
        transport.respond(None, &pair[0].path, None, pair[0].reply.clone());
        transport.respond(
            None,
            "/v1/sessions/conv_a/items",
            None,
            Reply::json(200, r#"{"data":[],"has_more":false}"#),
        );
        transport.respond(Some("POST"), &pair[1].path, None, pair[1].reply.clone());
        let core = live(transport);
        // Opening the session caches the row a send is checked against.
        block_on(core.conversation_snapshot("conv_a")).unwrap();
        let sent = block_on(core.send_message("conv_a", "Wake this session")).unwrap();
        assert!(sent.submission.queued);
        assert_eq!(
            lines_after_connect(&core),
            [
                "GET /v1/sessions/conv_a",
                "GET /v1/sessions/conv_a/items",
                "POST /v1/sessions/conv_a/events"
            ]
        );
        let writes = core.transport().writes();
        assert_eq!(Some(body_json(&writes[0])), pair[1].body);
    }
}

#[test]
fn a_message_to_a_session_whose_sandbox_is_starting_is_the_servers_to_hold() {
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
    // No runner and no host, which alone would refuse the message without a request.
    let sent = block_on(core.send_message("conv_a", "While it starts")).unwrap();
    assert!(sent.submission.queued);
}

#[test]
fn unavailable_session_never_posts_text_or_attachment_message() {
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
        // Opening the session caches the row that refuses, so no later request is made.
        block_on(core.conversation_snapshot("conv_a")).unwrap();
        let Reply::Response { body, .. } = &envelope.reply else {
            panic!("expected a response");
        };
        let fields: Value = serde_json::from_str(body).unwrap();
        let reason = super::sessions::test_support::summary_of(&fields, None, true)
            .configuration
            .unwrap()
            .execution_unavailable_reason()
            .unwrap()
            .to_owned();
        let expected = SessionError::ExecutionUnavailable { reason };
        assert_eq!(
            block_on(core.send_message("conv_a", "Keep this draft")),
            Err(expected.clone())
        );
        let file = UploadFile::new("draft.txt", Some("text/plain"), b"draft".to_vec()).unwrap();
        let item = core.add_attachment("conv_a", file).unwrap();
        assert_eq!(
            block_on(core.upload_attachment("conv_a", item, "boundary-1")),
            Err(expected.clone())
        );
        assert_eq!(
            block_on(core.send_message("conv_a", "Keep this draft")),
            Err(SessionError::Draft(
                crate::attachments::DraftError::NotReady
            ))
        );
        assert_eq!(
            lines_after_connect(&core),
            ["GET /v1/sessions/conv_a", "GET /v1/sessions/conv_a/items"]
        );
    }
}

#[test]
fn hosted_requests_carry_bearer_and_never_a_cookie() {
    let transport = RouteTransport::with_prefix(MOUNT, false);
    transport.ok(
        &format!("{MOUNT}/v1/sessions"),
        r#"{"data":[],"has_more":false}"#,
    );
    let core = connected_hosted(transport);
    block_on(core.sessions()).unwrap();
    for request in core.transport().taken() {
        assert!(header(&request, "Authorization").is_some());
        assert_eq!(header(&request, "Cookie"), None);
    }
}

#[test]
fn edits_trim_titles_pin_with_a_stamp_and_publish_the_acknowledgement() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("PATCH"),
        "/v1/sessions/conv_a",
        None,
        Reply::json(
            200,
            r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"title":"Renamed","labels":{"omnigent.pinned":"42"}}"#,
        ),
    );
    let core = connected(transport);
    let recorder = record(&core);
    assert_eq!(core.cached_summary("conv_a"), None);
    let renamed =
        block_on(core.edit_session("conv_a", SessionChange::Title("  Renamed  ".into()))).unwrap();
    assert_eq!(renamed.title, "Renamed");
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
    assert_eq!(
        core.transport().write_bodies(),
        vec![
            json!({"title": "Renamed"}),
            json!({"labels": {"omnigent.pinned": "42"}}),
            json!({"labels": {"omnigent.pinned": ""}}),
        ]
    );
    for title in [" \n ".to_owned(), "x".repeat(121)] {
        assert_eq!(
            block_on(core.edit_session("conv_a", SessionChange::Title(title))),
            Err(SessionError::InvalidTitle)
        );
    }
    // One request per edit, with no cached row and then with the acknowledged one.
    assert_eq!(lines_after_connect(&core), ["PATCH /v1/sessions/conv_a"; 3]);
    assert_eq!(core.cached_summary("conv_a").unwrap().title, "Renamed");
    assert!(recorder
        .take()
        .iter()
        .any(|event| matches!(event, ClientEvent::SessionsChanged { sessions } if sessions[0].title == "Renamed")));
}

#[test]
fn archive_asks_for_worktree_removal_only_when_archiving() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("PATCH"),
        "/v1/sessions/conv_a",
        None,
        Reply::json(200, WRITABLE_ROW),
    );
    let core = connected(transport);
    for (archived, delete_worktree) in [(true, true), (true, false), (false, true)] {
        block_on(core.edit_session(
            "conv_a",
            SessionChange::Archived {
                archived,
                delete_worktree,
            },
        ))
        .unwrap();
    }
    assert_eq!(
        core.transport().write_bodies(),
        vec![
            json!({"archived": true, "delete_worktree": true}),
            json!({"archived": true}),
            json!({"archived": false}),
        ]
    );
    assert_eq!(lines_after_connect(&core), ["PATCH /v1/sessions/conv_a"; 3]);
}

/// One change of each permission tier: rename (edit), pin (view), archive and file (owner).
fn tiered_changes() -> [(i64, SessionChange); 4] {
    [
        (2, SessionChange::Title("Renamed".into())),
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
    ]
}

#[test]
fn an_edit_below_its_tier_on_the_cached_row_is_refused_without_a_request() {
    for (needed, change) in tiered_changes() {
        let row = |level: i64| {
            format!(
                r#"{{"id":"conv_a","status":"idle","created_at":1,"permission_level":{level}}}"#
            )
        };
        let transport = RouteTransport::local();
        transport.respond(
            Some("PATCH"),
            "/v1/sessions/conv_a",
            None,
            Reply::json(200, row(needed)),
        );
        let core = connected(transport);
        cache_row(&core, &row(needed - 1));
        assert_eq!(
            block_on(core.edit_session("conv_a", change.clone())),
            Err(SessionError::ReadOnly)
        );
        assert_eq!(lines_after_connect(&core), Vec::<String>::new());
        // The same change at its tier is one request.
        cache_row(&core, &row(needed));
        block_on(core.edit_session("conv_a", change)).unwrap();
        assert_eq!(lines_after_connect(&core), ["PATCH /v1/sessions/conv_a"]);
    }
}

#[test]
fn a_refused_edit_reads_as_the_removed_check_did() {
    let gone = SessionError::SessionNotFound {
        session_id: "conv_a".into(),
    };
    for (status, expected) in [(403, SessionError::ReadOnly), (404, gone)] {
        let transport = RouteTransport::local();
        transport.respond(
            Some("PATCH"),
            "/v1/sessions/conv_a",
            None,
            Reply::json(status, r#"{"detail":"no"}"#),
        );
        let core = connected(transport);
        for (_, change) in tiered_changes() {
            assert_eq!(
                block_on(core.edit_session("conv_a", change)),
                Err(expected.clone())
            );
        }
        assert_eq!(lines_after_connect(&core), ["PATCH /v1/sessions/conv_a"; 4]);
        assert_eq!(core.cached_summary("conv_a"), None);
    }
}

#[test]
fn filing_into_a_project_that_is_gone_keeps_the_servers_explanation() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("PATCH"),
        "/v1/sessions/conv_a",
        None,
        Reply::json(404, r#"{"detail":"Project not found"}"#),
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.edit_session("conv_a", SessionChange::Project(Some("p1".into())))),
        Err(SessionError::Rejected {
            status: 404,
            message: "Project not found".into()
        })
    );
    // The server's `403` is still the permission the caller lacks.
    core.transport().respond(
        Some("PATCH"),
        "/v1/sessions/conv_a",
        None,
        Reply::json(403, "{}"),
    );
    assert_eq!(
        block_on(core.edit_session("conv_a", SessionChange::Project(Some("p1".into())))),
        Err(SessionError::ReadOnly)
    );
}

#[test]
fn a_rotated_bearer_signs_later_requests_without_reconnecting() {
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
    assert_eq!(
        requests.len(),
        before + 1,
        "no identity re-confirmation: {:?}",
        core.transport().lines()
    );
    assert_eq!(
        header(&requests[before], "Authorization"),
        Some("Bearer renewed-token")
    );
    assert!(core.is_connected());
    assert!(core.is_live_session("conv_a"));
    assert!(
        !recorder
            .take()
            .iter()
            .any(|event| matches!(event, ClientEvent::ConnectionChanged { .. }))
    );
    assert!(matches!(
        core.rotate_bearer(crate::auth::SecretString::new("not a token")),
        Err(SessionError::Auth(_))
    ));
    core.disconnect();
    assert_eq!(
        core.rotate_bearer(crate::auth::SecretString::new("later")),
        Err(SessionError::NotConnected)
    );
}

#[test]
fn declared_terminal_names_come_from_the_session_agent() {
    let agent = "/v1/sessions/conv_a/agent";
    for (body, expected) in [
        (
            r#"{"id":"agent_1","terminals":["zsh","bash","fish"]}"#,
            Ok(Some(vec![
                "zsh".to_owned(),
                "bash".to_owned(),
                "fish".to_owned(),
            ])),
        ),
        (r#"{"id":"agent_1","terminals":[]}"#, Ok(Some(Vec::new()))),
        // An older server that does not report them.
        (r#"{"id":"agent_1"}"#, Ok(None)),
        (
            r#"{"id":"agent_1","terminals":["zsh",""]}"#,
            Err(SessionError::MalformedResponse {
                detail: format!("{agent}: `terminals` is not a list of terminal names"),
            }),
        ),
    ] {
        let transport = RouteTransport::local();
        transport.ok(agent, body);
        let core = connected(transport);
        assert_eq!(
            block_on(core.declared_terminal_names("conv_a")),
            expected,
            "{body}"
        );
    }
    let transport = RouteTransport::local();
    transport.respond(None, agent, None, Reply::json(404, "{}"));
    let core = connected(transport);
    assert_eq!(
        block_on(core.declared_terminal_names("conv_a")),
        Err(SessionError::SessionNotFound {
            session_id: "conv_a".into()
        })
    );
    assert!(matches!(
        block_on(core.declared_terminal_names("a/b")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
}

fn notes(name: &str) -> UploadFile {
    UploadFile::new(name, Some("text/plain"), b"notes".to_vec()).unwrap()
}

/// A `conv_a` that accepts messages and file uploads.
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

#[test]
fn a_staged_upload_goes_out_with_the_message_and_leaves_the_composer() {
    let core = live(upload_stub());
    let item = core.add_attachment("conv_a", notes("plan.txt")).unwrap();
    block_on(core.upload_attachment("conv_a", item, "boundary-1")).unwrap();
    block_on(core.send_message("conv_a", "with a file")).unwrap();
    // The upload and the message are each one request.
    assert_eq!(
        lines_after_connect(&core),
        [
            "POST /v1/sessions/conv_a/resources/files",
            "POST /v1/sessions/conv_a/events"
        ]
    );
    let body = body_json(core.transport().writes().last().unwrap());
    assert_eq!(
        body["data"]["content"][0],
        json!({"type": "input_file", "file_id": "file_1", "filename": "plan.txt"})
    );
    assert!(!core.attachment_draft("conv_a").unwrap().has_attachments());
}

#[test]
fn a_staged_file_can_be_removed_and_removing_it_twice_is_refused() {
    let core = live(upload_stub());
    let item = core.add_attachment("conv_a", notes("plan.txt")).unwrap();
    core.remove_attachment("conv_a", item).unwrap();
    assert!(!core.attachment_draft("conv_a").unwrap().has_attachments());
    assert_eq!(
        core.remove_attachment("conv_a", item),
        Err(SessionError::Draft(
            crate::attachments::DraftError::UnknownItem
        ))
    );
    let disconnected = core_with_no_connection();
    assert_eq!(
        disconnected.remove_attachment("conv_a", item),
        Err(SessionError::NotConnected)
    );
}

fn core_with_no_connection() -> crate::ClientCore<RouteTransport> {
    core(RouteTransport::local())
}

#[test]
fn a_skill_cannot_carry_staged_files() {
    let core = live(upload_stub());
    let item = core.add_attachment("conv_a", notes("plan.txt")).unwrap();
    block_on(core.upload_attachment("conv_a", item, "boundary-1")).unwrap();
    assert_eq!(
        block_on(core.send_command("conv_a", "", super::events::SendPayload::Compact)),
        Err(SessionError::Draft(
            crate::attachments::DraftError::NotReady
        ))
    );
    assert_eq!(
        core.transport()
            .writes()
            .iter()
            .filter(|request| path_of(request).ends_with("/events"))
            .count(),
        0
    );
}

#[test]
fn the_first_upload_of_a_new_session_needs_no_live_stream() {
    let core = connected(upload_stub());
    let item = core.add_attachment("conv_a", notes("plan.txt")).unwrap();
    assert_eq!(
        block_on(core.upload_attachment("conv_a", item, "boundary-1")),
        Err(SessionError::StreamNotReady)
    );
    let uploaded = block_on(core.upload_first_attachment("conv_a", item, "boundary-1")).unwrap();
    assert_eq!(uploaded.id, "file_1");
}

#[test]
fn an_upload_whose_body_contains_the_boundary_fails_and_marks_the_item() {
    let core = live(upload_stub());
    let file = UploadFile::new("a.txt", Some("text/plain"), b"x--boundary-1y".to_vec()).unwrap();
    let item = core.add_attachment("conv_a", file).unwrap();
    assert_eq!(
        block_on(core.upload_attachment("conv_a", item, "boundary-1")),
        Err(SessionError::Upload(
            crate::attachments::UploadError::BoundaryInBody
        ))
    );
    assert!(
        core.transport()
            .writes()
            .iter()
            .all(|request| !path_of(request).ends_with("/resources/files"))
    );
    // A new boundary is a fresh attempt for the same item.
    assert!(block_on(core.upload_attachment("conv_a", item, "boundary-2")).is_ok());
}

#[test]
fn a_hosted_upload_carries_the_bearer_and_a_401_ends_the_connection() {
    let transport = RouteTransport::with_prefix(MOUNT, false);
    transport.respond(
        Some("POST"),
        &format!("{MOUNT}/v1/sessions/conv_a/resources/files"),
        None,
        Reply::json(401, "{}"),
    );
    let core = connected_hosted(transport);
    core.set_live_session("conv_a", true);
    let item = core.add_attachment("conv_a", notes("plan.txt")).unwrap();
    let result = block_on(core.upload_attachment("conv_a", item, "boundary-1"));
    assert_eq!(
        result,
        Err(SessionError::Upload(
            crate::attachments::UploadError::Unauthorized
        ))
    );
    let requests = core.transport().taken();
    let upload = requests
        .iter()
        .find(|request| path_of(request).ends_with("/resources/files"))
        .unwrap();
    assert_eq!(
        header(upload, "Authorization"),
        Some(format!("Bearer {}", super::test_support::TOKEN).as_str())
    );
    assert!(matches!(
        block_on(core.send_message("conv_a", "still here?")),
        Err(SessionError::NotConnected | SessionError::Unauthorized { .. })
    ));
}

#[test]
fn a_refused_upload_reads_as_the_removed_check_did() {
    let gone = SessionError::SessionNotFound {
        session_id: "conv_a".into(),
    };
    for (status, expected) in [(403, SessionError::ReadOnly), (404, gone)] {
        let transport = RouteTransport::local();
        transport.respond(
            Some("POST"),
            "/v1/sessions/conv_a/resources/files",
            None,
            Reply::json(status, "{}"),
        );
        let core = live(transport);
        let item = core.add_attachment("conv_a", notes("plan.txt")).unwrap();
        assert_eq!(
            block_on(core.upload_attachment("conv_a", item, "boundary-1")),
            Err(expected)
        );
        assert_eq!(
            lines_after_connect(&core),
            ["POST /v1/sessions/conv_a/resources/files"]
        );
    }
}

#[test]
fn a_disconnect_during_an_upload_makes_its_outcome_uncertain() {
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
fn an_unreadable_acknowledgement_is_an_uncertain_delivery() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("POST"),
        "/v1/sessions/conv_a/events",
        None,
        Reply::json(202, "not json"),
    );
    let core = live(transport);
    assert!(matches!(
        block_on(core.send_message("conv_a", "hello")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
}

#[test]
fn a_decision_that_is_gone_is_reported_and_a_mirrored_one_posts_to_its_child() {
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
    // Each answer reads the session once for its card; the child is not read at all.
    let read = "GET /v1/sessions/conv_a".to_owned();
    let answered = vec![read.clone(), read.clone(), format!("POST {resolve}")];
    assert_eq!(lines_after_connect(&core), answered);

    // The server's refusal of the answer names the child the answer went to.
    let gone = SessionError::SessionNotFound {
        session_id: "child1".into(),
    };
    for (status, expected) in [(403, SessionError::ReadOnly), (404, gone)] {
        core.transport()
            .respond(Some("POST"), resolve, None, Reply::json(status, "{}"));
        assert_eq!(
            block_on(core.resolve_decision("conv_a", "ask1", &DecisionResponse::Approve)),
            Err(expected)
        );
    }
    let refusal = vec![read.clone(), format!("POST {resolve}")];
    let refused = [answered, refusal.clone(), refusal].concat();
    assert_eq!(lines_after_connect(&core), refused);

    // A child whose cached row is read-only is refused after the read, with no answer sent.
    cache_row(
        &core,
        r#"{"id":"child1","status":"idle","created_at":1,"permission_level":1}"#,
    );
    assert_eq!(
        block_on(core.resolve_decision("conv_a", "ask1", &DecisionResponse::Approve)),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(lines_after_connect(&core), [refused, vec![read]].concat());
}

#[test]
fn an_invalidation_during_a_read_repeats_it_and_a_session_closed_meanwhile_drops_it() {
    let changes = "/v1/sessions/conv_a/resources/environments/default/changes";
    let transport = RouteTransport::local();
    transport.writable_session("[]");
    transport.ok(changes, r#"{"data":[{"path":"a.rs","status":"modified"}]}"#);
    let gate = transport.gate("GET", changes);
    let core = live(transport);
    let recorder = record(&core);
    let mut first = pin!(core.invalidate_changed_files("conv_a", "default"));
    assert!(still_pending(first.as_mut()));
    // The second invalidation joins the read in flight rather than starting another.
    block_on(core.invalidate_changed_files("conv_a", "default"));
    let reads = || {
        core.transport()
            .taken()
            .iter()
            .filter(|request| path_of(request) == changes)
            .count()
    };
    assert_eq!(reads(), 1);
    gate.open();
    block_on(first);
    assert_eq!(reads(), 2, "the read repeats once for the invalidation");
    assert_eq!(
        recorder.take().len(),
        1,
        "only the fresh answer is published"
    );

    let closing = RouteTransport::local();
    closing.ok(changes, r#"{"data":[]}"#);
    let gate = closing.gate("GET", changes);
    let core = live(closing);
    let recorder = record(&core);
    let mut read = pin!(core.invalidate_changed_files("conv_a", "default"));
    assert!(still_pending(read.as_mut()));
    core.set_live_session("conv_a", false);
    gate.open();
    block_on(read);
    assert_eq!(recorder.take(), []);
}

#[test]
fn a_malformed_changes_body_reads_as_unavailable() {
    let changes = "/v1/sessions/conv_a/resources/environments/default/changes";
    let transport = RouteTransport::local();
    transport.ok(changes, "[7]");
    let core = live(transport);
    let recorder = record(&core);
    block_on(core.invalidate_changed_files("conv_a", "default"));
    let events = recorder.take();
    assert!(matches!(
        events.as_slice(),
        [ClientEvent::ChangedFiles {
            update: ChangedFilesUpdate::Unavailable(_),
            ..
        }]
    ));
}

#[test]
fn a_disconnect_during_connecting_wins() {
    let transport = RouteTransport::local();
    let gate = transport.gate("GET", "/v1/info");
    let core = core(transport);
    let endpoint = crate::auth::endpoint::ServerEndpoint::new(super::test_support::LOCAL).unwrap();
    let mut connecting = pin!(core.connect(endpoint, None, None));
    assert!(still_pending(connecting.as_mut()));
    core.disconnect();
    gate.open();
    assert_eq!(
        block_on(connecting).map(|_| ()),
        Err(SessionError::NotConnected)
    );
    assert!(!core.is_connected());
}

#[test]
fn listeners_and_ids_report_themselves_without_their_callbacks() {
    let core = core(RouteTransport::local());
    assert!(core.config().allows_insecure_http);
    assert_eq!(super::SubscriptionId(7).get(), 7);
    let listed = format!("{:?}", super::Listeners::default());
    assert!(listed.contains("count: 0"), "{listed}");
}

#[test]
fn errors_say_whether_delivery_is_uncertain_and_whether_to_sign_in() {
    use crate::attachments::{UploadError, UploadUncertainty};
    use crate::auth::errors::HostedAuthError;
    use crate::ledger::SubmissionOutcome;

    let transport_error = TransportError::Offline {
        message: "gone".to_owned(),
    };
    assert_eq!(
        SessionError::Upload(UploadError::Uncertain(UploadUncertainty::Transport(
            transport_error.clone()
        )))
        .submission_outcome(),
        SubmissionOutcome::Uncertain
    );
    assert_eq!(
        SessionError::from(HostedAuthError::Transport(transport_error.clone())),
        SessionError::Transport(transport_error)
    );
    assert_eq!(
        SessionError::from(HostedAuthError::Forbidden),
        SessionError::Auth(HostedAuthError::Forbidden)
    );
    assert!(SessionError::NotConnected.requires_sign_in());
    assert!(SessionError::Auth(HostedAuthError::IdentityMismatch).requires_sign_in());
    assert!(!SessionError::Cancelled.requires_sign_in());
}

#[test]
fn a_missing_session_and_an_unreadable_history_page_read_differently() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        "/v1/sessions/conv_a/items",
        vec![Reply::json(404, "{}"), Reply::json(200, "not json")],
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.history_page("conv_a", None, 10)).map(|_| ()),
        Err(SessionError::SessionNotFound {
            session_id: "conv_a".to_owned()
        })
    );
    assert!(matches!(
        block_on(core.history_page("conv_a", None, 10)),
        Err(SessionError::MalformedResponse { detail }) if detail.contains("/items")
    ));
}

#[test]
fn an_upload_to_a_databricks_workspace_names_its_org() {
    let transport = upload_stub();
    transport.ok(
        "/v1/info",
        r#"{"single_user":false,"accounts_enabled":false,"login_url":"/auth/login"}"#,
    );
    let core = core(transport);
    let workspace = format!(
        "https://w.cloud.{}/?o=123",
        crate::auth::testing::WORKSPACE_DOMAIN
    );
    let workspace = crate::auth::endpoint::ServerEndpoint::new(&workspace).unwrap();
    block_on(core.connect(
        workspace,
        Some(crate::auth::SecretString::new("workspace-token")),
        None,
    ))
    .unwrap();
    core.set_live_session("conv_a", true);
    let item = core.add_attachment("conv_a", notes("plan.txt")).unwrap();
    block_on(core.upload_attachment("conv_a", item, "boundary-1")).unwrap();
    let writes = core.transport().writes();
    let upload = writes.last().unwrap();
    assert!(
        upload.headers.iter().any(
            |header| header.name.eq_ignore_ascii_case("X-Databricks-Org-Id")
                && header.value == "123"
        ),
        "{:?}",
        upload.headers
    );
}

#[test]
fn connecting_again_while_connected_reports_the_old_connection_ended() {
    let core = connected(RouteTransport::local());
    let recorder = record(&core);
    let endpoint = crate::auth::endpoint::ServerEndpoint::new(super::test_support::LOCAL).unwrap();
    block_on(core.connect(endpoint, None, None)).unwrap();
    let changes: Vec<bool> = recorder
        .take()
        .iter()
        .filter_map(|event| match event {
            ClientEvent::ConnectionChanged { connected } => Some(*connected),
            _ => None,
        })
        .collect();
    assert_eq!(changes.first(), Some(&false), "{changes:?}");
}

#[test]
fn server_info_shares_overlap_and_reads_later_flag_changes() {
    let core = connected(RouteTransport::local());
    let mut expected_requests = 0;
    for (body, offered) in [
        (
            r#"{"remote_browser":true,"session_event_types":["clear"]}"#,
            true,
        ),
        (
            r#"{"remote_browser":false,"session_event_types":["clear"]}"#,
            false,
        ),
        (r#"{"session_event_types":["clear"]}"#, false),
    ] {
        core.transport().ok("/v1/info", body);
        let gate = core.transport().gate("GET", "/v1/info");
        let mut remote = pin!(core.remote_browsers_offered());
        let mut commands = pin!(core.slash_options());
        let mut second_tab = pin!(core.remote_browsers_offered());
        assert!(still_pending(remote.as_mut()));
        assert!(still_pending(commands.as_mut()));
        assert!(still_pending(second_tab.as_mut()));
        expected_requests += 1;
        assert_eq!(lines_after_connect(&core).len(), expected_requests);
        gate.open();
        assert_eq!(block_on(remote), Ok(offered));
        core.transport().ok("/v1/info", "{}");
        assert!(!block_on(core.remote_browsers_offered()).unwrap());
        expected_requests += 1;
        assert!(block_on(commands).unwrap().server_clears);
        assert_eq!(block_on(second_tab), Ok(offered));
        assert_eq!(lines_after_connect(&core).len(), expected_requests);
    }
}

#[test]
fn server_info_explicit_refresh_starts_a_new_read_for_later_feature_consumers() {
    let core = connected(RouteTransport::local());
    core.transport()
        .ok("/v1/info", r#"{"remote_browser":true}"#);
    let gate = core.transport().gate("GET", "/v1/info");
    let mut previous = pin!(core.remote_browsers_offered());
    assert!(still_pending(previous.as_mut()));
    core.transport().ok("/v1/info", "{}");
    let mut refresh = pin!(core.server_pages_and_branding());
    let mut current = pin!(core.remote_browsers_offered());
    assert!(still_pending(refresh.as_mut()));
    assert!(still_pending(current.as_mut()));
    assert_eq!(lines_after_connect(&core), ["GET /v1/info"; 2]);
    gate.open();
    assert_eq!(block_on(previous), Ok(true));
    assert!(block_on(refresh).is_ok());
    assert_eq!(block_on(current), Ok(false));
}

#[test]
fn server_info_cancelled_reader_and_transient_failure_allow_retry() {
    let core = connected(RouteTransport::local());
    let gate = core.transport().gate("GET", "/v1/info");
    let mut abandoned = Box::pin(core.remote_browsers_offered());
    let mut commands = pin!(core.slash_options());
    assert!(still_pending(abandoned.as_mut()));
    assert!(still_pending(commands.as_mut()));
    drop(abandoned);
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(503, "{}")]);
    assert!(still_pending(commands.as_mut()));
    let mut retrying_tab = pin!(core.remote_browsers_offered());
    assert!(still_pending(retrying_tab.as_mut()));
    assert_eq!(lines_after_connect(&core), ["GET /v1/info"; 2]);
    gate.open();
    assert_eq!(
        block_on(commands),
        Err(SessionError::HttpStatus { status: 503 })
    );
    assert_eq!(
        block_on(retrying_tab),
        Err(SessionError::HttpStatus { status: 503 })
    );
    core.transport()
        .ok("/v1/info", r#"{"remote_browser":true}"#);
    assert_eq!(block_on(core.remote_browsers_offered()), Ok(true));
    assert_eq!(lines_after_connect(&core), ["GET /v1/info"; 3]);
}

#[test]
fn server_info_drops_a_previous_bearer_and_server_even_if_its_waiters_resume_late() {
    let core = connected_hosted(RouteTransport::with_prefix(MOUNT, false));
    let path = format!("{MOUNT}/v1/info");
    let gate = core.transport().gate("GET", &path);
    core.transport()
        .enqueue("GET", &path, vec![Reply::json(401, "{}")]);
    let mut expired = pin!(core.remote_browsers_offered());
    let mut old_waiter = pin!(core.remote_browsers_offered());
    assert!(still_pending(expired.as_mut()));
    assert!(still_pending(old_waiter.as_mut()));
    core.rotate_bearer(crate::auth::SecretString::new("renewed-token"))
        .unwrap();
    core.transport().ok(&path, r#"{"remote_browser":true}"#);
    let mut renewed = pin!(core.remote_browsers_offered());
    assert!(still_pending(renewed.as_mut()));
    assert_eq!(
        header(core.transport().taken().last().unwrap(), "Authorization"),
        Some("Bearer renewed-token")
    );
    gate.open();
    assert_eq!(block_on(renewed), Ok(true));
    assert_eq!(block_on(expired), Err(SessionError::NotConnected));
    assert_eq!(block_on(old_waiter), Err(SessionError::NotConnected));
    assert!(core.is_connected());

    let gate = core.transport().gate("GET", &path);
    let mut previous = pin!(core.remote_browsers_offered());
    let mut previous_waiter = pin!(core.remote_browsers_offered());
    assert!(still_pending(previous.as_mut()));
    assert!(still_pending(previous_waiter.as_mut()));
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
    assert_eq!(block_on(previous_waiter), Err(SessionError::NotConnected));
}
