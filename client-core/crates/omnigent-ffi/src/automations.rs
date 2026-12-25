//! Automations, schedules, trigger templates, saved workflows, and server feature flags.

use omnigent_core::automation_triggers as triggers_core;
pub use omnigent_core::automation_triggers::{
    TriggerCondition, TriggerConfig, TriggerConfigContext, TriggerFields, TriggerMessageBudget,
    TriggerOperator, TriggerPollingTarget, TriggerPromptDisplay, TriggerPromptParts,
    TriggerScopeOperator, TriggerSource, TriggerWorker, WorkerPlacement,
};
use omnigent_core::automations as core;
pub use omnigent_core::automations::{
    Automation, AutomationDraft, AutomationFilter, AutomationGrant, AutomationRunStatus,
    AutomationSort, AutomationState, AutomationWorkflowChange, RunPullRequestStatus,
    SharedAutomationsPage,
};
pub use omnigent_core::branding::Branding as ServerBranding;
use omnigent_core::schedule as rules;
pub use omnigent_core::schedule::{
    ScheduleEnd, ScheduleFrequency, ScheduleModel, SchedulePreset, Weekday,
};
use omnigent_core::session_journal as journal;
use omnigent_core::workflows::automation_runs as run_steps;
pub use omnigent_core::workflows::automation_runs::AutomationRunSteps;
pub use omnigent_core::workflows::graph::{StepEdge, StepNode, StepsLayout};
pub use omnigent_core::workflows::proposal::{
    DescriptionEdit, DescriptionWrite, PlanProposal, SourcePosition,
};
pub use omnigent_core::workflows::runs::{PlanRunControl, RunState, RunStateKind};
use omnigent_core::workflows::{self as wf_core, proposal, runs};
pub use omnigent_core::workflows::{
    RunProgress, RunSessionStatus, RunStarter, SavedWorkflow, SavedWorkflowRun, WorkflowDetail,
    WorkflowPage, WorkflowRun, WorkflowRunPage,
};

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::macros::{export_fns, ffi_records, map_struct, session_methods, struct_from};
use crate::sessions::SiblingSessionDestinations;
use crate::transcript::{JournalEntry, PlanStep, StepState, StepStatus, TaskAction};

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
    pub struct AutomationRun {
        id: String, status: AutomationRunStatus, in_flight_label: Option<String>,
        started_at: i64, duration: Option<String>, session_id: Option<String>,
        failure_stage: Option<String>, failure_reason: Option<String>, unread: bool,
        ?session_cost: Option<String>, ?needs_approval: bool, ?error_detail: Option<String>,
        ?session_running: bool,
    }
    pub struct RunPullRequest {
        url: String, repository: String, number: String, title: Option<String>,
        status: RunPullRequestStatus, status_label: String, created_by_run: bool,
    }
    pub struct RunPullRequests {
        run_id: String, pull_requests: Vec<RunPullRequest>, summary: String,
    }
    [Clone, Copy, PartialEq, Eq, Hash]
    pub struct ScheduleLimits {
        subhour_supported: bool, continues_session: bool, on_connected_host: bool,
        ?new_sandbox_subhour_supported: bool,
    }
    pub struct RunStatusText { status: StepStatus, label: String, text: String }
    pub struct TriggerEventTarget {
        word: String, label: String, placeholder: String, hint: Option<String>, required: bool,
    }
    pub struct TriggerEvent {
        id: String, label: String, author_action: String, ?scope_label: String,
        ?scope_placeholder: String, ?scope_prefix: String, ?scope_is_group: bool,
        ?hidden_fields: Vec<String>, ?target: Option<TriggerEventTarget>, ?description: String,
    }
    pub struct TriggerOperatorChoice {
        operator: TriggerOperator, label: String, is_valueless: bool,
    }
    pub struct TriggerScopeOperatorChoice { operator: TriggerScopeOperator, label: String }
    pub struct TriggerConditionField {
        id: String, label: String, operators: Vec<TriggerOperatorChoice>, placeholder: String,
        ?name_placeholder: Option<String>,
    }
    pub struct TriggerTemplate {
        source: TriggerSource, title: String, ?description: String, name: String,
        events: Vec<TriggerEvent>, scope_label: String, scope_placeholder: String,
        ?scope_operators: Vec<TriggerScopeOperatorChoice>, fields: Vec<TriggerConditionField>,
        instructions_placeholder: String, link_back_label: String, item_plural: String,
        tools_example: String, service_name: String,
    }
    pub struct RunStep {
        id: String, number: u32, name: String, state: StepState, goal: Option<String>,
        action: Option<TaskAction>, action_title: Option<String>,
    }
    [Clone, Copy, PartialEq, Eq, Hash]
    pub struct WorkflowSkills { runs: bool, saves: bool }
}

