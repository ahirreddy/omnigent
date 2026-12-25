//! One attention model for every surface that says what needs the user: the session row, the Inbox, the sidebar counts, the Dock badge, the menu bar and notifications.

use std::collections::HashMap;

use crate::client::sessions::{SessionSummary, SummaryStatus};
use crate::macros::{pub_enums, pub_structs};

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AttentionState => "Why a session needs (or does not need) the user, most urgent first." {
        NeedsYou => "Pending decisions the caller can answer, or a prompt in the agent's terminal.",
        Failed => "The last turn failed.",
        Working => "A turn or background work is in progress (including a turn blocked on a decision the caller cannot answer, and work outliving the ended turn).",
        Unread => "Activity the user has not seen.",
        Idle => "Nothing to show.",
    }
}

pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SessionAttention => "One session's attention." {
        pub state: AttentionState => "The state.",
        pub requests: u32 => "Pending decisions the caller can answer; zero unless `state` is [`AttentionState::NeedsYou`].",
    }
}

impl SessionAttention {
    /// The attention of `summary`. `is_unread` is the host's read state.
    #[must_use]
    pub const fn of(summary: &SessionSummary, is_unread: bool) -> Self {
        let can_answer = !summary.is_read_only;
        let requests = if can_answer {
            summary.pending_requests
        } else {
            0
        };
        let state = if requests > 0 || (can_answer && summary.is_parked_in_terminal()) {
            AttentionState::NeedsYou
        } else if summary.failure_message.is_some() {
            AttentionState::Failed
        } else if summary.background_work_running
            || matches!(
                summary.status,
                SummaryStatus::Running | SummaryStatus::NeedsResponse
            )
        {
            AttentionState::Working
        } else if is_unread {
            AttentionState::Unread
        } else {
            AttentionState::Idle
        };
        Self { state, requests }
    }
}

pub_structs! {
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct AttentionTotals => "Totals across sessions (see the module docs for what each counts)." {
        pub sessions_needing_you: u32 => "Sessions in Needs you, archived or not.",
        pub requests: u32 => "Pending decisions the caller can answer, across those sessions.",
        pub working: u32 => "Working sessions that are not archived.",
        pub failed: u32 => "Failed sessions that are not archived.",
        pub unread: u32 => "Unread sessions that are not archived.",
    }
}

impl AttentionTotals {
    /// The totals over `sessions`; `is_unread` is the host's read state for a session id.
    #[must_use]
    pub fn of<'a>(
        sessions: impl IntoIterator<Item = &'a SessionSummary>,
        is_unread: impl Fn(&str) -> bool,
    ) -> Self {
        let mut totals = Self::default();
        let mut requests_by_owner: HashMap<&str, u32> = HashMap::new();
        for session in sessions {
            let attention = SessionAttention::of(session, is_unread(&session.id));
            match attention.state {
                AttentionState::NeedsYou => {
                    let mirrored = session
                        .pending_mirrors
                        .iter()
                        .filter(|(owner, _)| !owner.is_empty() && *owner != &session.id);
                    let mirror_count: u64 =
                        mirrored.clone().map(|(_, count)| u64::from(*count)).sum();
                    let mut own = attention.requests;
                    // An inconsistent report cannot safely identify which requests overlap.
                    if let Some(count) = u32::try_from(mirror_count)
                        .ok()
                        .filter(|count| *count <= own)
                    {
                        own -= count;
                        for (owner, count) in mirrored.filter(|(_, count)| **count > 0) {
                            let seen = requests_by_owner.entry(owner).or_default();
                            *seen = (*seen).max(*count);
                        }
                    }
                    if own > 0 || session.is_parked_in_terminal() {
                        let seen = requests_by_owner.entry(&session.id).or_default();
                        *seen = (*seen).max(own);
                    }
                }
                _ if session.is_archived => {}
                AttentionState::Failed => totals.failed += 1,
                AttentionState::Working => totals.working += 1,
                AttentionState::Unread => totals.unread += 1,
                AttentionState::Idle => {}
            }
        }
        totals.sessions_needing_you = u32::try_from(requests_by_owner.len()).unwrap_or(u32::MAX);
        totals.requests = requests_by_owner
            .values()
            .copied()
            .fold(0, u32::saturating_add);
        totals
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn mk(id: &str, f: impl FnOnce(&mut SessionSummary)) -> SessionSummary {
        let mut row = SessionSummary::new(id, id, "");
        f(&mut row);
        row
    }
    fn waiting(id: &str, pending_requests: u32) -> SessionSummary {
        mk(id, |r| {
            (r.status, r.pending_requests) = (SummaryStatus::NeedsResponse, pending_requests);
        })
    }

    #[test]
    fn precedence_mirrors_and_totals() {
        use AttentionState as A;
        let att = |state, requests| SessionAttention { state, requests };
        let failed = mk("b", |r| r.failure_message = Some("err".into()));
        let mut ro = waiting("ro", 4);
        ro.is_read_only = true;
        let bg = mk("bg", |r| r.background_work_running = true);
        let parked = mk("p", |r| {
            (r.status, r.blocked_on) = (SummaryStatus::NeedsResponse, Some("prompt".into()));
        });
        for (row, unread, want) in [
            (&waiting("a", 3), true, att(A::NeedsYou, 3)),
            (&failed, true, att(A::Failed, 0)),
            (&ro, false, att(A::Working, 0)),
            (&bg, true, att(A::Working, 0)),
            (&parked, false, att(A::NeedsYou, 0)),
            (&SessionSummary::new("u", "u", ""), true, att(A::Unread, 0)),
            (&SessionSummary::new("i", "i", ""), false, att(A::Idle, 0)),
        ] {
            assert_eq!(SessionAttention::of(row, unread), want, "{}", row.id);
        }
        let mut root = waiting("root", 3);
        root.pending_mirrors.insert("worker".into(), 2);
        let worker = waiting("worker", 2);
        let tot = AttentionTotals::of([&worker, &root, &failed], |_| false);
        assert_eq!(
            (tot.sessions_needing_you, tot.requests, tot.failed),
            (2, 3, 1)
        );
    }
}
