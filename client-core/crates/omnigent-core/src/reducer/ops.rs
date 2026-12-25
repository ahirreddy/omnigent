//! Granular change operations for the UI.

use std::collections::{BTreeSet, HashMap, HashSet};

use super::presentation::EventSection;
use super::state::{Decision, Row, SessionHeader};
use crate::macros::{pub_enums, pub_structs};

pub_enums! {
    /// One edit to the row list. Apply in order.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum RowOp {
        Insert {
            index: u32 => "Position.",
            row: Row => "The new row.",
        } => "Insert `row` at `index` (indexes are positions after every earlier op of the set).",
        Update {
            index: u32 => "Position.",
            row: Row => "The new content.",
        } => "Replace the row at `index`, which has the same id as `row`.",
        Remove { id: String => "The row id." } => "Remove the row with `id`.",
    }
}

pub_structs! {
    /// Everything one reducer call changed.
    #[derive(Debug, Clone, PartialEq, Eq, Default)]
    pub struct ChangeSet {
        pub rows: Vec<RowOp> => "Row edits, in order.",
        pub header: Option<SessionHeader> => "The new header, when it changed.",
        pub decisions: Option<Vec<Decision>> => "The new decision list, when it changed.",
        pub sections: Option<Vec<EventSection>> => "The new session sections, when they changed.",
    }
}

impl ChangeSet {
    /// True when nothing changed.
    #[must_use]
    pub const fn is_empty(&self) -> bool {
        self.rows.is_empty()
            && self.header.is_none()
            && self.decisions.is_none()
            && self.sections.is_none()
    }

    /// Appends a later change set: row ops concatenate, wholesale parts take the later value.
    pub fn extend(&mut self, later: Self) {
        self.rows.extend(later.rows);
        if later.header.is_some() {
            self.header = later.header;
        }
        if later.decisions.is_some() {
            self.decisions = later.decisions;
        }
        if later.sections.is_some() {
            self.sections = later.sections;
        }
    }
}

pub_enums! {
    /// Why [`apply_row_ops`] could not apply an op.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum RowOpError {
        #[error("row op index {index} is out of bounds for {len} rows")] OutOfBounds {
            index: u32 => "The index.",
            len: usize => "The row count.",
        } => "An insert or update position is past the end.",
        #[error("update at {index} targets `{found}`, not `{expected}`")] IdMismatch {
            index: u32 => "The index.",
            expected: String => "The op's row id.",
            found: String => "The id at that index.",
        } => "An update targets a row with a different id.",
        #[error("no row `{id}` to remove")] MissingRow { id: String => "The id." } => "A remove names a row that is not there.",
    }
}

fn position(index: u32) -> usize {
    usize::try_from(index).unwrap_or(usize::MAX)
}

pub(super) fn index_of(position: usize) -> u32 {
    u32::try_from(position).unwrap_or(u32::MAX)
}

/// Applies `ops` to `rows` in order: the reference semantics a host store must follow.
/// # Errors
/// An op that does not fit `rows`; `rows` keeps the ops applied before it.
pub fn apply_row_ops(rows: &mut Vec<Row>, ops: &[RowOp]) -> Result<(), RowOpError> {
    for op in ops {
        match op {
            RowOp::Insert { index, row } => {
                let at = position(*index);
                if at > rows.len() {
                    return Err(RowOpError::OutOfBounds {
                        index: *index,
                        len: rows.len(),
                    });
                }
                rows.insert(at, row.clone());
            }
            RowOp::Update { index, row } => {
                let len = rows.len();
                let slot = rows
                    .get_mut(position(*index))
                    .ok_or(RowOpError::OutOfBounds { index: *index, len })?;
                if slot.id != row.id {
                    return Err(RowOpError::IdMismatch {
                        index: *index,
                        expected: row.id.clone(),
                        found: slot.id.clone(),
                    });
                }
                *slot = row.clone();
            }
            RowOp::Remove { id } => {
                let at = rows
                    .iter()
                    .position(|row| row.id == *id)
                    .ok_or_else(|| RowOpError::MissingRow { id: id.clone() })?;
                rows.remove(at);
            }
        }
    }
    Ok(())
}

pub(super) fn diff_ids(
    old_ids: &[String],
    new: &[Row],
    changed: &dyn Fn(&Row) -> bool,
) -> Vec<RowOp> {
    let new_ids: HashSet<&str> = new.iter().map(|row| row.id.as_str()).collect();
    let mut ops = Vec::new();
    let mut working: Vec<&str> = Vec::with_capacity(old_ids.len());
    for id in old_ids {
        if new_ids.contains(id.as_str()) {
            working.push(id);
        } else {
            ops.push(RowOp::Remove { id: id.clone() });
        }
    }
    for (at, row) in new.iter().enumerate() {
        if working.get(at).copied() == Some(row.id.as_str()) {
            if changed(row) {
                ops.push(RowOp::Update {
                    index: index_of(at),
                    row: row.clone(),
                });
            }
            continue;
        }
        let later = working
            .iter()
            .skip(at)
            .position(|id| *id == row.id)
            .map(|offset| offset + at);
        if let Some(from) = later {
            working.remove(from);
            ops.push(RowOp::Remove { id: row.id.clone() });
        }
        working.insert(at, row.id.as_str());
        ops.push(RowOp::Insert {
            index: index_of(at),
            row: row.clone(),
        });
    }
    ops
}

/// The ops that turn `old` into `new`, comparing row content.
#[must_use]
pub fn diff_rows(old: &[Row], new: &[Row]) -> Vec<RowOp> {
    let ids: Vec<String> = old.iter().map(|row| row.id.clone()).collect();
    let previous: HashMap<&str, &Row> = old.iter().map(|row| (row.id.as_str(), row)).collect();
    diff_ids(&ids, new, &|row| {
        previous.get(row.id.as_str()) != Some(&row)
    })
}

#[derive(Debug, Clone, Default)]
pub(super) struct Journal {
    old_ids: Option<Vec<String>>,
    touched: BTreeSet<String>,
}

impl Journal {
    pub(super) fn structural(&mut self, rows: &[Row]) {
        if self.old_ids.is_none() {
            self.old_ids = Some(rows.iter().map(|row| row.id.clone()).collect());
        }
    }

    pub(super) fn touch(&mut self, id: &str) {
        if !self.touched.contains(id) {
            self.touched.insert(id.to_owned());
        }
    }

    pub(super) fn finish(&mut self, rows: &[Row]) -> Vec<RowOp> {
        let touched = std::mem::take(&mut self.touched);
        if let Some(old_ids) = self.old_ids.take() {
            return diff_ids(&old_ids, rows, &|row| touched.contains(&row.id));
        }
        rows.iter()
            .enumerate()
            .filter(|(_, row)| touched.contains(&row.id))
            .map(|(at, row)| RowOp::Update {
                index: index_of(at),
                row: row.clone(),
            })
            .collect()
    }
}
