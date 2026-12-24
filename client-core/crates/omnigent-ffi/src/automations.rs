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
    /// One UI feature default advertised by the server.
    pub struct UiFeatureDefault { name: String, enabled: bool }
    /// Top-level pages and capabilities offered by the server.
    pub struct ServerPages {
        #[uniffi(default)] ui_feature_defaults: Vec<UiFeatureDefault>,
        automations: bool, automation_session_modes: bool, usage: bool,
        #[uniffi(default)] archive_worktree_cleanup: bool,
        #[uniffi(default)] sharing: bool,
        #[uniffi(default)] sharing_disabled: bool,
        #[uniffi(default)] gadgets: bool,
        #[uniffi(default)] gadget_shared_list: bool,
        #[uniffi(default)] gadget_shared_from_opened: bool,
        #[uniffi(default)] canvas: bool,
        #[uniffi(default)] automations_v2: bool,
        #[uniffi(default)] automation_projects: bool,
        #[uniffi(default)] managed_sandboxes: bool,
        #[uniffi(default)] automation_triggers: bool,
        #[uniffi(default)] sibling_sessions: bool,
        #[uniffi(default)] session_nest_moves: bool,
        #[uniffi(default)] sibling_session_destinations: Option<SiblingSessionDestinations>,
        #[uniffi(default)] inbox_items: bool,
        #[uniffi(default)] inbox_mark_all_read: bool,
        #[uniffi(default)] automation_inbox: bool,
        #[uniffi(default)] advisor: bool,
        #[uniffi(default)] branding: Option<ServerBranding>,
        #[uniffi(default = true)] public_sharing: bool,
        #[uniffi(default)] sharing_read_only: bool,
        #[uniffi(default)] sharing_restricted: bool,
        #[uniffi(default)] public_edit: bool,
        #[uniffi(default)] project_repository_creation: bool,
        #[uniffi(default)] project_kanban: bool,
        #[uniffi(default)] session_overview: bool,
        #[uniffi(default)] import_review: bool,
        #[uniffi(default)] floating_composer: bool,
        #[uniffi(default)] splittable_terminal_view: bool,
        #[uniffi(default)] automation_subhour: bool,
        #[uniffi(default)] automation_subhour_new_sandbox: bool,
        #[uniffi(default)] automation_trigger_headers: bool,
        #[uniffi(default = 10)] automation_trigger_poll_minutes: u32,
        #[uniffi(default)] session_message_max_chars: u32,
        #[uniffi(default)] automation_mcp_services: bool,
        #[uniffi(default)] automation_source_sessions: bool,
        #[uniffi(default)] automation_sharing: bool,
        #[uniffi(default)] automation_shared_with_me: bool,
        #[uniffi(default)] automation_clone: bool,
        #[uniffi(default)] automation_default_timezone: bool,
        #[uniffi(default)] automation_run_pull_requests: bool,
        #[uniffi(default)] automation_harness_settings: bool,
        #[uniffi(default)] automation_approval_skipping_modes: bool,
        #[uniffi(default)] session_create_permission_modes: bool,
        #[uniffi(default)] workflows: bool,
        #[uniffi(default)] workflow_sharing: bool,
        #[uniffi(default)] session_create_workflow_id: bool,
        #[uniffi(default)] scheduled_task_workflow_id: bool,
        #[uniffi(default)] session_mute: bool,
        #[uniffi(default)] project_mute: bool,
        #[uniffi(default)] session_grids: bool,
        sidebar_saved_views: bool,
    }
    /// One run in an automation's history.
    pub struct AutomationRun {
        id: String, status: AutomationRunStatus, in_flight_label: Option<String>,
        started_at: i64, duration: Option<String>, session_id: Option<String>,
        failure_stage: Option<String>, failure_reason: Option<String>, unread: bool,
        #[uniffi(default)] session_cost: Option<String>,
        #[uniffi(default)] needs_approval: bool,
        #[uniffi(default)] error_detail: Option<String>,
        #[uniffi(default)] session_running: bool,
    }
    /// One pull request created or updated by an automation run.
    pub struct RunPullRequest {
        url: String, repository: String, number: String, title: Option<String>,
        status: RunPullRequestStatus, status_label: String, created_by_run: bool,
    }
    /// Pull requests associated with one automation run.
    pub struct RunPullRequests {
        run_id: String, pull_requests: Vec<RunPullRequest>, summary: String,
    }
    /// Constraints governing minimum schedule interval.
    [Clone, Copy, PartialEq, Eq, Hash]
    pub struct ScheduleLimits {
        subhour_supported: bool, continues_session: bool, on_connected_host: bool,
        #[uniffi(default)] new_sandbox_subhour_supported: bool,
    }
    /// Latest status text written by an automation run's agent.
    pub struct RunStatusText { status: StepStatus, label: String, text: String }
    /// Inline target parameter for a trigger event.
    pub struct TriggerEventTarget {
        word: String, label: String, placeholder: String, hint: Option<String>, required: bool,
    }
    /// One event offered by a trigger template.
    pub struct TriggerEvent {
        id: String, label: String, author_action: String,
        #[uniffi(default)] scope_label: String,
        #[uniffi(default)] scope_placeholder: String,
        #[uniffi(default)] scope_prefix: String,
        #[uniffi(default)] scope_is_group: bool,
        #[uniffi(default)] hidden_fields: Vec<String>,
        #[uniffi(default)] target: Option<TriggerEventTarget>,
        #[uniffi(default)] description: String,
    }
    /// Operator option for a trigger condition field.
    pub struct TriggerOperatorChoice {
        operator: TriggerOperator, label: String, is_valueless: bool,
    }
    /// Scope operator option for a trigger template.
    pub struct TriggerScopeOperatorChoice { operator: TriggerScopeOperator, label: String }
    /// Condition field offered by a trigger template.
    pub struct TriggerConditionField {
        id: String, label: String, operators: Vec<TriggerOperatorChoice>,
        placeholder: String,
        #[uniffi(default)] name_placeholder: Option<String>,
    }
    /// Editor template for one trigger source.
    pub struct TriggerTemplate {
        source: TriggerSource, title: String,
        #[uniffi(default)] description: String,
        name: String, events: Vec<TriggerEvent>, scope_label: String, scope_placeholder: String,
        #[uniffi(default)] scope_operators: Vec<TriggerScopeOperatorChoice>,
        fields: Vec<TriggerConditionField>, instructions_placeholder: String,
        link_back_label: String, item_plural: String, tools_example: String, service_name: String,
    }
    /// One step in a workflow run's strip and graph.
    pub struct RunStep {
        id: String, number: u32, name: String, state: StepState, goal: Option<String>,
        action: Option<TaskAction>, action_title: Option<String>,
    }
    /// Availability of workflow run and save skills.
    [Clone, Copy, PartialEq, Eq, Hash]
    pub struct WorkflowSkills { runs: bool, saves: bool }
}

