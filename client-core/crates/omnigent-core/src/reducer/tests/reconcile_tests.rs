//! Tests of `crate::reconcile`: monotonic snapshots, hydration streaming, configuration/metadata
//! epochs, workspace access, side-chat labels, sandbox launch, and optimistic turn status.

use omnigent_protocol::{ConversationItem, FromWire, SessionListItem, SessionSnapshot};
use serde_json::{Value, json};

use super::*;
use crate::reducer::tests::{assistant, fixture, fixture_lines, sse_data, swift_snapshot, user};
use crate::reducer::{ConversationSnapshot, ReportedValue, SessionHeader};
use crate::sandbox_state::LaunchStage;

const SESSION: &str = "conv_a";
const CONFIG: &str = "sessions/SessionConfiguration--";

fn response(path: &str) -> Value {
    fixture(path)["response"].clone()
}

fn session(value: Value) -> SessionSnapshot {
    SessionSnapshot::from_value(value).expect("session decodes")
}

fn minimal_session(extra: &Value) -> SessionSnapshot {
    let mut base = json!({"id": SESSION, "status": "idle", "created_at": 1});
    for (key, value) in extra.as_object().unwrap() {
        base[key] = value.clone();
    }
    session(base)
}

fn history(path: &str) -> Vec<ConversationItem> {
    let mut items: Vec<ConversationItem> = response(path)["data"]
        .as_array()
        .expect("items")
        .iter()
        .map(|item| ConversationItem::from_value(item.clone()).expect("item decodes"))
        .collect();
    items.reverse();
    items
}

fn rows_of(message: &Value) -> Vec<SessionListItem> {
    message["items"]
        .as_array()
        .or_else(|| message["data"].as_array())
        .expect("rows")
        .iter()
        .map(|row| SessionListItem::from_value(row.clone()).expect("row decodes"))
        .collect()
}

fn frames(path: &str) -> Vec<Value> {
    fixture_lines(path)
        .into_iter()
        .map(|line| line["message"].clone())
        .collect()
}

fn with_low_effort(mut message: Value) -> Value {
    for key in ["items", "data"] {
        if let Some(rows) = message[key].as_array_mut() {
            for row in rows {
                row["reasoning_effort"] = json!("low");
            }
        }
    }
    message
}

fn effort(header: Option<&SessionHeader>) -> ReportedValue {
    header
        .and_then(|header| header.settings.as_ref())
        .map(|settings| settings.reasoning_effort.clone())
        .unwrap_or_default()
}

fn low() -> ReportedValue {
    ReportedValue::Value {
        value: "low".to_owned(),
    }
}

fn reducer_header(sync: &ConversationSync) -> Option<&SessionHeader> {
    sync.reducer().map(|reducer| &reducer.snapshot().header)
}

fn texts(sync: &ConversationSync) -> Vec<String> {
    sync.published()
        .map(|snapshot| snapshot.rows.iter().map(|row| row.text.clone()).collect())
        .unwrap_or_default()
}

fn ids(sync: &ConversationSync) -> Vec<String> {
    sync.published()
        .map(|snapshot| snapshot.rows.iter().map(|row| row.id.clone()).collect())
        .unwrap_or_default()
}

fn writable_session() -> SessionSnapshot {
    session(response(
        "sessions/LocalServerSessionClient--_shared--writable-session.json",
    ))
}

fn seeded_sync() -> ConversationSync {
    let header = header_from_snapshot(&writable_session(), None).expect("header");
    let mut snapshot = ConversationSnapshot::new(header);
    snapshot.rows = vec![user("question", "Question")];
    let mut sync = ConversationSync::new(SESSION);
    sync.adopt(snapshot);
    sync
}

fn send(sync: &mut ConversationSync, events: &[Value]) {
    for event in events {
        sync.handle_event(event.clone()).expect("event applies");
    }
}

fn hydration_case(name: &str) -> (Vec<Value>, Vec<Value>, Vec<Value>, Vec<ConversationItem>) {
    let base = format!("LocalServerHydrationStreaming--{name}");
    let optional = |label: &str| {
        let path = format!(
            "{}/../../fixtures/sse/{base}--{label}.jsonl",
            env!("CARGO_MANIFEST_DIR")
        );
        if std::path::Path::new(&path).exists() {
            sse_data(&format!("{base}--{label}.jsonl"))
        } else {
            Vec::new()
        }
    };
    (
        optional("before"),
        optional("during"),
        optional("after"),
        history(&format!("items/{base}--history.json")),
    )
}

