//! The session list kept in display order while its sessions change.
//!
//! [`session_query::matching`] filters and sorts every session each time it is asked. A list of
//! hundreds changes one row at a time, so a [`SessionIndex`] holds the sessions, places a changed
//! one by binary search and reports what the change altered. Its order and membership are always
//! what `matching` returns for the same sessions, and its attention is
//! [`SessionAttention::of`] for each of them.

use std::cmp::Ordering;
use std::collections::{HashMap, HashSet};

use crate::client::sessions::SessionSummary;
use crate::session_attention::{AttentionTotals, SessionAttention};
use crate::session_query::{self, SessionFilter};

/// One session's attention after a change.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct SessionAttentionChange {
    /// The session.
    pub session_id: String,
    /// Its attention now; `None` when the session left the list.
    pub attention: Option<SessionAttention>,
}

/// What one change to a [`SessionIndex`] altered.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct SessionIndexChange {
    /// The matching sessions' ids in display order, when the order or the membership changed.
    pub visible: Option<Vec<String>>,
    /// The ids of the sessions that need a response, in display order, when that changed.
    pub needs_response: Option<Vec<String>>,
    /// Each session whose attention changed, by id, with its attention now; `None` for a session
    /// that left.
    pub attention: Vec<SessionAttentionChange>,
    /// The totals after the change.
    pub totals: AttentionTotals,
}

/// The sessions, the ones matching a search and filter in display order, the ones needing a
/// response in display order, and each one's attention.
#[derive(Debug, Default)]
pub struct SessionIndex {
    sessions: HashMap<String, SessionSummary>,
    unread: HashSet<String>,
    /// The search text, trimmed and folded.
    query: String,
    filter: SessionFilter,
    visible: Vec<String>,
    needs_response: Vec<String>,
    attention: HashMap<String, SessionAttention>,
}

impl SessionIndex {
    /// An empty index showing every session that is not archived.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// The matching sessions' ids, in display order.
    #[must_use]
    pub fn visible(&self) -> &[String] {
        &self.visible
    }

    /// The ids of the sessions that need a response, in display order.
    #[must_use]
    pub fn needs_response(&self) -> &[String] {
        &self.needs_response
    }

    /// Replaces every session and the unread ids.
    pub fn reset(
        &mut self,
        sessions: Vec<SessionSummary>,
        unread: HashSet<String>,
    ) -> SessionIndexChange {
        let visible = std::mem::take(&mut self.visible);
        let needs_response = std::mem::take(&mut self.needs_response);
        let attention = std::mem::take(&mut self.attention);
        self.sessions = sessions
            .into_iter()
            .map(|session| (session.id.clone(), session))
            .collect();
        self.unread = unread;
        self.attention = self
            .sessions
            .iter()
            .map(|(id, session)| {
                let attention = SessionAttention::of(session, self.unread.contains(id));
                (id.clone(), attention)
            })
            .collect();
        self.visible = self.matching();
        self.needs_response =
            self.ordered(|session| SessionFilter::NeedsResponse.includes(session));
        // A session in both keeps the attention it had; one that only arrived had none.
        let before = self
            .attention
            .keys()
            .map(|id| (id.clone(), None))
            .chain(attention.into_iter().map(|(id, was)| (id, Some(was))))
            .collect();
        SessionIndexChange {
            visible: (self.visible != visible).then(|| self.visible.clone()),
            needs_response: (self.needs_response != needs_response)
                .then(|| self.needs_response.clone()),
            attention: self.attention_changes(before),
            totals: self.totals(),
        }
    }

