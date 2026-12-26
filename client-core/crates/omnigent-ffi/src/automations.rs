//! Server capability flags, branding, and Chat workflow helpers.

use omnigent_core::automations as core;
pub use omnigent_core::automations::{ServerPages, UiFeatureDefault};
pub use omnigent_core::branding::Branding as ServerBranding;
use omnigent_core::workflows as wf_core;
pub use omnigent_core::workflows::{SavedWorkflow, WorkflowPage};

use crate::client::ClientCore;
use crate::macros::{export_fns, ffi_records, session_methods};

ffi_records! {
    [Clone, Copy, PartialEq, Eq, Hash]
    pub struct WorkflowSkills { runs: bool, saves: bool }
}

export_fns! {
    fn sharing_disabled_reason(sharing_disabled: bool) -> Option<String>
        => core::sharing_disabled_reason(sharing_disabled).map(str::to_owned);
    fn skill_invocation_prefix(harness: Option<String>) -> String
        => omnigent_core::slash::skill_invocation_prefix(harness.as_deref()).to_owned();
    fn workflow_skills(skill_names: Vec<String>) -> WorkflowSkills => WorkflowSkills {
        runs: skill_names.iter().any(|n| n == wf_core::WORKFLOW_SKILL),
        saves: skill_names.iter().any(|n| n == wf_core::SAVE_WORKFLOW_SKILL),
    };
}

session_methods! {
    fwd branding_logo(path: String = r) -> Vec<u8>;
    fwd delete_source_automation(id: String = r) -> ();
    fwd report_automation_timezone(timezone: String = r) -> ();
    fwd workflows(after: Option<String> = d) -> WorkflowPage;
    fwd shared_workflows(after: Option<String> = d) -> WorkflowPage;
    fwd server_pages() -> ServerPages;
}
