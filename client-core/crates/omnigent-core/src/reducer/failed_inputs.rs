//! Place startup messages without delivery receipts at their transcript neighbors.

use std::collections::{HashMap, HashSet};

use omnigent_protocol::sessions::FailedInput;
use omnigent_protocol::{ConversationItem, ItemData, content};

use super::activity::apply_message_parts;
use super::ops::index_of;
use super::{ActivityKind, LiveReducer, Row, RowOp, RowRole};
use crate::macros::{build, choose, methods};

struct VisibleHistory<'row, 'item> {
    items: Vec<&'item str>,
    positions: HashMap<&'item str, usize>,
    spans: HashMap<&'row str, (usize, usize)>,
    notice: Option<usize>,
    end: usize,
}

impl<'row, 'item> VisibleHistory<'row, 'item> {
    fn new(rows: &'row [Row], items: impl Iterator<Item = &'item ConversationItem>) -> Self {
        let (mut spans, mut end) = (HashMap::new(), 0);
        for row in rows.iter().filter(|r| r.startup_delivery.is_none()) {
            if !row.is_activity_only() {
                let id = choose! { row.activity_kind() == Some(ActivityKind::AnsweredDecision) => row.id.strip_suffix(":answer").unwrap_or(&row.id); &row.id };
                spans.entry(id).or_insert((end, end)).1 = end;
            }
            end += 1;
        }
        let (mut positions, mut ordered, mut notice) = (HashMap::new(), Vec::new(), None);
        for item in items {
            if notice.is_none()
                && matches!(&item.data, ItemData::Error(e) if e.code == "startup_input_failed")
            {
                notice = spans.get(item.id.as_str()).map(|&(first, _)| first);
            }
            positions.entry(item.id.as_str()).or_insert_with(|| {
                ordered.push(item.id.as_str());
                ordered.len() - 1
            });
        }
        build! { Self { items: ordered, positions, spans, notice, end } }
    }
    methods! {
        fn position(&self, input: &FailedInput) -> usize {
            let Some(preceding) = &input.preceding_item_ids else { return self.notice.unwrap_or(self.end); };
            if preceding.is_empty() { return 0; }
            let following = input.following_item_ids.as_deref().unwrap_or_default();
            let before = preceding.iter().find_map(|id| self.positions.get(id.as_str()).map(|at| at + 1));
            let Some(at) = before.or_else(|| following.iter().find_map(|id| self.positions.get(id.as_str()).copied())) else {
                return choose! { following.is_empty() => self.end; 0 };
            };
            let (before, after) = self.items.split_at(at);
            before.iter().rev().find_map(|id| self.spans.get(id).map(|(_, last)| last + 1))
                .or_else(|| after.iter().find_map(|id| self.spans.get(id).map(|(first, _)| *first)))
                .unwrap_or_default()
        }
    }
}

impl LiveReducer {
    pub(crate) fn place_failed_inputs<'a>(
        rows: &mut Vec<Row>,
        inputs: &[FailedInput],
        items: impl Iterator<Item = &'a ConversationItem>,
    ) -> Vec<RowOp> {
        if inputs.is_empty() {
            return Vec::new();
        }
        let history = VisibleHistory::new(rows, items);
        let (mut previous, mut seen, mut placed) = (0, HashSet::new(), Vec::new());
        for input in inputs.iter().filter(|f| seen.insert(&f.input.pending_id)) {
            let pid = input.input.pending_id.as_str();
            if history.positions.contains_key(pid) || history.spans.contains_key(pid) {
                continue;
            }
            previous = previous.max(history.position(input));
            placed.push((
                previous + placed.len(),
                input.input.pending_id.clone(),
                input,
            ));
        }
        let existing = rows
            .iter()
            .enumerate()
            .filter(|(_, r)| r.startup_delivery.is_some());
        if existing
            .clone()
            .map(|(at, r)| (at, &r.id))
            .eq(placed.iter().map(|(at, id, _)| (*at, id)))
        {
            return Vec::new();
        }
        let mut ops: Vec<_> = existing
            .map(|(_, r)| RowOp::Remove { id: r.id.clone() })
            .collect();
        let mut committed = std::mem::take(rows)
            .into_iter()
            .filter(|r| r.startup_delivery.is_none());
        for (at, id, input) in placed {
            rows.extend(committed.by_ref().take(at - rows.len()));
            let mut row = Row::text(
                id,
                RowRole::User,
                content::visible_text(&input.input.content),
            );
            row.startup_delivery = Some(input.delivery_outcome);
            row.author.clone_from(&input.input.created_by);
            apply_message_parts(&mut row, &input.input.content, None);
            ops.push(RowOp::Insert {
                index: index_of(at),
                row: row.clone(),
            });
            rows.push(row);
        }
        rows.extend(committed);
        ops
    }
    pub(crate) fn reposition_failed_inputs<'a>(
        &mut self,
        inputs: &[FailedInput],
        items: impl Iterator<Item = &'a ConversationItem>,
    ) -> Vec<RowOp> {
        Self::place_failed_inputs(&mut self.snap.rows, inputs, items)
    }
}