impl From<core::RunPullRequests> for RunPullRequests {
    fn from(run: core::RunPullRequests) -> Self {
        Self {
            summary: core::run_pull_requests_summary(&run.pull_requests),
            run_id: run.run_id,
            pull_requests: run
                .pull_requests
                .into_iter()
                .map(|pr| RunPullRequest {
                    status_label: pr.status.label().to_owned(),
                    status: pr.status,
                    url: pr.url,
                    repository: pr.repository,
                    number: pr.number,
                    title: pr.title,
                    created_by_run: pr.created_by_run,
                })
                .collect(),
        }
    }
}

struct_from!(core::AutomationRun => AutomationRun {
    same: [
        id, status, started_at, duration, session_id, failure_stage, failure_reason,
        unread, session_cost, needs_approval, error_detail, session_running,
    ],
    pre(run): { in_flight_label: run.status.in_flight_label().map(str::to_owned) },
});

impl From<ScheduleLimits> for rules::ScheduleLimits {
    fn from(limits: ScheduleLimits) -> Self {
        Self {
            subhour_supported: limits.subhour_supported,
            opens_new_sandbox: !limits.continues_session && !limits.on_connected_host,
            new_sandbox_subhour_supported: limits.new_sandbox_subhour_supported,
        }
    }
}

fn trigger_event_record(
    source: TriggerSource,
    event: &triggers_core::TriggerEvent,
) -> TriggerEvent {
    let scope = triggers_core::trigger_scope(source, event.id);
    TriggerEvent {
        id: event.id.to_owned(),
        label: event.label.to_owned(),
        author_action: event.author_action.to_owned(),
        scope_label: scope.label.to_owned(),
        scope_placeholder: scope.placeholder.to_owned(),
        scope_prefix: scope.prefix.to_owned(),
        scope_is_group: scope.is_group,
        hidden_fields: event.hidden_fields.iter().map(|&f| f.to_owned()).collect(),
        target: event.target.as_ref().map(|target| TriggerEventTarget {
            word: target.word.to_owned(),
            label: target.label.to_owned(),
            placeholder: target.placeholder.to_owned(),
            hint: target.hint.map(str::to_owned),
            required: target.required,
        }),
        description: triggers_core::trigger_event_description(source, event.id),
    }
}