    /// Adds or replaces `upserted`, then drops the sessions of `removed`. Each session is placed
    /// by binary search, so the cost follows the sessions changed, not the sessions held.
    pub fn update(
        &mut self,
        upserted: Vec<SessionSummary>,
        removed: &[String],
    ) -> SessionIndexChange {
        let mut visible_moved = false;
        let mut needs_response_moved = false;
        let mut before: HashMap<String, Option<SessionAttention>> = HashMap::new();
        for session in upserted {
            let shown = session_query::matches(&session, &self.query, self.filter);
            let needs = SessionFilter::NeedsResponse.includes(&session);
            visible_moved |= place(&mut self.visible, &self.sessions, &session, shown);
            needs_response_moved |=
                place(&mut self.needs_response, &self.sessions, &session, needs);
            let attention = SessionAttention::of(&session, self.unread.contains(&session.id));
            let previous = self.attention.insert(session.id.clone(), attention);
            before.entry(session.id.clone()).or_insert(previous);
            self.sessions.insert(session.id.clone(), session);
        }
        for id in removed {
            if self.sessions.remove(id).is_none() {
                continue;
            }
            visible_moved |= take(&mut self.visible, id).is_some();
            needs_response_moved |= take(&mut self.needs_response, id).is_some();
            let previous = self.attention.remove(id);
            before.entry(id.clone()).or_insert(previous);
        }
        SessionIndexChange {
            visible: visible_moved.then(|| self.visible.clone()),
            needs_response: needs_response_moved.then(|| self.needs_response.clone()),
            attention: self.attention_changes(before),
            totals: self.totals(),
        }
    }

    /// Replaces the unread ids. Read state changes attention, never the order.
    pub fn set_unread(&mut self, unread: HashSet<String>) -> SessionIndexChange {
        let flipped: Vec<String> = self.unread.symmetric_difference(&unread).cloned().collect();
        self.unread = unread;
        let mut before = HashMap::new();
        for id in flipped {
            let Some(session) = self.sessions.get(&id) else {
                continue;
            };
            let attention = SessionAttention::of(session, self.unread.contains(&id));
            let previous = self.attention.insert(id.clone(), attention);
            before.insert(id, previous);
        }
        SessionIndexChange {
            visible: None,
            needs_response: None,
            attention: self.attention_changes(before),
            totals: self.totals(),
        }
    }

    /// Searches for `text` among the sessions `filter` includes.
    pub fn set_query(&mut self, text: &str, filter: SessionFilter) -> SessionIndexChange {
        self.query = session_query::fold(text.trim());
        self.filter = filter;
        let visible = self.matching();
        let changed = visible != self.visible;
        self.visible = visible;
        SessionIndexChange {
            visible: changed.then(|| self.visible.clone()),
            needs_response: None,
            attention: Vec::new(),
            totals: self.totals(),
        }
    }

    fn matching(&self) -> Vec<String> {
        self.ordered(|session| session_query::matches(session, &self.query, self.filter))
    }

    /// The ids of the sessions `belongs` accepts, in display order.
    fn ordered(&self, belongs: impl Fn(&SessionSummary) -> bool) -> Vec<String> {
        let mut sessions: Vec<&SessionSummary> = self
            .sessions
            .values()
            .filter(|session| belongs(session))
            .collect();
        sessions.sort_by(|left, right| session_query::order(left, right));
        sessions
            .into_iter()
            .map(|session| session.id.clone())
            .collect()
    }

    /// The sessions of `before` whose attention is no longer what `before` holds, by id.
    fn attention_changes(
        &self,
        before: HashMap<String, Option<SessionAttention>>,
    ) -> Vec<SessionAttentionChange> {
        let mut changes: Vec<SessionAttentionChange> = before
            .into_iter()
            .filter_map(|(session_id, previous)| {
                let attention = self.attention.get(&session_id).copied();
                (attention != previous).then_some(SessionAttentionChange {
                    session_id,
                    attention,
                })
            })
            .collect();
        changes.sort_by(|left, right| left.session_id.cmp(&right.session_id));
        changes
    }

    /// Counted over every session: a pass with no allocation, exactly [`AttentionTotals::of`].
    fn totals(&self) -> AttentionTotals {
        AttentionTotals::of(self.sessions.values(), |id| self.unread.contains(id))
    }
}

/// Removes `id` from `order` and returns where it was.
fn take(order: &mut Vec<String>, id: &str) -> Option<usize> {
    let index = order.iter().position(|other| other == id)?;
    order.remove(index);
    Some(index)
}

