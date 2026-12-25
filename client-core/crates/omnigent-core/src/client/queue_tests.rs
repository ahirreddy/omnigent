//! Queued messages: held composer files, lost-ack recovery, native submission modes, and reviewed retries.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::events::SendPayload;
use super::test_support::{
    RouteTransport, TOKEN, body_json, core as make_core, json_str, lines_after_connect, live, run,
    still_pending,
};
use super::{ClientCore, SessionError as E, lock};
use crate::attachments::{DraftError, DraftItemId, DraftKey, HoldId, UploadFile};
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::ledger::SubmissionOutcome;
use crate::testing::{asserts, eqs, for_cases};
use omnigent_protocol::FromWire;
use omnigent_protocol::events::ServerStreamEvent;
use serde_json::Value;
type Core = ClientCore<RouteTransport>;
const SESS: &str = "/v1/sessions/conv_a";
const ITEMS: &str = "/v1/sessions/conv_a/items";
const UPLOAD: &str = "/v1/sessions/conv_a/resources/files";
const EV: &str = "/v1/sessions/conv_a/events";
const ROW: &str = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4}"#;
const FIRST_ID: &str = "00000000000000ab0000000000000000";
const HARNESS_ACK: &str = r#"{"queued":true,"acknowledged_by":"harness"}"#;
fn transport() -> RouteTransport {
    let t = RouteTransport::local();
    t.ok(EV, r#"{"queued":true}"#).on(
        "POST",
        UPLOAD,
        201,
        r#"{"id":"file_1","session_id":"conv_a"}"#,
    );
    t
}
fn file(name: &str) -> UploadFile {
    UploadFile::new(name, Some("text/plain"), b"notes".to_vec()).unwrap()
}
fn up(c: &Core, name: &str) -> DraftItemId {
    let id = c.add_attachment("conv_a", file(name)).unwrap();
    run(c.upload_attachment("conv_a", id, "boundary")).unwrap();
    id
}
fn hold_new(c: &Core, name: &str) -> (DraftItemId, HoldId) {
    let id = up(c, name);
    (id, c.hold_attachments("conv_a").unwrap().unwrap().0)
}
fn nat(c: &Core, txt: &str, h: Option<HoldId>, ps: &[String], q: bool) -> Result<(), E> {
    run(c.submit_native_message("conv_a", txt, h, None, ps, q)).map(|_| ())
}
fn ev(raw: Value) -> ServerStreamEvent {
    ServerStreamEvent::from_value(raw).unwrap()
}
const fn is_uncertain<T>(r: &Result<T, E>) -> bool {
    matches!(r, Err(E::DeliveryUncertain { .. }))
}
fn trunc_core(snap: &str, items: &str) -> Core {
    let t = RouteTransport::local();
    t.ok(EV, "truncated").ok(SESS, snap).ok(ITEMS, items);
    live(t).with_submission_seed(0xab)
}
fn retry_504() -> Core {
    let t = transport();
    t.writable_session("[]").ok(EV, HARNESS_ACK);
    t.queue("POST", EV, [(504, "{}")]);
    live(t).with_submission_seed(0xab)
}