export_fns! {
    /// Returns why sharing an automation is disabled, if applicable.
    fn automation_share_disabled_reason(
        sharing_disabled: bool,
        shareable: bool,
        can_clone: bool,
    ) -> Option<String> => core::automation_share_disabled_reason(sharing_disabled, shareable, can_clone)
        .map(str::to_owned);
    /// Returns the post-clone status message for `clone`.
    fn automation_clone_message(clone: Automation) -> String
        => core::automation_clone_message(&clone).to_owned();
    /// Returns why a cost limit input cannot be saved, if invalid.
    fn cost_limit_problem(text: String) -> Option<String> => core::parse_cost_limit(&text).err();
    /// Formats a cost limit for display.
    fn describe_cost_limit(max_cost_usd: Option<String>) -> String => max_cost_usd
        .and_then(|text| text.parse::<f64>().ok())
        .map_or_else(|| "No limit".to_owned(), core::format_cost_usd);
    /// Validates `model` against `now` and `limits`.
    fn validate_schedule(
        model: ScheduleModel,
        now: i64,
        allow_past_end: bool,
        limits: ScheduleLimits,
    ) -> Option<String> => rules::validate_schedule(&model, now, allow_past_end, limits.into());
    /// Returns the smallest allowed interval for `frequency`.
    fn minimum_schedule_interval(frequency: ScheduleFrequency, limits: ScheduleLimits) -> u16
        => rules::minimum_schedule_interval(frequency, limits.into());
    /// Returns the default daily schedule model.
    fn default_schedule_model() -> ScheduleModel => ScheduleModel::default();
    /// Returns the newest status text written by an automation run's agent.
    fn automation_run_status_text(steps: AutomationRunSteps) -> Option<RunStatusText> => {
        run_steps::latest_status_text(&steps.statuses).map(|found| RunStatusText {
            status: found.status,
            label: found.status.label().to_owned(),
            text: found.text,
        })
    };
    /// Returns whether an automation run supports task controls.
    fn automation_run_takes_actions(steps: AutomationRunSteps) -> bool => steps.takes_actions();
    /// Converts automation run steps into a `WorkflowRun`.
    fn automation_run_workflow_run(
        steps: AutomationRunSteps,
        session_id: String,
        started_at: i64,
        session_working: bool,
    ) -> WorkflowRun => steps.as_workflow_run(&session_id, started_at, session_working);
}

