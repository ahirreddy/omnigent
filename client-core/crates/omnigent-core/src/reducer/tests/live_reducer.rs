//! Live conversation reducer state machine, reconciliation invariants, row-op properties,
//! and safety-cap tests.

use std::collections::{BTreeMap, BTreeSet};

use omnigent_protocol::sessions::{SessionListItem, SessionSnapshot};
use omnigent_protocol::{FromWire, ServerStreamEvent};
use proptest::prelude::*;
use serde_json::Value;

use super::{Harness, assistant, conversation, events, item_row, parse_json, user};
use crate::reducer::state::update_record;
use crate::reducer::{
    ActivityKind, ChangeSet, MAX_RECORDS, ReducerError, Row, RowOp, RowOpError, RowRole,
    TurnStatus, apply_row_ops, diff_rows, effort_label, model_label,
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
fn native_wrapper_completion_interruption_and_dedup_fixtures() {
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
    for (name, want) in [
        (
            "WrapperCompletionDoesNotSealNativeTextAlreadyStreaming",
            "saved",
        ),
        (
            "NativeDeltasDeduplicateIndexAndCommitRetiresPreview",
            "persisted1",
        ),
        (
            "OrdinaryDeltaSegmentsBecomePersistedItemsWithoutDuplicates",
            "item1,item2",
        ),
        ("HiddenContextNeverAppearsFromStream", ""),
    ] {
        assert_eq!(replay(name).ids().join(","), want, "{name}");
    }
    let mut dup = Harness::with_rows(SESSION, vec![assistant("old", "Old reply")]);
    dup.send_all(&lr("DuplicateCommittedItemCannotDiscardNewerPreview"));
    assert_eq!(dup.last().text, "New streaming reply continues");
    let mut blocked = Harness::new(SESSION);
    let bl = lr("OrdinaryResponseDeltasRemainBlockedAfterCompletion");
    blocked.send_all(&bl[..3]);
    assert_eq!(blocked.send_at(&bl, 3).changes, ChangeSet::default());
    let mut stale = Harness::new(SESSION);
    let st = lr("StaleResponseCompletionCannotStopNewerReply");
    stale.send_at(&st, 0);
    assert!(!stale.send_at(&st, 1).effects.changed && stale.status() == TurnStatus::Running);
}

#[test]
fn hydration_reconciliation_config_and_consumed_input_fixtures() {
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
    assert_eq!(
        failed.send_at(&fl, 2).effects.error.as_deref(),
        Some("Sign in again")
    );
    assert_eq!(failed.status(), TurnStatus::Idle);
    let err = replay("PersistedErrorItemRetainsCauseWhenReplayedAndDoesNotDuplicate");
    assert!(err.ids() == ["error_1"] && err.last().role == RowRole::Tool);
}

#[test]
fn config_goals_decisions_scoping_and_caps() {
    let raw = r#"{"id":"session1","status":"idle","created_at":1,"harness":"codex-native","model_override":"sample-balanced","reasoning_effort":null,"model_options":[{"id":"sample-balanced","displayName":"Sample Balanced"}]}"#;
    let base: SessionSnapshot = serde_json::from_str(raw).unwrap();
    let mut snap = conversation(SESSION, Vec::new());
    snap.header = crate::reconcile::header_from_snapshot(&base, None).unwrap();
    let mut h = Harness::from_snapshot(snap);
    let lines = lr("ConfigurationEventsRetainUnknownValuesAndDistinguishNullFromMissing");
    assert!(h.try_send(lines[1].clone()).is_err() && h.send_at(&lines, 3).effects.reconcile);
    assert_eq!(
        model_label(h.snapshot().header.settings.as_ref().unwrap()),
        "unknown-raw-model"
    );
    h.send_at(&lines, 4);
    assert_eq!(
        effort_label(h.snapshot().header.settings.as_ref().unwrap()),
        "High"
    );
    h.send_at(&lines, 5);
    assert_eq!(
        effort_label(h.snapshot().header.settings.as_ref().unwrap()),
        "Harness default"
    );
    let mut goals = Harness::new(SESSION);
    let active = r#"{"type":"session.goal.updated","conversation_id":"session1","source":"codex-native","reported_at":10,"goal":{"objective":"Ship","status":"active"}}"#;
    goals.send_str(active);
    goals.send_str(r#"{"type":"session.goal.updated","conversation_id":"session1","source":"codex-native","reported_at":11,"goal":null}"#);
    assert!(goals.is_noop(active));
    let row = r#"{"id":"session1","status":"idle","created_at":1,"native_goal":{"source":"codex-native","reported_at":10,"goal":{"objective":"Ship","status":"active"}}}"#;
    let listed: SessionListItem = serde_json::from_str(row).unwrap();
    assert!(
        crate::sessions::saved_summaries(&[listed]).unwrap()[0]
            .goal_observation
            .is_some()
    );

    let mut dec = Harness::new(SESSION);
    dec.send_str(r#"{"type":"response.elicitation_request","elicitation_id":"ask1","params":{"message":"Ok?"}}"#);
    dec.send_str(r#"{"type":"session.status","status":"idle"}"#);
    assert_eq!(dec.status(), TurnStatus::NeedsResponse);
    dec.send_str(r#"{"type":"response.elicitation_resolved","elicitation_id":"ask1"}"#);
    assert_ne!(dec.status(), TurnStatus::NeedsResponse);
    let ev = ServerStreamEvent::from_value(parse_json(
        r#"{"type":"turn.started","session_id":"other"}"#,
    ))
    .unwrap();
    assert_eq!(
        dec.reducer.apply(&ev).unwrap().changes,
        ChangeSet::default()
    );
    is_err!(dec.try_send(parse_json(r#"{"type":""}"#)) => ReducerError::Decode(_));
    for i in 0..90 {
        dec.send_str(&format!(r#"{{"type":"future.event","id":"event{i}"}}"#));
    }
    assert_eq!(dec.rows().len(), 80);
    let mut records: Option<BTreeMap<String, u32>> = None;
    for i in 0..=MAX_RECORDS {
        update_record(&mut records, &format!("{i:08}"), Some(1));
    }
    assert_eq!(records.unwrap().len(), MAX_RECORDS);
}

#[test]
fn live_event_reconciliation_fixtures() {
    let snap = |rs| conversation(REC_SESSION, rs);
    let q = user("user", "Question");
    let mut h = Harness::with_rows(REC_SESSION, vec![q.clone()]);
    h.send_all(&rec(
        "StoppedPartialTextAndFileKeepTheirChronologyAcrossHydration",
    ));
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
    assert_eq!(
        rec_replay("NativeMessagesWithoutOptionalIndicesKeepEveryDelta").texts(),
        ["Hello world"]
    );

    let mut ord = Harness::new(REC_SESSION);
    let ol = rec("OldResponseStartStatusAndDeltasCannotInterruptNewResponse");
    ord.send_all(&ol[..4]);
    let cur = ord.snapshot().clone();
    for stale in &ol[4..9] {
        ord.send(stale.clone());
        assert_eq!(*ord.snapshot(), cur);
    }
    ord.send_all(&ol[9..]);
    assert!(ord.ids() == ["old-final", "live:response:new:0"] && ord.last().is_streaming);
}

#[test]
fn reconciliation_calls_reasoning_secrets_and_elicitations() {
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
    assert!(
        err.ids() == ["error1"]
            && err.snapshot().header.failure_message.as_deref() == Some("Visible failure")
    );
    let inc = rec_replay("IncompleteReasonIsVisibleAfterResponseStops");
    assert!(
        inc.status() == TurnStatus::Idle
            && inc.snapshot().header.failure_message.as_deref() == Some("max_output_tokens")
    );

    let mut st = Harness::new(REC_SESSION);
    let lines = rec("InvalidSessionStatusDoesNotPoisonMetadata");
    st.send_at(&lines, 0);
    let before = st.snapshot().clone();
    assert_eq!(st.send_at(&lines, 1).changes, ChangeSet::default());
    assert_eq!(*st.snapshot(), before);

    let mut sec = Harness::new(REC_SESSION);
    let sl = rec("StreamingStructuredToolOutputDoesNotLeakPartialSecrets");
    sec.send_at(&sl, 0);
    assert!(
        !sec.rows()[0].activity.as_ref().unwrap().details[0]
            .text
            .contains("PRIVATE")
    );
    sec.send_at(&sl, 1);
    let det = &sec.rows()[0].activity.as_ref().unwrap().details[0].text;
    assert!(det.contains("Visible") && !det.contains("PRIVATE"));

    let mut el = Harness::new(REC_SESSION);
    let ell = rec("ResolvedElicitationReplayCannotReappearAndUnknownResolutionDoesNotStopResponse");
    el.send_all(&ell[..3]);
    let stale = el.snapshot().clone();
    el.send_all(&ell[3..]);
    el.reconcile(stale);
    assert!(el.snapshot().pending_decisions().count() == 0 && el.status() == TurnStatus::Running);
}

fn spec_rows(spec: &[(u8, bool)]) -> Vec<Row> {
    let mut seen = BTreeSet::new();
    spec.iter()
        .filter(|(id, _)| seen.insert(*id))
        .map(|&(id, ed)| {
            assistant(
                &format!("row-{id}"),
                if ed { "text (edited)" } else { "text" },
            )
        })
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
fn row_op_guards_and_swap() {
    let (a, b) = (user("a", "A"), assistant("b", "B"));
    let swap = diff_rows(&[a.clone(), b.clone()], &[b.clone(), a]);
    assert_eq!(
        swap,
        [
            RowOp::Remove { id: "b".into() },
            RowOp::Insert { index: 0, row: b }
        ]
    );
    let mut list = vec![user("a", "A")];
    is_err!(apply_row_ops(&mut list, &[RowOp::Update { index: 0, row: user("b", "B") }]) => RowOpError::IdMismatch { .. });
    is_err!(apply_row_ops(&mut list, &[RowOp::Remove { id: "zz".into() }]) => RowOpError::MissingRow { .. });
    is_err!(apply_row_ops(&mut list, &[RowOp::Insert { index: 5, row: user("c", "C") }]) => RowOpError::OutOfBounds { .. });
}
