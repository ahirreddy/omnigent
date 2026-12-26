//! Sidebar Inbox badge feeds, file comments, reply previews, and Omni Advisor settings.

use std::collections::BTreeSet;

use omnigent_core::comments as comments_core;
pub use omnigent_core::comments::FileComment;
pub use omnigent_core::inbox::LatestOutput;
pub use omnigent_core::inbox_items::{
    AgentInboxUnread as AgentInboxUnreadRecord, AutomationFailure as AutomationFailureRecord,
    AutomationFailurePage as AutomationFailurePageRecord,
};
pub use omnigent_core::proactive_agent::AdvisorSettings as AdvisorSettingsRecord;

use crate::client::ClientCore;
use crate::macros::{export_fns, session_methods};

export_fns! {
    fn comment_inbox(comments: Vec<FileComment>, seen_ids: Vec<String>, viewer_id: Option<String>) -> Vec<FileComment> => {
        let seen: BTreeSet<_> = seen_ids.into_iter().collect();
        comments_core::comment_inbox(&comments, &seen, viewer_id.as_deref())
    };
}

session_methods! {
    fwd latest_output(session_id: String = r) -> Option<LatestOutput>;
    fwd session_comments(session_id: String = r) -> Vec<FileComment>;
    fwd agent_inbox_unread() -> AgentInboxUnreadRecord;
    fwd automation_failures(after: Option<String> = d) -> AutomationFailurePageRecord;
    fwd advisor_settings() -> AdvisorSettingsRecord;
    fwd set_advisor_enabled(enabled: bool) -> AdvisorSettingsRecord;
}
