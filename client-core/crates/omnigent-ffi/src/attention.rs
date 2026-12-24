//! The attention model (`omnigent_core::session_attention`): one state per session, in the order
//! Needs you > Failed > Working > Unread > Idle, and the counts every surface shows.

use std::collections::HashSet;

pub use omnigent_core::session_attention::{AttentionState, AttentionTotals, SessionAttention};
use omnigent_core::sessions::SessionSummary as CoreSummary;

use crate::sessions::SessionSummary;

/// The attention of `session`; `is_unread` is the host's read state.
#[uniffi::export]
pub fn session_attention(session: SessionSummary, is_unread: bool) -> SessionAttention {
    SessionAttention::of(&CoreSummary::from(&session), is_unread)
}

/// The totals over `sessions`; `unread_ids` are the sessions the host considers unread.
#[uniffi::export]
pub fn attention_totals(sessions: Vec<SessionSummary>, unread_ids: Vec<String>) -> AttentionTotals {
    let unread: HashSet<String> = unread_ids.into_iter().collect();
    let core: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
    AttentionTotals::of(&core, |id| unread.contains(id))
}
