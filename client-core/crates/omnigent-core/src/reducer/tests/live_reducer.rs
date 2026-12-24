//! Live conversation reducer state machine, reconciliation invariants, row-op properties,
//! and safety-cap tests.

use std::collections::{BTreeMap, BTreeSet};

use omnigent_protocol::sessions::{SessionListItem, SessionSnapshot};
use omnigent_protocol::{FromWire, ServerStreamEvent};
use proptest::prelude::*;
use serde_json::Value;

use super::{Harness, assistant, conversation, events, item_row, parse_json, user};
use crate::reducer::live::matches_text;
use crate::reducer::state::update_record;
use crate::reducer::{
    ActivityKind, ChangeSet, ChangedFiles, MAX_RECORDS, ReducerError, Row, RowOp, RowOpError,
    RowRole, SessionSettings, TurnStatus, apply_row_ops, canonical_event_type, diff_rows,
    effort_label, model_label, sections,
};

const SESSION: &str = "session1";
const REC_SESSION: &str = "session";

macro_rules! is_err {
    ($e:expr => $p:pat) => {
        assert!(matches!($e, Err($p)));
    };
}

fn lr(name: &str) -> Vec<Value> {
    events(&format!("LiveConversationReducer--{name}.jsonl"))
}
fn replay(name: &str) -> Harness {
    Harness::replay(SESSION, &format!("LiveConversationReducer--{name}.jsonl"))
}
fn rec(name: &str) -> Vec<Value> {
    events(&format!("LiveEventReconciliation--{name}.jsonl"))
}
fn rec_replay(name: &str) -> Harness {
    let mut h = Harness::new(REC_SESSION);
    h.send_all(&rec(name));
    h
}

