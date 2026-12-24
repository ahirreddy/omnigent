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

fn row(id: &str) -> SessionSummary {
    SessionSummary::new(id, "Old", "")
}

fn agreed(patch: &SessionPatch) -> SessionSummary {
    let mut r = row("a");
    patch.apply(&mut r);
    r
}

fn rec(l: &mut IntentLedger, patch: SessionPatch) -> IntentId {
    let Begun::Recorded(id) = l.begin(SCOPE, "a", patch, Some(&row("a"))) else {
        panic!("expected recorded")
    };
    id
}

fn go(l: &mut IntentLedger, patch: SessionPatch) -> IntentId {
    let id = rec(l, patch);
    assert_eq!(l.turn(SCOPE, "a", id, Waker::noop()), Turn::Go);
    id
}

fn is_empty(l: &IntentLedger) -> bool {
    l.is_empty()
}

#[test]
fn patches_apply_project_serialize_and_supersede() {
    let (base, p7) = (row("a"), SessionPatch::Pin(Some("7".into())));
    let mut pinned = base.clone();
    p7.apply(&mut pinned);
    assert!(pinned.is_pinned && p7.agrees_with(&pinned) && !p7.agrees_with(&base));
    let mut arch = pinned.clone();
    SessionPatch::Archived(true).apply(&mut arch);
    assert!(arch.is_archived && !arch.is_pinned && SessionPatch::Archived(true).agrees_with(&arch));
    pinned.is_archived = true;
    assert!(!SessionPatch::Archived(true).agrees_with(&pinned));
    let mut moved = SessionSummary {
        project_label: Some("Old".into()),
        ..base.clone()
    };
    SessionPatch::Project(Some("p1".into())).apply(&mut moved);
    assert!(moved.project_id.as_deref() == Some("p1") && moved.project_label.is_none());
    assert!(!SessionPatch::Removed.agrees_with(&base));

    let (mut l, (wakes, w)) = (IntentLedger::new(), waker());
    let first = rec(&mut l, SessionPatch::Title("New".into()));
    let second = rec(&mut l, p7);
    let shown = l.project(SCOPE, &base).unwrap();
    assert_eq!(
        (shown.title.as_str(), shown.pin_stamp.as_deref()),
        ("New", Some("7"))
    );
    assert_eq!(l.project("other", &base), Some(base));
    assert_eq!(l.turn(SCOPE, "a", second, &w), Turn::Wait);
    assert_eq!(l.turn(SCOPE, "a", first, Waker::noop()), Turn::Go);
    assert_eq!(l.state(SCOPE, "a", first), Some(IntentState::InFlight));

    let newer = rec(&mut l, SessionPatch::Pin(Some("9".into())));
    assert_eq!(wakes.0.load(Ordering::SeqCst), 1);
    assert!(matches!(
        l.turn(SCOPE, "a", second, &w),
        Turn::Left(Departure::Superseded(_))
    ));
    assert_eq!(l.turn(SCOPE, "a", second, &w), Turn::Left(Departure::Gone));

    let ar = rec(&mut l, SessionPatch::Archived(true));
    let undo = l.begin(SCOPE, "a", SessionPatch::Archived(false), Some(&row("a")));
    assert!(matches!(undo, Begun::Unneeded(_)));
    assert!(matches!(
        l.turn(SCOPE, "a", ar, Waker::noop()),
        Turn::Left(Departure::Superseded(_))
    ));

    assert!(l.confirm(
        SCOPE,
        "a",
        first,
        &agreed(&SessionPatch::Title("New".into()))
    ));
    assert_eq!(l.turn(SCOPE, "a", newer, &w), Turn::Go);
    let Begun::Recorded(other) =
        l.begin(SCOPE, "b", SessionPatch::Title("B".into()), Some(&row("b")))
    else {
        panic!("recorded")
    };
    assert_eq!(l.turn(SCOPE, "b", other, Waker::noop()), Turn::Go);
    rec(&mut l, SessionPatch::Removed);
    assert_eq!(l.project(SCOPE, &row("a")), None);
    assert_eq!(l.overlay(SCOPE, &row("a")).title, "New");
}

#[test]
fn unclear_holds_reindex_timers_and_disagreement_control_lane() {
    let (mut l, (wakes, w)) = (IntentLedger::new(), waker());
    let title = |t: &str| SessionPatch::Title(t.into());
    let q = rec(&mut l, title("New"));
    assert!(!l.mark_unclear(SCOPE, "a", q));
    assert_eq!(l.turn(SCOPE, "a", q, Waker::noop()), Turn::Go);
    assert!(l.mark_unclear(SCOPE, "a", q) && l.turn(SCOPE, "a", q, &w) == Turn::Wait);
    l.link_returned();
    assert_eq!(
        (wakes.0.load(Ordering::SeqCst), l.turn(SCOPE, "a", q, &w)),
        (1, Turn::Go)
    );

    assert!(l.mark_unclear(SCOPE, "a", q) && l.turn(SCOPE, "a", q, &w) == Turn::Wait);
    let unc = IntentTimer {
        intent: q,
        kind: IntentTimerKind::Unclear,
    };
    assert_eq!(unc.delay_ms(), UNCLEAR_INTENT_LIMIT_MS);
    assert_eq!(l.timer_elapsed(unc), Some((SCOPE.into(), "a".into())));
    assert_eq!(l.turn(SCOPE, "a", q, &w), Turn::Left(Departure::GaveUp));

    let ren = go(&mut l, title("New"));
    assert!(l.confirm(SCOPE, "a", ren, &agreed(&title("New"))));
    l.settle(SCOPE, &row("a"));
    assert_eq!(l.project(SCOPE, &row("a")).unwrap().title, "New");
    l.settle(SCOPE, &agreed(&title("New")));
    assert_eq!(l.state(SCOPE, "a", ren), None);

    let mute = SessionPatch::Muted(true);
    let mid = go(&mut l, mute.clone());
    assert!(l.confirm(SCOPE, "a", mid, &agreed(&mute)));
    l.settle(SCOPE, &agreed(&mute));
    assert!(l.project(SCOPE, &row("a")).unwrap().is_muted);
    let re = IntentTimer {
        intent: mid,
        kind: IntentTimerKind::ReindexHold,
    };
    assert_eq!(re.delay_ms(), REINDEX_HOLD_MS);
    assert_eq!(l.timer_elapsed(re), Some((SCOPE.into(), "a".into())));
    assert!(is_empty(&l));

    let older = go(&mut l, title("One"));
    assert!(l.confirm(SCOPE, "a", older, &agreed(&title("One"))));
    let (second, behind) = (
        go(&mut l, title("Two")),
        rec(&mut l, SessionPatch::Pin(Some("7".into()))),
    );
    assert_eq!(l.turn(SCOPE, "a", behind, &w), Turn::Wait);
    assert!(!l.confirm(SCOPE, "a", second, &row("a")));
    assert_eq!(
        (l.state(SCOPE, "a", older), l.turn(SCOPE, "a", behind, &w)),
        (None, Turn::Go)
    );
    let next = rec(&mut l, SessionPatch::Archived(true));
    assert_eq!(l.turn(SCOPE, "a", next, &w), Turn::Wait);
    assert!(l.abandon(SCOPE, "a", behind) && l.turn(SCOPE, "a", next, &w) == Turn::Go);
    let tail = rec(&mut l, title("Last"));
    assert_eq!(l.turn(SCOPE, "a", tail, &w), Turn::Wait);
    l.drop_session(SCOPE, "a");
    assert!(is_empty(&l) && l.turn(SCOPE, "a", tail, &w) == Turn::Left(Departure::Gone));
}
