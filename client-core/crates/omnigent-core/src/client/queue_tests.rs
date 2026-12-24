//! Queued messages: held composer files, lost-ack recovery, native submission modes, and reviewed
//! retries.

use futures::executor::block_on;
use omnigent_protocol::FromWire;
use omnigent_protocol::events::ServerStreamEvent;
use serde_json::{Value, json};

use super::events::SendPayload;
use super::test_support::{
    Reply, RouteTransport, TOKEN, body_json, core as make_core, lines_after_connect, live,
    still_pending,
};
use super::{SessionError, lock};
use crate::attachments::{DraftError, DraftKey, UploadFile};
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::ledger::SubmissionOutcome;

const UPLOAD: &str = "/v1/sessions/conv_a/resources/files";
const EVENT_ROUTE: &str = "/v1/sessions/conv_a/events";
const FIRST_SEND_ID: &str = "00000000000000ab0000000000000000";
const HARNESS_RECEIPT: &str = r#"{"queued":true,"acknowledged_by":"harness"}"#;

fn transport() -> RouteTransport {
    let transport = RouteTransport::local();
    transport.ok(EVENT_ROUTE, r#"{"queued":true}"#).respond(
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
fn queued_message_holds_restores_and_sends_files_preserving_draft() {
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
    let (hold, staged) = core.hold_attachments("conv_a").unwrap().unwrap();
    assert!(staged.len() == 1 && !core.attachment_draft("conv_a").unwrap().has_attachments());
    let later = core.add_attachment("conv_a", file("later.txt")).unwrap();
    core.update_composer("conv_a", "still typing").unwrap();

    let sent = block_on(core.send_queued_message(
        "conv_a",
        "then this",
        Some(hold),
        None,
        &["src/lib.rs".into()],
    ))
    .unwrap();
    assert_eq!(sent.draft, "still typing");
    assert_eq!(
        lines_after_connect(&core),
        [format!("POST {UPLOAD}"), format!("POST {EVENT_ROUTE}")]
    );
    assert_eq!(
        body_json(core.transport().writes().last().unwrap())["data"]["content"],
        json!([{"type": "input_file", "file_id": "file_1", "filename": "plan.txt"}, {"type": "input_text", "text": "[Attached: src/lib.rs]\n\nthen this"}])
    );
    assert_eq!(
        core.discard_held_attachments("conv_a", hold),
        Err(SessionError::Draft(DraftError::UnknownItem))
    );

    block_on(core.upload_attachment("conv_a", later, "boundary")).unwrap();
    let (files_only, _) = core.hold_attachments("conv_a").unwrap().unwrap();
    block_on(core.send_queued_message("conv_a", "", Some(files_only), None, &[])).unwrap();
    assert_eq!(
        body_json(core.transport().writes().last().unwrap())["data"]["content"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        block_on(core.send_queued_message("conv_a", " ", None, None, &[])),
        Err(SessionError::EmptyMessage)
    );
}

#[test]
fn held_send_failure_to_capture_leaves_nothing_in_flight() {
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
        block_on(core.send_queued_message("conv_a", "then", Some(hold), None, &[])),
        Err(SessionError::Draft(DraftError::NotReady))
    );
    assert_eq!(core.transport().writes().len(), writes_before);
    lock(&core.state)
        .drafts
        .finish_submission(&stuck, SubmissionOutcome::Rejected)
        .unwrap();
    block_on(core.send_queued_message("conv_a", "then", Some(hold), None, &[])).unwrap();
    assert_eq!(core.transport().writes().len(), writes_before + 1);
}

#[test]
fn lost_ack_recovers_exact_history_pending_or_stream_receipt() {
    let pending_id = "pending_d5e557684f805598a99f791edaa2d87f";
    for mode in ["message", "terminal", "queued"] {
        let queued = mode == "queued";
        let t = RouteTransport::local();
        let mut snap = json!({"id":"conv_a","status":"idle","created_at":1,"permission_level":4});
        let items = if queued {
            snap["pending_inputs"] = json!([{"pending_id": pending_id, "content": "hello"}]);
            json!([])
        } else if mode == "terminal" {
            json!([{"id":"native-record","type":"terminal_command","data":{"kind":"input","input":"hello","submission":{"pending_id":pending_id}}}])
        } else {
            json!([{"id":"native-record","type":"message","data":{"role":"user","content":"hello","input_stable_id":FIRST_SEND_ID}}])
        };
        t.ok(EVENT_ROUTE, "truncated")
            .ok("/v1/sessions/conv_a", snap.to_string())
            .ok(
                "/v1/sessions/conv_a/items",
                json!({"data": items, "has_more": false}).to_string(),
            );
        let core = live(t).with_submission_seed(0xab);
        let sent = block_on(core.send_message("conv_a", "hello")).unwrap();
        assert_eq!(
            (
                sent.submission.queued,
                sent.submission.pending_id.as_deref(),
                sent.submission.item_id.as_deref()
            ),
            (
                queued,
                queued.then_some(pending_id),
                (!queued).then_some("native-record")
            )
        );
        assert!(!core.is_send_blocked("conv_a").unwrap() && core.transport().writes().len() == 1);
        assert_eq!(
            body_json(&core.transport().writes()[0])["data"]["stable_id"],
            FIRST_SEND_ID
        );
    }

    let t = RouteTransport::local();
    t.ok(EVENT_ROUTE, "truncated")
        .ok("/v1/sessions/conv_a", r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4}"#)
        .ok("/v1/sessions/conv_a/items", r#"{"data":[{"id":"another","type":"message","data":{"role":"user","content":"hello"}}],"has_more":false}"#);
    let core = live(t).with_submission_seed(0xab);
    assert!(matches!(
        block_on(core.send_message("conv_a", "hello")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    let event = ServerStreamEvent::from_value(json!({"type":"session.input.consumed","data":{"type":"message","item_id":"native-record","cleared_pending_id":pending_id,"data":{"role":"user","content":"hello"}}})).unwrap();
    core.record_stream_event("conv_b", &event);
    assert!(!core.confirm_received_send("conv_a"));
    core.record_stream_event("conv_a", &event);
    assert!(core.confirm_received_send("conv_a") && !core.confirm_received_send("conv_a"));
}

#[test]
fn identical_shell_commands_settle_only_matching_stable_id() {
    let earlier = json!({"kind":"input","input":"pwd","submission":{"stable_id":"earlier-send"}});
    let external = json!({"kind":"input","input":"pwd","submission":{}});
    let matched = json!({"kind":"input","input":"pwd","submission":{"stable_id":FIRST_SEND_ID}});
    let cmd = |id: &str, data: &Value| json!({"id": id, "type": "terminal_command", "data": data});

    for during_reconnect in [true, false] {
        let mut history = vec![cmd("previous", &earlier), cmd("manual", &external)];
        if during_reconnect {
            history.push(cmd("current", &matched));
        }
        let t = RouteTransport::local();
        t.ok(EVENT_ROUTE, "truncated")
            .ok(
                "/v1/sessions/conv_a",
                r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4}"#,
            )
            .ok(
                "/v1/sessions/conv_a/items",
                json!({"data": history, "has_more": false}).to_string(),
            );
        let core = live(t).with_submission_seed(0xab);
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
                let event = ServerStreamEvent::from_value(json!({"type":"session.input.consumed","data":{"type":"terminal_command","item_id":id,"data":data}})).unwrap();
                core.record_stream_event("conv_a", &event);
                assert_eq!(core.confirm_received_send("conv_a"), id == "current");
            }
        }
        assert!(!core.is_send_blocked("conv_a").unwrap() && core.transport().writes().len() == 1);
    }
}

#[test]
fn native_submission_modes_handle_concurrency_lagging_info_and_errors() {
    const OLD: &str = r#"{"single_user":true,"accounts_enabled":false}"#;
    const NEW: &str = r#"{"single_user":true,"accounts_enabled":false,"session_event_types":["queue_message","steer_message"]}"#;
    const A: &str = "/v1/sessions/conv_a/native_submission_modes";
    const B: &str = "/v1/sessions/conv_b/native_submission_modes";

    let t = transport();
    t.ok("/v1/info", NEW)
        .ok(A, r#"{"acknowledged_by":"harness","modes":["steer"]}"#)
        .ok(B, r#"{"acknowledged_by":"harness","modes":["queue"]}"#);
    let core = live(t);
    let gate = core.transport().gate("GET", A);
    let mut first = Box::pin(core.native_submission_modes("conv_a"));
    assert!(still_pending(first.as_mut()));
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

    let info_gate = core.transport().gate("GET", "/v1/info");
    let mut stale = Box::pin(core.server_pages());
    assert!(still_pending(stale.as_mut()));
    core.transport().ok("/v1/info", NEW);
    let mut current = Box::pin(core.server_pages());
    assert!(still_pending(current.as_mut()));
    info_gate.open();
    block_on(current).unwrap();
    block_on(stale).unwrap();
    core.transport().ok("/v1/info", OLD);
    block_on(core.reconnect()).unwrap();
    assert_eq!(
        block_on(core.native_submission_modes("conv_a")),
        Ok((false, true))
    );

    core.transport().enqueue(
        "GET",
        A,
        vec![
            Reply::json(503, "{}"),
            Reply::json(404, "{}"),
            Reply::json(200, r#"{"modes":["queue","steer"]}"#),
        ],
    );
    assert!(block_on(core.native_submission_modes("conv_a")).is_err());
    assert_eq!(
        block_on(core.native_submission_modes("conv_a")),
        Ok((false, false))
    );
    assert_eq!(
        block_on(core.native_submission_modes("conv_a")),
        Ok((false, false))
    );
    core.disconnect();
    assert_eq!(
        block_on(core.native_submission_modes("conv_a")),
        Err(SessionError::NotConnected)
    );
}

#[test]
fn native_message_preserves_ordering_and_requires_harness_receipt() {
    let t = transport();
    t.ok(EVENT_ROUTE, HARNESS_RECEIPT);
    let core = live(t);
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
        assert_eq!(
            (
                body["type"].as_str(),
                body["data"]["content"][0]["file_id"].as_str()
            ),
            (Some(kind), Some("file_1"))
        );
        assert_eq!(
            body["data"]["content"][1]["text"],
            "[Attached: README.md]\n\nfollow up"
        );
    }

    for receipt in [
        r#"{"queued":true}"#,
        r#"{"queued":true,"acknowledged_by":"runner"}"#,
        r#"{"queued":false,"acknowledged_by":"harness"}"#,
    ] {
        let t = transport();
        t.ok(EVENT_ROUTE, receipt);
        let core = live(t);
        assert!(matches!(
            block_on(core.submit_native_message("conv_a", "draft", None, None, &[], true)),
            Err(SessionError::DeliveryUncertain { .. })
        ));
        assert!(core.is_send_blocked("conv_a").unwrap() && core.transport().writes().len() == 1);
    }
}

#[test]
fn reviewed_native_retry_reuses_id_and_settles_on_late_consumed() {
    let t = transport();
    t.writable_session("[]")
        .ok(EVENT_ROUTE, HARNESS_RECEIPT)
        .enqueue("POST", EVENT_ROUTE, vec![Reply::json(504, "{}")]);
    let core = live(t).with_submission_seed(0xab);
    assert!(matches!(
        block_on(core.submit_native_message("conv_a", "follow up", None, None, &[], true)),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert_eq!(core.acknowledge_uncertain_send("conv_a"), Ok(true));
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
    block_on(core.submit_native_message("conv_a", "follow up", None, None, &[], true)).unwrap();
    let bodies = core.transport().write_bodies();
    assert_eq!(
        (
            bodies.len(),
            bodies[0]["type"].as_str(),
            bodies[0]["data"]["stable_id"].as_str()
        ),
        (3, Some("queue_message"), Some(FIRST_SEND_ID))
    );
    assert_eq!(bodies[0], bodies[1]);
    assert_ne!(
        bodies[1]["data"]["stable_id"],
        bodies[2]["data"]["stable_id"]
    );

    let t = transport();
    t.writable_session("[]")
        .ok(EVENT_ROUTE, HARNESS_RECEIPT)
        .ok("/v1/sessions/conv_a", r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"pending_inputs":[{"pending_id":"pending_d5e557684f805598a99f791edaa2d87f","content":"hello"}]}"#)
        .enqueue("POST", EVENT_ROUTE, vec![Reply::json(504, "{}")]);
    let core = live(t).with_submission_seed(0xab);
    assert!(
        block_on(core.submit_native_message("conv_a", "hello", None, None, &[], true)).is_err()
    );
    assert_eq!(core.acknowledge_uncertain_send("conv_a"), Ok(true));
    let event = ServerStreamEvent::from_value(json!({"type":"session.input.consumed","data":{"type":"message","item_id":"observed","data":{"role":"user","content":"hello","input_stable_id":FIRST_SEND_ID}}})).unwrap();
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
}

#[test]
fn reviewed_native_retry_drops_identity_on_edit() {
    for edit in ["unchanged", "text", "path", "file"] {
        let t = transport();
        t.writable_session("[]")
            .ok(EVENT_ROUTE, HARNESS_RECEIPT)
            .enqueue("POST", EVENT_ROUTE, vec![Reply::json(504, "{}")]);
        let core = live(t).with_submission_seed(0xab);
        let staged = core.add_attachment("conv_a", file("notes.txt")).unwrap();
        block_on(core.upload_attachment("conv_a", staged, "boundary")).unwrap();
        let (hold, _) = core.hold_attachments("conv_a").unwrap().unwrap();
        let paths = ["README.md".to_owned()];
        assert!(
            block_on(core.submit_native_message("conv_a", "draft", Some(hold), None, &paths, true))
                .is_err()
        );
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
        let next_paths = if edit == "path" {
            ["LICENSE".to_owned()]
        } else {
            paths
        };
        block_on(core.send_message_mentioning("conv_a", text, None, &next_paths)).unwrap();
        let posts: Vec<_> = core
            .transport()
            .writes()
            .iter()
            .filter(|p| p.url.ends_with(EVENT_ROUTE))
            .map(body_json)
            .collect();
        if edit == "unchanged" {
            assert_eq!(posts[0], posts[1]);
        } else {
            assert_eq!(posts[1]["type"], "message");
            assert_ne!(posts[0]["data"]["stable_id"], posts[1]["data"]["stable_id"]);
        }
    }
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn reviewed_native_retry_connection_scope_and_legacy_queue() {
    let t = RouteTransport::with_prefix("", false);
    t.writable_session("[]")
        .ok(EVENT_ROUTE, HARNESS_RECEIPT)
        .ok("/v1/sessions/conv_b/events", HARNESS_RECEIPT)
        .enqueue("POST", EVENT_ROUTE, vec![Reply::json(504, "{}")]);
    let core = make_core(t).with_submission_seed(0xab);
    let connect = |url, user| {
        core.disconnect();
        core.transport().ok(
            "/v1/me",
            json!({"user_id": user, "is_admin": true}).to_string(),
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
    assert_eq!(
        block_on(core.post_message(
            "conv_a",
            "same",
            &SendPayload::NativeMessage {
                queue_after_turn: false,
                preamble: String::new()
            },
            &[],
            true,
            Some((FIRST_SEND_ID, previous_epoch))
        )),
        Err(SessionError::NotConnected)
    );
    block_on(core.send_message("conv_a", "same")).unwrap();
    connect("https://two.example", "first");
    block_on(core.send_message("conv_a", "same")).unwrap();
    connect("https://one.example", "first");
    block_on(core.send_message("conv_a", "same")).unwrap();
    let bodies = core.transport().write_bodies();
    assert!(bodies.len() == 5 && bodies[0] == bodies[4]);
    assert!(
        bodies[1..4]
            .iter()
            .all(|b| b["type"] == "message" && b["data"]["stable_id"] != FIRST_SEND_ID)
    );

    let legacy = RouteTransport::local();
    legacy
        .respond(
            Some("GET"),
            "/v1/sessions/conv_a/native_queue",
            None,
            Reply::json(404, "{}"),
        )
        .ok(
            "/v1/sessions/conv_a",
            r#"{"pending_inputs":[{"pending_id":"p1","content":"follow up"}]}"#,
        )
        .ok("/v1/sessions/conv_a/native_queue/stale", "{}");
    let core = live(legacy);
    let queue = block_on(core.harness_queue("conv_a")).unwrap().unwrap();
    assert_eq!(
        (
            queue.scope.as_str(),
            queue.items.len(),
            queue.items[0].id.as_str(),
            queue.items[0].action.as_deref()
        ),
        ("pending", 1, "p1", None)
    );
    assert!(matches!(
        block_on(core.start_harness_queue("conv_a", "stale")),
        Err(SessionError::MalformedResponse { .. })
    ));
}