fn idle_sync(harness: &str) -> ConversationSync {
    let mut sync = ConversationSync::new(SESSION);
    let first = sync.open_stream();
    sync.finish_hydration(&first, &minimal_session(&json!({"harness": harness})), &[])
        .expect("first read");
    sync
}

fn session_status(status: &str) -> Value {
    json!({"type": "session.status", "conversation_id": SESSION, "status": status})
}

#[test]
fn conversation_state_enforces_session_identity_and_monotonic_revisions() {
    let initial = swift_snapshot(&fixture("sessions/DemoFixtures--demo-design.json"));
    let mut state = ConversationState::new(initial.clone());
    let mut incoming = initial.clone();
    incoming.revision += 1;
    incoming.decisions[0].answered = true;
    incoming.header.status = TurnStatus::Idle;
    incoming.rows.push(assistant("next", "Ready."));
    assert!(state.apply(incoming.clone()));
    assert_eq!(state.snapshot().pending_decisions().count(), 0);
    assert!(!state.apply(initial.clone()));
    let mut equal = initial;
    equal.revision = incoming.revision;
    assert!(!state.apply(equal));

    let mut other = swift_snapshot(&fixture("sessions/DemoFixtures--demo-question.json"));
    other.revision = 100;
    assert!(!state.apply(other));
    assert_eq!(*state.snapshot(), incoming);
}

#[test]
fn hydration_preserves_growing_previews_and_retires_committed_rows() {
    for name in [
        "RehydrationKeepsGrowingTextAndChunkIndicesWithoutReplayingDeltas",
        "ShorterPersistedPrefixCannotReplaceTextThatGrewDuringHydration",
    ] {
        let (before, during, after, items) = hydration_case(name);
        let mut sync = seeded_sync();
        send(&mut sync, &before);
        let req = sync.request_hydration().expect("hydration starts");
        send(&mut sync, &during);
        sync.finish_hydration(&req, &writable_session(), &items)
            .unwrap();
        send(&mut sync, &after);
        assert_eq!(texts(&sync), ["Question", "Hello world!"], "{name}");
    }

    let (before, _, after, items) =
        hydration_case("HydratedCommitReplacesLivePreviewWithoutDuplicatingText");
    let mut sync = ConversationSync::new(SESSION);
    let req = sync.request_hydration().expect("hydration starts");
    send(&mut sync, &before);
    sync.finish_hydration(&req, &writable_session(), &items)
        .unwrap();
    send(&mut sync, &after);
    assert_eq!(ids(&sync), ["question", "saved"]);
}

#[test]
fn consumed_input_reconnect_and_stopped_sync_boundaries() {
    let base = "LocalServerHydrationStreaming--ConsumedInputIsPublishedImmediatelyAndItsEffectIsNotRepeatedOnHydration";
    let items = history(&format!("items/{base}--history.json"));
    let mut sync = seeded_sync();
    let req = sync.request_hydration().unwrap();
    let update = sync
        .handle_event(sse_data(&format!("{base}--live.jsonl"))[0].clone())
        .unwrap();
    assert_eq!(
        (
            update.effects.consumed_item_id.as_deref(),
            update.effects.consumed_pending_id.as_deref()
        ),
        (Some("next"), Some("pending"))
    );
    let finished = sync
        .finish_hydration(&req, &writable_session(), &items)
        .unwrap();
    assert_eq!(
        (finished.effects.consumed_item_id, ids(&sync)),
        (None, vec!["question".into(), "next".into()])
    );

    let mut reconnecting = seeded_sync();
    send(
        &mut reconnecting,
        &[
            json!({"type":"response.output_text.delta","message_id":"native1","index":4,"delta":"stale"}),
        ],
    );
    let req = reconnecting.open_stream();
    send(
        &mut reconnecting,
        &[
            json!({"type":"response.output_text.delta","message_id":"native1","index":4,"delta":"fresh"}),
            json!({"type":"response.output_text.delta","message_id":"native1","index":5,"delta":" tail"}),
        ],
    );
    reconnecting
        .finish_hydration(&req, &writable_session(), &[])
        .unwrap();
    assert_eq!(texts(&reconnecting), ["Question", "fresh tail"]);

    reconnecting.stop();
    let stale_req = reconnecting.request_hydration();
    assert_eq!(stale_req, None);
    assert!(
        reconnecting
            .handle_event(json!({"type": "response.output_text.delta", "delta": "late"}))
            .unwrap()
            .changes
            .is_empty()
    );
}

