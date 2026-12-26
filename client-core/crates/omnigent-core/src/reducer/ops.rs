//! Granular change operations for the UI.

use std::collections::{BTreeSet, HashMap, HashSet};

use super::presentation::EventSection;
use super::state::{Decision, Row, SessionHeader};
use crate::macros::{methods, pub_enums, pub_structs};

/// A single insert, update, or remove step over an arbitrary row representation.
#[derive(Debug, Clone, PartialEq, Eq)]
#[allow(missing_docs, reason = "variant and field names mirror RowOp directly")]
pub enum RowOpAction<R> {
    Insert { index: u32, row: R },
    Update { index: u32, row: R },
    Remove { id: String },
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum RowOp { Insert { index: u32, row: Row }, Update { index: u32, row: Row }, Remove { id: String } }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum RowOpError {
        #[error("row op index {index} is out of bounds for {len} rows")] OutOfBounds { index: u32, len: usize },
        #[error("update at {index} targets `{found}`, not `{expected}`")] IdMismatch { index: u32, expected: String, found: String },
        #[error("no row `{id}` to remove")] MissingRow { id: String },
    }
}
pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct ChangeSet { pub rows: Vec<RowOp>, pub header: Option<SessionHeader>, pub decisions: Option<Vec<Decision>>, pub sections: Option<Vec<EventSection>> }
    #[derive(Debug, Clone, Default)] pub(super) struct Journal { old_ids: Option<Vec<String>>, touched: BTreeSet<String> }
}

impl ChangeSet {
    methods! {
        #[must_use] pub const fn is_empty(&self) -> bool => "True when nothing changed." {
            self.rows.is_empty() && self.header.is_none() && self.decisions.is_none() && self.sections.is_none()
        }
        pub fn extend(&mut self, later: Self) => "Appends a later change set: row ops concatenate, wholesale parts take the later value." {
            self.rows.extend(later.rows);
            if later.header.is_some() { self.header = later.header; }
            if later.decisions.is_some() { self.decisions = later.decisions; }
            if later.sections.is_some() { self.sections = later.sections; }
        }
    }
}

/// Applies `ops` to `rows` in order, comparing row identities via `id_of`.
///
/// # Errors
/// An op that does not fit `rows`; `rows` keeps the ops applied before it.
pub fn apply_row_ops_by<R>(
    rows: &mut Vec<R>,
    ops: impl IntoIterator<Item = RowOpAction<R>>,
    id_of: impl Fn(&R) -> &str,
) -> Result<(), RowOpError> {
    for op in ops {
        match op {
            RowOpAction::Insert { index, row } => {
                let at = position(index);
                if at > rows.len() {
                    return Err(RowOpError::OutOfBounds {
                        index,
                        len: rows.len(),
                    });
                }
                rows.insert(at, row);
            }
            RowOpAction::Update { index, row } => {
                let len = rows.len();
                let slot = rows
                    .get_mut(position(index))
                    .ok_or(RowOpError::OutOfBounds { index, len })?;
                if id_of(slot) != id_of(&row) {
                    return Err(RowOpError::IdMismatch {
                        index,
                        expected: id_of(&row).to_owned(),
                        found: id_of(slot).to_owned(),
                    });
                }
                *slot = row;
            }
            RowOpAction::Remove { id } => {
                let at = rows
                    .iter()
                    .position(|r| id_of(r) == id)
                    .ok_or(RowOpError::MissingRow { id })?;
                rows.remove(at);
            }
        }
    }
    Ok(())
}

methods! {
    fn position(index: u32) -> usize { usize::try_from(index).unwrap_or(usize::MAX) }
    pub(super) fn index_of(position: usize) -> u32 { u32::try_from(position).unwrap_or(u32::MAX) }
    pub fn apply_row_ops(rows: &mut Vec<Row>, ops: &[RowOp]) -> Result<(), RowOpError> => "Applies `ops` to `rows` in order: the reference semantics a host store must follow.\n# Errors\nAn op that does not fit `rows`; `rows` keeps the ops applied before it." {
        apply_row_ops_by(rows, ops.iter().cloned().map(|op| match op {
            RowOp::Insert { index, row } => RowOpAction::Insert { index, row },
            RowOp::Update { index, row } => RowOpAction::Update { index, row },
            RowOp::Remove { id } => RowOpAction::Remove { id },
        }), |r| &r.id)
    }
    pub(super) fn diff_ids(old_ids: &[String], new: &[Row], changed: &dyn Fn(&Row) -> bool) -> Vec<RowOp> {
        let new_ids: HashSet<&str> = new.iter().map(|r| r.id.as_str()).collect();
        let (mut ops, mut working) = (Vec::new(), Vec::with_capacity(old_ids.len()));
        for id in old_ids {
            if new_ids.contains(id.as_str()) { working.push(id.as_str()); } else { ops.push(RowOp::Remove { id: id.clone() }); }
        }
        for (at, row) in new.iter().enumerate() {
            if working.get(at).copied() == Some(row.id.as_str()) {
                if changed(row) { ops.push(RowOp::Update { index: index_of(at), row: row.clone() }); }
                continue;
            }
            if let Some(from) = working.iter().skip(at).position(|id| *id == row.id).map(|o| o + at) {
                working.remove(from);
                ops.push(RowOp::Remove { id: row.id.clone() });
            }
            working.insert(at, row.id.as_str());
            ops.push(RowOp::Insert { index: index_of(at), row: row.clone() });
        }
        ops
    }
    #[must_use] pub fn diff_rows(old: &[Row], new: &[Row]) -> Vec<RowOp> => "The ops that turn `old` into `new`, comparing row content." {
        let ids: Vec<String> = old.iter().map(|r| r.id.clone()).collect();
        let prev: HashMap<&str, &Row> = old.iter().map(|r| (r.id.as_str(), r)).collect();
        diff_ids(&ids, new, &|row| prev.get(row.id.as_str()) != Some(&row))
    }
}

impl Journal {
    methods! {
        pub(super) fn structural(&mut self, rows: &[Row]) { if self.old_ids.is_none() { self.old_ids = Some(rows.iter().map(|r| r.id.clone()).collect()); } }
        pub(super) fn touch(&mut self, id: &str) { if !self.touched.contains(id) { self.touched.insert(id.to_owned()); } }
        pub(super) fn finish(&mut self, rows: &[Row]) -> Vec<RowOp> {
            let touched = std::mem::take(&mut self.touched);
            if let Some(old_ids) = self.old_ids.take() { return diff_ids(&old_ids, rows, &|r| touched.contains(&r.id)); }
            rows.iter().enumerate().filter(|(_, r)| touched.contains(&r.id)).map(|(at, r)| RowOp::Update { index: index_of(at), row: r.clone() }).collect()
        }
    }
}
