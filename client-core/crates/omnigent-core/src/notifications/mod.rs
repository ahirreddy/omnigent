//! Notification scope and push-payload decisions.

pub mod attention;
pub mod push;
pub mod route;

pub use attention::{
    AttentionNotification, AttentionTracker, ELICITATION_BODY, IDLE_BODY, IDLE_SETTLE_MS,
    ViewContext, unread_badge_ids,
};
pub use push::{
    PushCapabilities, PushError, PushRegistration, PushSupport, capabilities_request,
    capabilities_response, mutation_response, register_request, unregister_request,
};
pub use route::{
    MAX_LEDGER_ENTRIES, NotificationError, NotificationKind, NotificationLedger, NotificationRoute,
    NotificationScope, PushPresentation, foreground_presentation, is_valid_identifier,
};

#[cfg(test)]
mod tests;
