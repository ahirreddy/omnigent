//! Sidebar Inbox badge feeds, file comments, reply previews, and Omni Advisor settings.

use std::collections::BTreeSet;

use omnigent_core::comments as comments_core;
pub use omnigent_core::comments::FileComment;
pub use omnigent_core::inbox::LatestOutput;
pub use omnigent_core::inbox_items::{
    AgentInboxUnread as AgentInboxUnreadRecord, AutomationFailure as AutomationFailureRecord,
    AutomationFailurePage as AutomationFailurePageRecord,
};
pub use omnigent_core::proactive_agent::{
    AdvisorPrompt as AdvisorPromptRecord, AdvisorScope as AdvisorScopeRecord,
};
use omnigent_core::proactive_agent::{AdvisorRuns, AdvisorSettings};

use crate::client::ClientCore;
use crate::macros::{export_fns, ffi_records, session_methods, struct_from, u32_of};

ffi_records! {
    pub struct AdvisorSettingsRecord {
        workspace_enabled: bool, user_enabled: bool, enabled: bool,
        can_manage_workspace: bool, agent_id: Option<String>, shows_on: bool,
    }
    pub struct AdvisorRunsRecord { started: u32, summary: String }
}

struct_from! {
    AdvisorSettings => AdvisorSettingsRecord {
        same: [workspace_enabled, user_enabled, enabled, can_manage_workspace, agent_id],
        pre(s): { shows_on: s.shows_on() },
    };
    AdvisorRuns => AdvisorRunsRecord {
        pre(r): { started: u32_of(r.started.len()), summary: r.summary() },
    };
}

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
    fwd advisor_settings() -> AdvisorSettingsRecord => into;
    fwd set_advisor_enabled(scope: AdvisorScopeRecord, enabled: bool) -> AdvisorSettingsRecord => into;
    fwd advisor_prompt() -> AdvisorPromptRecord;
    fwd save_advisor_prompt(prompt: Option<String> = d) -> AdvisorPromptRecord;
    fwd run_advisor(users: Vec<String> = r) -> AdvisorRunsRecord => into;
}