export_fns! {
    /// Lists trigger sources in gallery order.
    fn trigger_sources() -> Vec<TriggerSource> => TriggerSource::ALL.to_vec();
    /// Builds the editor template for `source`.
    fn trigger_template(source: TriggerSource) -> TriggerTemplate => {
        let template = triggers_core::trigger_template(source);
        TriggerTemplate {
            source,
            title: template.title.to_owned(),
            description: template.description.to_owned(),
            name: template.name.to_owned(),
            events: template.events.iter().map(|e| trigger_event_record(source, e)).collect(),
            scope_label: template.scope_label.to_owned(),
            scope_placeholder: template.scope_placeholder.to_owned(),
            scope_operators: template.scope_operators.iter().map(|&operator| TriggerScopeOperatorChoice {
                operator,
                label: operator.label().to_owned(),
            }).collect(),
            fields: template.fields.iter().map(|field| TriggerConditionField {
                id: field.id.to_owned(),
                label: field.label.to_owned(),
                operators: field.operators.iter().map(|&operator| TriggerOperatorChoice {
                    operator,
                    label: field.operator_label(operator).to_owned(),
                    is_valueless: operator.is_valueless(),
                }).collect(),
                placeholder: field.placeholder.to_owned(),
                name_placeholder: field.name_placeholder.map(str::to_owned),
            }).collect(),
            instructions_placeholder: template.instructions_placeholder.to_owned(),
            link_back_label: template.link_back_label.to_owned(),
            item_plural: template.item_plural.to_owned(),
            tools_example: template.tools_example.to_owned(),
            service_name: source.service_name().to_owned(),
        }
    };
    /// Returns the session link placeholder carried by triggers.
    fn trigger_session_link_placeholder() -> String
        => triggers_core::SESSION_LINK_ID_PLACEHOLDER.to_owned();
    /// Strips the saved header line from a trigger prompt.
    fn strip_trigger_header(prompt: String) -> String
        => triggers_core::strip_trigger_header(&prompt).to_owned();
    /// Recombines user instructions with a trigger system prompt.
    fn combine_trigger_prompt(user_prompt: String, system_prompt: Option<String>) -> String
        => triggers_core::combine_trigger_prompt(&user_prompt, system_prompt.as_deref());
    /// Computes step rows and available actions for a workflow run.
    fn workflow_run_steps(
        run: WorkflowRun,
        session_working: bool,
        stopping: bool,
        owned: bool,
    ) -> Vec<RunStep> => runs::run_step_actions(&run, session_working, stopping, owned)
        .into_iter()
        .zip(1_u32..)
        .map(|((item, action), number)| RunStep {
            id: item.step.id,
            number,
            name: item.step.name,
            state: item.state,
            goal: item.step.goal,
            action,
            action_title: action.map(|action| action.title().to_owned()),
        })
        .collect();
    /// Returns the starter session shown for a workflow run.
    fn workflow_run_starter_shown(
        run: WorkflowRun,
        parent_session_id: Option<String>,
    ) -> Option<RunStarter> => runs::run_starter_shown(&run, parent_session_id.as_deref());
    /// Computes the plan run control from journal entries.
    fn plan_run_control(
        entries: Vec<JournalEntry>,
        session_working: bool,
        awaiting_user: bool,
        stopping: bool,
    ) -> Option<PlanRunControl> => {
        let plan = journal::current_plan(&entries)?;
        let progress = journal::tasks::step_progress(&plan.steps, &entries, session_working, awaiting_user);
        let revision = journal::plan_graph_revision(&entries);
        runs::plan_run_control(&progress, &entries, session_working, revision.as_ref(), stopping)
    };
    /// Returns the current plan's steps from `entries`.
    fn journal_plan_steps(entries: Vec<JournalEntry>) -> Vec<PlanStep>
        => journal::current_plan(&entries).map(|plan| plan.steps.clone()).unwrap_or_default();
    /// Resolves what saving a workflow description draft does.
    fn workflow_description_edit(
        draft: String,
        current: String,
        proposed: Option<String>,
    ) -> DescriptionEdit => proposal::description_edit(&draft, &current, proposed.as_deref());
    /// Returns the skill invocation prefix for `harness`.
    fn skill_invocation_prefix(harness: Option<String>) -> String
        => omnigent_core::slash::skill_invocation_prefix(harness.as_deref()).to_owned();
    /// Detects workflow run and save skills in `skill_names`.
    fn workflow_skills(skill_names: Vec<String>) -> WorkflowSkills => WorkflowSkills {
        runs: skill_names.iter().any(|name| name == wf_core::WORKFLOW_SKILL),
        saves: skill_names.iter().any(|name| name == wf_core::SAVE_WORKFLOW_SKILL),
    };
}

session_methods! {
    /// Reads branding logo bytes from `path`.
    fwd branding_logo(path: String = r) -> Vec<u8>;
    /// Lists a page of automations shared with the caller.
    fwd shared_automations(after: Option<String> = d) -> SharedAutomationsPage;
    /// Lists pull requests from the newest runs of automation `id`.
    fwd automation_run_pull_requests(id: String = r) -> Vec<RunPullRequests> => vec;
    /// Lists access grants for automation `id`.
    fwd automation_grants(id: String = r) -> Vec<AutomationGrant>;
    /// Grants `user_id` read access to automation `id`.
    fwd grant_automation_access(id: String = r, user_id: String = r) -> ();
    /// Revokes `user_id`'s access to automation `id`.
    fwd revoke_automation_access(id: String = r, user_id: String = r) -> ();
    /// Lists hosts that support long session messages.
    fwd long_message_hosts() -> Vec<String>;
    /// Lists the caller's automations.
    fwd automations() -> Vec<Automation>;
    /// Creates an automation from `draft`.
    fwd create_automation(draft: AutomationDraft = r) -> Automation;
    /// Updates `saved` with changes from `draft`.
    fwd update_automation(saved: Automation = r, draft: AutomationDraft = r) -> Automation;
    /// Lists runs for automation `id`.
    fwd automation_runs(id: String = r) -> Vec<AutomationRun> => vec;
    /// Pauses or resumes automation `id`.
    fwd set_automation_paused(id: String = r, paused: bool) -> Automation;
    /// Triggers an immediate run of automation `id`.
    fwd run_automation(id: String = r) -> ();
    /// Triggers a run of automation `id` and returns its run id if reported.
    fwd start_automation_run(id: String = r) -> Option<String>;
    /// Deletes automation `id`.
    fwd delete_automation(id: String = r) -> ();
    /// Deletes the automation sourcing a session.
    fwd delete_source_automation(id: String = r) -> ();
    /// Reports the device's IANA time zone for agent-created automations.
    fwd report_automation_timezone(timezone: String = r) -> ();
    /// Reads plan steps for the newest runs of automation `id`.
    fwd automation_run_steps(id: String = r) -> Vec<AutomationRunSteps>;
}

