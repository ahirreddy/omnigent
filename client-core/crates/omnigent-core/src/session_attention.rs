//! One attention model for every surface that says what needs the user: the session row, the Inbox, the sidebar counts, the Dock badge, the menu bar and notifications.

use std::collections::HashMap;

use crate::client::sessions::{SessionSummary, SummaryStatus};
use crate::macros::{choose, methods, pub_enums, pub_structs};

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AttentionState { NeedsYou, Failed, Working, Unread, Idle }
}
pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SessionAttention { pub state: AttentionState, pub requests: u32 }
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct AttentionTotals { pub sessions_needing_you: u32, pub requests: u32, pub working: u32, pub failed: u32, pub unread: u32 }
}

impl SessionAttention {
    methods! {
        #[must_use] pub const fn of(summary: &SessionSummary, is_unread: bool) -> Self => "The attention of `summary`. `is_unread` is the host's read state." {
            let can_answer = !summary.is_read_only;
            let requests = choose! { can_answer => summary.pending_requests; 0 };
            let state = if requests > 0 || (can_answer && summary.is_parked_in_terminal()) {
                AttentionState::NeedsYou
            } else if summary.failure_message.is_some() {
                AttentionState::Failed
            } else if summary.background_work_running || matches!(summary.status, SummaryStatus::Running | SummaryStatus::NeedsResponse) {
                AttentionState::Working
            } else if is_unread {
                AttentionState::Unread
            } else {
                AttentionState::Idle
            };
            Self { state, requests }
        }
    }
}

impl AttentionTotals {
    /// The totals over `sessions`; `is_unread` is the host's read state for a session id.
    #[must_use]
    pub fn of<'a>(
        sessions: impl IntoIterator<Item = &'a SessionSummary>,
        is_unread: impl Fn(&str) -> bool,
    ) -> Self {
        let (mut totals, mut by_owner) = (Self::default(), HashMap::<&str, u32>::new());
        for s in sessions {
            let att = SessionAttention::of(s, is_unread(&s.id));
            match att.state {
                AttentionState::NeedsYou => {
                    let mirrored = s
                        .pending_mirrors
                        .iter()
                        .filter(|(o, _)| !o.is_empty() && *o != &s.id);
                    let sum: u64 = mirrored.clone().map(|(_, c)| u64::from(*c)).sum();
                    let mut own = att.requests;
                    if let Some(count) = u32::try_from(sum).ok().filter(|c| *c <= own) {
                        own -= count;
                        for (o, c) in mirrored.filter(|(_, c)| **c > 0) {
                            let seen = by_owner.entry(o).or_default();
                            *seen = (*seen).max(*c);
                        }
                    }
                    if own > 0 || s.is_parked_in_terminal() {
                        let seen = by_owner.entry(&s.id).or_default();
                        *seen = (*seen).max(own);
                    }
                }
                _ if s.is_archived => {}
                AttentionState::Failed => totals.failed += 1,
                AttentionState::Working => totals.working += 1,
                AttentionState::Unread => totals.unread += 1,
                AttentionState::Idle => {}
            }
        }
        totals.sessions_needing_you = u32::try_from(by_owner.len()).unwrap_or(u32::MAX);
        totals.requests = by_owner.values().copied().fold(0, u32::saturating_add);
        totals
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::for_cases;

    #[test]
    fn precedence_mirrors_and_totals() {
        use AttentionState as A;
        let mk = |id: &str, f: fn(&mut SessionSummary)| {
            let mut r = SessionSummary::new(id, id, "");
            f(&mut r);
            r
        };
        let waiting = |id: &str, n| {
            let mut r = SessionSummary::new(id, id, "");
            (r.status, r.pending_requests) = (SummaryStatus::NeedsResponse, n);
            r
        };
        let att = |state, requests| SessionAttention { state, requests };
        let failed = mk("b", |r| r.failure_message = Some("err".into()));
        let mut ro = waiting("ro", 4);
        ro.is_read_only = true;
        let bg = mk("bg", |r| r.background_work_running = true);
        let parked = mk("p", |r| {
            (r.status, r.blocked_on) = (SummaryStatus::NeedsResponse, Some("prompt".into()));
        });
        for_cases! { (row, unread, want) in {
            (&waiting("a", 3), true, att(A::NeedsYou, 3)); (&failed, true, att(A::Failed, 0)); (&ro, false, att(A::Working, 0));
            (&bg, true, att(A::Working, 0)); (&parked, false, att(A::NeedsYou, 0));
            (&SessionSummary::new("u", "u", ""), true, att(A::Unread, 0)); (&SessionSummary::new("i", "i", ""), false, att(A::Idle, 0));
        } { assert_eq!(SessionAttention::of(row, unread), want, "{}", row.id); }}
        let mut root = waiting("root", 3);
        root.pending_mirrors.insert("worker".into(), 2);
        let tot = AttentionTotals::of([&waiting("worker", 2), &root, &failed], |_| false);
        assert_eq!(
            (tot.sessions_needing_you, tot.requests, tot.failed),
            (2, 3, 1)
        );
    }
}
