//! The Pinned section's order.

use std::cmp::Ordering;

use super::requests::uncertain;
use super::sessions::{SessionChange, SessionSummary};
use super::{SessionError, lock};
use crate::session_families::pinned_units;

const MAX_SAFE_INTEGER: f64 = 9_007_199_254_740_991.0;

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct PinStamp(String);
client_records! { [Clone, PartialEq] pub struct PinOrderWrite { session_id: String, key: f64 } }

impl_fns! {
    PinStamp {
        #[must_use] pub fn new(value: f64) -> Option<Self> => value.is_finite().then(|| Self(value.to_string()));
        #[must_use] pub fn label(&self) -> &str => &self.0;
    }
}
#[allow(
    clippy::as_conversions,
    clippy::cast_precision_loss,
    reason = "list lengths and epoch milliseconds are far below 2^53, so the conversion is exact"
)]
const fn exact(value: u64) -> f64 {
    value as f64
}
fns! {
    fn pin_stamp(key: f64) -> Result<PinStamp, SessionError> => PinStamp::new(key).ok_or_else(|| uncertain(format!("pin key {key} is not finite")));
    fn key(session: &SessionSummary) -> f64 => session.pin_stamp.as_deref().and_then(|r| r.trim().parse::<f64>().ok()).unwrap_or(f64::NAN);
    #[must_use] pub fn compare(left: &SessionSummary, right: &SessionSummary) -> Ordering => {
        let sortable = |v: f64| if v.is_finite() { v } else { f64::MAX };
        sortable(key(left)).total_cmp(&sortable(key(right)))
    };
    #[must_use] pub fn pin_order_writes(pinned: &[SessionSummary], from_id: &str, to_id: &str, now_ms: u64) -> Vec<PinOrderWrite> => {
        let from = pinned.iter().position(|s| s.id == from_id);
        let Some(to) = pinned.iter().position(|s| s.id == to_id) else { return Vec::new(); };
        if from == Some(to) { return Vec::new(); }
        let mut moved: Vec<(String, f64)> = pinned.iter().map(|s| (s.id.clone(), key(s))).collect();
        let row = from.map_or_else(|| (from_id.to_owned(), f64::NAN), |i| moved.remove(i));
        moved.insert(to, row);
        let last = moved.len() - 1;
        let previous = to.checked_sub(1).and_then(|i| moved.get(i)).map_or(f64::NAN, |r| r.1);
        let next = moved.get(to + 1).map_or(f64::NAN, |r| r.1);
        let between = if to == 0 { next - 1.0 } else if to == last { previous + 1.0 } else { previous + (next - previous) / 2.0 };
        if between.is_finite() && (to == 0 || between > previous) && (to == last || between < next) {
            return vec![PinOrderWrite { session_id: from_id.to_owned(), key: between }];
        }
        renumbered(pinned, moved, now_ms)
    };
    fn renumbered(pinned: &[SessionSummary], ordered: Vec<(String, f64)>, now_ms: u64) -> Vec<PinOrderWrite> => {
        let lowest = pinned.iter().map(key).filter(|v| v.is_finite()).reduce(f64::min).unwrap_or(f64::NAN);
        let count = exact_count(ordered.len());
        let base = if lowest.abs() + count <= MAX_SAFE_INTEGER { lowest } else { exact(now_ms) - count };
        ordered.into_iter().enumerate().filter_map(|(i, (session_id, current))| {
            let key = base + exact_count(i);
            #[allow(clippy::float_cmp, reason = "skips a key that is already exactly right")]
            let unchanged = current == key;
            (!unchanged).then_some(PinOrderWrite { session_id, key })
        }).collect()
    };
    #[must_use] pub fn pin_sequence_writes(pinned: &[SessionSummary], order: &[String], now_ms: u64) -> Vec<PinOrderWrite> => {
        let mut named: Vec<&SessionSummary> = Vec::new();
        for id in order {
            if let Some(pin) = pinned.iter().find(|s| s.id == *id).filter(|p| !named.iter().any(|s| s.id == p.id)) {
                named.push(pin);
            }
        }
        let current: Vec<&SessionSummary> = pinned.iter().collect();
        let is_named = |s: &SessionSummary| named.iter().any(|p| p.id == s.id);
        let mut next = named.iter().copied();
        let target: Vec<&SessionSummary> = current.iter().filter_map(|h| if is_named(h) { next.next() } else { Some(*h) }).collect();
        let Some(first) = target.iter().zip(&current).position(|(w, h)| w.id != h.id) else { return Vec::new(); };
        let without = |rows: &[&SessionSummary], skip: &str| rows.iter().filter(|r| r.id != skip).map(|r| r.id.clone()).collect::<Vec<_>>();
        for moved in [target.get(first), current.get(first)].into_iter().flatten() {
            let only_it_moved = without(&target, &moved.id) == without(&current, &moved.id);
            if let Some(holder) = target.iter().position(|r| r.id == moved.id).and_then(|i| current.get(i)).filter(|_| only_it_moved) {
                return pin_order_writes(pinned, &moved.id, &holder.id, now_ms);
            }
        }
        renumbered(pinned, target.iter().map(|r| (r.id.clone(), key(r))).collect(), now_ms)
    };
    fn exact_count(count: usize) -> f64 => exact(u64::try_from(count).unwrap_or(u64::MAX));
}
client_methods! {
    pub dispatched move_pin(&self, session_id: &str, target_id: &str, now_ms: u64) -> () => {
        if self.cached_summary(session_id).is_some_and(|s| s.is_nested_member()) {
            return Err(super::families::nested_member_refusal());
        }
        let mut writes = pin_order_writes(&self.shown_pins(), session_id, target_id, now_ms);
        if let Some(index) = writes.iter().position(|w| w.session_id == session_id) {
            let moved = writes.remove(index);
            writes.insert(0, moved);
        }
        self.write_pin_keys(writes).await
    };
    pub async fn set_pin_order(&self, order: &[String], now_ms: u64) -> () =>
        dispatch!(self, self.write_pin_keys(pin_sequence_writes(&self.shown_pins(), order, now_ms)).await);
    fn shown_pins(&self) -> Vec<SessionSummary> => {
        let shown: Vec<SessionSummary> = {
            let state = lock(&self.state);
            state.shown_rows(state.summaries.values().cloned().collect())
        };
        let mut pinned: Vec<SessionSummary> = pinned_units(&shown).into_iter().cloned().collect();
        pinned.sort_by(compare);
        pinned
    };
    async fn write_pin_keys(&self, writes: Vec<PinOrderWrite>) -> () => {
        let edits = writes.into_iter().map(|w| Ok((w.session_id, SessionChange::PinnedAt(pin_stamp(w.key)?)))).collect::<Result<Vec<_>, SessionError>>()?;
        for planned in self.plan_edits(edits) { self.run_edit(planned?).await?; }
        Ok(())
    };
}

#[cfg(test)]
#[path = "pin_order_tests.rs"]
mod tests;