#[test]
fn queued_holds_and_lost_ack_recovery() {
    let c = live(transport());
    let item = c.add_attachment("conv_a", file("plan.txt")).unwrap();
    let h_err = c.hold_attachments("conv_a");
    run(c.upload_attachment("conv_a", item, "boundary")).unwrap();
    let (hold, _) = c.hold_attachments("conv_a").unwrap().unwrap();
    c.restore_held_attachments("conv_a", hold).unwrap();
    let (hold, staged) = c.hold_attachments("conv_a").unwrap().unwrap();
    let no_atts = !c.attachment_draft("conv_a").unwrap().has_attachments();
    c.update_composer("conv_a", "still typing").unwrap();
    let sent =
        run(c.send_queued_message("conv_a", "then", Some(hold), None, &["a.rs".into()])).unwrap();
    let content = c.transport().last_body()["data"]["content"].clone();
    let disc_err = c.discard_held_attachments("conv_a", hold);
    let (_, hold2) = hold_new(&c, "p2.txt");
    let stuck = {
        let mut s = lock(&c.state);
        let key = DraftKey::new(s.scope().unwrap(), "conv_a");
        s.drafts.begin_submission(&key).unwrap()
    };
    let busy_err = run(c.send_queued_message("conv_a", "x", Some(hold2), None, &[]));
    lock(&c.state)
        .drafts
        .finish_submission(&stuck, SubmissionOutcome::Rejected)
        .unwrap();
    run(c.send_queued_message("conv_a", "x", Some(hold2), None, &[])).unwrap();
    let pid = "pending_d5e557684f805598a99f791edaa2d87f";
    for_cases! { (snap, items, queued) in {
        (ROW, r#"[{"id":"r1","type":"message","data":{"role":"user","content":"hello","input_stable_id":"00000000000000ab0000000000000000"}}]"#, false);
        (ROW, r#"[{"id":"r1","type":"terminal_command","data":{"kind":"input","input":"hello","submission":{"pending_id":"pending_d5e557684f805598a99f791edaa2d87f"}}}]"#, false);
        (r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"pending_inputs":[{"pending_id":"pending_d5e557684f805598a99f791edaa2d87f","content":"hello"}]}"#, "[]", true);
    } {
        let s = run(trunc_core(snap, &format!(r#"{{"data":{items},"has_more":false}}"#)).send_message("conv_a", "hello")).unwrap().submission;
        assert!(s.queued == queued && s.pending_id.as_deref() == queued.then_some(pid) && s.item_id.as_deref() == (!queued).then_some("r1"));
    }}
    let ct = trunc_core(ROW, r#"{"data":[],"has_more":false}"#);
    let unc = run(ct.send_message("conv_a", "hello"));
    let consumed = ev(json_str(
        r#"{"type":"session.input.consumed","data":{"type":"message","item_id":"r1","cleared_pending_id":"pending_d5e557684f805598a99f791edaa2d87f","data":{"role":"user","content":"hello"}}}"#,
    ));
    ct.record_stream_event("conv_b", &consumed);
    let c_b = ct.confirm_received_send("conv_a");
    ct.record_stream_event("conv_a", &consumed);
    asserts! { no_atts; is_uncertain(&unc); !c_b; ct.confirm_received_send("conv_a"); !ct.confirm_received_send("conv_a"); }
    eqs! {
        (h_err, staged.len(), sent.draft.as_str(), disc_err, busy_err) => (Err(E::Draft(DraftError::NotReady)), 1, "still typing", Err(E::Draft(DraftError::UnknownItem)), Err(E::Draft(DraftError::NotReady)));
        content => json_str(r#"[{"type":"input_file","file_id":"file_1","filename":"plan.txt"},{"type":"input_text","text":"[Attached: a.rs]\n\nthen"}]"#);
    }
}

#[test]
fn native_modes_and_receipts() {
    const A: &str = "/v1/sessions/conv_a/native_submission_modes";
    const B: &str = "/v1/sessions/conv_b/native_submission_modes";
    let t = transport();
    t.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"session_event_types":["queue_message","steer_message"]}"#)
        .ok(A, r#"{"acknowledged_by":"harness","modes":["steer"]}"#).ok(B, r#"{"acknowledged_by":"harness","modes":["queue"]}"#);
    let c = live(t);
    let gate = c.transport().gate("GET", A);
    let mut first = Box::pin(c.native_submission_modes("conv_a"));
    assert!(still_pending(first.as_mut()));
    let mb = run(c.native_submission_modes("conv_b"));
    gate.open();
    let ma = run(first);
    let lines = lines_after_connect(&c);
    c.transport().queue(
        "GET",
        A,
        [(503, "{}"), (404, "{}"), (200, r#"{"modes":["queue"]}"#)],
    );
    let (m503, m404, m200) = (
        run(c.native_submission_modes("conv_a")),
        run(c.native_submission_modes("conv_a")),
        run(c.native_submission_modes("conv_a")),
    );
    let c2 = live({
        let t = transport();
        t.ok(EV, HARNESS_ACK);
        t
    });
    for (q_after, kind) in [(true, "queue_message"), (false, "steer_message")] {
        let (_, hold) = hold_new(&c2, "plan.txt");
        nat(&c2, "follow up", Some(hold), &["README.md".into()], q_after).unwrap();
        assert_eq!(c2.transport().last_body()["type"], kind);
    }
    for bad in [
        r#"{"queued":true}"#,
        r#"{"queued":true,"acknowledged_by":"runner"}"#,
    ] {
        let c = live({
            let t = transport();
            t.ok(EV, bad);
            t
        });
        assert!(
            is_uncertain(&nat(&c, "draft", None, &[], true))
                && c.is_send_blocked("conv_a") == Ok(true)
        );
    }
    assert!(m503.is_err());
    eqs! {
        (mb, ma, m404, m200) => (Ok((true, false)), Ok((false, true)), Ok((false, false)), Ok((false, false)));
        lines => [format!("GET {A}"), format!("GET {B}")];
    }
}

#[test]
fn reviewed_retries_scope_and_legacy_queue() {
    for edit in ["unchanged", "text", "file"] {
        let c = retry_504();
        let (staged, hold) = hold_new(&c, "notes.txt");
        assert!(
            nat(&c, "draft", Some(hold), &["README.md".into()], true).is_err()
                && c.acknowledge_uncertain_send("conv_a") == Ok(true)
        );
        c.restore_held_attachments("conv_a", hold).unwrap();
        if edit == "file" {
            c.remove_attachment("conv_a", staged).unwrap();
            c.transport().on(
                "POST",
                UPLOAD,
                201,
                r#"{"id":"file_2","session_id":"conv_a"}"#,
            );
            up(&c, "notes.txt");
        }
        run(c.send_message_mentioning(
            "conv_a",
            if edit == "text" { "edited" } else { "draft" },
            None,
            &["README.md".into()],
        ))
        .unwrap();
        let posts: Vec<_> = c
            .transport()
            .writes()
            .iter()
            .filter(|p| p.url.ends_with(EV))
            .map(body_json)
            .collect();
        assert_eq!(posts[0] == posts[1], edit == "unchanged");
    }
    let t = RouteTransport::with_prefix("", false);
    t.writable_session("[]")
        .ok(EV, HARNESS_ACK)
        .queue("POST", EV, [(504, "{}")]);
    let c = make_core(t).with_submission_seed(0xab);
    let connect = |url, user| {
        c.disconnect();
        c.transport().ok(
            "/v1/me",
            format!(r#"{{"user_id":"{user}","is_admin":true}}"#),
        );
        run(c.connect(
            ServerEndpoint::new(url).unwrap(),
            Some(SecretString::new(TOKEN)),
            None,
        ))
        .unwrap();
        c.set_live_session("conv_a", true);
    };
    connect("https://one.example", "first");
    assert!(
        nat(&c, "same", None, &[], false).is_err()
            && c.acknowledge_uncertain_send("conv_a") == Ok(true)
    );
    let prev = lock(&c.state).epoch;
    connect("https://one.example", "second");
    let native = SendPayload::NativeMessage {
        queue_after_turn: false,
        preamble: String::new(),
    };
    let stale = run(c.post_message("conv_a", "same", &native, &[], true, Some((FIRST_ID, prev))));
    run(c.send_message("conv_a", "same")).unwrap();
    connect("https://one.example", "first");
    run(c.send_message("conv_a", "same")).unwrap();
    let b = c.transport().write_bodies();
    let legacy = RouteTransport::local();
    legacy
        .on("GET", "/v1/sessions/conv_a/native_queue", 404, "{}")
        .ok(
            SESS,
            r#"{"pending_inputs":[{"pending_id":"p1","content":"follow up"}]}"#,
        )
        .ok("/v1/sessions/conv_a/native_queue/stale", "{}");
    let cl = live(legacy);
    let q = run(cl.harness_queue("conv_a")).unwrap().unwrap();
    asserts! { b[0] == b[2]; b[1]["data"]["stable_id"] != FIRST_ID; run(cl.start_harness_queue("conv_a", "stale")).is_err(); }
    eqs! { (stale, q.scope.as_str(), q.items[0].id.as_str()) => (Err(E::NotConnected), "pending", "p1"); }
}
