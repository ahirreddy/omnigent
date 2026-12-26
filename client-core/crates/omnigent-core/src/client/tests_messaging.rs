//! Configuration, queued messages, external sends, rewind, skills, session tools, previews, and export tests.

use super::create::FirstMessage;
use super::events::SendPayload;
use super::lock;
use super::rewind::{
    REWIND_PROMPT_PAGES, RestoredPrompt, RewindAttachment, Rewound, copied_file, rewind_scope,
};
use super::session_tools::{
    GoalControl, SIDE_CHAT_LABEL, SIDE_CHAT_SOURCE_LABEL, SideChatConfig, SideChatDelivery,
    StartedSideChat, codex_plan_mode, goal_command, goal_control, message_forks_side_chat,
    offers_side_chat, reply_quote, side_chat_inherited_before, side_chat_source_id,
    side_chat_start,
};
use super::sessions::SessionSummary;
use super::sessions::test_support::{summary_of, wire};
use super::test_support::prelude::*;
use crate::attachments::policy::MAX_UNCOMPRESSED_IMAGE_BYTES;
use crate::attachments::{
    DraftError, DraftItemId, DraftKey, FilesystemAttachments, HoldId, PreviewError as PE,
    UploadFile, UploadState,
};
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::config::session::{ConfigurationEdit, ConfigurationError as CE, SessionConfiguration};
use crate::http::{HttpHeader, HttpResponse};
use crate::ledger::SubmissionOutcome;
use crate::reconcile::ConversationSync;
use SessionError as E;
use omnigent_protocol::{FromWire, ServerStreamEvent};
use std::collections::BTreeMap;
use std::pin::pin;

type Core = ClientCore<RouteTransport>;
const SESS: &str = "/v1/sessions/conv_a";
const ITEMS: &str = "/v1/sessions/conv_a/items";
const UPLOAD: &str = "/v1/sessions/conv_a/resources/files";
const EV: &str = "/v1/sessions/conv_a/events";
const CONFIG: &str = "sessions/SessionConfiguration--";
const MODEL_OPTIONS: &str = "/v1/hosts/demo-host/harnesses/codex-native/model-options";
const BASE_CFG: &str = r#"{"harness":"codex-native","agent_id":"clone","labels":{"omnigent.wrapper":"codex-native-ui"},"model_override":"sample-balanced","reasoning_effort":"high","host_id":"demo-host","host_online":true,"runner_online":true,"model_options":[{"id":"sample-balanced","isDefault":true,"supportedReasoningEfforts":[{"reasoningEffort":"high"},{"reasoningEffort":"low"}]},{"id":"sample-fast","supportedReasoningEfforts":[{"reasoningEffort":"low"}]}]}"#;
const FIRST_ID: &str = "00000000000000ab0000000000000000";
const HARNESS_ACK: &str = r#"{"queued":true,"acknowledged_by":"harness"}"#;
const REWIND_SCRIPT: &str = "sessions/ComposerParity--RewindPromptsAndRewind.jsonl";
const FILE_NEW: &str = "/v1/sessions/conv_rewound/resources/files/file_new/content";