#[test]
fn native_goal_and_model_reports_survive_stale_hydration_and_harness_switch() {
    let active = json!({"source":"codex-native","reported_at":10,"goal":{"objective":"Finish","status":"active"}});
    let previous = json!({"id":SESSION,"status":"idle","created_at":1,"native_goal":active,
        "harness":"codex-native","labels":{"omnigent.wrapper":"codex-native-ui"},
        "reported_reasoning_effort":{"value":"low"},"reasoning_effort":"low",
        "reported_model":"before","llm_model":"before","model_override":"requested"});
    let stale = session(previous.clone());
    let mut sync = ConversationSync::new(SESSION);
    sync.adopt(ConversationSnapshot::new(
        header_from_snapshot(&stale, None).unwrap(),
    ));
    let req = sync.request_hydration().unwrap();
    send(
        &mut sync,
        &[
            json!({"type":"session.goal.updated","conversation_id":SESSION,"source":"codex-native","reported_at":11,"goal":null}),
            json!({"type":"session.model","conversation_id":SESSION,"model":"after"}),
            json!({"type":"session.native_reasoning_effort","conversation_id":SESSION,"reported_reasoning_effort":{"value":"high"}}),
        ],
    );
    sync.finish_hydration(&req, &stale, &[]).unwrap();
    let settings = sync.published().unwrap().header.settings.as_ref().unwrap();
    assert_eq!(
        (
            settings.base_model.as_deref(),
            settings.model_override.value()
        ),
        (Some("after"), Some("requested"))
    );
    assert_eq!(
        settings
            .reported_reasoning_effort
            .as_ref()
            .and_then(ReportedValue::value),
        Some("high")
    );
    sync.handle_list_rows(&[SessionListItem::from_value(previous).unwrap()])
        .unwrap();
    assert!(
        sync.published()
            .unwrap()
            .header
            .goal_observation
            .as_ref()
            .unwrap()
            .goal
            .is_none()
    );

    // Replaced harness ignores old harness goal reports.
    let orig = header_from_snapshot(&minimal_session(&json!({
        "harness":"claude-native","native_goal":{"source":"claude-native","reported_at":100,"goal":null}
    })), None).unwrap();
    let switched = header_from_snapshot(&minimal_session(&json!({
        "harness":"codex-native","native_goal":{"source":"codex-native","reported_at":10,"goal":null}
    })), Some(&orig)).unwrap();
    let mut sw = ConversationSync::new(SESSION);
    sw.adopt(ConversationSnapshot::new(switched));
    send(
        &mut sw,
        &[
            json!({"type":"session.goal.updated","conversation_id":SESSION,"source":"claude-native","reported_at":150,"goal":null}),
        ],
    );
    assert_eq!(
        sw.published()
            .unwrap()
            .header
            .goal_observation
            .as_ref()
            .unwrap()
            .source,
        "codex-native"
    );
}

