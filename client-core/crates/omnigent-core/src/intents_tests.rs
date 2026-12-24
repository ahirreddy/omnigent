use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::task::{Wake, Waker};

use super::*;

const SCOPE: &str = "https://omni.example|user_a";

#[derive(Default)]
struct Wakes(AtomicUsize);

impl Wake for Wakes {
    fn wake(self: Arc<Self>) {
        self.0.fetch_add(1, Ordering::SeqCst);
    }
}

fn waker() -> (Arc<Wakes>, Waker) {
    let wakes = Arc::new(Wakes::default());
    (Arc::clone(&wakes), Waker::from(wakes))
}

fn woken(wakes: &Wakes) -> usize {
    wakes.0.load(Ordering::SeqCst)
}

fn row(id: &str) -> SessionSummary {
    SessionSummary::new(id, "Old", "")
}

fn title(text: &str) -> SessionPatch {
    SessionPatch::Title(text.to_owned())
}

fn pin(stamp: &str) -> SessionPatch {
    SessionPatch::Pin(Some(stamp.to_owned()))
}

fn agreed(patch: &SessionPatch) -> SessionSummary {
    let mut answered = row("a");
    patch.apply(&mut answered);
    answered
}

fn recorded(ledger: &mut IntentLedger, patch: SessionPatch) -> IntentId {
    match ledger.begin(SCOPE, "a", patch, Some(&row("a"))) {
        Begun::Recorded(id) => id,
        Begun::Unneeded(row) => panic!("unneeded: {row:?}"),
    }
}

fn in_flight(ledger: &mut IntentLedger, patch: SessionPatch) -> IntentId {
    let id = recorded(ledger, patch);
    assert_eq!(ledger.turn(SCOPE, "a", id, Waker::noop()), Turn::Go);
    id
}

#[test]
fn patches_apply_project_serialize_and_supersede() {
    let base = row("a");
    let mut pinned = base.clone();
    pin("7").apply(&mut pinned);
    assert!(pinned.is_pinned && pin("7").agrees_with(&pinned) && !pin("7").agrees_with(&base));
    let mut archived = pinned.clone();
    SessionPatch::Archived(true).apply(&mut archived);
    assert!(
        archived.is_archived
            && !archived.is_pinned
            && SessionPatch::Archived(true).agrees_with(&archived)
    );
    pinned.is_archived = true;
    assert!(!SessionPatch::Archived(true).agrees_with(&pinned));
    let mut moved = SessionSummary {
        project_label: Some("Old".into()),
        ..base.clone()
    };
    SessionPatch::Project(Some("p1".into())).apply(&mut moved);
    assert!(moved.project_id.as_deref() == Some("p1") && moved.project_label.is_none());
    assert!(!SessionPatch::Removed.agrees_with(&base));

    let mut ledger = IntentLedger::new();
    let first = recorded(&mut ledger, title("New"));
    let second = recorded(&mut ledger, pin("7"));
    let (counter, waker) = waker();
    let shown = ledger.project(SCOPE, &base).unwrap();
    assert_eq!(
        (shown.title.as_str(), shown.pin_stamp.as_deref()),
        ("New", Some("7"))
    );
    assert_eq!(ledger.project("other", &base), Some(base));

    assert_eq!(ledger.turn(SCOPE, "a", second, &waker), Turn::Wait);
    assert_eq!(ledger.turn(SCOPE, "a", first, Waker::noop()), Turn::Go);
    assert_eq!(ledger.state(SCOPE, "a", first), Some(IntentState::InFlight));

    // Later queued patch supersedes earlier one; undoing queued archive drops both.
    let newer_pin = recorded(&mut ledger, pin("9"));
    assert_eq!(woken(&counter), 1);
    assert!(matches!(
        ledger.turn(SCOPE, "a", second, &waker),
        Turn::Left(Departure::Superseded(_))
    ));
    assert_eq!(
        ledger.turn(SCOPE, "a", second, &waker),
        Turn::Left(Departure::Gone)
    );
    let archive = recorded(&mut ledger, SessionPatch::Archived(true));
    assert!(matches!(
        ledger.begin(SCOPE, "a", SessionPatch::Archived(false), Some(&row("a"))),
        Begun::Unneeded(_)
    ));
    assert!(matches!(
        ledger.turn(SCOPE, "a", archive, Waker::noop()),
        Turn::Left(Departure::Superseded(_))
    ));

    assert!(ledger.confirm(SCOPE, "a", first, &agreed(&title("New"))));
    assert_eq!(ledger.turn(SCOPE, "a", newer_pin, &waker), Turn::Go);
    let Begun::Recorded(other) = ledger.begin(SCOPE, "b", title("B"), Some(&row("b"))) else {
        panic!("recorded")
    };
    assert_eq!(ledger.turn(SCOPE, "b", other, Waker::noop()), Turn::Go);
    recorded(&mut ledger, SessionPatch::Removed);
    assert_eq!(ledger.project(SCOPE, &row("a")), None);
    assert_eq!(ledger.overlay(SCOPE, &row("a")).title, "New");
}

