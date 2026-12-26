//! Notification scope and attention tracking.

pub mod attention;
pub mod route;

pub use attention::{
    AttentionNotification, AttentionTracker, ELICITATION_BODY, IDLE_BODY, IDLE_SETTLE_MS,
    ViewContext, unread_badge_ids,
};
pub use route::NotificationKind;

#[cfg(test)]
mod tests;
