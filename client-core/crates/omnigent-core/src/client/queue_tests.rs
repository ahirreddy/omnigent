//! Queued messages: held composer files, lost-ack recovery, native submission modes, and reviewed
//! retries.

use omnigent_protocol::FromWire;
use omnigent_protocol::events::ServerStreamEvent;
use serde_json::{Value, json};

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
    let f1 = r#"{"id":"file_1","session_id":"conv_a"}"#;
    t.ok(EV, r#"{"queued":true}"#).on("POST", UPLOAD, 201, f1);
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
fn queued_message_holds_restores_sends_and_recovers_failed_capture() {
    let c = live(transport());
    let tr = c.transport();
    let send_q = |txt: &str, h: Option<HoldId>, ps: &[String]| {
        run(c.send_queued_message("conv_a", txt, h, None, ps))
    };
    assert_eq!(c.hold_attachments("conv_a"), Ok(None));
    let item = c.add_attachment("conv_a", file("plan.txt")).unwrap();
    assert_eq!(
        c.hold_attachments("conv_a"),
        Err(E::Draft(DraftError::NotReady))
    );
    run(c.upload_attachment("conv_a", item, "boundary")).unwrap();
    let (hold, _) = c.hold_attachments("conv_a").unwrap().unwrap();
    c.restore_held_attachments("conv_a", hold).unwrap();
    let (hold, staged) = c.hold_attachments("conv_a").unwrap().unwrap();
    assert!(staged.len() == 1 && !c.attachment_draft("conv_a").unwrap().has_attachments());
    let later = c.add_attachment("conv_a", file("later.txt")).unwrap();
    c.update_composer("conv_a", "still typing").unwrap();
    let sent = send_q("then this", Some(hold), &["src/lib.rs".into()]).unwrap();
    assert_eq!(sent.draft, "still typing");
    let expected = [format!("POST {UPLOAD}"), format!("POST {EV}")];
    assert_eq!(lines_after_connect(&c), expected);
    let want = r#"[{"type":"input_file","file_id":"file_1","filename":"plan.txt"},{"type":"input_text","text":"[Attached: src/lib.rs]\n\nthen this"}]"#;
    assert_eq!(tr.last_body()["data"]["content"], json_str(want));
    let unknown = Err(E::Draft(DraftError::UnknownItem));
    assert_eq!(c.discard_held_attachments("conv_a", hold), unknown);
    run(c.upload_attachment("conv_a", later, "boundary")).unwrap();
    let (files_only, _) = c.hold_attachments("conv_a").unwrap().unwrap();
    send_q("", Some(files_only), &[]).unwrap();
    assert_eq!(
        tr.last_body()["data"]["content"].as_array().map(Vec::len),
        Some(1)
    );
    assert_eq!(send_q(" ", None, &[]), Err(E::EmptyMessage));
    let c = live(transport());
    let (_, hold) = hold_new(&c, "plan.txt");
    let before = c.transport().writes().len();
    let stuck = {
        let mut s = lock(&c.state);
        let key = DraftKey::new(s.scope().unwrap(), "conv_a");
        s.drafts.begin_submission(&key).unwrap()
    };
    let send_q = || run(c.send_queued_message("conv_a", "then", Some(hold), None, &[]));
    assert!(
        send_q() == Err(E::Draft(DraftError::NotReady)) && c.transport().writes().len() == before
    );
    let rej = SubmissionOutcome::Rejected;
    lock(&c.state)
        .drafts
        .finish_submission(&stuck, rej)
        .unwrap();
    send_q().unwrap();
    assert_eq!(c.transport().writes().len(), before + 1);
}

#[test]
fn lost_ack_and_identical_shell_commands_recover_by_stable_id() {
    let pid = "pending_d5e557684f805598a99f791edaa2d87f";
    let m_it = r#"[{"id":"native-record","type":"message","data":{"role":"user","content":"hello","input_stable_id":"00000000000000ab0000000000000000"}}]"#;
    let t_it = r#"[{"id":"native-record","type":"terminal_command","data":{"kind":"input","input":"hello","submission":{"pending_id":"pending_d5e557684f805598a99f791edaa2d87f"}}}]"#;
    let q_row = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"pending_inputs":[{"pending_id":"pending_d5e557684f805598a99f791edaa2d87f","content":"hello"}]}"#;
    let cases = [(ROW, m_it, false), (ROW, t_it, false), (q_row, "[]", true)];
    for (snap, items, queued) in cases {
        let body = format!(r#"{{"data":{items},"has_more":false}}"#);
        let c = trunc_core(snap, &body);
        let s = run(c.send_message("conv_a", "hello")).unwrap().submission;
        assert!(s.queued == queued && s.pending_id.as_deref() == queued.then_some(pid));
        assert_eq!(s.item_id.as_deref(), (!queued).then_some("native-record"));
        assert!(!c.is_send_blocked("conv_a").unwrap() && c.transport().writes().len() == 1);
        assert_eq!(c.transport().last_body()["data"]["stable_id"], FIRST_ID);
    }
    let other_it = r#"{"data":[{"id":"another","type":"message","data":{"role":"user","content":"hello"}}],"has_more":false}"#;
    let c = trunc_core(ROW, other_it);
    assert!(is_uncertain(&run(c.send_message("conv_a", "hello"))));
    let raw_c = r#"{"type":"session.input.consumed","data":{"type":"message","item_id":"native-record","cleared_pending_id":"pending_d5e557684f805598a99f791edaa2d87f","data":{"role":"user","content":"hello"}}}"#;
    let consumed = ev(json_str(raw_c));
    c.record_stream_event("conv_b", &consumed);
    assert!(!c.confirm_received_send("conv_a"));
    c.record_stream_event("conv_a", &consumed);
    assert!(c.confirm_received_send("conv_a") && !c.confirm_received_send("conv_a"));
    let earlier =
        json_str(r#"{"kind":"input","input":"pwd","submission":{"stable_id":"earlier-send"}}"#);
    let ext = json_str(r#"{"kind":"input","input":"pwd","submission":{}}"#);
    let matched = json_str(
        r#"{"kind":"input","input":"pwd","submission":{"stable_id":"00000000000000ab0000000000000000"}}"#,
    );
    let cmd = |id: &str, data: &Value| json!({"id": id, "type": "terminal_command", "data": data});
    let seq = [
        ("previous", &earlier),
        ("manual", &ext),
        ("current", &matched),
    ];
    for during_reconnect in [true, false] {
        let mut hist = vec![cmd("previous", &earlier), cmd("manual", &ext)];
        if during_reconnect {
            hist.push(cmd("current", &matched));
        }
        let c = trunc_core(ROW, &json!({"data": hist, "has_more": false}).to_string());
        let res = run(c.send_message("conv_a", "!pwd"));
        if during_reconnect {
            assert_eq!(res.unwrap().submission.item_id.as_deref(), Some("current"));
        } else {
            assert!(is_uncertain(&res));
            for (id, data) in seq {
                let raw = json!({"type":"session.input.consumed","data":{"type":"terminal_command","item_id":id,"data":data}});
                c.record_stream_event("conv_a", &ev(raw));
                assert_eq!(c.confirm_received_send("conv_a"), id == "current");
            }
        }
        assert!(!c.is_send_blocked("conv_a").unwrap() && c.transport().writes().len() == 1);
    }
}

#[test]
fn native_submission_modes_handle_concurrency_lagging_info_and_errors() {
    const OLD: &str = r#"{"single_user":true,"accounts_enabled":false}"#;
    const NEW: &str = r#"{"single_user":true,"accounts_enabled":false,"session_event_types":["queue_message","steer_message"]}"#;
    const A: &str = "/v1/sessions/conv_a/native_submission_modes";
    const B: &str = "/v1/sessions/conv_b/native_submission_modes";
    let t = transport();
    t.ok("/v1/info", NEW);
    t.ok(A, r#"{"acknowledged_by":"harness","modes":["steer"]}"#);
    t.ok(B, r#"{"acknowledged_by":"harness","modes":["queue"]}"#);
    let c = live(t);
    let tr = c.transport();
    let modes = |id| run(c.native_submission_modes(id));
    let gate = tr.gate("GET", A);
    let mut first = Box::pin(c.native_submission_modes("conv_a"));
    assert!(still_pending(first.as_mut()) && modes("conv_b") == Ok((true, false)));
    gate.open();
    assert_eq!(run(first), Ok((false, true)));
    let want_lines = [format!("GET {A}"), format!("GET {B}")];
    assert_eq!(lines_after_connect(&c), want_lines);
    let info_gate = tr.gate("GET", "/v1/info");
    let mut stale = Box::pin(c.server_pages());
    assert!(still_pending(stale.as_mut()));
    tr.ok("/v1/info", NEW);
    let mut cur = Box::pin(c.server_pages());
    assert!(still_pending(cur.as_mut()));
    info_gate.open();
    run(cur).unwrap();
    run(stale).unwrap();
    tr.ok("/v1/info", OLD);
    run(c.reconnect()).unwrap();
    assert_eq!(modes("conv_a"), Ok((false, true)));
    let m = r#"{"modes":["queue","steer"]}"#;
    tr.queue("GET", A, [(503, "{}"), (404, "{}"), (200, m)]);
    assert!(modes("conv_a").is_err());
    assert!(modes("conv_a") == Ok((false, false)) && modes("conv_a") == Ok((false, false)));
    c.disconnect();
    assert_eq!(modes("conv_a"), Err(E::NotConnected));
}

#[test]
fn native_message_ordering_receipts_and_reviewed_retries() {
    let t = transport();
    t.ok(EV, HARNESS_ACK);
    let c = live(t);
    for (q_after, kind) in [(true, "queue_message"), (false, "steer_message")] {
        let (_, hold) = hold_new(&c, "plan.txt");
        nat(&c, "follow up", Some(hold), &["README.md".into()], q_after).unwrap();
        let b = c.transport().last_body();
        assert!(b["type"] == kind && b["data"]["content"][0]["file_id"] == "file_1");
        let t1 = &b["data"]["content"][1]["text"];
        assert_eq!(t1, "[Attached: README.md]\n\nfollow up");
    }
    let bad = [
        r#"{"queued":true}"#,
        r#"{"queued":true,"acknowledged_by":"runner"}"#,
        r#"{"queued":false,"acknowledged_by":"harness"}"#,
    ];
    for receipt in bad {
        let t = transport();
        t.ok(EV, receipt);
        let c = live(t);
        assert!(is_uncertain(&nat(&c, "draft", None, &[], true)));
        assert!(c.is_send_blocked("conv_a").unwrap() && c.transport().writes().len() == 1);
    }
    let c = retry_504();
    let send = |m| run(c.send_message("conv_a", m));
    assert!(is_uncertain(&nat(&c, "follow up", None, &[], true)));
    assert_eq!(c.acknowledge_uncertain_send("conv_a"), Ok(true));
    c.set_live_session("conv_a", false);
    assert_eq!(send("follow up"), Err(E::StreamNotReady));
    c.set_live_session("conv_a", true);
    assert!(send("follow up").unwrap().submission.queued);
    nat(&c, "follow up", None, &[], true).unwrap();
    let b = c.transport().write_bodies();
    assert!(b.len() == 3 && b[0] == b[1] && b[0]["type"] == "queue_message");
    assert_eq!(b[0]["data"]["stable_id"], FIRST_ID);
    assert_ne!(b[1]["data"]["stable_id"], b[2]["data"]["stable_id"]);
    let c = retry_504();
    let pending = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"pending_inputs":[{"pending_id":"pending_d5e557684f805598a99f791edaa2d87f","content":"hello"}]}"#;
    c.transport().ok(SESS, pending);
    assert!(nat(&c, "hello", None, &[], true).is_err());
    assert_eq!(c.acknowledge_uncertain_send("conv_a"), Ok(true));
    let raw = r#"{"type":"session.input.consumed","data":{"type":"message","item_id":"observed","data":{"role":"user","content":"hello","input_stable_id":"00000000000000ab0000000000000000"}}}"#;
    c.record_stream_event("conv_a", &ev(json_str(raw)));
    let s = run(c.send_message("conv_a", "hello")).unwrap().submission;
    assert!(s.item_id.as_deref() == Some("observed") && c.transport().writes().len() == 1);
}

#[test]
fn reviewed_native_retry_drops_identity_on_edit() {
    for edit in ["unchanged", "text", "path", "file"] {
        let c = retry_504();
        let (staged, hold) = hold_new(&c, "notes.txt");
        let paths = ["README.md".to_owned()];
        assert!(nat(&c, "draft", Some(hold), &paths, true).is_err());
        assert_eq!(c.acknowledge_uncertain_send("conv_a"), Ok(true));
        c.restore_held_attachments("conv_a", hold).unwrap();
        if edit == "file" {
            c.remove_attachment("conv_a", staged).unwrap();
            let f2 = r#"{"id":"file_2","session_id":"conv_a"}"#;
            c.transport().on("POST", UPLOAD, 201, f2);
            up(&c, "notes.txt");
        }
        let text = if edit == "text" { "edited" } else { "draft" };
        let path = if edit == "path" {
            "LICENSE"
        } else {
            "README.md"
        };
        run(c.send_message_mentioning("conv_a", text, None, &[path.into()])).unwrap();
        let writes = c.transport().writes();
        let ev_post = |p: &crate::http::HttpRequest| p.url.ends_with(EV).then(|| body_json(p));
        let posts: Vec<_> = writes.iter().filter_map(ev_post).collect();
        if edit == "unchanged" {
            assert_eq!(posts[0], posts[1]);
        } else {
            assert_eq!(posts[1]["type"], "message");
            assert_ne!(posts[0]["data"]["stable_id"], posts[1]["data"]["stable_id"]);
        }
    }
}

#[test]
fn reviewed_native_retry_connection_scope_and_legacy_queue() {
    let t = RouteTransport::with_prefix("", false);
    t.writable_session("[]").ok(EV, HARNESS_ACK);
    t.ok("/v1/sessions/conv_b/events", HARNESS_ACK);
    t.queue("POST", EV, [(504, "{}")]);
    let c = make_core(t).with_submission_seed(0xab);
    let connect = |url, user| {
        c.disconnect();
        let me = format!(r#"{{"user_id":"{user}","is_admin":true}}"#);
        c.transport().ok("/v1/me", me);
        let ep = ServerEndpoint::new(url).unwrap();
        run(c.connect(ep, Some(SecretString::new(TOKEN)), None)).unwrap();
        c.set_live_session("conv_a", true);
        c.set_live_session("conv_b", true);
    };
    connect("https://one.example", "first");
    assert!(nat(&c, "same", None, &[], false).is_err());
    assert_eq!(c.acknowledge_uncertain_send("conv_a"), Ok(true));
    run(c.send_message("conv_b", "same")).unwrap();
    let prev = lock(&c.state).epoch;
    connect("https://one.example", "second");
    let native = SendPayload::NativeMessage {
        queue_after_turn: false,
        preamble: String::new(),
    };
    let stale = run(c.post_message("conv_a", "same", &native, &[], true, Some((FIRST_ID, prev))));
    assert_eq!(stale, Err(E::NotConnected));
    let hops = [
        ("", ""),
        ("https://two.example", "first"),
        ("https://one.example", "first"),
    ];
    for (url, user) in hops {
        if !url.is_empty() {
            connect(url, user);
        }
        run(c.send_message("conv_a", "same")).unwrap();
    }
    let b = c.transport().write_bodies();
    let ok = |v: &Value| v["type"] == "message" && v["data"]["stable_id"] != FIRST_ID;
    assert!(b.len() == 5 && b[0] == b[4] && b[1..4].iter().all(ok));
    let legacy = RouteTransport::local();
    let pend = r#"{"pending_inputs":[{"pending_id":"p1","content":"follow up"}]}"#;
    legacy.on("GET", "/v1/sessions/conv_a/native_queue", 404, "{}");
    legacy.ok(SESS, pend);
    legacy.ok("/v1/sessions/conv_a/native_queue/stale", "{}");
    let c = live(legacy);
    let q = run(c.harness_queue("conv_a")).unwrap().unwrap();
    assert!(q.scope == "pending" && q.items.len() == 1 && q.items[0].id == "p1");
    assert_eq!(q.items[0].action, None);
    let bad = run(c.start_harness_queue("conv_a", "stale"));
    assert!(matches!(bad, Err(E::MalformedResponse { .. })));
}
