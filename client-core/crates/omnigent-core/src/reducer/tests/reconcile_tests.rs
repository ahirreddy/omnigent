//! Tests of `crate::reconcile`: monotonic snapshots, hydration streaming, configuration/metadata
//! epochs, workspace access, side-chat labels, sandbox launch, and optimistic turn status.

use omnigent_protocol::{ConversationItem, FromWire, SessionListItem, SessionSnapshot};
use serde_json::{Value, json};

use super::*;
use crate::reducer::tests::{
    assistant, decode_items, fixture, fixture_lines, parse_json, sse_data, swift_snapshot, user,
};
use crate::reducer::{ChangeSet, ConversationSnapshot, ReportedValue, Row, SessionHeader};
use crate::sandbox_state::LaunchStage;

const SESSION: &str = "conv_a";
const CONFIG: &str = "sessions/SessionConfiguration--";
const HYD: &str = "LocalServerHydrationStreaming--";

fn resp(path: &str) -> Value {
    fixture(path)["response"].clone()
}
fn snap(value: Value) -> SessionSnapshot {
    SessionSnapshot::from_value(value).unwrap()
}
fn cfg_snap(suffix: &str) -> SessionSnapshot {
    snap(resp(&format!("{CONFIG}{suffix}")))
}
fn list_item(raw: &str) -> SessionListItem {
    serde_json::from_str(raw).unwrap()
}
fn min_snap(extra: &str) -> SessionSnapshot {
    let mut base = parse_json(r#"{"id":"conv_a","status":"idle","created_at":1}"#);
    if let Value::Object(map) = parse_json(extra) {
        base.as_object_mut().unwrap().extend(map);
    }
    snap(base)
}
fn hdr_of(extra: &str, prev: Option<&SessionHeader>) -> SessionHeader {
    header_from_snapshot(&min_snap(extra), prev).unwrap()
}
fn history(path: &str) -> Vec<ConversationItem> {
    let mut items = decode_items(resp(path)["data"].as_array().unwrap());
    items.reverse();
    items
}
fn rows_of(msg: &Value) -> Vec<SessionListItem> {
    let key = if msg["items"].is_array() {
        "items"
    } else {
        "data"
    };
    let one = |r: &Value| SessionListItem::from_value(r.clone()).unwrap();
    msg[key].as_array().unwrap().iter().map(one).collect()
}
fn ws_rows(suffix: &str, idx: usize, low: bool) -> Vec<SessionListItem> {
    let mut msg = fixture_lines(&format!("{CONFIG}{suffix}"))[idx]["message"].clone();
    let key = if msg.get("items").is_some() {
        "items"
    } else {
        "data"
    };
    if low && let Some(rs) = msg[key].as_array_mut() {
        for r in rs {
            r["reasoning_effort"] = json!("low");
        }
    }
    rows_of(&msg)
}
fn effort_of(header: Option<&SessionHeader>) -> Option<&str> {
    header?.settings.as_ref()?.reasoning_effort.value()
}
fn writable() -> SessionSnapshot {
    let p = "sessions/LocalServerSessionClient--_shared--writable-session.json";
    snap(resp(p))
}
fn h_sse(base: &str, label: &str) -> Vec<Value> {
    let rel = format!("{base}--{label}.jsonl");
    let full = format!("{}/../../fixtures/sse/{rel}", env!("CARGO_MANIFEST_DIR"));
    if std::path::Path::new(&full).exists() {
        sse_data(&rel)
    } else {
        Vec::new()
    }
}

struct Sync(ConversationSync);

impl Sync {
    fn new() -> Self {
        Self(ConversationSync::new(SESSION))
    }
    fn seeded() -> Self {
        let hdr = header_from_snapshot(&writable(), None).unwrap();
        let mut s = ConversationSnapshot::new(hdr);
        s.rows = vec![user("question", "Question")];
        let mut out = Self::new();
        out.0.adopt(s);
        out
    }
    fn idle(harness: &str) -> Self {
        let mut s = Self::new();
        let r = s.0.open_stream();
        s.done_min(&r, &format!(r#"{{"harness":"{harness}"}}"#));
        s
    }
    fn send(&mut self, events: &[Value]) {
        for ev in events {
            self.0.handle_event(ev.clone()).unwrap();
        }
    }
    fn ev(&mut self, raw: &str) -> SyncUpdate {
        self.0.handle_event(parse_json(raw)).unwrap()
    }
    fn done(
        &mut self,
        r: &HydrationRequest,
        s: &SessionSnapshot,
        xs: &[ConversationItem],
    ) -> SyncUpdate {
        self.0.finish_hydration(r, s, xs).unwrap()
    }
    fn done_min(&mut self, r: &HydrationRequest, extra: &str) -> SyncUpdate {
        self.done(r, &min_snap(extra), &[])
    }
    fn hdr(&self) -> &SessionHeader {
        &self.0.published().unwrap().header
    }
    fn effort(&self) -> Option<&str> {
        effort_of(Some(self.hdr()))
    }
    fn rows(&self, f: fn(&Row) -> &str) -> Vec<&str> {
        self.0.published().unwrap().rows.iter().map(f).collect()
    }
    fn push_low_ws(&mut self, suffix: &str) {
        self.0.handle_list_rows(&ws_rows(suffix, 0, true)).unwrap();
    }
}

#[test]
fn conversation_state_enforces_session_identity_and_monotonic_revisions() {
    let initial = swift_snapshot(&fixture("sessions/DemoFixtures--demo-design.json"));
    let mut state = ConversationState::new(initial.clone());
    let mut next = initial.clone();
    next.revision += 1;
    next.decisions[0].answered = true;
    next.header.status = TurnStatus::Idle;
    next.rows.push(assistant("next", "Ready."));
    assert!(state.apply(next.clone()) && state.snapshot().pending_decisions().count() == 0);
    assert!(!state.apply(initial.clone()));
    let mut equal = initial;
    equal.revision = next.revision;
    let mut other = swift_snapshot(&fixture("sessions/DemoFixtures--demo-question.json"));
    other.revision = 100;
    assert!(!state.apply(equal) && !state.apply(other) && *state.snapshot() == next);
}

#[test]
fn hydration_preserves_growing_previews_and_retires_committed_rows() {
    let ws = writable();
    for (seeded, name, want) in [
        (
            true,
            "RehydrationKeepsGrowingTextAndChunkIndicesWithoutReplayingDeltas",
            "Hello world!",
        ),
        (
            true,
            "ShorterPersistedPrefixCannotReplaceTextThatGrewDuringHydration",
            "Hello world!",
        ),
        (
            false,
            "HydratedCommitReplacesLivePreviewWithoutDuplicatingText",
            "saved",
        ),
    ] {
        let base = format!("{HYD}{name}");
        let items = history(&format!("items/{base}--history.json"));
        let mut s = if seeded { Sync::seeded() } else { Sync::new() };
        if seeded {
            s.send(&h_sse(&base, "before"));
        }
        let req = s.0.request_hydration().unwrap();
        s.send(&h_sse(&base, if seeded { "during" } else { "before" }));
        s.done(&req, &ws, &items);
        s.send(&h_sse(&base, "after"));
        let got = s.rows(if seeded { |r| &r.text } else { |r| &r.id });
        let first = if seeded { "Question" } else { "question" };
        assert_eq!(got, [first, want], "{name}");
    }
}

#[test]
fn consumed_input_reconnect_and_stopped_sync_boundaries() {
    let b = format!("{HYD}ConsumedInputIsPublishedImmediatelyAndItsEffectIsNotRepeatedOnHydration");
    let items = history(&format!("items/{b}--history.json"));
    let mut s = Sync::seeded();
    let req = s.0.request_hydration().unwrap();
    let upd =
        s.0.handle_event(sse_data(&format!("{b}--live.jsonl"))[0].clone())
            .unwrap();
    assert_eq!(upd.effects.consumed_item_id.as_deref(), Some("next"));
    assert_eq!(upd.effects.consumed_pending_id.as_deref(), Some("pending"));
    let done = s.done(&req, &writable(), &items);
    assert!(done.effects.consumed_item_id.is_none() && s.rows(|r| &r.id) == ["question", "next"]);
    let mut rec = Sync::seeded();
    let d = |i: u8, t: &str| {
        format!(
            r#"{{"type":"response.output_text.delta","message_id":"native1","index":{i},"delta":"{t}"}}"#
        )
    };
    rec.ev(&d(4, "stale"));
    let req = rec.0.open_stream();
    rec.ev(&d(4, "fresh"));
    rec.ev(&d(5, " tail"));
    rec.done(&req, &writable(), &[]);
    assert_eq!(rec.rows(|r| &r.text), ["Question", "fresh tail"]);
    rec.0.stop();
    let late = rec.ev(r#"{"type":"response.output_text.delta","delta":"late"}"#);
    assert!(rec.0.request_hydration().is_none() && late.changes == ChangeSet::default());
}

#[test]
fn native_goal_and_model_reports_survive_stale_hydration_and_harness_switch() {
    let raw = r#"{"id":"conv_a","status":"idle","created_at":1,"harness":"codex-native","native_goal":{"source":"codex-native","reported_at":10,"goal":{"objective":"Finish","status":"active"}},"labels":{"omnigent.wrapper":"codex-native-ui"},"reported_reasoning_effort":{"value":"low"},"reasoning_effort":"low","reported_model":"before","llm_model":"before","model_override":"requested"}"#;
    let stale: SessionSnapshot = serde_json::from_str(raw).unwrap();
    let mut s = Sync::new();
    s.0.adopt(ConversationSnapshot::new(
        header_from_snapshot(&stale, None).unwrap(),
    ));
    let req = s.0.request_hydration().unwrap();
    s.ev(r#"{"type":"session.goal.updated","conversation_id":"conv_a","source":"codex-native","reported_at":11,"goal":null}"#);
    s.ev(r#"{"type":"session.model","conversation_id":"conv_a","model":"after"}"#);
    s.ev(r#"{"type":"session.native_reasoning_effort","conversation_id":"conv_a","reported_reasoning_effort":{"value":"high"}}"#);
    s.done(&req, &stale, &[]);
    let cfg = s.hdr().settings.as_ref().unwrap();
    let rep = cfg.reported_reasoning_effort.as_ref();
    assert_eq!(cfg.base_model.as_deref(), Some("after"));
    assert_eq!(cfg.model_override.value(), Some("requested"));
    assert_eq!(rep.and_then(ReportedValue::value), Some("high"));
    s.0.handle_list_rows(&[list_item(raw)]).unwrap();
    assert!(s.hdr().goal_observation.as_ref().unwrap().goal.is_none());
    let orig_raw = r#"{"harness":"claude-native","native_goal":{"source":"claude-native","reported_at":100,"goal":null}}"#;
    let sw_raw = r#"{"harness":"codex-native","native_goal":{"source":"codex-native","reported_at":10,"goal":null}}"#;
    let mut sw = Sync::new();
    sw.0.adopt(ConversationSnapshot::new(hdr_of(
        sw_raw,
        Some(&hdr_of(orig_raw, None)),
    )));
    sw.ev(r#"{"type":"session.goal.updated","conversation_id":"conv_a","source":"claude-native","reported_at":150,"goal":null}"#);
    assert_eq!(
        sw.hdr().goal_observation.as_ref().unwrap().source,
        "codex-native"
    );
}

#[test]
fn crossed_events_reject_stale_configuration_reads_and_preserve_buffers() {
    let sse = |s: &str| sse_data(&format!("SessionConfiguration--{s}"));
    let chk = |s: &mut Sync, r: &ConfigurationRead, f: &str| {
        s.0.finish_configuration_read(r, &cfg_snap(f))
            .map(|(h, _)| h)
    };
    let stale_err = Err(ConfigurationReadError::ChangedElsewhere);
    let n = "StreamEventCrossingSnapshotReadRejectsStaleConfiguration";
    let mut sc = Sync::new();
    let r = sc.0.begin_configuration_read(SESSION);
    sc.send(&sse(&format!("{n}--event.jsonl")));
    assert_eq!(chk(&mut sc, &r, &format!("{n}--snapshot.json")), stale_err);
    let n = "ListEventCrossingSnapshotReadRejectsStaleConfiguration";
    let mut lc = Sync::new();
    let r = lc.0.begin_configuration_read(SESSION);
    lc.push_low_ws(&format!("{n}--ws.jsonl"));
    assert_eq!(chk(&mut lc, &r, &format!("{n}--snapshot.json")), stale_err);
    assert_eq!(effort_of(lc.0.ledger().header(SESSION)), Some("low"));
    let n = "StableConfigurationReadSupersedesBufferedSettingsButKeepsText";
    let mut buf = Sync::new();
    buf.0.request_hydration().unwrap();
    buf.send(&sse(&format!("{n}--buffered.jsonl")));
    let or = buf.0.begin_configuration_read("other");
    let os_raw = r#"{"id":"other","status":"idle","created_at":1}"#;
    let os: SessionSnapshot = serde_json::from_str(os_raw).unwrap();
    buf.0.finish_configuration_read(&or, &os).unwrap();
    let before = buf.0.buffered_event_types();
    assert_eq!(before, ["session.model", "response.output_text.delta"]);
    let r = buf.0.begin_configuration_read(SESSION);
    chk(&mut buf, &r, &format!("{n}.json")).unwrap();
    assert_eq!(buf.0.buffered_event_types(), ["response.output_text.delta"]);
}

#[test]
fn slow_history_list_and_sparse_reads_never_rollback_newer_metadata() {
    let n = "SlowHistoryCannotRollbackNewerMetadata";
    let mut slow = Sync::new();
    let items = history(&format!("items/SessionConfiguration--{n}--items.json"));
    let req = slow.0.open_stream();
    slow.push_low_ws(&format!("{n}--ws.jsonl"));
    let upd = slow.done(&req, &cfg_snap(&format!("{n}--session.json")), &items);
    assert!(slow.effort() == Some("low") && upd.hydrate.is_some());
    let n = "SlowListAndInventoryCannotRollbackNewerMetadata";
    let mut list = Sync::new();
    let page = rows_of(&resp(&format!("{CONFIG}{n}--list.json")));
    let r = list.0.begin_list_read();
    list.push_low_ws(&format!("{n}--ws.jsonl"));
    let headers = list.0.finish_list_read(&r, &page).unwrap().headers;
    assert_eq!(effort_of(headers.first()), Some("low"));
    let n = "SparseChangeHydrationCannotOverwriteLaterCompleteMetadata";
    let mut sp = Sync::new();
    let orig = cfg_snap(&format!("{n}--session.json"));
    let init = sp.0.open_stream();
    sp.done(&init, &orig, &[]);
    let ws1 = ws_rows(&format!("{n}--ws.jsonl"), 1, false);
    let req = sp.0.handle_list_rows(&ws1).unwrap().hydrate.unwrap();
    sp.push_low_ws(&format!("{n}--ws.jsonl"));
    sp.done(&req, &orig, &[]);
    assert_eq!(sp.effort(), Some("low"));
}

#[test]
fn browser_and_devtools_actions_deduplicate_with_bounded_memory() {
    let act = |s: &mut Sync, raw: &str| s.ev(raw).effects.browser_action.map(|a| a.action);
    let mut s = Sync::new();
    let first = s.0.open_stream();
    let nav = r#"{"type":"browser.action_request","action_id":"b1","action":"navigate","args":{"url":"https://example.com"}}"#;
    assert_eq!(act(&mut s, nav).as_deref(), Some("navigate"));
    let hyd = s.done_min(&first, r#"{"status":"running"}"#);
    assert!(hyd.effects.browser_action.is_none());
    s.0.open_stream();
    assert_eq!(act(&mut s, nav), None);
    let dt =
        r#"{"type":"browser.devtools_request","action_id":"d1","action":"tabs.list","args":{}}"#;
    assert!(act(&mut s, dt).as_deref() == Some("devtools.tabs.list") && act(&mut s, dt).is_none());
    let mut cap = Sync::seeded();
    let ev = |i: usize| {
        format!(r#"{{"type":"browser.action_request","action_id":"a{i}","action":"open"}}"#)
    };
    assert!(act(&mut cap, &ev(0)).is_some());
    for i in 1..=MAX_REMEMBERED_BROWSER_ACTIONS {
        cap.ev(&ev(i));
    }
    assert!(act(&mut cap, &ev(0)).is_some());
}

#[test]
fn workspace_file_access_and_side_chat_label_projection() {
    for spec in "null:false:true 2:false:true 1:false:false 1:true:true".split(' ') {
        let p: Vec<&str> = spec.split(':').collect();
        let extra = format!(
            r#"{{"permission_level":{},"share_workspace_files":{}}}"#,
            p[0], p[1]
        );
        let acc = hdr_of(&extra, None).workspace_file_access.unwrap();
        assert_eq!(acc.editor || acc.shared, p[2] == "true");
    }
    let mut cross = Sync::new();
    let open = cross.0.open_stream();
    let row = list_item(r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#);
    cross.0.handle_list_rows(&[row]).unwrap();
    cross.done_min(
        &open,
        r#"{"permission_level":2,"share_workspace_files":false}"#,
    );
    let acc = cross.hdr().workspace_file_access.unwrap();
    assert!(!acc.editor && !acc.shared);
    let tag = r#""omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_nickname":"Side chat","#;
    for spec in "1:true:false 1:false:true 0:true:true".split(' ') {
        let p: Vec<&str> = spec.split(':').collect();
        let w = if p[0] == "1" { tag } else { "" };
        let ex = format!(
            r#"{{"labels":{{"omnigent.closed":"true",{w}"omnigent.codex_native.side_chat_resume":"{}"}}}}"#,
            p[1]
        );
        assert_eq!(hdr_of(&ex, None).settings.unwrap().closed, p[2] == "true");
    }
}

#[test]
fn header_defaults_dedup_history_removal_and_buffer_overflow_guards() {
    let odd = header_from_snapshot(&min_snap(r#"{"status":"odd"}"#), None);
    assert!(matches!(odd, Err(ProjectionError::UnknownStatus { .. })));
    let named_raw = r#"{"title":"Named","permission_level":4,"archived":true}"#;
    let clear_raw = r#"{"title":null,"permission_level":null,"archived":null}"#;
    let cleared = hdr_of(clear_raw, Some(&hdr_of(named_raw, None)));
    assert!(cleared.title == UNTITLED_SESSION && cleared.read_only && !cleared.archived);
    let row = list_item(r#"{"id":"conv_a","status":"failed","created_at":1}"#);
    let msg = header_from_list_item(&row, None).unwrap().failure_message;
    assert_eq!(msg.as_deref(), Some(DEFAULT_FAILURE_MESSAGE));
    let raw_items = r#"[{"id":"a","type":"message","role":"user","content":"first"},{"id":"b","type":"message","role":"assistant","content":"second"},{"id":"a","type":"message","role":"user","content":"edited"}]"#;
    let items: Vec<ConversationItem> = serde_json::from_str(raw_items).unwrap();
    let rows = history_rows(&items).unwrap();
    assert!(rows[0].text == "edited" && rows[1].text == "second");
    let mut s = Sync::seeded();
    s.0.open_stream();
    for _ in 0..MAX_BUFFERED_EVENTS {
        s.ev(r#"{"type":"session.title","title":"x"}"#);
    }
    let over =
        s.0.handle_event(parse_json(r#"{"type":"session.title","title":"y"}"#));
    assert!(
        matches!(over, Err(SyncError::BufferOverflow { limit }) if limit == MAX_BUFFERED_EVENTS)
    );
    assert!(s.0.handle_removed(&[SESSION.into()]) && s.0.request_hydration().is_none());
}

#[test]
fn sandbox_launch_hydration_and_turn_status_expectation_lifecycle() {
    let stage = |s: &Sync| s.hdr().sandbox_launch.as_ref().map(|l| l.stage);
    let mut sb = Sync::new();
    let req = sb.0.request_hydration().unwrap();
    sb.done_min(&req, r#"{"sandbox_status":{"stage":"cloning"}}"#);
    assert_eq!(stage(&sb), Some(LaunchStage::Cloning));
    let raw =
        r#"{"type":"session.sandbox_status","conversation_id":"conv_a","stage":"connecting"}"#;
    let upd = sb.ev(raw);
    sb.done_min(&upd.hydrate.unwrap(), r#"{"sandbox_status":null}"#);
    assert_eq!(stage(&sb), Some(LaunchStage::Ready));
    let st_ev = |st: &str| {
        format!(r#"{{"type":"session.status","conversation_id":"conv_a","status":"{st}"}}"#)
    };
    let mut turn = Sync::idle("codex-native");
    let req = turn.0.request_hydration().unwrap();
    let run = st_ev("running");
    turn.ev(&run);
    turn.ev(r#"{"type":"response.in_progress","response":{"id":"resp_wrapper"}}"#);
    turn.ev(r#"{"type":"response.completed","response":{"id":"resp_wrapper"}}"#);
    turn.ev(r#"{"type":"session.status","conversation_id":"conv_a","status":"running","response_id":"codex_turn"}"#);
    turn.done_min(&req, r#"{"status":"idle"}"#);
    assert_eq!(turn.hdr().status, TurnStatus::Running);
    let st = |u: SyncUpdate| u.changes.header.unwrap().status;
    let mut opt = Sync::idle("codex-native");
    assert_eq!(st(opt.0.expect_turn(1)), TurnStatus::Running);
    opt.0.expect_turn(2);
    assert_eq!(opt.0.end_turn_expectation(1).changes, ChangeSet::default());
    assert_eq!(st(opt.0.end_turn_expectation(2)), TurnStatus::Idle);
    opt.0.expect_turn(3);
    opt.ev(&run);
    assert_eq!(st(opt.ev(&st_ev("idle"))), TurnStatus::Idle);
}