#[test]
fn crossed_events_reject_stale_configuration_reads_and_preserve_buffers() {
    let config_snap = session(response(&format!(
        "{CONFIG}StreamEventCrossingSnapshotReadRejectsStaleConfiguration--snapshot.json"
    )));
    let mut stream_cross = ConversationSync::new(SESSION);
    let read = stream_cross.begin_configuration_read(SESSION);
    send(
        &mut stream_cross,
        &sse_data(
            "SessionConfiguration--StreamEventCrossingSnapshotReadRejectsStaleConfiguration--event.jsonl",
        ),
    );
    assert_eq!(
        stream_cross
            .finish_configuration_read(&read, &config_snap)
            .map(|(h, _)| h),
        Err(ConfigurationReadError::ChangedElsewhere)
    );

    let list_snap = session(response(&format!(
        "{CONFIG}ListEventCrossingSnapshotReadRejectsStaleConfiguration--snapshot.json"
    )));
    let mut list_cross = ConversationSync::new(SESSION);
    let read = list_cross.begin_configuration_read(SESSION);
    let frame = with_low_effort(
        frames(&format!(
            "{CONFIG}ListEventCrossingSnapshotReadRejectsStaleConfiguration--ws.jsonl"
        ))[0]
            .clone(),
    );
    list_cross.handle_list_rows(&rows_of(&frame)).unwrap();
    assert_eq!(
        list_cross
            .finish_configuration_read(&read, &list_snap)
            .map(|(h, _)| h),
        Err(ConfigurationReadError::ChangedElsewhere)
    );
    assert_eq!(effort(list_cross.ledger().header(SESSION)), low());

    // Stable configuration read supersedes buffered settings for this session only, keeping text.
    let mut buf = ConversationSync::new(SESSION);
    buf.request_hydration().unwrap();
    send(
        &mut buf,
        &sse_data(
            "SessionConfiguration--StableConfigurationReadSupersedesBufferedSettingsButKeepsText--buffered.jsonl",
        ),
    );
    let other_read = buf.begin_configuration_read("other");
    buf.finish_configuration_read(
        &other_read,
        &session(json!({"id":"other","status":"idle","created_at":1})),
    )
    .unwrap();
    assert_eq!(
        buf.buffered_event_types(),
        ["session.model", "response.output_text.delta"]
    );
    let read = buf.begin_configuration_read(SESSION);
    let stable = session(response(&format!(
        "{CONFIG}StableConfigurationReadSupersedesBufferedSettingsButKeepsText.json"
    )));
    buf.finish_configuration_read(&read, &stable).unwrap();
    assert_eq!(buf.buffered_event_types(), ["response.output_text.delta"]);
}

#[test]
fn slow_history_list_and_sparse_reads_never_rollback_newer_metadata() {
    let mut slow_hist = ConversationSync::new(SESSION);
    let original = session(response(&format!(
        "{CONFIG}SlowHistoryCannotRollbackNewerMetadata--session.json"
    )));
    let items =
        history("items/SessionConfiguration--SlowHistoryCannotRollbackNewerMetadata--items.json");
    let req = slow_hist.open_stream();
    let frame = with_low_effort(
        frames(&format!(
            "{CONFIG}SlowHistoryCannotRollbackNewerMetadata--ws.jsonl"
        ))[0]
            .clone(),
    );
    slow_hist.handle_list_rows(&rows_of(&frame)).unwrap();
    let update = slow_hist.finish_hydration(&req, &original, &items).unwrap();
    assert_eq!(effort(reducer_header(&slow_hist)), low());
    assert!(update.hydrate.is_some());

    let mut list_sync = ConversationSync::new(SESSION);
    let page = rows_of(&response(&format!(
        "{CONFIG}SlowListAndInventoryCannotRollbackNewerMetadata--list.json"
    )));
    let read = list_sync.begin_list_read();
    let ws = with_low_effort(
        frames(&format!(
            "{CONFIG}SlowListAndInventoryCannotRollbackNewerMetadata--ws.jsonl"
        ))[0]
            .clone(),
    );
    list_sync.handle_list_rows(&rows_of(&ws)).unwrap();
    assert_eq!(
        effort(
            list_sync
                .finish_list_read(&read, &page)
                .unwrap()
                .headers
                .first()
        ),
        low()
    );

    let mut sparse = ConversationSync::new(SESSION);
    let sp_orig = session(response(&format!(
        "{CONFIG}SparseChangeHydrationCannotOverwriteLaterCompleteMetadata--session.json"
    )));
    let sp_ws = frames(&format!(
        "{CONFIG}SparseChangeHydrationCannotOverwriteLaterCompleteMetadata--ws.jsonl"
    ));
    let init = sparse.open_stream();
    sparse.finish_hydration(&init, &sp_orig, &[]).unwrap();
    let req = sparse
        .handle_list_rows(&rows_of(&sp_ws[1]))
        .unwrap()
        .hydrate
        .expect("re-reads");
    sparse
        .handle_list_rows(&rows_of(&with_low_effort(sp_ws[0].clone())))
        .unwrap();
    sparse.finish_hydration(&req, &sp_orig, &[]).unwrap();
    assert_eq!(effort(reducer_header(&sparse)), low());
}

