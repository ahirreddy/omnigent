use super::*;
use crate::testing::{asserts, chk, eqs};
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};
use std::task::{Wake, Waker};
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
        panic!()
    };
    id
}
fn go(l: &mut IntentLedger, patch: SessionPatch) -> IntentId {
    let id = rec(l, patch);
    assert_eq!(l.turn(SCOPE, "a", id, Waker::noop()), Turn::Go);
    id
}

#[test]
fn patches_apply_project_serialize_and_supersede() {
    let (base, p7) = (row("a"), SessionPatch::Pin(Some("7".into())));
    let mut pinned = base.clone();
    p7.apply(&mut pinned);
    let mut arch = pinned.clone();
    SessionPatch::Archived(true).apply(&mut arch);
    let mut moved = SessionSummary {
        project_label: Some("Old".into()),
        ..base.clone()
    };
    SessionPatch::Project(Some("p1".into())).apply(&mut moved);
    let (mut l, (wakes, w)) = (IntentLedger::new(), waker());
    let (first, second) = (
        rec(&mut l, SessionPatch::Title("New".into())),
        rec(&mut l, p7.clone()),
    );
    let shown = l.project(SCOPE, &base).unwrap();
    eqs! {
        (shown.title.as_str(), shown.pin_stamp.as_deref(), l.project("other", &base)) => ("New", Some("7"), Some(base.clone()));
        (l.turn(SCOPE, "a", second, &w), l.turn(SCOPE, "a", first, Waker::noop())) => (Turn::Wait, Turn::Go);
    }
    let newer = rec(&mut l, SessionPatch::Pin(Some("9".into())));
    let ar = rec(&mut l, SessionPatch::Archived(true));
    let undo = l.begin(SCOPE, "a", SessionPatch::Archived(false), Some(&row("a")));
    chk! { l.turn(SCOPE, "a", second, &w) => Turn::Left(Departure::Superseded(_)); undo => Begun::Unneeded(_); l.turn(SCOPE, "a", ar, Waker::noop()) => Turn::Left(Departure::Superseded(_)); }
    asserts! {
        pinned.is_pinned; p7.agrees_with(&pinned); !p7.agrees_with(&base); arch.is_archived; !arch.is_pinned; SessionPatch::Archived(true).agrees_with(&arch);
        moved.project_id.as_deref() == Some("p1"); moved.project_label.is_none(); wakes.0.load(Ordering::SeqCst) == 1;
        l.confirm(SCOPE, "a", first, &agreed(&SessionPatch::Title("New".into()))); l.turn(SCOPE, "a", newer, &w) == Turn::Go;
    }
    rec(&mut l, SessionPatch::Removed);
    asserts! { l.project(SCOPE, &row("a")).is_none(); l.overlay(SCOPE, &row("a")).title == "New"; }
}

#[test]
fn unclear_holds_reindex_timers_and_disagreement_control_lane() {
    let (mut l, (wakes, w)) = (IntentLedger::new(), waker());
    let title = |t: &str| SessionPatch::Title(t.into());
    let q = go(&mut l, title("New"));
    asserts! { l.mark_unclear(SCOPE, "a", q); l.turn(SCOPE, "a", q, &w) == Turn::Wait; }
    l.link_returned();
    eqs! { (wakes.0.load(Ordering::SeqCst), l.turn(SCOPE, "a", q, &w)) => (1, Turn::Go); }
    asserts! { l.mark_unclear(SCOPE, "a", q); l.turn(SCOPE, "a", q, &w) == Turn::Wait; }
    let unc = IntentTimer {
        intent: q,
        kind: IntentTimerKind::Unclear,
    };
    eqs! { l.timer_elapsed(unc) => Some((SCOPE.into(), "a".into())); l.turn(SCOPE, "a", q, &w) => Turn::Left(Departure::GaveUp); }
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
    let re = IntentTimer {
        intent: mid,
        kind: IntentTimerKind::ReindexHold,
    };
    eqs! { l.project(SCOPE, &row("a")).unwrap().is_muted => true; l.timer_elapsed(re) => Some((SCOPE.into(), "a".into())); l.is_empty() => true; }
    let older = go(&mut l, title("One"));
    assert!(l.confirm(SCOPE, "a", older, &agreed(&title("One"))));
    let (second, behind) = (
        go(&mut l, title("Two")),
        rec(&mut l, SessionPatch::Pin(Some("7".into()))),
    );
    asserts! { l.turn(SCOPE, "a", behind, &w) == Turn::Wait; !l.confirm(SCOPE, "a", second, &row("a")); }
    eqs! { (l.state(SCOPE, "a", older), l.turn(SCOPE, "a", behind, &w)) => (None, Turn::Go); }
    let tail = rec(&mut l, title("Last"));
    asserts! { l.abandon(SCOPE, "a", behind); l.turn(SCOPE, "a", tail, &w) == Turn::Go; }
    l.drop_session(SCOPE, "a");
    asserts! { l.is_empty(); l.turn(SCOPE, "a", tail, &w) == Turn::Left(Departure::Gone); }
}