struct_from! {
    core::RunPullRequests => RunPullRequests {
        same: [run_id],
        pre(r): { summary: core::run_pull_requests_summary(&r.pull_requests) },
        set(r): {
            pull_requests: r.pull_requests.into_iter().map(|pr| RunPullRequest {
                status_label: pr.status.label().to_owned(),
                status: pr.status, url: pr.url, repository: pr.repository,
                number: pr.number, title: pr.title, created_by_run: pr.created_by_run,
            }).collect(),
        },
    };
    core::AutomationRun => AutomationRun {
        same: [
            id, status, started_at, duration, session_id, failure_stage, failure_reason,
            unread, session_cost, needs_approval, error_detail, session_running,
        ],
        pre(r): { in_flight_label: r.status.in_flight_label().map(str::to_owned) },
    };
    ScheduleLimits => rules::ScheduleLimits {
        same: [subhour_supported, new_sandbox_subhour_supported],
        set(l): { opens_new_sandbox: !l.continues_session && !l.on_connected_host },
    };
}

fn trigger_event_record(source: TriggerSource, e: &triggers_core::TriggerEvent) -> TriggerEvent {
    let scope = triggers_core::trigger_scope(source, e.id);
    TriggerEvent {
        id: e.id.to_owned(),
        label: e.label.to_owned(),
        author_action: e.author_action.to_owned(),
        scope_label: scope.label.to_owned(),
        scope_placeholder: scope.placeholder.to_owned(),
        scope_prefix: scope.prefix.to_owned(),
        scope_is_group: scope.is_group,
        hidden_fields: e.hidden_fields.iter().map(|&f| f.to_owned()).collect(),
        target: e.target.as_ref().map(|t| TriggerEventTarget {
            word: t.word.to_owned(),
            label: t.label.to_owned(),
            placeholder: t.placeholder.to_owned(),
            hint: t.hint.map(str::to_owned),
            required: t.required,
        }),
        description: triggers_core::trigger_event_description(source, e.id),
    }
}

export_fns! {
    fn automation_share_disabled_reason(sharing_disabled: bool, shareable: bool, can_clone: bool) -> Option<String>
        => core::automation_share_disabled_reason(sharing_disabled, shareable, can_clone).map(str::to_owned);
    fn automation_clone_message(clone: Automation) -> String => core::automation_clone_message(&clone).to_owned();
    fn cost_limit_problem(text: String) -> Option<String> => core::parse_cost_limit(&text).err();
    fn describe_cost_limit(max_cost_usd: Option<String>) -> String
        => max_cost_usd.and_then(|t| t.parse::<f64>().ok()).map_or_else(|| "No limit".to_owned(), core::format_cost_usd);
    fn validate_schedule(model: ScheduleModel, now: i64, allow_past_end: bool, limits: ScheduleLimits) -> Option<String>
        => rules::validate_schedule(&model, now, allow_past_end, limits.into());
    fn minimum_schedule_interval(frequency: ScheduleFrequency, limits: ScheduleLimits) -> u16
        => rules::minimum_schedule_interval(frequency, limits.into());
    fn automation_run_status_text(steps: AutomationRunSteps) -> Option<RunStatusText>
        => run_steps::latest_status_text(&steps.statuses).map(|f| RunStatusText {
            status: f.status, label: f.status.label().to_owned(), text: f.text,
        });
    fn automation_run_takes_actions(steps: AutomationRunSteps) -> bool => steps.takes_actions();
    fn automation_run_workflow_run(steps: AutomationRunSteps, session_id: String, started_at: i64, session_working: bool) -> WorkflowRun
        => steps.as_workflow_run(&session_id, started_at, session_working);
    fn trigger_sources() -> Vec<TriggerSource> => TriggerSource::ALL.to_vec();
    fn trigger_template(source: TriggerSource) -> TriggerTemplate => {
        let t = triggers_core::trigger_template(source);
        TriggerTemplate {
            source, title: t.title.to_owned(), description: t.description.to_owned(), name: t.name.to_owned(),
            events: t.events.iter().map(|e| trigger_event_record(source, e)).collect(),
            scope_label: t.scope_label.to_owned(), scope_placeholder: t.scope_placeholder.to_owned(),
            scope_operators: t.scope_operators.iter().map(|&op| TriggerScopeOperatorChoice {
                operator: op, label: op.label().to_owned(),
            }).collect(),
            fields: t.fields.iter().map(|f| TriggerConditionField {
                id: f.id.to_owned(), label: f.label.to_owned(),
                operators: f.operators.iter().map(|&op| TriggerOperatorChoice {
                    operator: op, label: f.operator_label(op).to_owned(), is_valueless: op.is_valueless(),
                }).collect(),
                placeholder: f.placeholder.to_owned(), name_placeholder: f.name_placeholder.map(str::to_owned),
            }).collect(),
            instructions_placeholder: t.instructions_placeholder.to_owned(),
            link_back_label: t.link_back_label.to_owned(), item_plural: t.item_plural.to_owned(),
            tools_example: t.tools_example.to_owned(), service_name: source.service_name().to_owned(),
        }
    };
    fn trigger_session_link_placeholder() -> String => triggers_core::SESSION_LINK_ID_PLACEHOLDER.to_owned();
    fn strip_trigger_header(prompt: String) -> String => triggers_core::strip_trigger_header(&prompt).to_owned();
    fn combine_trigger_prompt(user_prompt: String, system_prompt: Option<String>) -> String
        => triggers_core::combine_trigger_prompt(&user_prompt, system_prompt.as_deref());
    fn workflow_run_steps(run: WorkflowRun, session_working: bool, stopping: bool, owned: bool) -> Vec<RunStep>
        => runs::run_step_actions(&run, session_working, stopping, owned).into_iter().zip(1_u32..).map(|((item, action), number)| RunStep {
            id: item.step.id, number, name: item.step.name, state: item.state, goal: item.step.goal,
            action, action_title: action.map(|a| a.title().to_owned()),
        }).collect();
    fn workflow_run_starter_shown(run: WorkflowRun, parent_session_id: Option<String>) -> Option<RunStarter>
        => runs::run_starter_shown(&run, parent_session_id.as_deref());
    fn journal_plan_steps(entries: Vec<JournalEntry>) -> Vec<PlanStep>
        => journal::current_plan(&entries).map(|plan| plan.steps.clone()).unwrap_or_default();
    fn workflow_description_edit(draft: String, current: String, proposed: Option<String>) -> DescriptionEdit
        => proposal::description_edit(&draft, &current, proposed.as_deref());
    fn skill_invocation_prefix(harness: Option<String>) -> String
        => omnigent_core::slash::skill_invocation_prefix(harness.as_deref()).to_owned();
    fn workflow_skills(skill_names: Vec<String>) -> WorkflowSkills => WorkflowSkills {
        runs: skill_names.iter().any(|n| n == wf_core::WORKFLOW_SKILL),
        saves: skill_names.iter().any(|n| n == wf_core::SAVE_WORKFLOW_SKILL),
    };
}