const fn is_uncertain<T>(r: &Result<T, E>) -> bool {
    matches!(r, Err(E::DeliveryUncertain { .. }))
}
fn cfg_fields() -> Value { json_str(BASE_CFG) }
fn cfg_with(extra: &str) -> Value { merge(cfg_fields(), &json_str(extra)) }
fn edit_from(v: &Value) -> ConfigurationEdit { ConfigurationEdit::new(summary_of(v, None, true).configuration.unwrap()) }
fn body_of(v: &Value) -> String { wire(v, true).to_string() }
fn claude_cfg(mode: &str) -> Value {
    json_str(&format!(r#"{{"harness":"claude-native","agent_id":"claude","labels":{{"omnigent.wrapper":"claude-code-native-ui","omnigent.claude_native.permission_mode":"{mode}"}},"host_id":"demo-host","host_online":true,"runner_online":true}}"#))
}
fn on_pair(get: &Value, patch: &Value) -> Core {
    let t = RouteTransport::local();
    t.on_ok("GET", SESS, body_of(get)).on_ok("PATCH", SESS, body_of(patch));
    live(t)
}
fn script_t(name: &str) -> RouteTransport {
    let t = RouteTransport::local();
    t.script(&format!("{CONFIG}{name}"));
    t
}
fn apply(c: &Core, e: &ConfigurationEdit) -> Result<SessionSummary, E> { run(c.apply_configuration(e, "conv_a")) }
fn cfg_of(r: Result<SessionSummary, E>) -> SessionConfiguration { r.unwrap().configuration.unwrap() }
fn upload_transport() -> RouteTransport {
    let t = RouteTransport::local();
    t.ok(EV, r#"{"queued":true}"#).on("POST", UPLOAD, 201, r#"{"id":"file_1","session_id":"conv_a"}"#);
    t
}
fn text_file(name: &str) -> UploadFile { UploadFile::new(name, Some("text/plain"), b"notes".to_vec()).unwrap() }
fn upload_file(c: &Core, name: &str) -> DraftItemId {
    let id = c.add_attachment("conv_a", text_file(name)).unwrap();
    run(c.upload_attachment("conv_a", id, "boundary")).unwrap();
    id
}
fn hold_new(c: &Core, name: &str) -> (DraftItemId, HoldId) {
    let id = upload_file(c, name);
    (id, c.hold_attachments("conv_a").unwrap().unwrap().0)
}
fn nat(c: &Core, txt: &str, h: Option<HoldId>, ps: &[String], q: bool) -> Result<(), E> {
    run(c.submit_native_message("conv_a", txt, h, None, ps, q)).map(|_| ())
}
fn trunc_core(snap: &str, items: &str) -> Core {
    let t = RouteTransport::local();
    t.ok(EV, "truncated").ok(SESS, snap).ok(ITEMS, items);
    live(t).with_submission_seed(0xab)
}
fn rewound_for(c: &Core, id: &str, attachments: Vec<RewindAttachment>) -> Rewound {
    Rewound {
        connection_scope: rewind_scope(&lock(&c.state), id).unwrap(),
        session_id: id.into(),
        prompt: "Add a test for the parser".into(),
        attachments,
        attachments_incomplete: false,
    }
}
fn rewind_file(fid: &str, data: &str, filename: &str) -> RewindAttachment {
    let opt = |s: &str| (!s.is_empty()).then(|| s.to_owned());
    RewindAttachment { is_image: false, file_id: opt(fid), image_url: None, file_data: opt(data), filename: filename.into() }
}
fn typed_reply(status: u16, ct: &str, body: &[u8]) -> Reply {
    Reply::Typed { status, content_type: ct.into(), body: body.to_vec() }
}
fn get_typed(t: &RouteTransport, path: &str, ct: &str, body: &[u8]) {
    t.respond(Some("GET"), path, None, typed_reply(200, ct, body));
}

#[test]
fn model_effort_preconditions_and_uncertain_patches() {
    let c = live(script_t("ModelAndEffortPatchAreOrderedAndUseExplicitResetSentinels.jsonl"));
    let mut edit = edit_from(&cfg_fields());
    (edit.model, edit.effort) = (None, None);
    let saved = cfg_of(apply(&c, &edit));
    let sc = envelopes(&format!("{CONFIG}BusyReadOnlyArchivedOfflineAndUnstreamedSessionsNeverPatch.jsonl"));
    let mut edit = edit_from(&cfg_fields());
    edit.model = Some("sample-fast".into());
    for (s, check) in sc.iter().zip([
        |e: &E| *e == E::Busy, |e: &E| *e == E::ReadOnly, |e: &E| *e == E::Archived,
        |e: &E| matches!(e, E::Configuration(CE::Unavailable(_))), |e: &E| *e == E::Busy,
    ]) {
        let t = RouteTransport::local();
        t.respond(Some("GET"), SESS, None, s.reply.clone());
        let c = live(t);
        assert!(check(&apply(&c, &edit).unwrap_err()) && c.transport().writes().is_empty());
    }
    let tu = RouteTransport::local();
    tu.respond(Some("GET"), SESS, None, sc[5].reply.clone());
    for s in envelopes(&format!("{CONFIG}ChangedSelectionAndRemovedCatalogOptionNeverPatch.jsonl")) {
        let t = RouteTransport::local();
        t.respond(Some("GET"), SESS, None, s.reply);
        let c = live(t);
        assert!(apply(&c, &edit).is_err() && c.transport().writes().is_empty());
    }
    let mut sel = edit_from(&cfg_fields());
    sel.select_model(Some("sample-fast".into()));
    for (fix, writes) in [
        ("UncertainModelPatchIsNeverRetriedOrFollowedByEffortPatch.jsonl", 1),
        ("PartialSuccessRequiresReviewWhenSecondWriteFails.jsonl", 2),
    ] {
        let c = live(script_t(fix));
        assert!(is_uncertain(&apply(&c, &sel)) && c.transport().writes().len() == writes);
    }
    for pair in envelopes(&format!("{CONFIG}UnacknowledgedAndMalformedMutationSnapshotsAreUncertain.jsonl")).chunks(2) {
        let t = RouteTransport::local();
        t.respond(Some("GET"), SESS, None, pair[0].reply.clone());
        t.respond(Some("PATCH"), SESS, None, pair[1].reply.clone());
        assert!(is_uncertain(&apply(&live(t), &sel)));
    }
    asserts! { saved.model_override.is_none(); saved.effort.is_none(); }
    eqs! {
        Value::Array(c.transport().write_bodies()) => json_str(r#"[{"model_override":"default"},{"reasoning_effort":"default"}]"#);
        apply(&connected(tu), &edit) => Err(E::StreamNotReady);
    }
}

#[test]
fn harness_switch_host_preview_and_concurrent_events() {
    let base = summary_of(&cfg_fields(), None, true).configuration.unwrap();
    let c1 = live(script_t("HarnessSwitchRetainsSessionAndChecksTargetAcknowledgement.jsonl"));
    let sw_h = cfg_of(run(c1.switch_harness("target", &base, "conv_a"))).harness;
    let c2 = live(script_t("HostPreviewStaysSeparateAndCannotFollowAnotherHarness.jsonl"));
    let cat = run(c2.configuration_catalog("conv_a")).unwrap();
    let no_opts = cfg_with(r#"{"model_options":[]}"#);
    let mut other = summary_of(&no_opts, None, true).configuration.unwrap();
    let opt_len = cat.configuration_by_adding_model_options(&other).models.len();
    other.harness = Some("claude-native".into());
    let t3 = script_t("HostPreviewFailureDoesNotHideHarnessCatalog.jsonl");
    t3.queue("GET", MODEL_OPTIONS, [(401, "{}")]);
    let c3 = live(t3);
    let (deg, cat401) = (run(c3.configuration_catalog("conv_a")).unwrap(), run(c3.configuration_catalog("conv_a")));
    let c4 = live(script_t("ApplyRevalidatesHostPreviewBeforeAnyWrite.jsonl"));
    let mut e4 = edit_from(&no_opts);
    e4.model = Some("sample-fast".into());
    let r4 = apply(&c4, &e4);
    let t5 = script_t("ConcurrentConfigurationMutationIsRejectedBeforeSecondWrite.jsonl");
    let g5 = t5.gate("PATCH", SESS);
    let c5 = live(t5);
    let mut e5 = edit_from(&cfg_with(r#"{"reasoning_effort":null}"#));
    e5.select_model(Some("sample-fast".into()));
    let mut first = pin!(c5.apply_configuration(&e5, "conv_a"));
    asserts! { still_pending(first.as_mut()); apply(&c5, &e5) == Err(E::Busy); }
    g5.open();
    run(first).unwrap();
    let t6 = script_t("ChangedEventDuringMutationUsesFreshAcknowledgementNotStaleResponse.jsonl");
    let g6 = t6.gate("PATCH", SESS);
    let c6 = live(t6);
    let ev = ServerStreamEvent::from_value(fixture_lines("sse/SessionConfiguration--ChangedEventDuringMutationUsesFreshAcknowledgementNotStaleResponse--event.jsonl")[0]["data"].clone()).unwrap();
    let mut e6 = edit_from(&cfg_fields());
    e6.select_model(Some("sample-fast".into()));
    let mut op = pin!(c6.apply_configuration(&e6, "conv_a"));
    assert!(still_pending(op.as_mut()));
    c6.record_stream_event("conv_a", &ev);
    g6.open();
    asserts! {
        cat.configuration_by_adding_model_options(&other).models.is_empty();
        deg.agents.len() == 1; deg.model_options_error.is_some(); c4.transport().writes().is_empty(); is_uncertain(&run(op));
    }
    chk! { cat401 => Err(E::Unauthorized { .. }); r4 => Err(E::Configuration(_)); }
    eqs! {
        (sw_h.as_deref(), c1.transport().last_body(), opt_len) => (Some("claude-native"), json_str(r#"{"agent_id":"target"}"#), 1);
        c6.cached_summary("conv_a").unwrap().configuration.unwrap().model_override.as_deref() => Some("external-model");
    }
}

#[test]
fn approval_mode_smart_routing_and_overlapping_reads() {
    let t = RouteTransport::local();
    t.on_ok("GET", SESS, body_of(&cfg_fields()))
        .ok(ITEMS, r#"{"data":[],"has_more":false}"#)
        .on_ok("PATCH", SESS, body_of(&cfg_with(r#"{"reasoning_effort":"low"}"#)))
        .ok("/v1/sessions/conv_a/resources/environments/default/changes", r#"{"entries":[{"path":"src/lib.rs","status":"modified"}]}"#);
    let (save_gate, ch_gate) = (t.gate("PATCH", SESS), t.gate("GET", "/v1/sessions/conv_a/resources/environments/default/changes"));
    let c = live(t);
    let mut sync = ConversationSync::new("conv_a");
    let req = sync.open_stream();
    run(c.hydrate(&mut sync, &req)).unwrap();
    let mut edit = edit_from(&cfg_fields());
    edit.effort = Some("low".into());
    let (mut save, mut refresh) = (pin!(c.apply_configuration(&edit, "conv_a")), pin!(c.load_changed_files("conv_a", "default")));
    asserts! { still_pending(save.as_mut()); still_pending(refresh.as_mut()); }
    save_gate.open();
    run(save).unwrap();
    ch_gate.open();
    let mode = |c: &Core, m| run(c.set_approval_mode(m, "conv_a"));
    let cm = on_pair(&merge(claude_cfg("default"), &json_str(r#"{"status":"running"}"#)), &merge(claude_cfg("acceptEdits"), &json_str(r#"{"status":"running"}"#)));
    let tr = RouteTransport::local();
    tr.queue_ok("GET", SESS, [body_of(&claude_cfg("default")), body_of(&claude_cfg("acceptEdits"))]);
    tr.on_ok("PATCH", SESS, body_of(&claude_cfg("default")));
    let gate = tr.gate("PATCH", SESS);
    let cr = live(tr);
    let mut op = pin!(cr.set_approval_mode("acceptEdits", "conv_a"));
    assert!(still_pending(op.as_mut()));
    cr.record_stream_event("conv_a", &ServerStreamEvent::from_value(json_str(r#"{"type":"session.model","model":"new"}"#)).unwrap());
    gate.open();
    let ts = RouteTransport::local();
    ts.on_ok("PATCH", SESS, body_of(&cfg_with(r#"{"cost_control_mode_override":"on"}"#)));
    let cs = live(ts);
    let rt_on = cfg_of(run(cs.set_smart_routing(true, "conv_a"))).routing_mode;
    let lines = lines_after_connect(&cs);
    let mut other = wire(&cfg_fields(), true);
    other["id"] = json!("conv_b");
    let to = RouteTransport::local();
    to.on_ok("GET", SESS, body_of(&cfg_fields())).on_ok("PATCH", SESS, other.to_string());
    asserts! { run(refresh).is_some(); is_uncertain(&run(cs.set_smart_routing(false, "conv_a"))); is_uncertain(&apply(&live(to), &edit)); }
    chk! {
        mode(&cm, "bypassPermissions") => Err(E::Configuration(CE::Unavailable(_)));
        mode(&on_pair(&claude_cfg("default"), &claude_cfg("plan")), "auto") => Err(E::Configuration(CE::Unavailable(_)));
    }
    eqs! {
        (cfg_of(mode(&cm, "acceptEdits")).approval_mode.as_deref(), cfg_of(run(op)).approval_mode.as_deref()) => (Some("acceptEdits"), Some("acceptEdits"));
        (rt_on.as_deref(), lines) => (Some("on"), vec![format!("PATCH {SESS}")]);
    }
}

#[test]
fn queued_holds_and_lost_ack_recovery() {
    const ROW: &str = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4}"#;
    let c = live(upload_transport());
    let item = c.add_attachment("conv_a", text_file("plan.txt")).unwrap();
    let h_err = c.hold_attachments("conv_a");
    run(c.upload_attachment("conv_a", item, "boundary")).unwrap();
    let (hold, _) = c.hold_attachments("conv_a").unwrap().unwrap();
    c.restore_held_attachments("conv_a", hold).unwrap();
    let (hold, staged) = c.hold_attachments("conv_a").unwrap().unwrap();
    let no_atts = !c.attachment_draft("conv_a").unwrap().has_attachments();
    c.update_composer("conv_a", "still typing").unwrap();
    let sent = run(c.send_queued_message("conv_a", "then", Some(hold), None, &["a.rs".into()])).unwrap();
    let content = c.transport().last_body()["data"]["content"].clone();
    let disc_err = c.discard_held_attachments("conv_a", hold);
    let (_, hold2) = hold_new(&c, "p2.txt");
    let stuck = {
        let mut s = lock(&c.state);
        let key = DraftKey::new(s.scope().unwrap(), "conv_a");
        s.drafts.begin_submission(&key).unwrap()
    };
    let busy_err = run(c.send_queued_message("conv_a", "x", Some(hold2), None, &[]));
    lock(&c.state).drafts.finish_submission(&stuck, SubmissionOutcome::Rejected).unwrap();
    run(c.send_queued_message("conv_a", "x", Some(hold2), None, &[])).unwrap();
    let pid = "pending_d5e557684f805598a99f791edaa2d87f";
    for_cases! { (snap, items, queued) in {
        (ROW, r#"[{"id":"r1","type":"message","data":{"role":"user","content":"hello","input_stable_id":"00000000000000ab0000000000000000"}}]"#, false);
        (ROW, r#"[{"id":"r1","type":"terminal_command","data":{"kind":"input","input":"hello","submission":{"pending_id":"pending_d5e557684f805598a99f791edaa2d87f"}}}]"#, false);
        (r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"pending_inputs":[{"pending_id":"pending_d5e557684f805598a99f791edaa2d87f","content":"hello"}]}"#, "[]", true);
    } {
        let s = run(trunc_core(snap, &format!(r#"{{"data":{items},"has_more":false}}"#)).send_command("conv_a", "hello", SendPayload::Message)).unwrap();
        assert!(s.queued == queued && s.pending_id.as_deref() == queued.then_some(pid) && s.item_id.as_deref() == (!queued).then_some("r1"));
    }}
    let ct = trunc_core(ROW, r#"{"data":[],"has_more":false}"#);
    let unc = run(ct.send_command("conv_a", "hello", SendPayload::Message));
    let consumed = ServerStreamEvent::from_value(json_str(r#"{"type":"session.input.consumed","data":{"type":"message","item_id":"r1","cleared_pending_id":"pending_d5e557684f805598a99f791edaa2d87f","data":{"role":"user","content":"hello"}}}"#)).unwrap();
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
    let t = upload_transport();
    t.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"session_event_types":["queue_message","steer_message"]}"#)
        .ok(A, r#"{"acknowledged_by":"harness","modes":["steer"]}"#)
        .ok(B, r#"{"acknowledged_by":"harness","modes":["queue"]}"#);
    let c = live(t);
    let gate = c.transport().gate("GET", A);
    let mut first = Box::pin(c.native_submission_modes("conv_a"));
    assert!(still_pending(first.as_mut()));
    let mb = run(c.native_submission_modes("conv_b"));
    gate.open();
    let ma = run(first);
    let lines = lines_after_connect(&c);
    c.transport().queue("GET", A, [(503, "{}"), (404, "{}"), (200, r#"{"modes":["queue"]}"#)]);
    let (m503, m404, m200) = (
        run(c.native_submission_modes("conv_a")),
        run(c.native_submission_modes("conv_a")),
        run(c.native_submission_modes("conv_a")),
    );
    let c2 = live({ let t = upload_transport(); t.ok(EV, HARNESS_ACK); t });
    for (q_after, kind) in [(true, "queue_message"), (false, "steer_message")] {
        let (_, hold) = hold_new(&c2, "plan.txt");
        nat(&c2, "follow up", Some(hold), &["README.md".into()], q_after).unwrap();
        assert_eq!(c2.transport().last_body()["type"], kind);
    }
    for bad in [r#"{"queued":true}"#, r#"{"queued":true,"acknowledged_by":"runner"}"#] {
        let c = live({ let t = upload_transport(); t.ok(EV, bad); t });
        assert!(is_uncertain(&nat(&c, "draft", None, &[], true)) && c.is_send_blocked("conv_a") == Ok(true));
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
        let t = upload_transport();
        t.writable_session("[]").ok(EV, HARNESS_ACK).queue("POST", EV, [(504, "{}")]);
        let c = live(t).with_submission_seed(0xab);
        let (staged, hold) = hold_new(&c, "notes.txt");
        assert!(nat(&c, "draft", Some(hold), &["README.md".into()], true).is_err() && c.acknowledge_uncertain_send("conv_a") == Ok(true));
        c.restore_held_attachments("conv_a", hold).unwrap();
        if edit == "file" {
            c.remove_attachment("conv_a", staged).unwrap();
            c.transport().on("POST", UPLOAD, 201, r#"{"id":"file_2","session_id":"conv_a"}"#);
            upload_file(&c, "notes.txt");
        }
        let preamble = crate::mentions::mention_preamble(None, &["README.md".into()]);
        run(c.send_command("conv_a", if edit == "text" { "edited" } else { "draft" }, SendPayload::Mentioning { preamble })).unwrap();
        let posts: Vec<_> = c.transport().writes().iter().filter(|p| p.url.ends_with(EV)).map(body_json).collect();
        assert_eq!(posts[0] == posts[1], edit == "unchanged");
    }
    let t = RouteTransport::with_prefix("", false);
    t.writable_session("[]").ok(EV, HARNESS_ACK).queue("POST", EV, [(504, "{}")]);
    let c = core(t).with_submission_seed(0xab);
    let connect = |url, user| {
        c.disconnect();
        c.transport().ok("/v1/me", format!(r#"{{"user_id":"{user}","is_admin":true}}"#));
        run(c.connect(ServerEndpoint::new(url).unwrap(), Some(SecretString::new(TOKEN)), None)).unwrap();
        c.set_live_session("conv_a", true);
    };
    connect("https://one.example", "first");
    assert!(nat(&c, "same", None, &[], false).is_err() && c.acknowledge_uncertain_send("conv_a") == Ok(true));
    let prev = lock(&c.state).epoch;
    connect("https://one.example", "second");
    let native = SendPayload::NativeMessage { queue_after_turn: false, preamble: String::new() };
    let stale = run(c.post_message("conv_a", "same", &native, &[], true, Some((FIRST_ID, prev))));
    run(c.send_command("conv_a", "same", SendPayload::Message)).unwrap();
    connect("https://one.example", "first");
    run(c.send_command("conv_a", "same", SendPayload::Message)).unwrap();
    let b = c.transport().write_bodies();
    let legacy = RouteTransport::local();
    legacy.on("GET", "/v1/sessions/conv_a/native_queue", 404, "{}")
        .ok(SESS, r#"{"pending_inputs":[{"pending_id":"p1","content":"follow up"}]}"#)
        .ok("/v1/sessions/conv_a/native_queue/stale", "{}");
    let cl = live(legacy);
    let q = run(cl.harness_queue("conv_a")).unwrap().unwrap();
    asserts! { b[0] == b[2]; b[1]["data"]["stable_id"] != FIRST_ID; run(cl.start_harness_queue("conv_a", "stale")).is_err(); }
    eqs! { (stale, q.scope.as_str(), q.items[0].id.as_str()) => (Err(E::NotConnected), "pending", "p1"); }
}

#[test]
fn send_external_uploads_files_and_enforces_guards() {
    let pic = [UploadFile::new("design-element.png", Some("image/png"), b"\x89PNG-bytes".to_vec()).unwrap()];
    let send = |c: &Core, t: &str, f: &[UploadFile]| run(c.send_external_message("conv_a", t, f, "boundary")).map(|r| r.queued);
    let core = live(upload_transport());
    core.update_composer("conv_a", "still typing").unwrap();
    let staged = core.add_attachment("conv_a", UploadFile::new("mine.txt", None, b"x".to_vec()).unwrap()).unwrap();
    let q1 = send(&core, "Make it red", &pic).unwrap();
    let idle = connected(upload_transport());
    send(&idle, "Words only", &[]).unwrap();
    let g = live(upload_transport());
    let empty_err = send(&g, "  ", &[]);
    cache_row(&g, r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"archived":true}"#);
    let arch_err = send(&g, "Hi", &pic);
    let denied = live(upload_transport());
    denied.transport().on("POST", UPLOAD, 403, "{}");
    let off = live(upload_transport());
    off.transport().on("POST", EV, 503, r#"{"error":{"code":"host_offline","message":"asleep"}}"#);
    asserts! { q1; !core.is_send_blocked("conv_a").unwrap(); !off.is_send_blocked("conv_a").unwrap(); }
    chk! { send(&off, "Hi", &pic) => Err(E::HostOffline { .. }); }
    eqs! {
        (lines_after_connect(&core), core.composer_text("conv_a").unwrap().as_str(), core.attachment_draft("conv_a").unwrap().items()[0].id()) => (vec![format!("POST {UPLOAD}"), format!("POST {EV}")], "still typing", staged);
        core.transport().last_body()["data"]["content"] => json!([{"type":"input_image","file_id":"file_1","filename":"design-element.png"},{"type":"input_text","text":"Make it red"}]);
        (lines_after_connect(&idle), empty_err, arch_err, lines_after_connect(&g).len()) => (vec![format!("POST {EV}")], Err(E::EmptyMessage), Err(E::Archived), 0);
        (send(&denied, "Hi", &pic), lines_after_connect(&denied)) => (Err(E::ReadOnly), vec![format!("POST {UPLOAD}")]);
    }
}

#[test]
fn rewind_prompts_and_session_contract() {
    const REWIND: &str = "/v1/sessions/conv_a/rewind";
    let t = RouteTransport::local();
    t.load(REWIND_SCRIPT);
    let c = connected(t);
    let page = run(c.rewind_prompts("conv_a", None)).unwrap();
    let reqs = c.transport().taken().split_off(2);
    let r = run(c.rewind_session("conv_a", "msg_3")).unwrap();
    let t2 = RouteTransport::local();
    let pages = (0..=REWIND_PROMPT_PAGES).map(|i| format!(r#"{{"object":"list","data":[{{"id":"msg_{i}","type":"message","role":"user","content":[{{"type":"input_text","text":"p{i}"}}]}}],"last_id":"msg_{i}","has_more":{}}}"#, i < REWIND_PROMPT_PAGES));
    t2.queue_ok("GET", ITEMS, pages);
    t2.queue("POST", REWIND, [(400, r#"{"error":{"code":"invalid_input","message":"Stop the current turn first."}}"#), (200, r#"{"prompt":"no id"}"#)]);
    let c2 = connected(t2);
    let first = run(c2.rewind_prompts("conv_a", None)).unwrap();
    let older = run(c2.rewind_prompts("conv_a", first.older_cursor.as_deref())).unwrap();
    c2.transport().ok(ITEMS, r#"{"data":[],"last_id":"msg_1","has_more":true}"#);
    let (bad_pg, r400, r_unc) = (
        run(c2.rewind_prompts("conv_a", Some("msg_1"))),
        run(c2.rewind_session("conv_a", "msg_3")),
        run(c2.rewind_session("conv_a", "msg_3")),
    );
    cache_row(&c2, r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#);
    asserts! { page.older_cursor.is_none(); r.attachments[0].is_image; older.older_cursor.is_none(); }
    chk! { r400 => Err(E::Rejected { status: 400, message }) if message.contains("Stop"); r_unc => Err(E::DeliveryUncertain { .. }); }
    eqs! {
        page.prompts.iter().map(|p| (p.item_id.as_str(), p.text.as_str())).collect::<Vec<_>>() => [("msg_3", "Add a test for the parser"), ("msg_2", ""), ("msg_1", "Fix the parser\nand its tests")];
        (page.prompts[0].created_at, query_value(&reqs[0], "order").as_deref(), query_value(&reqs[1], "after").as_deref()) => (Some(1_763_460_003.0), Some("desc"), Some("msg_skill"));
        (r.session_id.as_str(), r.prompt.as_str(), r.attachments[0].file_id.as_deref(), c.transport().last_body()) => ("conv_rewound", "Add a test for the parser", Some("file_new"), json_str(r#"{"item_id":"msg_3"}"#));
        (first.prompts.len(), first.older_cursor.as_deref(), older.prompts[0].item_id.as_str(), bad_pg, run(c2.rewind_session("conv_a", "msg_3"))) => (REWIND_PROMPT_PAGES, Some("msg_4"), "msg_5", Err(E::InvalidPagination), Err(E::ReadOnly));
    }
}

#[test]
fn restore_rewound_prompt_and_copied_files_retry() {
    let t = RouteTransport::local();
    get_typed(&t, FILE_NEW, "image/png", b"\x89PNG");
    let c = connected(t);
    c.update_composer("conv_rewound", "my own words").unwrap();
    let inline = rewind_file("", "data:text/plain;base64,aGVsbG8=", "notes.txt");
    let skipped = run(c.restore_rewound_prompt(&rewound_for(&c, "conv_rewound", vec![inline.clone()]))).unwrap();
    c.update_composer("conv_rewound", "").unwrap();
    let img = RewindAttachment { is_image: true, ..rewind_file("file_new", "", "diagram.png") };
    let res = run(c.restore_rewound_prompt(&rewound_for(&c, "conv_rewound", vec![img, inline, rewind_file("file_gone", "", "gone.pdf")]))).unwrap();
    let draft = c.attachment_draft("conv_rewound").unwrap();
    let t2 = RouteTransport::local();
    t2.writable_session("[]");
    get_typed(&t2, "/v1/sessions/conv_a/resources/files/file_copy/content", "application/octet-stream", &[0xff, 0x00]);
    t2.on("POST", UPLOAD, 201, r#"{"id":"file_inline","session_id":"conv_a"}"#)
        .queue("POST", EV, [(400, "{}"), (200, r#"{"queued":true}"#)]);
    let c2 = live(t2);
    let fork = rewound_for(&c2, "conv_a", vec![rewind_file("file_copy", "", "archive.zip"), rewind_file("unused", "data:text/plain;base64,YQ==", "inline.txt")]);
    let res2 = run(c2.restore_rewound_prompt(&fork)).unwrap();
    let d2 = c2.attachment_draft("conv_a").unwrap();
    run(c2.upload_attachment("conv_a", d2.items()[1].id(), "boundary")).unwrap();
    let s400 = run(c2.send_command("conv_a", &fork.prompt, SendPayload::Message));
    run(c2.send_command("conv_a", &fork.prompt, SendPayload::Message)).unwrap();
    let want = json!([{"type":"input_file","file_id":"file_copy","filename":"archive.zip"},{"type":"input_file","file_id":"file_inline","filename":"inline.txt"},{"type":"input_text","text":fork.prompt}]);
    let w = c2.transport().writes();
    asserts! { res.text_restored; res2.unrestored.is_empty(); }
    chk! { d2.items()[0].state() => UploadState::Uploaded(r) if r.id == "file_copy"; s400 => Err(E::Rejected { status: 400, .. }); }
    eqs! {
        (skipped, res.unrestored.len(), res.unrestored[0].filename.as_str(), c.composer_text("conv_rewound").unwrap().as_str()) => (RestoredPrompt::default(), 1, "gone.pdf", "Add a test for the parser");
        (draft.items()[0].file().filename(), draft.items()[1].file().data()) => ("diagram.png", &b"hello"[..]);
        (body_json(&w[1])["data"]["content"].clone(), body_json(&w[2])["data"]["content"].clone()) => (want.clone(), want);
    }
}

#[test]
fn copied_content_policy_and_restore_guards() {
    let pol = FilesystemAttachments { extensions: vec![".sample".into()], all_types: false };
    let resp = |status: u16, size: usize, len: &str| HttpResponse {
        status,
        headers: vec![HttpHeader::new("Content-Type", "application/octet-stream"), HttpHeader::new("Content-Length", len)],
        body: vec![0; size],
    };
    let t = RouteTransport::local();
    t.load(REWIND_SCRIPT).ok(FILE_NEW, "data");
    let gate = t.gate("GET", FILE_NEW);
    let c = connected(t);
    let fork = run(c.rewind_session("conv_a", "msg_3")).unwrap();
    let wrong_res = run(c.restore_rewound_prompt(&Rewound { session_id: "conv_other".into(), ..fork.clone() }));
    let mut pending = Box::pin(c.restore_rewound_prompt(&fork));
    assert!(still_pending(pending.as_mut()));
    c.disconnect();
    run(c.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    gate.open();
    let owner = connected_hosted(RouteTransport::with_prefix(MOUNT, false));
    let hosted_fork = rewound_for(&owner, "conv_rewound", vec![rewind_file("file_copy", "", "a.zip")]);
    let other_t = RouteTransport::with_prefix(MOUNT, false);
    other_t.queue_ok("GET", &format!("{MOUNT}/v1/me"), [r#"{"user_id":"other","is_admin":false}"#]);
    let other = connected_hosted(other_t);
    let other_res = run(other.restore_rewound_prompt(&hosted_fork));
    asserts! {
        copied_file(resp(200, 1, "1"), "model.sample", &pol).is_ok(); copied_file(resp(200, 1, "1"), "excluded.zip", &pol).is_err();
        copied_file(resp(200, 1, &(MAX_UNCOMPRESSED_IMAGE_BYTES + 1).to_string()), "image.tiff", &pol).unwrap_err().contains("5 MB");
        lines_after_connect(&other).is_empty();
    }
    eqs! { (wrong_res, run(pending), other_res) => (Err(E::NotConnected), Err(E::NotConnected), Err(E::NotConnected)); }
}

#[test]
fn skill_catalogs_commands_and_mentions() {
    let core = core_queue("GET", "/v1/skills", [
        (200, r#"{"skills":[{"name":"review","description":"Review diff"}],"warnings":["x"]}"#),
        (200, r#"{"skills":[{"name":"triage","description":"Triage"}]}"#),
        (409, r#"{"detail":"not ready"}"#),
        (200, r#"{"warnings":[]}"#),
    ]);
    let sk = run(core.session_skills("conv_a")).unwrap();
    let r1 = core.transport().taken().pop().unwrap();
    let hsk = run(core.host_skills("host_a", "claude-native", "/work/repo", Some("ag_1"))).unwrap();
    let r2 = core.transport().taken().pop().unwrap();
    let (e409, e_mal) = (run(core.session_skills("conv_a")), run(core.host_skills("host_a", "claude", "/w", None)));
    let t2 = RouteTransport::local();
    t2.queue_ok("POST", EV, [r#"{"queued":true,"item_id":"item_9"}"#, r#"{"queued":false}"#, r#"{"queued":true}"#]);
    let c2 = live(t2);
    let rec = record(&c2);
    let sent = run(c2.send_command("conv_a", "/review the diff", SendPayload::Skill { name: "review".into(), arguments: "the diff".into() })).unwrap();
    let cmp_q = run(c2.send_command("conv_a", "/compact", SendPayload::Compact)).unwrap().queued;
    c2.update_composer("conv_a", "explain it").unwrap();
    let reply = run(c2.send_queued_message("conv_a", "explain it", None, Some("claude-native"), &["src/lib.rs".into()])).unwrap();
    let w = c2.transport().writes();
    asserts! {
        sk.skills[0].name == "review" && sk.warnings == ["x"];
        sent.item_id.as_deref() == Some("item_9") && sent.draft.is_empty() && !cmp_q;
        rec.take().iter().any(|e| matches!(e, ClientEvent::TurnExpected { expectation: 1, .. }));
    }
    chk! { e409 => Err(E::HttpStatus { status: 409 }); e_mal => Err(E::MalformedResponse { .. }); }
    eqs! {
        (query_value(&r1, "session_id").as_deref(), hsk.skills[0].name.as_str(), query_value(&r2, "host_id").as_deref(), query_value(&r2, "agent_id").as_deref()) => (Some("conv_a"), "triage", Some("host_a"), Some("ag_1"));
        (reply.draft.as_str(), body_json(&w[0]), body_json(&w[1]), body_json(&w[2])["data"]["content"][0]["text"].clone()) => ("", json!({"type": "slash_command", "data": {"kind": "skill", "name": "review", "arguments": "the diff"}}), json!({"type": "compact", "data": {}}), json!("[Attached: src/lib.rs]\n\nexplain it"));
    }
}

#[test]
fn clear_context_offline_hold_and_background_titles() {
    let t = RouteTransport::local();
    t.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"session_event_types":["message","clear"]}"#)
        .queue_ok("POST", EV, [r#"{"queued":false}"#, r#"{"queued":false,"session_id":"conv_b"}"#]);
    let core = live(t);
    let clears = run(core.slash_options()).unwrap().server_clears;
    let c1 = run(core.clear_context("conv_a"));
    let clear_body = core.transport().last_body();
    let c2 = run(core.clear_context("conv_a"));
    cache_row(&core, r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#);
    let ro = run(core.clear_context("conv_a"));
    let t2 = RouteTransport::local();
    let (off, down, ok) = (
        r#"{"error":{"code":"host_offline","message":"The host is offline."}}"#,
        r#"{"error":{"code":"runner_unavailable","message":"x"}}"#,
        r#"{"queued":true}"#,
    );
    t2.queue("POST", EV, [(503, off), (503, down), (200, ok), (200, ok)]);
    let c_off = live(t2);
    let err = run(c_off.send_command("conv_a", "hello", SendPayload::Message)).unwrap_err();
    let blocked = c_off.is_send_blocked("conv_a").unwrap();
    let hold_hdr = header(&c_off.transport().writes().pop().unwrap(), "x-omnigent-hold-when-host-offline").map(str::to_owned);
    let unc = run(c_off.send_command("conv_a", "hi", SendPayload::Message));
    run(c_off.send_command("conv_a", "first", SendPayload::Message)).unwrap();
    c_off.set_background_session_titles(false);
    run(c_off.send_command("conv_a", "second", SendPayload::Message)).unwrap();
    let w = c_off.transport().writes();
    let hdr = "X-Omnigent-Background-Session-Titles";
    asserts! { clears; !blocked; header(&w[2], hdr).is_none() && header(&w[3], hdr) == Some("off"); }
    chk! { err => E::HostOffline { message } if message == "The host is offline."; unc => Err(E::DeliveryUncertain { .. }); }
    eqs! { (c1, clear_body, c2, ro, hold_hdr.as_deref()) => (Ok(None), json!({"type": "clear", "data": {}}), Ok(Some("conv_b".into())), Err(E::ReadOnly), Some("on")); }
}

fn tool_session(extra: &str) -> String {
    merge(json_str(r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"harness":"claude-native"}"#), &json_str(extra)).to_string()
}

#[test]
fn side_chat_discovery_creation_and_binding() {
    const SIDE: &str = "/v1/sessions/conv_side";
    let side_chat = |source: &str| {
        let t = RouteTransport::local();
        let side = r#"{"id":"conv_side","status":"idle","created_at":2,"permission_level":4,"runner_id":"run_1","labels":{"omnigent.side_chat":"1"}}"#;
        t.on_ok("GET", SESS, tool_session(source))
            .on_ok("POST", "/v1/sessions/conv_a/fork", side)
            .on_ok("PATCH", SIDE, side)
            .on("POST", "/v1/sessions/conv_side/events", 202, r#"{"queued":true,"item_id":"item_1"}"#);
        t
    };
    let path = "/v1/sessions/conv_a/side_chats";
    let c = core_queue("GET", path, [(200, r#"{"data":[{"id":"s2"},{"id":"s2"},{"id":"s3"}]}"#), (404, "{}"), (200, r#"{"data":[{"id":"s4"},{}]}"#)]);
    let (ls1, par, ls2, ls3) = (
        run(c.list_side_chats("conv_a")).unwrap(),
        lock(&c.state).routing.parent("s2").map(str::to_owned),
        run(c.list_side_chats("conv_a")),
        run(c.list_side_chats("conv_a")),
    );
    let c2 = connected(side_chat(r#"{"runner_id":"run_1","runner_online":true,"host_id":"h1"}"#));
    let empty_err = run(c2.create_side_chat("conv_a", " \n", &SideChatConfig::default()));
    let cfg = SideChatConfig { model_override: Some("gpt-5".into()), reasoning_effort: Some("high".into()) };
    let StartedSideChat::Created(cr) = run(c2.start_side_chat("conv_a", Some("claude-native"), "Why?", &cfg)).unwrap() else { panic!() };
    let b = c2.transport().write_bodies();
    let row = |id: &str, on: bool| format!(r#"{{"id":"conv_side","status":"idle","created_at":2,"permission_level":4,"runner_id":{id},"runner_online":{on}}}"#);
    let t3 = side_chat(r#"{"runner_id":"run_1","runner_online":true}"#);
    t3.on_ok("POST", "/v1/sessions/conv_a/fork", row("null", false));
    let c3 = connected(t3);
    c3.transport().queue_ok("PATCH", SIDE, [row(r#""run_1""#, true), row("null", false), r#"{"id":7}"#.into()]);
    let def = SideChatConfig::default();
    let (sc1, sc2, sc3) = (
        run(c3.create_side_chat("conv_a", "Why?", &def)).unwrap().first_message,
        run(c3.create_side_chat("conv_a", "Why?", &def)).unwrap().first_message,
        run(c3.create_side_chat("conv_a", "Why?", &def)),
    );
    let c4 = connected(side_chat(r#"{"runner_id":"run_1","runner_online":false,"host_id":"h1","host_online":false,"host_resumable":true}"#));
    c4.transport().on_ok("POST", EV, r#"{"recovered":true}"#);
    let sc4 = run(c4.create_side_chat("conv_a", "Why?", &def));
    asserts! { ls3.is_err(); !lock(&c.state).side_chats.contains("s4"); c.transport().taken().iter().filter(|r| path_of(r) == path).all(|r| r.url.ends_with("?limit=20")); }
    chk! { cr.first_message => FirstMessage::Sent(_); sc1 => FirstMessage::Sent(_); sc2 => FirstMessage::Failed(E::ExecutionUnavailable { .. }); sc3 => Err(E::DeliveryUncertain { .. }); sc4 => Err(E::ExecutionUnavailable { .. }); }
    eqs! {
        (ls1, par.as_deref(), ls2) => (vec!["s2".to_owned(), "s3".to_owned()], Some("conv_a"), Ok(Vec::new()));
        (empty_err, cr.session_id.as_str(), b[0].clone(), b[1].clone()) => (Err(E::EmptyMessage), "conv_side", json_str(r#"{"title":"Side chat","side_chat":true,"model_override":"gpt-5","reasoning_effort":"high"}"#), json!({"runner_id": "run_1"}));
        c4.transport().write_bodies() => [json!({"type": "retry_session", "data": {}})];
    }
}

#[test]
fn codex_side_chat_policies_and_row_filtering() {
    let def = SideChatConfig::default();
    let t = RouteTransport::local();
    t.queue("POST", EV, [
        (200, "bad"), (202, r#"{"queued":true}"#),
        (400, r#"{"error":{"code":"invalid_input","message":"Host is too old."}}"#),
        (200, r#"{"queued":false,"denied":true,"reason":"No."}"#),
    ]);
    let c = live(t);
    c.update_composer("conv_a", "A draft").unwrap();
    let send_unc = run(c.send_command("conv_a", "Hi", SendPayload::Message));
    let side = || run(c.start_side_chat("conv_a", Some("codex-native"), "Why?", &def));
    let (s1, w1, draft) = (side(), c.transport().writes().remove(1), c.composer_text("conv_a").unwrap());
    let (s2, s3) = (side(), side());
    let st = side_chat_start(Some("codex-native".into()), Some("why?".into()));
    let forked: BTreeMap<String, String> = [(SIDE_CHAT_LABEL.into(), "1".into()), ("omnigent.fork.source_id".into(), "conv_b".into())].into();
    let cf = core_local();
    let row = |id: &str, st: &str, labels: Value| json!({"id": id, "agent_id": "a", "status": st, "created_at": 1, "updated_at": 2, "title": id, "labels": labels});
    let rec = record(&cf);
    let err_rows = cf.apply_session_rows(vec![
        row("c1", "idle", Value::Null), row("bad", "future", Value::Null),
        row("side", "idle", json!({SIDE_CHAT_LABEL: "1", SIDE_CHAT_SOURCE_LABEL: "conv_a"})),
    ]);
    cf.apply_session_rows(vec![row("side", "idle", Value::Null)]).unwrap();
    let ids: Vec<String> = rec.take().into_iter().flat_map(|e| match e { ClientEvent::SessionsChanged { sessions } => sessions, _ => Vec::new() }).map(|s| s.id).collect();
    asserts! {
        message_forks_side_chat(Some("codex-native".into()), " /side why?"); !message_forks_side_chat(Some("codex-native".into()), "/sidebar x");
        offers_side_chat(Some("claude-native".into()), Some(true), Some(1)); err_rows.is_err();
    }
    chk! {
        send_unc => Err(E::DeliveryUncertain { .. }); s2 => Err(E::Rejected { .. });
        s3 => Err(E::MessageDenied { reason: Some(r) }) if r == "No."; st.delivery => SideChatDelivery::SendToParent;
    }
    eqs! {
        (s1, body_json(&w1)["data"]["content"][0]["text"].as_str(), header(&w1, "x-omnigent-hold-when-host-offline"), draft.as_str()) => (Ok(StartedSideChat::AwaitingFork), Some("/side Why?"), Some("on"), "A draft");
        run(core_local().start_side_chat("conv_a", Some("codex-native"), "Why?", &def)) => Err(E::StreamNotReady);
        (st.draft.as_str(), reply_quote("Look:", "one\r\ntwo\n").as_str(), side_chat_source_id(&forked), side_chat_inherited_before(Some(&forked), Some("claude-native"), 7)) => ("> why?\n\n", "Look:\n\n> one\n> two\n\n", Some("conv_b"), Some(7));
        ids => ["c1"];
    }
}

#[test]
fn plan_mode_quick_answer_and_goal_lifecycle() {
    let ok = tool_session(r#"{"labels":{"omnigent.codex_native.collaboration_mode":"plan"}}"#);
    let c = core_queue_ok("PATCH", SESS, [ok, r#"{"id":5}"#.into()]);
    c.transport().ok(EV, r#"{"queued":true}"#);
    let (pm1, pm2, dis) = (run(c.set_plan_mode("conv_a", true)), run(c.set_plan_mode("conv_a", true)), run(c.dismiss_quick_answer("conv_a")));
    for_cases! { (strict, body, ok_res) in {
        (true, r#"{"goal":null}"#, true); (false, r#"{"goal":null}"#, false);
        (true, r#"{"available":false,"goal":null}"#, false); (false, r#"{"available":true,"goal":null}"#, true);
    } {
        let c = core_ok("/v1/sessions/conv_a/codex_goal", body);
        assert_eq!(run(c.refresh_session_goal("conv_a", strict)).is_ok(), ok_res);
        assert_eq!(header(&c.transport().taken().pop().unwrap(), "X-Omnigent-Codex-Goal-Read"), strict.then_some("strict"));
    }}
    let path = "/v1/sessions/conv_a/codex_goal";
    let goal = r#"{"goal":{"thread_id":"t","objective":"Ship it","status":"active","token_budget":40000,"tokens_used":1200,"time_used_seconds":180}}"#;
    let bad = r#"{"goal":{"thread_id":"t","objective":"x","status":"active","token_budget":"many"}}"#;
    let cg = core_queue_ok("GET", path, [goal, r#"{"goal":null}"#, bad]);
    cg.transport()
        .queue_ok("PUT", path, [goal, bad])
        .on_ok("PATCH", "/v1/sessions/conv_a/codex_goal/status", goal.replace("active", "paused"))
        .queue_ok("DELETE", path, [r#"{"cleared":true}"#, "{}"]);
    let (g1, g2, g3) = (
        run(cg.refresh_session_goal("conv_a", true)).unwrap().unwrap(),
        run(cg.refresh_session_goal("conv_a", true)),
        run(cg.refresh_session_goal("conv_a", true)),
    );
    let s_empty = run(cg.set_session_goal("conv_a", " ", None, None));
    run(cg.set_session_goal("conv_a", " Ship it ", None, Some(true))).unwrap();
    let (s_bad, paused, clr1, clr2) = (
        run(cg.set_session_goal("conv_a", "x", None, None)),
        run(cg.set_session_goal_active("conv_a", false)).unwrap().unwrap(),
        run(cg.clear_session_goal("conv_a")),
        run(cg.clear_session_goal("conv_a")),
    );
    asserts! { g1.can_pause(); !g1.can_resume(); paused.can_resume(); }
    chk! { pm2 => Err(E::DeliveryUncertain { .. }); g3 => Err(E::MalformedResponse { .. }); s_bad => Err(E::DeliveryUncertain { .. }); clr2 => Err(E::DeliveryUncertain { .. }); }
    eqs! {
        (codex_plan_mode(Some("codex-native-ui".into()), Some("Plan".into())), codex_plan_mode(Some("claude-native-ui".into()), Some("plan".into()))) => (Some(true), None);
        (pm1, dis, c.transport().write_bodies()[2].clone()) => (Ok(true), Ok(()), json!({"type": "external_btw_dismiss", "data": {}}));
        (goal_control(None, Some("codex-native".into()), None, None), goal_command(" ship it ").as_deref()) => (Some(GoalControl::Managed), Some("/goal ship it"));
        (g1.objective.as_str(), g2, s_empty, clr1) => ("Ship it", Ok(None), Err(E::EmptyMessage), Ok(true));
    }
}

#[test]
fn preview_scoping_media_check_and_401_disconnect() {
    const CONTENT: &str = "/v1/sessions/conv_a/resources/files/file_1/content";
    let png = |s| typed_reply(s, "image/png", b"\x89PNG");
    let t = RouteTransport::local();
    t.enqueue("GET", CONTENT, vec![png(200), png(200), png(200), typed_reply(200, "image/svg+xml", b"<svg/>"), png(401)]);
    let c = connected(t);
    let get = |r: &str| run(c.attachment_preview("conv_a", r));
    let full = format!("{LOCAL}{CONTENT}");
    for r in ["file_1", CONTENT, full.as_str()] {
        let p = get(r).unwrap();
        assert!(p.file_extension == "png" && p.data == b"\x89PNG");
    }
    for r in ["https://example.com/cat.png", "/v1/sessions/conv_b/resources/files/file_1/content", "../file_1"] {
        assert_eq!(get(r), Err(E::Preview(PE::NotASessionFile)));
    }
    let (media, r401) = (get("file_1").unwrap_err(), get("file_1"));
    let sent = c.transport().taken();
    let hits: Vec<_> = sent.iter().filter(|r| r.url.contains("/resources/")).collect();
    let gated = RouteTransport::local();
    let gate = gated.gate("GET", CONTENT);
    gated.enqueue("GET", CONTENT, vec![png(200)]);
    let c2 = connected(gated);
    let mut fetching = pin!(c2.attachment_preview("conv_a", "file_1"));
    asserts! { !c.is_connected(); hits.len() == 5 && header(hits[0], "Accept") == Some("*/*"); still_pending(fetching.as_mut()); }
    c2.disconnect();
    gate.open();
    chk! { media => E::Preview(PE::UnsupportedMedia { .. }); }
    eqs! { (r401, run(fetching).map(|_| ())) => (Err(E::Preview(PE::Unauthorized)), Err(E::NotConnected)); }
}

#[test]
fn export_orders_pages_and_rejects_cycles_and_non_objects() {
    let c = core_ok(SESS, r#"{"id":"conv_a","title":"T"}"#);
    c.transport().queue_ok("GET", ITEMS, [
        r#"{"data":[{"id":"i1","type":"message"}],"has_more":true,"last_id":"i1"}"#,
        r#"{"data":[{"id":"i2","type":"message"}],"has_more":false}"#,
    ]);
    let text = run(c.export_transcript("conv_a")).unwrap();
    let reqs = c.transport().taken();
    let pages: Vec<_> = reqs.iter().filter(|r| r.url.contains("/items")).collect();
    let pg = |id: &str| format!(r#"{{"data":[{{"id":"{id}","type":"message"}}],"has_more":true,"last_id":"{id}"}}"#);
    c.transport().queue_ok("GET", ITEMS, [pg("i1"), pg("i2"), pg("i1")]);
    assert!(text.ends_with('\n'));
    chk! { super::export::record("item", json!(5), "/v1/x") => Err(E::MalformedResponse { detail }) if detail == "/v1/x: not an object"; }
    eqs! {
        text.lines().map(json_str).collect::<Vec<_>>() => vec![json!({"record_type":"session_meta","id":"conv_a","title":"T"}), json!({"record_type":"item","id":"i1","type":"message"}), json!({"record_type":"item","id":"i2","type":"message"})];
        (query_value(pages[0], "order").as_deref(), query_value(pages[0], "after"), query_value(pages[1], "after").as_deref(), run(c.export_transcript("conv_a"))) => (Some("asc"), None, Some("i1"), Err(E::InvalidPagination));
    }
}