#[test]
fn unclear_holds_reindex_timers_and_disagreement_control_lane() {
    let mut ledger = IntentLedger::new();
    let queued = recorded(&mut ledger, title("New"));
    assert!(!ledger.mark_unclear(SCOPE, "a", queued));
    assert_eq!(ledger.turn(SCOPE, "a", queued, Waker::noop()), Turn::Go);
    assert!(ledger.mark_unclear(SCOPE, "a", queued));
    let (counter, waker) = waker();
    assert_eq!(ledger.turn(SCOPE, "a", queued, &waker), Turn::Wait);
    ledger.link_returned();
    assert_eq!(
        (woken(&counter), ledger.turn(SCOPE, "a", queued, &waker)),
        (1, Turn::Go)
    );

    assert!(ledger.mark_unclear(SCOPE, "a", queued));
    assert_eq!(ledger.turn(SCOPE, "a", queued, &waker), Turn::Wait);
    let unclear = IntentTimer {
        intent: queued,
        kind: IntentTimerKind::Unclear,
    };
    assert_eq!(unclear.delay_ms(), UNCLEAR_INTENT_LIMIT_MS);
    assert_eq!(
        ledger.timer_elapsed(unclear),
        Some((SCOPE.to_owned(), "a".to_owned()))
    );
    assert_eq!(
        ledger.turn(SCOPE, "a", queued, &waker),
        Turn::Left(Departure::GaveUp)
    );

    // Normal hold settles on agreeing row; Mute uses ReindexHold and waits for its timer.
    let renamed = in_flight(&mut ledger, title("New"));
    assert!(ledger.confirm(SCOPE, "a", renamed, &agreed(&title("New"))));
    ledger.settle(SCOPE, &row("a"));
    assert_eq!(ledger.project(SCOPE, &row("a")).unwrap().title, "New");
    ledger.settle(SCOPE, &agreed(&title("New")));
    assert_eq!(ledger.state(SCOPE, "a", renamed), None);

    let mute = SessionPatch::Muted(true);
    let mid = in_flight(&mut ledger, mute.clone());
    assert!(ledger.confirm(SCOPE, "a", mid, &agreed(&mute)));
    ledger.settle(SCOPE, &agreed(&mute));
    assert!(ledger.project(SCOPE, &row("a")).unwrap().is_muted);
    let reindex = IntentTimer {
        intent: mid,
        kind: IntentTimerKind::ReindexHold,
    };
    assert_eq!(reindex.delay_ms(), REINDEX_HOLD_MS);
    assert_eq!(
        ledger.timer_elapsed(reindex),
        Some((SCOPE.to_owned(), "a".to_owned()))
    );
    assert!(ledger.is_empty());

    // Disagreement clears older holds; abandon and drop_session wake waiters and clear lane.
    let older = in_flight(&mut ledger, title("One"));
    assert!(ledger.confirm(SCOPE, "a", older, &agreed(&title("One"))));
    let second = in_flight(&mut ledger, title("Two"));
    let behind = recorded(&mut ledger, pin("7"));
    assert_eq!(ledger.turn(SCOPE, "a", behind, &waker), Turn::Wait);
    assert!(!ledger.confirm(SCOPE, "a", second, &row("a")));
    assert_eq!(ledger.state(SCOPE, "a", older), None);
    assert_eq!(ledger.turn(SCOPE, "a", behind, &waker), Turn::Go);
    let next = recorded(&mut ledger, SessionPatch::Archived(true));
    assert_eq!(ledger.turn(SCOPE, "a", next, &waker), Turn::Wait);
    assert!(ledger.abandon(SCOPE, "a", behind));
    assert_eq!(ledger.turn(SCOPE, "a", next, &waker), Turn::Go);
    let trailing = recorded(&mut ledger, title("Last"));
    assert_eq!(ledger.turn(SCOPE, "a", trailing, &waker), Turn::Wait);
    ledger.drop_session(SCOPE, "a");
    assert!(ledger.is_empty());
    assert_eq!(
        ledger.turn(SCOPE, "a", trailing, &waker),
        Turn::Left(Departure::Gone)
    );
}