session_methods! {
    fwd branding_logo(path: String = r) -> Vec<u8>;
    fwd shared_automations(after: Option<String> = d) -> SharedAutomationsPage;
    fwd automation_run_pull_requests(id: String = r) -> Vec<RunPullRequests> => vec;
    fwd automation_grants(id: String = r) -> Vec<AutomationGrant>;
    fwd grant_automation_access(id: String = r, user_id: String = r) -> ();
    fwd revoke_automation_access(id: String = r, user_id: String = r) -> ();
    fwd long_message_hosts() -> Vec<String>;
    fwd automations() -> Vec<Automation>;
    fwd create_automation(draft: AutomationDraft = r) -> Automation;
    fwd update_automation(saved: Automation = r, draft: AutomationDraft = r) -> Automation;
    fwd automation_runs(id: String = r) -> Vec<AutomationRun> => vec;
    fwd set_automation_paused(id: String = r, paused: bool) -> Automation;
    fwd start_automation_run(id: String = r) -> Option<String>;
    fwd delete_automation(id: String = r) -> ();
    fwd delete_source_automation(id: String = r) -> ();
    fwd report_automation_timezone(timezone: String = r) -> ();
    fwd automation_run_steps(id: String = r) -> Vec<AutomationRunSteps>;
    fwd workflows(after: Option<String> = d) -> WorkflowPage;
    fwd shared_workflows(after: Option<String> = d) -> WorkflowPage;
    fwd workflow(id: String = r) -> WorkflowDetail;
    fwd create_workflow_draft(name: String = r, description: String = r) -> WorkflowDetail;
    fwd clone_workflow(id: String = r) -> WorkflowDetail;
    fwd save_workflow_plan(id: String = r, steps: Vec<PlanStep> = r, description: Option<DescriptionWrite> = a) -> WorkflowDetail;
    fwd save_workflow_description(id: String = r, description: String = r) -> WorkflowDetail;
    fwd set_workflow_planning_session(id: String = r, session_id: String = r) -> WorkflowDetail;
    fwd delete_workflow(id: String = r) -> ();
    fwd workflow_runs(id: String = r, before: Option<String> = d, session_id: Option<String> = d) -> WorkflowRunPage;
    fwd workflow_run_descendants(workflow_id: String = r, run_id: String = r, session_id: String = r, after: Option<String> = d) -> WorkflowRunPage;
    fwd journal_entry_position(session_id: String = r, entry_id: String = r) -> Option<i64>;
    fwd workflow_grants(id: String = r) -> Vec<AutomationGrant>;
    fwd grant_workflow_access(id: String = r, user_id: String = r) -> ();
    fwd send_workflow_run_message(session_id: String = r, workflow_run_id: String = r, text: String = r) -> () => unit;
    fwd revoke_workflow_access(id: String = r, user_id: String = r) -> ();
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
    async fn clone_automation(automation: Automation) -> Automation => raw |this|
        this.sessions().clone_automation(&automation).await.map_err(|error| {
            let message = core::automation_clone_failure(&error);
            match CoreError::from(error) {
                CoreError::Session { kind, detail, requires_sign_in, delivery_uncertain, .. } =>
                    CoreError::Session { kind, message, detail, requires_sign_in, delivery_uncertain },
                other => other,
            }
        });
}
