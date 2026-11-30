//! Queued messages: the composer's files held for them, and their sends.

use futures::executor::block_on;
use omnigent_protocol::FromWire;
use serde_json::json;

use super::test_support::{Reply, RouteTransport, body_json, lines_after_connect, live};
use super::{SessionError, lock};
use crate::attachments::{DraftError, DraftKey, UploadFile};
use crate::ledger::SubmissionOutcome;

const UPLOAD: &str = "/v1/sessions/conv_a/resources/files";

fn transport() -> RouteTransport {
    let transport = RouteTransport::local();
    transport.ok("/v1/sessions/conv_a/events", r#"{"queued":true}"#);
    transport.respond(
        Some("POST"),
        UPLOAD,
        None,
        Reply::json(201, r#"{"id":"file_1","session_id":"conv_a"}"#),
    );
    transport
}

fn file(name: &str) -> UploadFile {
    UploadFile::new(name, Some("text/plain"), b"notes".to_vec()).unwrap()
}

#[test]
fn a_queued_message_sends_its_held_files_and_leaves_the_draft_alone() {
    let core = live(transport());
    let item = core.add_attachment("conv_a", file("plan.txt")).unwrap();
    block_on(core.upload_attachment("conv_a", item, "boundary")).unwrap();
    let (hold, held_items) = core.hold_attachments("conv_a").unwrap().unwrap();
    assert_eq!(held_items.len(), 1);
    assert!(!core.attachment_draft("conv_a").unwrap().has_attachments());
    // A file staged after queueing stays in the composer.
    core.add_attachment("conv_a", file("later.txt")).unwrap();
    core.update_composer("conv_a", "still typing").unwrap();
    let paths = ["src/lib.rs".to_owned()];
    let sent = block_on(core.send_queued_message("conv_a", "then this", Some(hold), None, &paths))
        .unwrap();
    assert_eq!(sent.draft, "still typing");
    assert_eq!(
        lines_after_connect(&core),
        [
            "POST /v1/sessions/conv_a/resources/files",
            "POST /v1/sessions/conv_a/events"
        ]
    );
    let body = body_json(core.transport().writes().last().unwrap());
    assert_eq!(
        body["data"]["content"],
        json!([
            {"type": "input_file", "file_id": "file_1", "filename": "plan.txt"},
            {"type": "input_text", "text": "[Attached: src/lib.rs]\n\nthen this"},
        ])
    );
    assert_eq!(core.attachment_draft("conv_a").unwrap().items().len(), 1);
    assert_eq!(
        core.discard_held_attachments("conv_a", hold),
        Err(SessionError::Draft(DraftError::UnknownItem))
    );
}

#[test]
fn files_alone_are_a_queued_message_and_can_go_back_to_the_composer() {
    let core = live(transport());
    assert_eq!(core.hold_attachments("conv_a"), Ok(None));
    let item = core.add_attachment("conv_a", file("plan.txt")).unwrap();
    assert_eq!(
        core.hold_attachments("conv_a"),
        Err(SessionError::Draft(DraftError::NotReady))
    );
    block_on(core.upload_attachment("conv_a", item, "boundary")).unwrap();
    let (hold, _) = core.hold_attachments("conv_a").unwrap().unwrap();
    core.restore_held_attachments("conv_a", hold).unwrap();
    assert_eq!(core.attachment_draft("conv_a").unwrap().items().len(), 1);
    let (hold, _) = core.hold_attachments("conv_a").unwrap().unwrap();
    block_on(core.send_queued_message("conv_a", "", Some(hold), None, &[])).unwrap();
    let body = body_json(core.transport().writes().last().unwrap());
    assert_eq!(body["data"]["content"].as_array().unwrap().len(), 1);
    assert!(matches!(
        block_on(core.send_queued_message("conv_a", " ", None, None, &[])),
        Err(SessionError::EmptyMessage)
    ));
}

/// No public path has a files send in flight without its ledger entry, so this seeds one: a
/// capture that fails after the ledger began must not leave the session unable to send.
#[test]
fn a_held_send_that_cannot_capture_its_files_leaves_nothing_in_flight() {
    let core = live(transport());
    let item = core.add_attachment("conv_a", file("plan.txt")).unwrap();
    block_on(core.upload_attachment("conv_a", item, "boundary")).unwrap();
    let (hold, _) = core.hold_attachments("conv_a").unwrap().unwrap();
    let writes_before = core.transport().writes().len();
    let stuck = {
        let mut state = lock(&core.state);
        let key = DraftKey::new(state.scope().unwrap(), "conv_a");
        state.drafts.begin_submission(&key).unwrap()
    };
    assert_eq!(
        block_on(core.send_queued_message("conv_a", "then this", Some(hold), None, &[])),
        Err(SessionError::Draft(DraftError::NotReady))
    );
    assert_eq!(core.transport().writes().len(), writes_before);
    lock(&core.state)
        .drafts
        .finish_submission(&stuck, SubmissionOutcome::Rejected)
        .unwrap();
    block_on(core.send_queued_message("conv_a", "then this", Some(hold), None, &[])).unwrap();
    assert_eq!(core.transport().writes().len(), writes_before + 1);
}

const FIRST_SEND_ID: &str = "00000000000000ab0000000000000000";

#[test]
fn lost_ack_recovers_from_history_or_the_exact_pending_input_without_reposting() {
    // The same UUIDv5 as the server's make_pending_id for conv_a and FIRST_SEND_ID.
    let pending_id = "pending_d5e557684f805598a99f791edaa2d87f";
    for mode in ["message", "terminal", "queued"] {
        let queued = mode == "queued";
        let transport = RouteTransport::local();
        let mut snapshot =
            json!({"id":"conv_a","status":"idle","created_at":1,"permission_level":4});
        let items = if queued {
            snapshot["pending_inputs"] = json!([{"pending_id": pending_id, "content":"hello"}]);
            json!([])
        } else if mode == "terminal" {
            json!([{"id":"native-record","type":"terminal_command","data":{"kind":"input","input":"hello","submission":{"pending_id":pending_id}}}])
        } else {
            json!([{"id":"native-record","type":"message","data":{"role":"user","content":"hello","input_stable_id":FIRST_SEND_ID}}])
        };
        transport
            .ok("/v1/sessions/conv_a/events", "truncated")
            .ok("/v1/sessions/conv_a", snapshot.to_string())
            .ok(
                "/v1/sessions/conv_a/items",
                json!({"data":items,"has_more":false}).to_string(),
            );
        let core = live(transport).with_submission_seed(0xab);
        let sent = block_on(core.send_message("conv_a", "hello")).unwrap();
        assert_eq!(sent.submission.queued, queued);
        assert_eq!(
            sent.submission.pending_id.as_deref(),
            queued.then_some(pending_id)
        );
        assert_eq!(
            sent.submission.item_id.as_deref(),
            (!queued).then_some("native-record")
        );
        assert!(!core.is_send_blocked("conv_a").unwrap());
        let writes = core.transport().writes();
        assert_eq!(writes.len(), 1);
        assert_eq!(body_json(&writes[0])["data"]["stable_id"], FIRST_SEND_ID);
    }
}

#[test]
fn lost_ack_needs_an_exact_receipt_in_its_own_session() {
    let transport = RouteTransport::local();
    transport.ok("/v1/sessions/conv_a/events", "truncated")
        .ok("/v1/sessions/conv_a", json!({"id":"conv_a","status":"idle","created_at":1,"permission_level":4}).to_string())
        .ok("/v1/sessions/conv_a/items", json!({"data":[{"id":"another","type":"message","data":{"role":"user","content":"hello"}}],"has_more":false}).to_string());
    let core = live(transport).with_submission_seed(0xab);
    assert!(matches!(
        block_on(core.send_message("conv_a", "hello")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    let event = omnigent_protocol::events::ServerStreamEvent::from_value(json!({
        "type":"session.input.consumed","data":{"type":"message","item_id":"native-record",
        "cleared_pending_id":"pending_d5e557684f805598a99f791edaa2d87f","data":{"role":"user","content":"hello"}}
    })).unwrap();
    core.record_stream_event("conv_b", &event);
    assert!(!core.confirm_received_send("conv_a"));
    core.record_stream_event("conv_a", &event);
    assert!(core.confirm_received_send("conv_a"));
    assert!(!core.confirm_received_send("conv_a"));
    assert_eq!(core.transport().writes().len(), 1);
}

#[test]
fn identical_shell_commands_across_reconnect_settle_only_the_matching_draft() {
    let snapshot = json!({"id":"conv_a","status":"idle","created_at":1,"permission_level":4});
    let earlier = json!({"kind":"input","input":"pwd","submission":{"stable_id":"earlier-send"}});
    let external = json!({"kind":"input","input":"pwd","submission":{}});
    let legacy = json!({"kind":"input","input":"pwd"});
    let matched = json!({"kind":"input","input":"pwd","submission":{"stable_id":FIRST_SEND_ID}});
    for during_reconnect in [true, false] {
        let command = |id: &str, data: &serde_json::Value| json!({"id":id,"type":"terminal_command","data":data});
        let mut history = vec![
            command("previous", &earlier),
            command("manual", &external),
            command("legacy", &legacy),
        ];
        if during_reconnect {
            history.push(command("current", &matched));
        }
        let transport = RouteTransport::local();
        transport
            .ok("/v1/sessions/conv_a/events", "truncated")
            .ok("/v1/sessions/conv_a", snapshot.to_string())
            .ok(
                "/v1/sessions/conv_a/items",
                json!({"data":history,"has_more":false}).to_string(),
            );
        let core = live(transport).with_submission_seed(0xab);
        let result = block_on(core.send_message("conv_a", "!pwd"));
        if during_reconnect {
            assert_eq!(
                result.unwrap().submission.item_id.as_deref(),
                Some("current")
            );
        } else {
            assert!(matches!(
                result,
                Err(SessionError::DeliveryUncertain { .. })
            ));
            for (id, data) in [
                ("previous", &earlier),
                ("manual", &external),
                ("current", &matched),
            ] {
                let event = omnigent_protocol::events::ServerStreamEvent::from_value(json!({
                    "type":"session.input.consumed",
                    "data":{"type":"terminal_command","item_id":id,"data":data}
                }))
                .unwrap();
                core.record_stream_event("conv_a", &event);
                assert_eq!(core.confirm_received_send("conv_a"), id == "current");
            }
        }
        assert!(!core.is_send_blocked("conv_a").unwrap());
        assert_eq!(core.transport().writes().len(), 1);
    }
}

#[test]
fn concurrent_composers_reuse_the_protocol_but_read_each_sessions_live_modes() {
    const INFO: &str =
        r#"{"single_user":true,"accounts_enabled":false,"session_event_types":["queue_message"]}"#;
    const A: &str = "/v1/sessions/conv_a/native_submission_modes";
    const B: &str = "/v1/sessions/conv_b/native_submission_modes";
    let transport = transport();
    transport.ok("/v1/info", INFO);
    transport.ok(A, r#"{"acknowledged_by":"harness","modes":["steer"]}"#);
    transport.ok(B, r#"{"acknowledged_by":"harness","modes":["queue"]}"#);
    let core = live(transport);
    let gate = core.transport().gate("GET", A);
    let mut first = Box::pin(core.native_submission_modes("conv_a"));
    assert!(super::test_support::still_pending(first.as_mut()));
    assert_eq!(
        block_on(core.native_submission_modes("conv_b")),
        Ok((true, false))
    );
    gate.open();
    assert_eq!(block_on(first), Ok((false, true)));
    assert_eq!(
        lines_after_connect(&core),
        [format!("GET {A}"), format!("GET {B}")]
    );

    core.transport()
        .enqueue("GET", A, vec![Reply::json(503, "{}")]);
    assert!(block_on(core.native_submission_modes("conv_a")).is_err());
    core.transport()
        .ok(A, r#"{"acknowledged_by":"harness","modes":[]}"#);
    assert_eq!(
        block_on(core.native_submission_modes("conv_a")),
        Ok((false, false))
    );
}

#[test]
fn native_modes_follow_the_session_even_when_server_info_lags() {
    const OLD: &str = r#"{"single_user":true,"accounts_enabled":false}"#;
    const NEW: &str =
        r#"{"single_user":true,"accounts_enabled":false,"session_event_types":["queue_message"]}"#;
    let core = live(transport());
    let mode = "/v1/sessions/conv_a/native_submission_modes";
    core.transport()
        .ok(mode, r#"{"acknowledged_by":"harness","modes":["queue"]}"#);
    let gate = core.transport().gate("GET", "/v1/info");
    let mut stale = Box::pin(core.server_pages());
    assert!(super::test_support::still_pending(stale.as_mut()));
    core.transport().ok("/v1/info", NEW);
    let mut current = Box::pin(core.server_pages());
    assert!(super::test_support::still_pending(current.as_mut()));
    gate.open();
    block_on(current).unwrap();
    block_on(stale).unwrap();
    assert_eq!(
        block_on(core.native_submission_modes("conv_a")),
        Ok((true, false))
    );
    core.transport().ok("/v1/info", OLD);
    block_on(core.reconnect()).unwrap();
    assert_eq!(
        block_on(core.native_submission_modes("conv_a")),
        Ok((true, false))
    );
    core.transport()
        .respond(Some("GET"), mode, None, Reply::json(404, "{}"));
    assert_eq!(
        block_on(core.native_submission_modes("conv_a")),
        Ok((false, false))
    );
    core.disconnect();
    assert!(matches!(
        block_on(core.native_submission_modes("conv_a")),
        Err(SessionError::NotConnected)
    ));
}

#[test]
fn native_modes_and_explicit_message_preserve_ordering_intent() {
    const MODES: &str = "/v1/sessions/conv_a/native_submission_modes";
    let old = transport();
    old.respond(Some("GET"), MODES, None, Reply::json(404, "{}"));
    assert_eq!(
        block_on(live(old).native_submission_modes("conv_a")).unwrap(),
        (false, false)
    );
    let current = transport();
    current.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"session_event_types":["queue_message","steer_message"]}"#);
    current.ok(
        MODES,
        r#"{"acknowledged_by":"harness","modes":["queue","steer"]}"#,
    );
    let core = live(current);
    assert_eq!(
        block_on(core.native_submission_modes("conv_a")).unwrap(),
        (true, true)
    );
    core.transport().ok(MODES, r#"{"modes":["queue","steer"]}"#);
    assert_eq!(
        block_on(core.native_submission_modes("conv_a")).unwrap(),
        (false, false)
    );
    core.transport().ok(
        "/v1/sessions/conv_a/events",
        r#"{"queued":true,"acknowledged_by":"harness"}"#,
    );
    for (queue_after_turn, kind) in [(true, "queue_message"), (false, "steer_message")] {
        let item = core.add_attachment("conv_a", file("plan.txt")).unwrap();
        block_on(core.upload_attachment("conv_a", item, "boundary")).unwrap();
        let (hold, _) = core.hold_attachments("conv_a").unwrap().unwrap();
        block_on(core.submit_native_message(
            "conv_a",
            "follow up",
            Some(hold),
            None,
            &["README.md".into()],
            queue_after_turn,
        ))
        .unwrap();
        let body = body_json(core.transport().writes().last().unwrap());
        assert_eq!(body["type"], kind);
        assert_eq!(body["data"]["content"][0]["file_id"], "file_1");
        assert_eq!(
            body["data"]["content"][1]["text"],
            "[Attached: README.md]\n\nfollow up"
        );
    }
}

#[test]
fn native_submission_stays_uncertain_when_a_server_loses_its_harness_receipt() {
    for receipt in [
        r#"{"queued":true}"#,
        r#"{"queued":true,"acknowledged_by":"runner"}"#,
        r#"{"queued":false,"acknowledged_by":"harness"}"#,
    ] {
        let transport = transport();
        transport.ok("/v1/sessions/conv_a/events", receipt);
        let core = live(transport);
        let result = block_on(core.submit_native_message("conv_a", "draft", None, None, &[], true));
        assert!(matches!(
            result,
            Err(SessionError::DeliveryUncertain { .. })
        ));
        assert!(core.is_send_blocked("conv_a").unwrap());
        assert_eq!(core.transport().writes().len(), 1);
    }
}

const EVENT_ROUTE: &str = "/v1/sessions/conv_a/events";
const HARNESS_RECEIPT: &str = r#"{"queued":true,"acknowledged_by":"harness"}"#;

#[test]
fn reviewed_native_retry_posts_the_same_id_and_original_mode_even_after_the_turn_ends() {
    for (queued, kind) in [(true, "queue_message"), (false, "steer_message")] {
        let transport = transport();
        transport
            .writable_session("[]")
            .ok(EVENT_ROUTE, HARNESS_RECEIPT);
        transport.enqueue("POST", EVENT_ROUTE, vec![Reply::json(504, "{}")]);
        let core = live(transport).with_submission_seed(0xab);
        let send = || core.submit_native_message("conv_a", "follow up", None, None, &[], queued);
        assert!(matches!(
            block_on(send()),
            Err(SessionError::DeliveryUncertain { .. })
        ));
        assert_eq!(core.acknowledge_uncertain_send("conv_a"), Ok(true));

        // A temporary offline gate on the retry leaves its original identity intact.
        core.set_live_session("conv_a", false);
        assert_eq!(
            block_on(core.send_message("conv_a", "follow up")),
            Err(SessionError::StreamNotReady)
        );
        core.set_live_session("conv_a", true);
        assert!(
            block_on(core.send_message("conv_a", "follow up"))
                .unwrap()
                .submission
                .queued
        );
        block_on(send()).unwrap();

        let bodies = core.transport().write_bodies();
        assert_eq!(bodies.len(), 3);
        assert_eq!(bodies[0]["type"], kind);
        assert_eq!(bodies[0]["data"]["stable_id"], FIRST_SEND_ID);
        assert_eq!(bodies[0], bodies[1]);
        assert_eq!(bodies[2]["type"], kind);
        assert_ne!(
            bodies[1]["data"]["stable_id"],
            bodies[2]["data"]["stable_id"]
        );
    }
}

#[test]
fn reviewed_native_retry_compares_text_paths_and_uploaded_file_refs_across_holds() {
    for edit in ["unchanged", "text", "path", "file"] {
        let transport = transport();
        transport
            .writable_session("[]")
            .ok(EVENT_ROUTE, HARNESS_RECEIPT);
        transport.enqueue("POST", EVENT_ROUTE, vec![Reply::json(504, "{}")]);
        let core = live(transport).with_submission_seed(0xab);
        let staged = core.add_attachment("conv_a", file("notes.txt")).unwrap();
        block_on(core.upload_attachment("conv_a", staged, "boundary")).unwrap();
        let (hold, _) = core.hold_attachments("conv_a").unwrap().unwrap();
        let paths = ["README.md".to_string()];
        let first =
            block_on(core.submit_native_message("conv_a", "draft", Some(hold), None, &paths, true));
        assert!(matches!(first, Err(SessionError::DeliveryUncertain { .. })));
        assert_eq!(core.acknowledge_uncertain_send("conv_a"), Ok(true));
        core.restore_held_attachments("conv_a", hold).unwrap();
        if edit == "file" {
            core.remove_attachment("conv_a", staged).unwrap();
            core.transport().respond(
                Some("POST"),
                UPLOAD,
                None,
                Reply::json(201, r#"{"id":"file_2","session_id":"conv_a"}"#),
            );
            let replaced = core.add_attachment("conv_a", file("notes.txt")).unwrap();
            block_on(core.upload_attachment("conv_a", replaced, "boundary")).unwrap();
        }
        let text = if edit == "text" { "edited" } else { "draft" };
        let paths = if edit == "path" {
            ["LICENSE".to_string()]
        } else {
            paths
        };
        block_on(core.send_message_mentioning("conv_a", text, None, &paths)).unwrap();
        let bodies: Vec<_> = core
            .transport()
            .writes()
            .iter()
            .filter(|post| post.url.ends_with(EVENT_ROUTE))
            .map(body_json)
            .collect();
        assert_eq!(bodies.len(), 2);
        if edit == "unchanged" {
            assert_eq!(bodies[0], bodies[1]);
        } else {
            assert_eq!(bodies[1]["type"], "message");
            assert_ne!(
                bodies[0]["data"]["stable_id"],
                bodies[1]["data"]["stable_id"]
            );
        }
        assert!(!core.attachment_draft("conv_a").unwrap().has_attachments());
    }
}

#[test]
fn reviewed_native_retry_accepts_a_late_consumed_receipt_but_a_pending_row_is_inconclusive() {
    let transport = transport();
    transport
        .writable_session("[]")
        .ok(EVENT_ROUTE, HARNESS_RECEIPT);
    transport.ok("/v1/sessions/conv_a", json!({
        "id":"conv_a","status":"idle","created_at":1,"permission_level":4,
        "pending_inputs":[{"pending_id":"pending_d5e557684f805598a99f791edaa2d87f","content":"hello"}]
    }).to_string());
    transport.enqueue("POST", EVENT_ROUTE, vec![Reply::json(504, "{}")]);
    let core = live(transport).with_submission_seed(0xab);
    let result = block_on(core.submit_native_message("conv_a", "hello", None, None, &[], true));
    assert!(matches!(
        result,
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert_eq!(core.acknowledge_uncertain_send("conv_a"), Ok(true));
    let event = omnigent_protocol::events::ServerStreamEvent::from_value(json!({
        "type":"session.input.consumed","data":{"type":"message","item_id":"observed",
            "data":{"role":"user","content":"hello","input_stable_id":FIRST_SEND_ID}}
    }))
    .unwrap();
    core.record_stream_event("conv_a", &event);
    assert_eq!(
        block_on(core.send_message("conv_a", "hello"))
            .unwrap()
            .submission
            .item_id
            .as_deref(),
        Some("observed")
    );
    assert_eq!(core.transport().writes().len(), 1);
    block_on(core.send_message("conv_a", "hello")).unwrap();
    let bodies = core.transport().write_bodies();
    assert_eq!(bodies.len(), 2);
    assert_eq!(bodies[1]["type"], "message");
    assert_ne!(bodies[1]["data"]["stable_id"], FIRST_SEND_ID);
}

#[test]
fn reviewed_native_retry_is_scoped_to_the_original_account_server_and_session() {
    use super::test_support::{TOKEN, core};
    use crate::auth::SecretString;
    use crate::auth::endpoint::ServerEndpoint;

    let transport = RouteTransport::with_prefix("", false);
    transport
        .writable_session("[]")
        .ok(EVENT_ROUTE, HARNESS_RECEIPT);
    transport.ok("/v1/sessions/conv_b/events", HARNESS_RECEIPT);
    transport.enqueue("POST", EVENT_ROUTE, vec![Reply::json(504, "{}")]);
    let core = core(transport).with_submission_seed(0xab);
    let connect = |url, user| {
        core.disconnect();
        core.transport().ok(
            "/v1/me",
            json!({"user_id":user,"is_admin":true}).to_string(),
        );
        block_on(core.connect(
            ServerEndpoint::new(url).unwrap(),
            Some(SecretString::new(TOKEN)),
            None,
        ))
        .unwrap();
        core.set_live_session("conv_a", true);
        core.set_live_session("conv_b", true);
    };
    connect("https://one.example", "first");
    assert!(
        block_on(core.submit_native_message("conv_a", "same", None, None, &[], false)).is_err()
    );
    assert_eq!(core.acknowledge_uncertain_send("conv_a"), Ok(true));
    block_on(core.send_message("conv_b", "same")).unwrap();
    let previous_epoch = lock(&core.state).epoch;
    connect("https://one.example", "second");
    // A captured request can cross an account switch before it reaches the HTTP transport.
    assert_eq!(
        block_on(core.post_message(
            "conv_a",
            "same",
            &super::events::SendPayload::NativeMessage {
                queue_after_turn: false,
                preamble: String::new(),
            },
            &[],
            true,
            Some((FIRST_SEND_ID, previous_epoch)),
        )),
        Err(SessionError::NotConnected)
    );
    block_on(core.send_message("conv_a", "same")).unwrap();
    connect("https://two.example", "first");
    block_on(core.send_message("conv_a", "same")).unwrap();
    connect("https://one.example", "first");
    block_on(core.send_message("conv_a", "same")).unwrap();

    let bodies = core.transport().write_bodies();
    assert_eq!(bodies.len(), 5);
    assert_eq!(bodies[0], bodies[4]);
    for separate in &bodies[1..4] {
        assert_eq!(separate["type"], "message");
        assert_ne!(separate["data"]["stable_id"], FIRST_SEND_ID);
    }
}

#[test]
fn legacy_pending_receipts_are_visible_without_an_unconfirmed_start_action() {
    let transport = RouteTransport::local();
    let path = "/v1/sessions/conv_a/native_queue";
    transport.respond(Some("GET"), path, None, Reply::json(404, "{}"));
    transport.ok(
        "/v1/sessions/conv_a",
        r#"{"pending_inputs":[{"pending_id":"p1","content":"follow up"}]}"#,
    );
    let core = live(transport);
    let queue = block_on(core.harness_queue("conv_a")).unwrap().unwrap();
    assert_eq!(queue.scope, "pending");
    assert_eq!(queue.items.len(), 1);
    assert_eq!(queue.items[0].id, "p1");
    assert_eq!(queue.items[0].text, "follow up");
    assert_eq!(queue.items[0].action, None);
    core.transport()
        .ok("/v1/sessions/conv_a/native_queue/stale", "{}");
    assert!(matches!(
        block_on(core.start_harness_queue("conv_a", "stale")),
        Err(SessionError::MalformedResponse { .. })
    ));
}
