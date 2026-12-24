//! One attention model for every surface that says what needs the user: the session row, the
//! Inbox, the sidebar counts, the Dock badge, the menu bar and notifications.
//!
//! A session has exactly one [`AttentionState`], in precedence order
//! **Needs you > Failed > Working > Unread > Idle**:
//! - **Needs you:** it has pending decisions the caller can answer (edit permission or above), or
//!   its agent is parked on a prompt in its terminal (`blocked_on`). A read-only viewer cannot
//!   answer, so for them the session is blocked on someone else and reads as Working.
//! - **Failed:** the last turn failed.
//! - **Working:** a turn is in progress, or work outlives the ended turn
//!   (`background_work_running`), as the web's sidebar shows it.
//! - **Unread:** the host says it has activity the user has not seen.
//! - **Idle:** none of the above.
//!
//! Counts, as every surface uses them:
//! - [`SessionAttention::requests`]: the session's pending decisions the caller can answer, as the
//!   server reports them (`pending_elicitations_count`, or the snapshot's pending requests).
//! - [`AttentionTotals::sessions_needing_you`]: sessions in Needs you, archived or not, so a
//!   pending decision is never hidden. This is the badge number (sidebar Inbox and Needs
//!   response, Dock, menu bar).
//! - [`AttentionTotals::requests`]: pending decisions counted once per originating session, including
//!   requests only visible through an ancestor.
//! - [`AttentionTotals::working`], [`AttentionTotals::failed`], [`AttentionTotals::unread`]:
//!   sessions in that state that are not archived.

use std::collections::HashMap;

use crate::client::sessions::{SessionSummary, SummaryStatus};

/// Why a session needs (or does not need) the user, most urgent first. The derived order is the
/// precedence: a smaller value wins.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum AttentionState {
    /// Pending decisions the caller can answer, or a prompt in the agent's terminal.
    NeedsYou,
    /// The last turn failed.
    Failed,
    /// A turn or background work is in progress (including a turn blocked on a decision the
    /// caller cannot answer, and work outliving the ended turn).
    Working,
    /// Activity the user has not seen.
    Unread,
    /// Nothing to show.
    Idle,
}

/// One session's attention.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct SessionAttention {
    /// The state.
    pub state: AttentionState,
    /// Pending decisions the caller can answer; zero unless `state` is
    /// [`AttentionState::NeedsYou`].
    pub requests: u32,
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

/// Totals across sessions (see the module docs for what each counts).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct AttentionTotals {
    /// Sessions in Needs you, archived or not.
    pub sessions_needing_you: u32,
    /// Pending decisions the caller can answer, across those sessions.
    pub requests: u32,
    /// Working sessions that are not archived.
    pub working: u32,
    /// Failed sessions that are not archived.
    pub failed: u32,
    /// Unread sessions that are not archived.
    pub unread: u32,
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

    fn s(id: &str) -> SessionSummary {
        SessionSummary::new(id, id, "")
    }

    fn mk(id: &str, f: impl FnOnce(&mut SessionSummary)) -> SessionSummary {
        let mut row = s(id);
        f(&mut row);
        row
    }

    fn waiting(id: &str, pending_requests: u32) -> SessionSummary {
        mk(id, |r| {
            (r.status, r.pending_requests) = (SummaryStatus::NeedsResponse, pending_requests);
        })
    }

    #[test]
    fn precedence_blocked_read_only_and_background_states() {
        use AttentionState as A;
        use SummaryStatus as S;

        assert!(A::NeedsYou < A::Failed && A::Failed < A::Working);
        assert!(A::Working < A::Unread && A::Unread < A::Idle);
        let att = |state, requests| SessionAttention { state, requests };
        let failed = mk("b", |r| r.failure_message = Some("err".into()));
        let running = mk("c", |r| r.status = S::Running);
        let blocked = mk("blk", |r| (r.status, r.pending_requests) = (S::Running, 2));
        let mut ro = waiting("ro", 4);
        ro.is_read_only = true;
        let bg = mk("bg", |r| r.background_work_running = true);
        let mut bg_fail = bg.clone();
        bg_fail.failure_message = Some("boom".into());
        let parked = mk("p", |r| {
            (r.status, r.blocked_on) = (S::NeedsResponse, Some("prompt".into()));
        });
        let mut ro_parked = parked.clone();
        ro_parked.is_read_only = true;

        for (row, u, want) in [
            (&waiting("a", 3), true, att(A::NeedsYou, 3)),
            (&failed, true, att(A::Failed, 0)),
            (&running, true, att(A::Working, 0)),
            (&s("d"), true, att(A::Unread, 0)),
            (&s("e"), false, att(A::Idle, 0)),
            (&blocked, false, att(A::NeedsYou, 2)),
            (&ro, false, att(A::Working, 0)),
            (&bg, true, att(A::Working, 0)),
            (&bg_fail, false, att(A::Failed, 0)),
            (&parked, false, att(A::NeedsYou, 0)),
            (&ro_parked, false, att(A::Working, 0)),
        ] {
            assert_eq!(SessionAttention::of(row, u), want, "{}", row.id);
        }
        let got = AttentionTotals::of([&bg, &parked, &ro_parked], |_| false);
        assert_eq!(
            (
                got.sessions_needing_you,
                got.requests,
                got.working,
                got.failed,
                got.unread
            ),
            (1, 0, 2, 0, 0)
        );
    }

    #[test]
    fn mirrors_and_totals_with_archived_decisions() {
        let mut root = waiting("root", 3);
        root.pending_mirrors.insert("worker".into(), 2);
        let mut middle = waiting("middle", 2);
        middle.pending_mirrors.insert("worker".into(), 2);
        let worker = waiting("worker", 2);
        let want = AttentionTotals {
            requests: 3,
            sessions_needing_you: 2,
            ..AttentionTotals::default()
        };
        assert_eq!(AttentionTotals::of([&root], |_| false), want);
        assert_eq!(
            AttentionTotals::of([&worker, &middle, &root], |_| false),
            want
        );
        (middle.blocked_on, middle.status) =
            (Some("terminal prompt".into()), SummaryStatus::NeedsResponse);
        assert_eq!(
            AttentionTotals::of([&root, &middle, &worker], |_| false).sessions_needing_you,
            3
        );
        root.is_read_only = true;
        let ro = AttentionTotals::of([&root, &worker], |_| false);
        assert_eq!((ro.requests, ro.sessions_needing_you), (2, 1));
        middle.pending_mirrors.insert("worker".into(), 4);
        assert_eq!(AttentionTotals::of([&middle], |_| false).requests, 2);

        let mut arch_wait = waiting("archived", 1);
        arch_wait.is_archived = true;
        let sessions = [
            waiting("current", 7),
            waiting("other", 2),
            arch_wait,
            mk("running", |r| r.status = SummaryStatus::Running),
            mk("arch-run", |r| {
                (r.status, r.is_archived) = (SummaryStatus::Running, true);
            }),
            mk("failed", |r| r.failure_message = Some("boom".into())),
            s("unread"),
            s("idle"),
        ];
        let tot = AttentionTotals::of(&sessions, |id| id == "unread" || id == "current");
        assert_eq!(
            (
                tot.sessions_needing_you,
                tot.requests,
                tot.working,
                tot.failed,
                tot.unread
            ),
            (3, 10, 1, 1, 1)
        );
    }
}