#[test]
fn native_wrapper_completion_and_interruption_streaming_lifecycle() {
    use TurnStatus as T;
    let mut consecutive = Harness::new(SESSION);
    let lines = lr("NativeRepliesStreamAfterWrapperCompletionAcrossConsecutiveTurns");
    for (turn, chunk) in lines.chunks(7).enumerate() {
        consecutive.send_all(&chunk[..4]);
        assert!(consecutive.last().is_streaming);
        consecutive.send_all(&chunk[4..]);
        assert_eq!(consecutive.last().id, format!("saved{}", turn + 1));
    }
    let mut intr = Harness::new(SESSION);
    let il = lr("NativeInterruptionRejectsLateTextButNextTurnStillStreams");
    intr.send_all(&il[..4]);
    assert!(intr.last().interrupted && !intr.last().is_streaming);
    intr.send_all(&il[4..]);
    assert_eq!(intr.texts(), ["Partial", "Next reply"]);
    let run = r#"{"type":"session.status","conversation_id":"session1","status":"running"}"#;
    for spec in "codex-native:1:r codex-native:0:i openai-agents:1:i".split(' ') {
        let p: Vec<&str> = spec.split(':').collect();
        let mut snap = conversation(SESSION, Vec::new());
        snap.header.settings = Some(SessionSettings {
            harness: Some(p[0].into()),
            ..SessionSettings::default()
        });
        let mut h = Harness::from_snapshot(snap);
        if p[1] == "1" {
            h.send_str(run);
        }
        h.send_str(r#"{"type":"response.in_progress","response":{"id":"resp_wrapper"}}"#);
        h.send_str(r#"{"type":"response.completed","response":{"id":"resp_wrapper"}}"#);
        let want = if p[2] == "r" { T::Running } else { T::Idle };
        assert_eq!(h.status(), want);
    }
}

#[test]
fn delta_dedup_commit_retirement_and_post_completion_blocking() {
    for spec in [
        "WrapperCompletionDoesNotSealNativeTextAlreadyStreaming:saved",
        "NativeDeltasDeduplicateIndexAndCommitRetiresPreview:persisted1",
        "OrdinaryDeltaSegmentsBecomePersistedItemsWithoutDuplicates:item1,item2",
        "HiddenContextNeverAppearsFromStream:",
    ] {
        let (name, want) = spec.split_once(':').unwrap();
        assert_eq!(replay(name).ids().join(","), want, "{name}");
    }
    let mut dup = Harness::with_rows(SESSION, vec![assistant("old", "Old reply")]);
    dup.send_all(&lr("DuplicateCommittedItemCannotDiscardNewerPreview"));
    assert_eq!(dup.last().text, "New streaming reply continues");
    let mut blocked = Harness::new(SESSION);
    let bl = lr("OrdinaryResponseDeltasRemainBlockedAfterCompletion");
    blocked.send_all(&bl[..3]);
    assert_eq!(blocked.send_at(&bl, 3).changes, ChangeSet::default());
    let mut split = Harness::new(SESSION);
    split.send_str(r#"{"type":"response.in_progress","response_id":"r1"}"#);
    split.send_str(r#"{"type":"response.output_text.delta","delta":"first","final":true}"#);
    split.send_str(r#"{"type":"response.output_text.delta","delta":"second"}"#);
    assert_eq!(split.texts(), ["first", "second"]);
    let mut late = Harness::new(SESSION);
    late.send_str(r#"{"type":"response.in_progress","response_id":"r1"}"#);
    late.send_str(r#"{"type":"response.output_item.done","response_id":"r1","item":{"id":"out1","type":"function_call_output","call_id":"c1","output":"done","response_id":"r1"}}"#);
    let d = r#"{"type":"response.function_call_output.delta","call_id":"c1","delta":"late"}"#;
    assert!(late.is_noop(d));
}

#[test]
fn hydration_reconciliation_preserves_previews_order_and_retires_commits() {
    let snap = |rs| conversation(SESSION, rs);
    let run = |name, auth| {
        let mut h = Harness::new(SESSION);
        let xs = lr(name);
        h.send_at(&xs, 0);
        h.reconcile(auth);
        (h, xs)
    };
    let mut meta = snap(Vec::new());
    meta.header.title = "Renamed".into();
    let (mut h, xs) = run(
        "InPlaceHydrationPreservesPrefixAndNativeChunkDeduplication",
        meta,
    );
    h.send_all(&xs[1..]);
    assert_eq!(h.texts(), ["Hello world"]);
    let (mut h, xs) = run(
        "OlderHistoryPrefixCannotRetireNewerStreamingText",
        snap(vec![assistant("saved", "Hello")]),
    );
    assert!(h.last().is_streaming);
    h.send_all(&xs[1..]);
    assert_eq!(h.ids(), ["saved"]);
    let (mut h, xs) = run(
        "HydrationCommitRetiresMatchingPreviewBeforeBufferedFinalItem",
        snap(vec![assistant("persisted", "Hello world")]),
    );
    h.send_all(&xs[1..]);
    assert_eq!(h.ids(), ["persisted"]);
    let q = user("user", "Question");
    let mut pos_h = Harness::with_rows(SESSION, vec![q.clone()]);
    let pos = lr("InPlaceHydrationPreservesOrdinaryResponsePrefixAndPreviewPosition");
    pos_h.send_all(&pos[..3]);
    let tool = pos_h.last().clone();
    pos_h.reconcile(snap(vec![q, tool]));
    pos_h.send_at(&pos, 3);
    assert_eq!(pos_h.ids(), ["user", "live:response:response1:0", "tool"]);
}

#[test]
fn response_queuing_adoption_stale_completion_and_pending_decision_precedence() {
    let mut h = Harness::new(SESSION);
    h.send_str(r#"{"type":"response.in_progress"}"#);
    h.send_str(r#"{"type":"response.output_text.delta","delta":"early"}"#);
    h.send_str(r#"{"type":"response.in_progress","response_id":"r1"}"#);
    assert_eq!(h.last().response_id.as_deref(), Some("r1"));
    assert!(h.is_noop(r#"{"type":"response.queued","response_id":"r2"}"#));
    h.send_str(r#"{"type":"session.status","status":"running","response_id":"r2"}"#);
    assert_eq!(h.reducer.response_id(), Some("r2"));
    let late = r#"{"type":"response.output_text.delta","delta":"late","response_id":"r1"}"#;
    assert!(h.is_noop(late));
    let mut stale = Harness::new(SESSION);
    let st = lr("StaleResponseCompletionCannotStopNewerReply");
    stale.send_at(&st, 0);
    assert!(!stale.send_at(&st, 1).effects.changed && stale.status() == TurnStatus::Running);
    let mut dec = Harness::new(SESSION);
    dec.send_str(r#"{"type":"response.elicitation_request","elicitation_id":"ask1","params":{"message":"Approve?"}}"#);
    dec.send_str(r#"{"type":"response.elicitation_request","elicitation_id":"ask2","params":{"message":"Approve?"}}"#);
    dec.send_str(r#"{"type":"session.status","status":"idle"}"#);
    assert_eq!(dec.status(), TurnStatus::NeedsResponse);
    dec.send_str(r#"{"type":"response.elicitation_resolved","elicitation_id":"ask1"}"#);
    assert_eq!(dec.status(), TurnStatus::NeedsResponse);
    dec.send_str(r#"{"type":"response.elicitation_resolved","elicitation_id":"ask2"}"#);
    assert_ne!(dec.status(), TurnStatus::NeedsResponse);
}

#[test]
fn reasoning_compaction_and_preview_matching_boundaries() {
    let mut h = Harness::new(SESSION);
    h.send_str(r#"{"type":"response.in_progress","response_id":"r1"}"#);
    h.send_str(r#"{"type":"response.reasoning.started","item_id":"x"}"#);
    h.send_str(
        r#"{"type":"response.reasoning_summary_text.delta","delta":"thinking","item_id":"x"}"#,
    );
    h.send_str(r#"{"type":"response.reasoning.started","item_id":"x"}"#);
    let r_id = h.last().id.clone();
    h.send_str(r#"{"type":"response.output_text.delta","delta":"answer"}"#);
    assert!(!h.snapshot().row(&r_id).unwrap().is_streaming);
    let done = r#"{"type":"response.output_item.done","item":{"id":"c1","type":"compaction","summary":"Shorter"}}"#;
    let (mut ok, mut fail) = (Harness::new(SESSION), Harness::new(SESSION));
    ok.send_str(r#"{"type":"response.compaction.in_progress"}"#);
    ok.send_str(done);
    fail.send_str(r#"{"type":"response.compaction.failed"}"#);
    fail.send_str(done);
    assert!(ok.ids() == ["c1"] && fail.ids().len() == 2);
    let r_item = |s: &str, r: &str| {
        item_row(&format!(
            r#"{{"id":"r","type":"reasoning","response_id":"{r}","summary":[{{"type":"summary_text","text":"{s}"}}]}}"#
        ))
    };
    let mut m = Harness::new(SESSION);
    m.send_str(r#"{"type":"response.in_progress","response_id":"r1"}"#);
    m.send_str(r#"{"type":"response.reasoning_summary_text.delta","delta":"thinking long"}"#);
    let prev = m.last().clone();
    let (r1, r2) = (r_item("thinking", "r1"), r_item("thinking long", "r2"));
    assert!(m.reducer.matches_activity(&prev, &r1) && !m.reducer.matches_activity(&prev, &r2));
    let (mut tp, mut com) = (assistant("live:m", "Hello"), assistant("c", "Hello there"));
    tp.response_id = Some("r1".into());
    com.response_id = Some("r1".into());
    assert!(matches_text(&tp, &com));
    com.response_id = Some("r2".into());
    assert!(!matches_text(&tp, &com));
}

#[test]
fn configuration_catalog_and_goal_ordering_respect_scope() {
    fn cfg(h: &Harness) -> &SessionSettings {
        h.snapshot().header.settings.as_ref().unwrap()
    }
    let raw = r#"{"id":"session1","status":"idle","created_at":1,"harness":"codex-native","model_override":"sample-balanced","reasoning_effort":null,"model_options":[{"id":"sample-balanced","displayName":"Sample Balanced"}]}"#;
    let base: SessionSnapshot = serde_json::from_str(raw).unwrap();
    let mut snap = conversation(SESSION, Vec::new());
    snap.header = crate::reconcile::header_from_snapshot(&base, None).unwrap();
    let mut h = Harness::from_snapshot(snap);
    let lines = lr("ConfigurationEventsRetainUnknownValuesAndDistinguishNullFromMissing");
    assert!(h.try_send(lines[1].clone()).is_err() && h.send_at(&lines, 3).effects.reconcile);
    assert_eq!(model_label(cfg(&h)), "unknown-raw-model");
    h.send_at(&lines, 4);
    assert_eq!(effort_label(cfg(&h)), "High");
    h.send_at(&lines, 5);
    assert_eq!(effort_label(cfg(&h)), "Harness default");
    let opts = h.send_str(r#"{"type":"session.model_options"}"#);
    assert!(opts.effects.reconcile);
    let mut goals = Harness::new(SESSION);
    let active = r#"{"type":"session.goal.updated","conversation_id":"session1","source":"codex-native","reported_at":10,"goal":{"objective":"Ship a fix","status":"active"}}"#;
    goals.send_str(active);
    goals.send_str(r#"{"type":"session.goal.updated","conversation_id":"session1","source":"codex-native","reported_at":11,"goal":null}"#);
    assert!(goals.is_noop(active));
    let row = r#"{"id":"session1","status":"idle","created_at":1,"native_goal":{"source":"codex-native","reported_at":10,"goal":{"objective":"Ship a fix","status":"active"}}}"#;
    let listed: SessionListItem = serde_json::from_str(row).unwrap();
    let saved = crate::sessions::saved_summaries(&[listed]).unwrap();
    assert!(saved[0].goal_observation.is_some());
    let stale: SessionSnapshot = serde_json::from_str(row).unwrap();
    let cleared = &goals.snapshot().header;
    let merged = crate::reconcile::header_from_snapshot(&stale, Some(cleared)).unwrap();
    assert_eq!(merged.goal_observation, cleared.goal_observation);
}

#[test]
fn consumed_input_provider_failure_and_persisted_error() {
    let mut c = Harness::new(SESSION);
    let cl = lr("ConsumedInputKeepsStableIDAndPendingCorrelation");
    let first = c.send_at(&cl, 0);
    c.send_at(&cl, 1);
    assert_eq!(first.effects.consumed_item_id.as_deref(), Some("user1"));
    assert_eq!(
        first.effects.consumed_pending_id.as_deref(),
        Some("pending1")
    );
    assert_eq!(c.ids(), ["user1"]);
    let mut failed = Harness::new(SESSION);
    let fl = lr("ProviderFailureEndsSpinnerAndRetainsReadableError");
    failed.send_all(&fl[..2]);
    let out = failed.send_at(&fl, 2);
    assert_eq!(out.effects.error.as_deref(), Some("Sign in again"));
    assert_eq!(failed.status(), TurnStatus::Idle);
    let err = replay("PersistedErrorItemRetainsCauseWhenReplayedAndDoesNotDuplicate");
    assert!(err.ids() == ["error_1"] && err.last().role == RowRole::Tool);
}

#[test]
fn scoping_hollow_malformed_payloads_and_safety_caps() {
    let mut h = Harness::new(SESSION);
    for hollow in [
        r#"{"type":"session.sandbox_status","stage":"brand_new_stage"}"#,
        r#"{"type":"session.superseded","target_conversation_id":""}"#,
        r#"{"type":"response.output_file.done","file_id":""}"#,
        r#"{"type":"session.title","conversation_id":"other","title":"x"}"#,
    ] {
        assert!(h.is_noop(hollow));
    }
    for other in [
        r#"{"type":"turn.started","session_id":"other"}"#,
        r#"{"type":"session.btw_sidechat","conversation_id":"other","question":"q","answer":"a"}"#,
        r#"{"type":"future.event","session_id":"other"}"#,
    ] {
        let ev = ServerStreamEvent::from_value(parse_json(other)).unwrap();
        assert_eq!(h.reducer.apply(&ev).unwrap().changes, ChangeSet::default());
    }
    for bad in [
        "7",
        r#"{"type":""}"#,
        r#"{"type":"session.input.consumed","data":{"item_id":"i1","type":"function_call","data":{"name":7}}}"#,
        r#"{"type":"response.output_item.done","item":{"id":"m1","type":"message","data":{"role":"narrator","content":[]}}}"#,
    ] {
        is_err!(h.try_send(parse_json(bad)) => ReducerError::Decode(_) | ReducerError::Projection(_));
    }
    let canon = canonical_event_type("response.TaskStatus.COMPLETED");
    assert_eq!(canon, "response.completed");
    let btw =
        r#"{"type":"session.btw_sidechat","question":"why?","answer":"because","truncated":true}"#;
    h.send_str(btw);
    assert!(h.rows().is_empty() && h.state().quick_answer.as_ref().unwrap().truncated);
    let todo =
        r#"{"type":"session.todos","todos":[{"id":"t1","content":"Ship","status":"in_progress"}]}"#;
    h.send_str(todo);
    let mut st = h.state().clone();
    let fail = ChangedFiles::Failed {
        message: "unavailable".into(),
    };
    st.changed_files = Some(BTreeMap::from([("default".into(), fail)]));
    let rendered = format!("{:?}", sections(&st));
    assert!(rendered.contains("Ship") && rendered.contains("unavailable"));
    for i in 0..90 {
        h.send_str(&format!(r#"{{"type":"future.event","id":"event{i}"}}"#));
    }
    assert_eq!(h.rows().len(), 80);
    let mut records: Option<BTreeMap<String, u32>> = None;
    update_record(&mut records, "", Some(1));
    for i in 0..=MAX_RECORDS {
        update_record(&mut records, &format!("{i:08}"), Some(1));
    }
    assert_eq!(records.unwrap().len(), MAX_RECORDS);
}

#[test]
fn reconciliation_chronology_idle_sealing_and_native_finals() {
    let snap = |rs| conversation(REC_SESSION, rs);
    let q = user("user", "Question");
    let mut h = Harness::with_rows(REC_SESSION, vec![q.clone()]);
    let evs = rec("StoppedPartialTextAndFileKeepTheirChronologyAcrossHydration");
    h.send_all(&evs);
    let fid = h.find_kind(ActivityKind::File).id.clone();
    let newer = user("newer", "Next question");
    h.reconcile(snap(vec![q.clone(), newer.clone()]));
    assert!(h.ids() == ["user", "live:response:r1:0", &fid, "newer"] && !h.any_streaming());
    let mut fin = assistant("final", "Partial answer");
    fin.response_id = Some("r1".into());
    h.reconcile(snap(vec![q, fin, newer]));
    assert_eq!(h.ids(), ["user", "final", &fid, "newer"]);
    let mut idle = Harness::new(REC_SESSION);
    let lines = rec("SessionIdleSealsAllActivityAndLateDeltasCannotRestartSpinner");
    idle.send_all(&lines[..5]);
    let saved = idle.rows().to_vec();
    idle.send_all(&lines[5..]);
    assert!(idle.rows() == saved && !idle.any_streaming() && idle.status() == TurnStatus::Idle);
    let mut nf = Harness::new(REC_SESSION);
    let lines = rec("NativeFinalSealsPreviewAndRejectsLateOrFractionalIndices");
    nf.send_at(&lines, 0);
    is_err!(nf.try_send(lines[1].clone()) => ReducerError::Decode(_));
    nf.send_all(&lines[2..]);
    assert!(nf.texts() == ["Hello world"] && !nf.rows()[0].is_streaming);
    nf.reconcile(snap(Vec::new()));
    assert_eq!(nf.texts(), ["Hello world"]);
    let un = rec_replay("NativeMessagesWithoutOptionalIndicesKeepEveryDelta");
    assert_eq!(un.texts(), ["Hello world"]);
}

#[test]
fn reconciliation_response_scoping_reasoning_errors_and_guards() {
    fn fail(h: &Harness) -> Option<&str> {
        h.snapshot().header.failure_message.as_deref()
    }
    let mut h = Harness::new(REC_SESSION);
    let lines = rec("OldResponseStartStatusAndDeltasCannotInterruptNewResponse");
    h.send_all(&lines[..4]);
    let cur = h.snapshot().clone();
    for stale in &lines[4..9] {
        h.send(stale.clone());
        assert_eq!(*h.snapshot(), cur);
    }
    h.send_all(&lines[9..]);
    assert!(h.ids() == ["old-final", "live:response:new:0"] && h.last().is_streaming);
    let mut calls = Harness::new(REC_SESSION);
    let cl = rec("RepeatedToolCallIDsRemainResponseScopedAndOldCommitDoesNotConsumeNewPreview");
    calls.send_all(&cl[..6]);
    assert_eq!(calls.last().response_id.as_deref(), Some("r2"));
    calls.send_all(&cl[6..]);
    assert_eq!(calls.ids(), ["old-result", "new-result"]);
    let mut r = Harness::new(REC_SESSION);
    let rl = rec("ReasoningCommitReplayAndHydrationRetireOnlyCorrespondingSummary");
    let (before, last) = rl.split_at(rl.len() - 1);
    r.send_all(before);
    let s2 = item_row(
        r#"{"id":"summary2","type":"reasoning","response_id":"r1","summary":[{"type":"summary_text","text":"Second summary"}]}"#,
    );
    r.reconcile(conversation(REC_SESSION, vec![r.rows()[0].clone(), s2]));
    r.send_all(last);
    assert_eq!(r.ids(), ["summary1", "summary2"]);
    let err = rec_replay("ErrorLiveStatusStoredAndReplayBecomeOneReadableRow");
    assert!(err.ids() == ["error1"] && fail(&err) == Some("Visible failure"));
    let inc = rec_replay("IncompleteReasonIsVisibleAfterResponseStops");
    assert!(inc.status() == TurnStatus::Idle && fail(&inc) == Some("max_output_tokens"));
}

#[test]
fn reconciliation_invalid_status_secret_redaction_and_elicitation_replay() {
    fn text(h: &Harness) -> &str {
        &h.rows()[0].activity.as_ref().unwrap().details[0].text
    }
    let mut st = Harness::new(REC_SESSION);
    let lines = rec("InvalidSessionStatusDoesNotPoisonMetadata");
    st.send_at(&lines, 0);
    let before = st.snapshot().clone();
    assert_eq!(st.send_at(&lines, 1).changes, ChangeSet::default());
    assert_eq!(*st.snapshot(), before);
    let mut sec = Harness::new(REC_SESSION);
    let sl = rec("StreamingStructuredToolOutputDoesNotLeakPartialSecrets");
    sec.send_at(&sl, 0);
    assert!(!text(&sec).contains("PRIVATE"));
    sec.send_at(&sl, 1);
    assert!(text(&sec).contains("Visible") && !text(&sec).contains("PRIVATE"));
    let mut el = Harness::new(REC_SESSION);
    let ell = rec("ResolvedElicitationReplayCannotReappearAndUnknownResolutionDoesNotStopResponse");
    el.send_all(&ell[..2]);
    assert_eq!(el.status(), TurnStatus::Running);
    el.send_at(&ell, 2);
    let stale = el.snapshot().clone();
    el.send_all(&ell[3..]);
    el.reconcile(stale);
    assert!(el.snapshot().pending_decisions().count() == 0 && el.status() == TurnStatus::Running);
}

fn spec_rows(spec: &[(u8, bool)]) -> Vec<Row> {
    let mut seen = BTreeSet::new();
    let row = |&(id, ed): &(u8, bool)| {
        assistant(
            &format!("row-{id}"),
            if ed { "text (edited)" } else { "text" },
        )
    };
    spec.iter()
        .filter(|(id, _)| seen.insert(*id))
        .map(row)
        .collect()
}

proptest! {
    #[test]
    fn diff_then_apply_reproduces_any_reordering(
        old in prop::collection::vec((0_u8..24, any::<bool>()), 0..16),
        new in prop::collection::vec((0_u8..24, any::<bool>()), 0..16),
    ) {
        let (old, new) = (spec_rows(&old), spec_rows(&new));
        let ops = diff_rows(&old, &new);
        let mut patched = old;
        apply_row_ops(&mut patched, &ops).expect("ops apply");
        prop_assert_eq!(patched, new);
    }
}

#[test]
fn moves_malformed_ops_and_changeset_extend_semantics() {
    let (a, b) = (user("a", "A"), assistant("b", "B"));
    assert_eq!(
        diff_rows(&[a.clone(), b.clone()], &[a.clone(), b.clone()]),
        []
    );
    let swap = diff_rows(&[a.clone(), b.clone()], &[b.clone(), a]);
    let want = [
        RowOp::Remove { id: "b".into() },
        RowOp::Insert { index: 0, row: b },
    ];
    assert_eq!(swap, want);
    let mut list = vec![user("a", "A")];
    let (upd_row, missing_id, ins_row) = (user("b", "B"), "zz".into(), user("c", "C"));
    is_err!(apply_row_ops(&mut list, &[RowOp::Update { index: 0, row: upd_row }]) => RowOpError::IdMismatch { .. });
    is_err!(apply_row_ops(&mut list, &[RowOp::Remove { id: missing_id }]) => RowOpError::MissingRow { .. });
    is_err!(apply_row_ops(&mut list, &[RowOp::Insert { index: 5, row: ins_row }]) => RowOpError::OutOfBounds { .. });
    assert_eq!(list, [user("a", "A")]);
    let mut earlier = ChangeSet {
        decisions: Some(Vec::new()),
        ..ChangeSet::default()
    };
    earlier.extend(ChangeSet::default());
    let mut empty = ChangeSet::default();
    empty.extend(earlier);
    assert_eq!(empty.decisions, Some(Vec::new()));
}
