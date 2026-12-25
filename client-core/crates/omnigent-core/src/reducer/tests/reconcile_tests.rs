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
    msg[key]
        .as_array()
        .unwrap()
        .iter()
        .map(|r| SessionListItem::from_value(r.clone()).unwrap())
        .collect()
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
    snap(resp(
        "sessions/LocalServerSessionClient--_shared--writable-session.json",
    ))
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
        let mut s = ConversationSnapshot::new(header_from_snapshot(&writable(), None).unwrap());
        s.rows = vec![user("question", "Question")];
        let mut out = Self::new();
        out.0.adopt(s);
        out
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
    fn rows(&self, f: fn(&Row) -> &str) -> Vec<&str> {
        self.0.published().unwrap().rows.iter().map(f).collect()
    }
    fn push_low_ws(&mut self, suffix: &str) {
        self.0.handle_list_rows(&ws_rows(suffix, 0, true)).unwrap();
    }
}

#[test]
fn state_hydration_streaming_and_consumed_input_fixtures() {
    let initial = swift_snapshot(&fixture("sessions/DemoFixtures--demo-design.json"));
    let mut state = ConversationState::new(initial.clone());
    let mut next = initial.clone();
    next.revision += 1;
    next.decisions[0].answered = true;
    next.rows.push(assistant("next", "Ready."));
    assert!(state.apply(next.clone()) && !state.apply(initial));
    let mut other = swift_snapshot(&fixture("sessions/DemoFixtures--demo-question.json"));
    other.revision = 100;
    assert!(!state.apply(other) && *state.snapshot() == next);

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
        assert_eq!(
            got,
            [if seeded { "Question" } else { "question" }, want],
            "{name}"
        );
    }
    let b = format!("{HYD}ConsumedInputIsPublishedImmediatelyAndItsEffectIsNotRepeatedOnHydration");
    let mut s = Sync::seeded();
    let req = s.0.request_hydration().unwrap();
    let upd =
        s.0.handle_event(sse_data(&format!("{b}--live.jsonl"))[0].clone())
            .unwrap();
    assert_eq!(upd.effects.consumed_item_id.as_deref(), Some("next"));
    let done = s.done(&req, &ws, &history(&format!("items/{b}--history.json")));
    assert!(done.effects.consumed_item_id.is_none() && s.rows(|r| &r.id) == ["question", "next"]);
    s.0.stop();
    assert!(s.0.request_hydration().is_none());
}

#[test]
fn configuration_epochs_slow_reads_and_buffer_preservation() {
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
    let r = buf.0.begin_configuration_read(SESSION);
    chk(&mut buf, &r, &format!("{n}.json")).unwrap();
    assert_eq!(buf.0.buffered_event_types(), ["response.output_text.delta"]);

    let n = "SlowHistoryCannotRollbackNewerMetadata";
    let mut slow = Sync::new();
    let items = history(&format!("items/SessionConfiguration--{n}--items.json"));
    let req = slow.0.open_stream();
    slow.push_low_ws(&format!("{n}--ws.jsonl"));
    let upd = slow.done(&req, &cfg_snap(&format!("{n}--session.json")), &items);
    assert!(effort_of(Some(slow.hdr())) == Some("low") && upd.hydrate.is_some());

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
    let req =
        sp.0.handle_list_rows(&ws_rows(&format!("{n}--ws.jsonl"), 1, false))
            .unwrap()
            .hydrate
            .unwrap();
    sp.push_low_ws(&format!("{n}--ws.jsonl"));
    sp.done(&req, &orig, &[]);
    assert_eq!(effort_of(Some(sp.hdr())), Some("low"));
}

#[test]
fn reports_browser_dedup_access_overflow_and_turn_status() {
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
    assert_eq!(cfg.base_model.as_deref(), Some("after"));
    assert_eq!(
        cfg.reported_reasoning_effort
            .as_ref()
            .and_then(ReportedValue::value),
        Some("high")
    );
    s.0.handle_list_rows(&[list_item(raw)]).unwrap();
    assert!(s.hdr().goal_observation.as_ref().unwrap().goal.is_none());

    let mut b = Sync::new();
    let first = b.0.open_stream();
    let nav = r#"{"type":"browser.action_request","action_id":"b1","action":"navigate","args":{"url":"https://example.com"}}"#;
    assert_eq!(
        b.ev(nav)
            .effects
            .browser_action
            .map(|a| a.action)
            .as_deref(),
        Some("navigate")
    );
    assert!(
        b.done_min(&first, r#"{"status":"running"}"#)
            .effects
            .browser_action
            .is_none()
    );
    b.0.open_stream();
    assert!(b.ev(nav).effects.browser_action.is_none());

    let acc = hdr_of(
        r#"{"permission_level":1,"share_workspace_files":false}"#,
        None,
    )
    .workspace_file_access
    .unwrap();
    assert!(!acc.editor && !acc.shared);
    let raw_items = r#"[{"id":"a","type":"message","role":"user","content":"first"},{"id":"a","type":"message","role":"user","content":"edited"}]"#;
    let items: Vec<ConversationItem> = serde_json::from_str(raw_items).unwrap();
    assert_eq!(history_rows(&items).unwrap()[0].text, "edited");

    let mut ov = Sync::seeded();
    ov.0.open_stream();
    for _ in 0..MAX_BUFFERED_EVENTS {
        ov.ev(r#"{"type":"session.title","title":"x"}"#);
    }
    let over =
        ov.0.handle_event(parse_json(r#"{"type":"session.title","title":"y"}"#));
    assert!(
        matches!(over, Err(SyncError::BufferOverflow { limit }) if limit == MAX_BUFFERED_EVENTS)
    );

    let mut sb = Sync::new();
    let req = sb.0.request_hydration().unwrap();
    sb.done_min(&req, r#"{"sandbox_status":{"stage":"cloning"}}"#);
    let upd = sb
        .ev(r#"{"type":"session.sandbox_status","conversation_id":"conv_a","stage":"connecting"}"#);
    sb.done_min(&upd.hydrate.unwrap(), r#"{"sandbox_status":null}"#);
    assert_eq!(
        sb.hdr().sandbox_launch.as_ref().map(|l| l.stage),
        Some(LaunchStage::Ready)
    );
    assert_eq!(
        sb.0.expect_turn(1).changes.header.unwrap().status,
        TurnStatus::Running
    );
    assert_eq!(
        sb.0.end_turn_expectation(1).changes.header.unwrap().status,
        TurnStatus::Idle
    );
    assert_eq!(sb.0.end_turn_expectation(99).changes, ChangeSet::default());
}