#[test]
fn browser_and_devtools_actions_deduplicate_with_bounded_memory() {
    let mut sync = ConversationSync::new(SESSION);
    let first = sync.open_stream();
    let nav = json!({"type": "browser.action_request", "action_id": "b1", "action": "navigate", "args": {"url": "https://example.com"}});
    assert_eq!(
        sync.handle_event(nav.clone())
            .unwrap()
            .effects
            .browser_action
            .unwrap()
            .action,
        "navigate"
    );
    assert!(
        sync.finish_hydration(&first, &minimal_session(&json!({"status": "running"})), &[])
            .unwrap()
            .effects
            .browser_action
            .is_none()
    );
    sync.open_stream();
    assert!(
        sync.handle_event(nav)
            .unwrap()
            .effects
            .browser_action
            .is_none()
    );

    let devtools = json!({"type": "browser.devtools_request", "action_id": "d1", "action": "tabs.list", "args": {}});
    assert_eq!(
        sync.handle_event(devtools.clone())
            .unwrap()
            .effects
            .browser_action
            .unwrap()
            .action,
        "devtools.tabs.list"
    );
    assert!(
        sync.handle_event(devtools)
            .unwrap()
            .effects
            .browser_action
            .is_none()
    );

    let mut cap = seeded_sync();
    let action = |i: usize| json!({"type": "browser.action_request", "action_id": format!("a{i}"), "action": "open"});
    assert!(
        cap.handle_event(action(0))
            .unwrap()
            .effects
            .browser_action
            .is_some()
    );
    for i in 1..=MAX_REMEMBERED_BROWSER_ACTIONS {
        cap.handle_event(action(i)).unwrap();
    }
    assert!(
        cap.handle_event(action(0))
            .unwrap()
            .effects
            .browser_action
            .is_some()
    );
}

#[test]
fn workspace_file_access_and_side_chat_label_projection() {
    for (level, shared, allowed) in [
        (json!(null), false, true),
        (json!(2), false, true),
        (json!(1), false, false),
        (json!(1), true, true),
    ] {
        let access = header_from_snapshot(
            &minimal_session(&json!({"permission_level": level, "share_workspace_files": shared})),
            None,
        )
        .unwrap()
        .workspace_file_access
        .unwrap();
        assert_eq!(access.editor || access.shared, allowed);
    }
    let mut cross = ConversationSync::new(SESSION);
    let opening = cross.open_stream();
    let row = SessionListItem::from_value(
        json!({"id": SESSION, "status": "idle", "created_at": 1, "permission_level": 1}),
    )
    .unwrap();
    cross.handle_list_rows(&[row]).unwrap();
    cross
        .finish_hydration(
            &opening,
            &minimal_session(&json!({"permission_level": 2, "share_workspace_files": false})),
            &[],
        )
        .unwrap();
    let access = cross
        .published()
        .unwrap()
        .header
        .workspace_file_access
        .unwrap();
    assert!(!access.editor && !access.shared);

    // Side chat closed/resumable rules.
    let is_closed = |labels: Value| {
        header_from_snapshot(&minimal_session(&json!({"labels": labels})), None)
            .unwrap()
            .settings
            .unwrap()
            .closed
    };
    assert!(!is_closed(json!({
        "omnigent.closed": "true", "omnigent.wrapper": "codex-native-ui-subagent",
        "omnigent.codex_native.agent_nickname": "Side chat", "omnigent.codex_native.side_chat_resume": "true"
    })));
    assert!(is_closed(json!({
        "omnigent.closed": "true", "omnigent.wrapper": "codex-native-ui-subagent",
        "omnigent.codex_native.agent_nickname": "Side chat", "omnigent.codex_native.side_chat_resume": "false"
    })));
    assert!(is_closed(
        json!({"omnigent.closed": "true", "omnigent.codex_native.side_chat_resume": "true"})
    ));
}

