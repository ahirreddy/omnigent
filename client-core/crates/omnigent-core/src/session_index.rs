//! The session list kept in display order while its sessions change.

use std::cmp::Ordering;
use std::collections::{HashMap, HashSet};

use crate::client::sessions::SessionSummary;
use crate::macros::pub_structs;
use crate::session_attention::{AttentionTotals, SessionAttention};
use crate::session_query::{self, SessionFilter};

pub_structs! {
    /// One session's attention after a change.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct SessionAttentionChange {
        pub session_id: String => "The session.",
        pub attention: Option<SessionAttention> => "Its attention now; `None` when the session left the list.",
    }
    /// What one change to a [`SessionIndex`] altered.
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct SessionIndexChange {
        pub visible: Option<Vec<String>> => "The matching sessions' ids in display order, when the order or the membership changed.",
        pub needs_response: Option<Vec<String>> => "The ids of the sessions that need a response, in display order, when that changed.",
        pub attention: Vec<SessionAttentionChange> => "Each session whose attention changed, by id, with its attention now; `None` for a session that left.",
        pub totals: AttentionTotals => "The totals after the change.",
    }
    /// The sessions, the ones matching a search and filter in display order, the ones needing a response in display order, and each one's attention.
    #[derive(Debug, Default)]
    pub struct SessionIndex {
        sessions: HashMap<String, SessionSummary>,
        unread: HashSet<String>,
        query: String,
        filter: SessionFilter,
        visible: Vec<String>,
        needs_response: Vec<String>,
        attention: HashMap<String, SessionAttention>,
    }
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

    /// Adds or replaces `upserted`, then drops the sessions of `removed`.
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

    fn totals(&self) -> AttentionTotals {
        AttentionTotals::of(self.sessions.values(), |id| self.unread.contains(id))
    }
}

fn take(order: &mut Vec<String>, id: &str) -> Option<usize> {
    let index = order.iter().position(|other| other == id)?;
    order.remove(index);
    Some(index)
}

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

    fn next(seed: &mut u64) -> usize {
        *seed = seed
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        usize::try_from(*seed >> 40).unwrap()
    }

    fn varied(id: &str, seed: &mut u64) -> SessionSummary {
        let r = next(seed);
        let mut s = SessionSummary::new(
            id,
            ["Café notes", "Build", "Review"][r % 3],
            ["keyboard", "", "tests"][(r / 3) % 3],
        );
        s.status = [
            SummaryStatus::Idle,
            SummaryStatus::Running,
            SummaryStatus::NeedsResponse,
        ][r % 3];
        s.pending_requests = u32::from(r.is_multiple_of(5));
        s.is_pinned = r.is_multiple_of(7);
        s.pin_stamp = s.is_pinned.then(|| format!("{:04}", r % 11));
        s.is_archived = r.is_multiple_of(6);
        s.failure_message = r.is_multiple_of(13).then(|| "failed".into());
        s.updated_at = i64::try_from(r % 9).unwrap();
        s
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
        let (mut rows, mut read) = (
            HashMap::<String, SessionSummary>::new(),
            HashSet::<String>::new(),
        );
        let (mut text, mut filter) = queries[0];
        let ids = |xs: &[SessionSummary]| xs.iter().map(|s| s.id.clone()).collect::<Vec<_>>();
        for step in 0..300 {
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
                    let batch = vec![
                        varied(&id, &mut seed),
                        varied(&format!("s{}", next(&mut seed) % 24), &mut seed),
                    ];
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
        }
    }
}