/// Puts `session` where it sorts among `order`, or takes it out when it does not belong. The
/// other ids of `order` are in `sessions`; `session`'s own entry there may be its old row.
/// Returns whether `order` changed.
fn place(
    order: &mut Vec<String>,
    sessions: &HashMap<String, SessionSummary>,
    session: &SessionSummary,
    belongs: bool,
) -> bool {
    let old = take(order, &session.id);
    if !belongs {
        return old.is_some();
    }
    let new = order.partition_point(|id| {
        sessions
            .get(id)
            .is_some_and(|other| session_query::order(other, session) == Ordering::Less)
    });
    order.insert(new, session.id.clone());
    old != Some(new)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client::sessions::SummaryStatus;
    use crate::session_attention::AttentionState;

    fn mk(id: &str, updated_at: i64, f: impl FnOnce(&mut SessionSummary)) -> SessionSummary {
        let mut s = SessionSummary::new(id, id, "");
        s.updated_at = updated_at;
        f(&mut s);
        s
    }

    fn session(id: &str, updated_at: i64) -> SessionSummary {
        mk(id, updated_at, |_| {})
    }

    fn next(seed: &mut u64) -> usize {
        *seed = seed
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        usize::try_from(*seed >> 40).unwrap()
    }

    fn varied(id: &str, seed: &mut u64) -> SessionSummary {
        let r = next(seed);
        let status = [
            SummaryStatus::Idle,
            SummaryStatus::Running,
            SummaryStatus::NeedsResponse,
        ][r % 3];
        let mut s = SessionSummary::new(
            id,
            ["Café notes", "Build", "Review"][r % 3],
            ["keyboard", "", "tests"][(r / 3) % 3],
        );
        (s.status, s.pending_requests, s.is_pinned) =
            (status, u32::from(r.is_multiple_of(5)), r.is_multiple_of(7));
        s.pin_stamp = s.is_pinned.then(|| format!("{:04}", r % 11));
        s.is_archived = r.is_multiple_of(6);
        s.failure_message = r.is_multiple_of(13).then(|| "failed".into());
        s.updated_at = i64::try_from(r % 9).unwrap();
        s
    }

    fn sv(xs: &[&str]) -> Vec<String> {
        xs.iter().map(|&s| s.to_owned()).collect()
    }

    #[test]
    fn randomized_walk_matches_full_recomputation() {
        use SessionFilter as F;
        let queries = [
            ("", F::All),
            (" cafe ", F::All),
            ("", F::Running),
            ("build", F::NeedsResponse),
            ("", F::Archived),
        ];
        let (mut seed, mut index) = (7_u64, SessionIndex::new());
        let (mut rows, mut read): (HashMap<String, SessionSummary>, HashSet<String>) =
            (HashMap::new(), HashSet::new());
        let (mut text, mut filter) = queries[0];
        let ids = |xs: &[SessionSummary]| xs.iter().map(|s| s.id.clone()).collect::<Vec<_>>();
        for step in 0..600 {
            let id = format!("s{}", next(&mut seed) % 24);
            match next(&mut seed) % 10 {
                0 => {
                    rows.remove(&id);
                    index.update(Vec::new(), std::slice::from_ref(&id));
                }
                1 => {
                    if !read.remove(&id) {
                        read.insert(id);
                    }
                    index.set_unread(read.clone());
                }
                2 => {
                    (text, filter) = queries[next(&mut seed) % queries.len()];
                    index.set_query(text, filter);
                }
                3 if step % 50 == 3 => {
                    let kept: Vec<_> = rows.values().take(5).cloned().collect();
                    rows = kept.iter().map(|s| (s.id.clone(), s.clone())).collect();
                    index.reset(kept, read.clone());
                }
                _ => {
                    let other = format!("s{}", next(&mut seed) % 24);
                    let batch = vec![varied(&id, &mut seed), varied(&other, &mut seed)];
                    for s in &batch {
                        rows.insert(s.id.clone(), s.clone());
                    }
                    index.update(batch, &[]);
                }
            }
            let all: Vec<_> = rows.values().cloned().collect();
            assert_eq!(
                index.visible(),
                ids(&session_query::matching(&all, text, filter))
            );
            assert_eq!(
                index.needs_response(),
                ids(&session_query::matching(&all, "", F::NeedsResponse))
            );
            assert_eq!(
                index.totals(),
                AttentionTotals::of(&all, |k| read.contains(k))
            );
            assert_eq!(index.attention.len(), rows.len());
            for (k, s) in &rows {
                assert_eq!(
                    index.attention.get(k),
                    Some(&SessionAttention::of(s, read.contains(k)))
                );
            }
        }
    }

    #[test]
    fn order_and_search_deltas() {
        let mut idx = SessionIndex::new();
        let first = idx.reset(
            vec![session("a", 3), session("b", 2), session("c", 1)],
            HashSet::new(),
        );
        assert_eq!(first.visible, Some(sv(&["a", "b", "c"])));
        assert_eq!((first.needs_response, first.attention.len()), (None, 3));
        let quiet = idx.update(
            vec![
                mk("b", 2, |s| s.preview = "Reading".into()),
                session("a", 5),
            ],
            &[],
        );
        assert_eq!(quiet, SessionIndexChange::default());
        let moved = idx.update(vec![session("c", 9)], &[]);
        assert_eq!(
            (moved.visible, moved.attention),
            (Some(sv(&["c", "a", "b"])), vec![])
        );

        let titled = |id: &str, t: &str| mk(id, 1, |s| s.title = t.into());
        idx.reset(
            vec![titled("a", "Café design"), titled("b", "Build")],
            HashSet::new(),
        );
        assert_eq!(
            idx.set_query(" cafe ", SessionFilter::All).visible,
            Some(sv(&["a"]))
        );
        assert_eq!(idx.set_query("CAFE", SessionFilter::All).visible, None);
        assert_eq!(
            idx.update(vec![titled("a", "Design"), titled("b", "Cafe")], &[])
                .visible,
            Some(sv(&["b"]))
        );
        let res = idx.reset(vec![titled("b", "Cafe")], HashSet::new());
        assert_eq!(res.visible, None);
        assert_eq!(
            res.attention,
            [SessionAttentionChange {
                session_id: "a".into(),
                attention: None
            }]
        );
    }

    #[test]
    fn attention_unread_and_removal_deltas() {
        let mut idx = SessionIndex::new();
        let att = |id: &str, state: Option<AttentionState>| SessionAttentionChange {
            session_id: id.into(),
            attention: state.map(|state| SessionAttention { state, requests: 0 }),
        };
        idx.reset(vec![session("a", 2), session("b", 1)], HashSet::new());
        let run = idx.update(vec![mk("a", 2, |s| s.status = SummaryStatus::Running)], &[]);
        assert_eq!((run.visible, run.totals.working), (None, 1));
        assert_eq!(run.attention, [att("a", Some(AttentionState::Working))]);

        let un = idx.set_unread(sv(&["a", "b", "elsewhere"]).into_iter().collect());
        assert_eq!(un.totals.unread, 1);
        assert_eq!(un.attention, [att("b", Some(AttentionState::Unread))]);
        let cleared = idx.set_unread(HashSet::new());
        assert_eq!((cleared.attention.len(), cleared.totals.unread), (1, 0));

        let wait = idx.update(
            vec![mk("b", 1, |s| {
                (s.status, s.pending_requests) = (SummaryStatus::NeedsResponse, 2);
            })],
            &[],
        );
        assert_eq!(
            (wait.needs_response, wait.totals.requests),
            (Some(sv(&["b"])), 2)
        );
        let rem = idx.update(Vec::new(), &sv(&["b", "unknown"]));
        assert_eq!(rem.visible, Some(sv(&["a"])));
        assert_eq!(
            (rem.needs_response, rem.totals.sessions_needing_you),
            (Some(vec![]), 0)
        );
        assert_eq!(rem.attention, [att("b", None)]);
    }
}