#[test]
fn header_defaults_dedup_history_removal_and_buffer_overflow_guards() {
    assert!(matches!(
        header_from_snapshot(&minimal_session(&json!({"status": "odd"})), None),
        Err(ProjectionError::UnknownStatus { .. })
    ));
    let named = header_from_snapshot(
        &minimal_session(&json!({"title": "Named", "permission_level": 4, "archived": true})),
        None,
    )
    .unwrap();
    let cleared = header_from_snapshot(
        &minimal_session(&json!({"title": null, "permission_level": null, "archived": null})),
        Some(&named),
    )
    .unwrap();
    assert_eq!(
        (cleared.title.as_str(), cleared.read_only, cleared.archived),
        (UNTITLED_SESSION, true, false)
    );

    let failed_row: SessionListItem =
        serde_json::from_value(json!({"id": SESSION, "status": "failed", "created_at": 1}))
            .unwrap();
    assert_eq!(
        header_from_list_item(&failed_row, None)
            .unwrap()
            .failure_message
            .as_deref(),
        Some(DEFAULT_FAILURE_MESSAGE)
    );

    let items: Vec<ConversationItem> = serde_json::from_value(json!([
        {"id": "a", "type": "message", "role": "user", "content": "first"},
        {"id": "b", "type": "message", "role": "assistant", "content": "second"},
        {"id": "a", "type": "message", "role": "user", "content": "edited"},
    ]))
    .unwrap();
    let rows = history_rows(&items).unwrap();
    assert_eq!(
        (rows[0].text.as_str(), rows[1].text.as_str()),
        ("edited", "second")
    );

    let mut sync = seeded_sync();
    let _req = sync.open_stream();
    for _ in 0..MAX_BUFFERED_EVENTS {
        sync.handle_event(json!({"type": "session.title", "title": "x"}))
            .unwrap();
    }
    assert_eq!(
        sync.handle_event(json!({"type": "session.title", "title": "y"})),
        Err(SyncError::BufferOverflow {
            limit: MAX_BUFFERED_EVENTS
        })
    );
    assert!(sync.handle_removed(&[SESSION.to_owned()]));
    assert_eq!(sync.request_hydration(), None);
}

#[test]
fn sandbox_launch_hydration_and_turn_status_expectation_lifecycle() {
    let mut sb = ConversationSync::new(SESSION);
    let req = sb.request_hydration().unwrap();
    sb.finish_hydration(
        &req,
        &minimal_session(&json!({"sandbox_status": {"stage": "cloning"}})),
        &[],
    )
    .unwrap();
    let stage = |s: &ConversationSync| {
        reducer_header(s)
            .and_then(|h| h.sandbox_launch.as_ref())
            .map(|l| l.stage)
    };
    assert_eq!(stage(&sb), Some(LaunchStage::Cloning));
    let upd = sb.handle_event(json!({"type": "session.sandbox_status", "conversation_id": SESSION, "stage": "connecting"})).unwrap();
    sb.finish_hydration(
        &upd.hydrate.unwrap(),
        &minimal_session(&json!({"sandbox_status": null})),
        &[],
    )
    .unwrap();
    assert_eq!(stage(&sb), Some(LaunchStage::Ready));

    // Turn starting during a read stays running even if the read returns idle.
    let mut turn = idle_sync("codex-native");
    let req = turn.request_hydration().unwrap();
    send(
        &mut turn,
        &[
            session_status("running"),
            json!({"type": "response.in_progress", "response": {"id": "resp_wrapper"}}),
            json!({"type": "response.completed", "response": {"id": "resp_wrapper"}}),
            json!({"type": "session.status", "conversation_id": SESSION, "status": "running", "response_id": "codex_turn"}),
        ],
    );
    turn.finish_hydration(&req, &minimal_session(&json!({"status": "idle"})), &[])
        .unwrap();
    assert_eq!(
        reducer_header(&turn).map(|h| h.status),
        Some(TurnStatus::Running)
    );

    // Optimistic turn expectation shows running until server reports turn or refusal/timeout.
    let mut opt = idle_sync("codex-native");
    assert_eq!(
        opt.expect_turn(1).changes.header.unwrap().status,
        TurnStatus::Running
    );
    opt.expect_turn(2);
    assert!(opt.end_turn_expectation(1).changes.is_empty());
    assert_eq!(
        opt.end_turn_expectation(2).changes.header.unwrap().status,
        TurnStatus::Idle
    );
    opt.expect_turn(3);
    send(&mut opt, &[session_status("running")]);
    assert_eq!(
        opt.handle_event(session_status("idle"))
            .unwrap()
            .changes
            .header
            .unwrap()
            .status,
        TurnStatus::Idle
    );
}