session_methods! {
    /// Lists a page of the caller's saved workflows.
    fwd workflows(after: Option<String> = d) -> WorkflowPage;
    /// Lists a page of workflows shared with the caller.
    fwd shared_workflows(after: Option<String> = d) -> WorkflowPage;
    /// Reads one workflow and its steps.
    fwd workflow(id: String = r) -> WorkflowDetail;
    /// Creates an empty workflow draft.
    fwd create_workflow_draft(name: String = r, description: String = r) -> WorkflowDetail;
    /// Clones a workflow's saved plan into a new workflow.
    fwd clone_workflow(id: String = r) -> WorkflowDetail;
    /// Saves reviewed workflow plan steps and optional description.
    fwd save_workflow_plan(
        id: String = r,
        steps: Vec<PlanStep> = r,
        description: Option<DescriptionWrite> = a,
    ) -> WorkflowDetail;
    /// Updates a workflow's description.
    fwd save_workflow_description(id: String = r, description: String = r) -> WorkflowDetail;
    /// Associates a planning session with a workflow.
    fwd set_workflow_planning_session(id: String = r, session_id: String = r) -> WorkflowDetail;
    /// Deletes one of the caller's workflows.
    fwd delete_workflow(id: String = r) -> ();
    /// Lists a page of runs for a workflow.
    fwd workflow_runs(
        id: String = r,
        before: Option<String> = d,
        session_id: Option<String> = d,
    ) -> WorkflowRunPage;
    /// Lists descendant runs under a workflow run.
    fwd workflow_run_descendants(
        workflow_id: String = r,
        run_id: String = r,
        session_id: String = r,
        after: Option<String> = d,
    ) -> WorkflowRunPage;
    /// Finds the position of a journal entry in `session_id`.
    fwd journal_entry_position(session_id: String = r, entry_id: String = r) -> Option<i64>;
    /// Lists access grants on workflow `id`.
    fwd workflow_grants(id: String = r) -> Vec<AutomationGrant>;
    /// Shares workflow `id` with `user_id`.
    fwd grant_workflow_access(id: String = r, user_id: String = r) -> ();
    /// Sends a message scoped to a workflow run.
    fwd send_workflow_run_message(
        session_id: String = r,
        workflow_run_id: String = r,
        text: String = r,
    ) -> () => unit;
    /// Revokes `user_id`'s access to workflow `id`.
    fwd revoke_workflow_access(id: String = r, user_id: String = r) -> ();
}

#[uniffi::export]
impl ClientCore {
    /// Reads which top-level pages and features the server offers.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub async fn server_pages(&self) -> Result<ServerPages, CoreError> {
        let (pages, branding) = self
            .sessions()
            .server_pages_and_branding()
            .await
            .map_err(CoreError::from)?;
        let ui_feature_defaults = pages
            .ui_feature_defaults
            .advertised()
            .map(|(name, enabled)| UiFeatureDefault {
                name: name.to_owned(),
                enabled,
            })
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
            set: {
                ui_feature_defaults: ui_feature_defaults,
                branding: branding,
                sibling_session_destinations: Some(pages.sibling_destinations),
            },
        }))
    }

    /// Clones an automation under a new id with its settings and schedule.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub async fn clone_automation(&self, automation: Automation) -> Result<Automation, CoreError> {
        self.sessions()
            .clone_automation(&automation)
            .await
            .map_err(|error| {
                let shown = core::automation_clone_failure(&error);
                match CoreError::from(error) {
                    CoreError::Session {
                        kind,
                        detail,
                        requires_sign_in,
                        delivery_uncertain,
                        ..
                    } => CoreError::Session {
                        kind,
                        message: shown,
                        detail,
                        requires_sign_in,
                        delivery_uncertain,
                    },
                    other => other,
                }
            })
    }
}
