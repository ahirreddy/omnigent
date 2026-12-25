//! The session list kept in display order while its sessions change.

use std::cmp::Ordering;
use std::collections::{HashMap, HashSet};

use crate::client::sessions::SessionSummary;
use crate::macros::{build, methods, pub_structs};
use crate::session_attention::{AttentionTotals, SessionAttention};
use crate::session_query::{self, SessionFilter};

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SessionAttentionChange { pub session_id: String, pub attention: Option<SessionAttention> }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SessionIndexChange { pub visible: Option<Vec<String>>, pub needs_response: Option<Vec<String>>, pub attention: Vec<SessionAttentionChange>, pub totals: AttentionTotals }
    #[derive(Debug, Default)] pub struct SessionIndex { sessions: HashMap<String, SessionSummary>, unread: HashSet<String>, query: String, filter: SessionFilter, visible: Vec<String>, needs_response: Vec<String>, attention: HashMap<String, SessionAttention> }
}

impl SessionIndex {
    methods! {
        #[must_use] pub fn new() -> Self => "An empty index showing non-archived sessions." { Self::default() }
        #[must_use] pub fn visible(&self) -> &[String] => "Matching session ids in display order." { &self.visible }
        #[must_use] pub fn needs_response(&self) -> &[String] => "Needs-response session ids in display order." { &self.needs_response }
        pub fn reset(&mut self, sessions: Vec<SessionSummary>, unread: HashSet<String>) -> SessionIndexChange => "Replaces every session and the unread ids." {
            let (visible, needs_response, attention) = (std::mem::take(&mut self.visible), std::mem::take(&mut self.needs_response), std::mem::take(&mut self.attention));
            self.sessions = sessions.into_iter().map(|s| (s.id.clone(), s)).collect();
            self.unread = unread;
            self.attention = self.sessions.iter().map(|(id, s)| (id.clone(), SessionAttention::of(s, self.unread.contains(id)))).collect();
            self.visible = self.matching();
            self.needs_response = self.ordered(|s| SessionFilter::NeedsResponse.includes(s));
            let before = self.attention.keys().map(|id| (id.clone(), None)).chain(attention.into_iter().map(|(id, w)| (id, Some(w)))).collect();
            build! { SessionIndexChange {
                visible: (self.visible != visible).then(|| self.visible.clone()),
                needs_response: (self.needs_response != needs_response).then(|| self.needs_response.clone()),
                attention: self.attention_changes(before), totals: self.totals(),
            } }
        }
        pub fn update(&mut self, upserted: Vec<SessionSummary>, removed: &[String]) -> SessionIndexChange => "Adds/replaces `upserted`, then drops `removed`." {
            let (mut vis_moved, mut nr_moved, mut before) = (false, false, HashMap::new());
            for s in upserted {
                vis_moved |= place(&mut self.visible, &self.sessions, &s, session_query::matches(&s, &self.query, self.filter));
                nr_moved |= place(&mut self.needs_response, &self.sessions, &s, SessionFilter::NeedsResponse.includes(&s));
                let prev = self.attention.insert(s.id.clone(), SessionAttention::of(&s, self.unread.contains(&s.id)));
                before.entry(s.id.clone()).or_insert(prev);
                self.sessions.insert(s.id.clone(), s);
            }
            for id in removed {
                if self.sessions.remove(id).is_none() { continue; }
                vis_moved |= take(&mut self.visible, id).is_some();
                nr_moved |= take(&mut self.needs_response, id).is_some();
                let prev = self.attention.remove(id);
                before.entry(id.clone()).or_insert(prev);
            }
            build! { SessionIndexChange {
                visible: vis_moved.then(|| self.visible.clone()), needs_response: nr_moved.then(|| self.needs_response.clone()),
                attention: self.attention_changes(before), totals: self.totals(),
            } }
        }
        pub fn set_unread(&mut self, unread: HashSet<String>) -> SessionIndexChange => "Replaces unread ids." {
            let flipped: Vec<_> = self.unread.symmetric_difference(&unread).cloned().collect();
            self.unread = unread;
            let mut before = HashMap::new();
            for id in flipped {
                let Some(s) = self.sessions.get(&id) else { continue; };
                let prev = self.attention.insert(id.clone(), SessionAttention::of(s, self.unread.contains(&id)));
                before.insert(id, prev);
            }
            build! { SessionIndexChange { visible: None, needs_response: None, attention: self.attention_changes(before), totals: self.totals() } }
        }
        pub fn set_query(&mut self, text: &str, filter: SessionFilter) -> SessionIndexChange => "Searches for `text` among sessions matching `filter`." {
            (self.query, self.filter) = (session_query::fold(text.trim()), filter);
            let visible = self.matching();
            let changed = visible != self.visible;
            self.visible = visible;
            build! { SessionIndexChange { visible: changed.then(|| self.visible.clone()), needs_response: None, attention: Vec::new(), totals: self.totals() } }
        }
        fn matching(&self) -> Vec<String> { self.ordered(|s| session_query::matches(s, &self.query, self.filter)) }
        fn ordered(&self, belongs: impl Fn(&SessionSummary) -> bool) -> Vec<String> {
            let mut sessions: Vec<_> = self.sessions.values().filter(|s| belongs(s)).collect();
            sessions.sort_by(|l, r| session_query::order(l, r));
            sessions.into_iter().map(|s| s.id.clone()).collect()
        }
        fn attention_changes(&self, before: HashMap<String, Option<SessionAttention>>) -> Vec<SessionAttentionChange> {
            let mut changes: Vec<_> = before.into_iter().filter_map(|(session_id, prev)| {
                let attention = self.attention.get(&session_id).copied();
                (attention != prev).then_some(build! { SessionAttentionChange { session_id, attention } })
            }).collect();
            changes.sort_by(|l, r| l.session_id.cmp(&r.session_id));
            changes
        }
        fn totals(&self) -> AttentionTotals { AttentionTotals::of(self.sessions.values(), |id| self.unread.contains(id)) }
    }
}

methods! {
    fn take(order: &mut Vec<String>, id: &str) -> Option<usize> {
        let i = order.iter().position(|other| other == id)?;
        order.remove(i);
        Some(i)
    }
    fn place(order: &mut Vec<String>, sessions: &HashMap<String, SessionSummary>, session: &SessionSummary, belongs: bool) -> bool {
        let old = take(order, &session.id);
        if !belongs { return old.is_some(); }
        let new = order.partition_point(|id| sessions.get(id).is_some_and(|o| session_query::order(o, session) == Ordering::Less));
        order.insert(new, session.id.clone());
        old != Some(new)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{client::sessions::SummaryStatus, testing::eqs};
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
        (s.pending_requests, s.is_pinned, s.is_archived) = (
            u32::from(r.is_multiple_of(5)),
            r.is_multiple_of(7),
            r.is_multiple_of(6),
        );
        (s.pin_stamp, s.failure_message, s.updated_at) = (
            s.is_pinned.then(|| format!("{:04}", r % 11)),
            r.is_multiple_of(13).then(|| "failed".into()),
            i64::try_from(r % 9).unwrap(),
        );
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
        let (mut seed, mut index, mut rows, mut read) = (
            7_u64,
            SessionIndex::new(),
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
            eqs! {
                index.visible() => ids(&session_query::matching(&all, text, filter));
                index.needs_response() => ids(&session_query::matching(&all, "", F::NeedsResponse));
                index.totals() => AttentionTotals::of(&all, |k| read.contains(k));
            }
        }
    }
}
