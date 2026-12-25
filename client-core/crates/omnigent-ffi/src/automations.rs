//! Server capability flags, branding, and Chat workflow helpers.

use omnigent_core::automations as core;
pub use omnigent_core::branding::Branding as ServerBranding;
use omnigent_core::session_journal as journal;
pub use omnigent_core::workflows::graph::{StepEdge, StepNode, StepsLayout};
pub use omnigent_core::workflows::runs::{PlanRunControl, RunState, RunStateKind};
use omnigent_core::workflows::{self as wf_core, runs};
pub use omnigent_core::workflows::{
    RunProgress, RunSessionStatus, RunStarter, SavedWorkflow, WorkflowPage, WorkflowRun,
    WorkflowRunPage,
};

use crate::client::ClientCore;
use crate::macros::{export_fns, ffi_records, map_struct, session_methods};
use crate::sessions::SiblingSessionDestinations;
use crate::transcript::{JournalEntry, PlanStep, StepState, TaskAction};

ffi_records! {
    pub struct UiFeatureDefault { name: String, enabled: bool }
    pub struct ServerPages {
        ?ui_feature_defaults: Vec<UiFeatureDefault>,
        automations: bool, automation_session_modes: bool, usage: bool,
        ?archive_worktree_cleanup: bool, ?sharing: bool, ?sharing_disabled: bool, ?gadgets: bool,
        ?gadget_shared_list: bool, ?gadget_shared_from_opened: bool, ?canvas: bool,
        ?automations_v2: bool, ?automation_projects: bool, ?managed_sandboxes: bool,
        ?automation_triggers: bool, ?sibling_sessions: bool, ?session_nest_moves: bool,
        ?sibling_session_destinations: Option<SiblingSessionDestinations>, ?inbox_items: bool,
        ?inbox_mark_all_read: bool, ?automation_inbox: bool, ?advisor: bool,
        ?branding: Option<ServerBranding>, #[uniffi(default = true)] public_sharing: bool,
        ?sharing_read_only: bool, ?sharing_restricted: bool, ?public_edit: bool,
        ?project_repository_creation: bool, ?project_kanban: bool, ?session_overview: bool,
        ?import_review: bool, ?floating_composer: bool, ?splittable_terminal_view: bool,
        ?automation_subhour: bool, ?automation_subhour_new_sandbox: bool,
        ?automation_trigger_headers: bool,
        #[uniffi(default = 10)] automation_trigger_poll_minutes: u32,
        ?session_message_max_chars: u32, ?automation_mcp_services: bool,
        ?automation_source_sessions: bool, ?automation_sharing: bool,
        ?automation_shared_with_me: bool, ?automation_clone: bool,
        ?automation_default_timezone: bool, ?automation_run_pull_requests: bool,
        ?automation_harness_settings: bool, ?automation_approval_skipping_modes: bool,
        ?session_create_permission_modes: bool, ?workflows: bool, ?workflow_sharing: bool,
        ?session_create_workflow_id: bool, ?scheduled_task_workflow_id: bool, ?session_mute: bool,
        ?project_mute: bool, ?session_grids: bool, sidebar_saved_views: bool,
    }
    pub struct RunStep {
        id: String, number: u32, name: String, state: StepState, goal: Option<String>,
        action: Option<TaskAction>, action_title: Option<String>,
    }
    [Clone, Copy, PartialEq, Eq, Hash]
    pub struct WorkflowSkills { runs: bool, saves: bool }
}

export_fns! {
    fn sharing_disabled_reason(sharing_disabled: bool) -> Option<String>
        => core::sharing_disabled_reason(sharing_disabled).map(str::to_owned);
    fn workflow_run_steps(run: WorkflowRun, session_working: bool, stopping: bool, owned: bool) -> Vec<RunStep>
        => runs::run_step_actions(&run, session_working, stopping, owned).into_iter().zip(1_u32..).map(|((item, action), number)| RunStep {
            id: item.step.id, number, name: item.step.name, state: item.state, goal: item.step.goal,
            action, action_title: action.map(|a| a.title().to_owned()),
        }).collect();
    fn workflow_run_starter_shown(run: WorkflowRun, parent_session_id: Option<String>) -> Option<RunStarter>
        => runs::run_starter_shown(&run, parent_session_id.as_deref());
    fn journal_plan_steps(entries: Vec<JournalEntry>) -> Vec<PlanStep>
        => journal::current_plan(&entries).map(|plan| plan.steps.clone()).unwrap_or_default();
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
    fwd workflow_runs(id: String = r, before: Option<String> = d, session_id: Option<String> = d) -> WorkflowRunPage;
    fwd workflow_run_descendants(workflow_id: String = r, run_id: String = r, session_id: String = r, after: Option<String> = d) -> WorkflowRunPage;
    fwd send_workflow_run_message(session_id: String = r, workflow_run_id: String = r, text: String = r) -> () => unit;
    async fn server_pages() -> ServerPages => raw |this| {
        let (pages, branding) = this.sessions().server_pages_and_branding().await?;
        let ui_feature_defaults = pages.ui_feature_defaults.advertised()
            .map(|(name, enabled)| UiFeatureDefault { name: name.to_owned(), enabled })
            .collect();
        Ok(map_struct!(pages => ServerPages {
            same: [
                automations, automation_session_modes, usage, archive_worktree_cleanup, sharing,
                sharing_disabled, gadgets, gadget_shared_list, gadget_shared_from_opened, canvas,
                automations_v2, automation_projects, managed_sandboxes, automation_triggers,
                sibling_sessions, session_nest_moves, inbox_items, inbox_mark_all_read,
                automation_inbox, advisor, public_sharing, sharing_read_only, sharing_restricted,
                public_edit, project_repository_creation, project_kanban, session_overview,
                import_review, floating_composer, splittable_terminal_view, automation_subhour,
                automation_subhour_new_sandbox, automation_trigger_headers,
                automation_trigger_poll_minutes, session_message_max_chars,
                automation_mcp_services, automation_source_sessions, automation_sharing,
                automation_shared_with_me, automation_clone, automation_default_timezone,
                automation_run_pull_requests, automation_harness_settings,
                automation_approval_skipping_modes, session_create_permission_modes, workflows,
                workflow_sharing, session_create_workflow_id, scheduled_task_workflow_id,
                session_mute, project_mute, session_grids, sidebar_saved_views,
            ],
            vars: [ui_feature_defaults, branding],
            set: { sibling_session_destinations: Some(pages.sibling_destinations) },
        }))
    };
}
