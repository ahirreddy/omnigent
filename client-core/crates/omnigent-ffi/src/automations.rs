//! Automations (scheduled tasks) and their schedules. The rules are `omnigent_core::schedule`'s;
//! the REST calls are `omnigent_core::automations`'.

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
use omnigent_core::workflows::automation_runs as run_steps;
pub use omnigent_core::workflows::automation_runs::AutomationRunSteps;

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::macros::{map_struct, session_methods};
use crate::session_journal::StepStatus;
use crate::workflows::WorkflowRun;

/// One UI feature default explicitly advertised by the server.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct UiFeatureDefault {
    /// The feature key in the server's information response.
    pub name: String,
    /// The operator's default for this UI.
    pub enabled: bool,
}

/// The top-level pages the server offers. Missing fields mean unsupported.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ServerPages {
    /// Device-local UI preferences available for this server.
    #[uniffi(default)]
    pub ui_feature_defaults: Vec<UiFeatureDefault>,
    /// The Automations page.
    pub automations: bool,
    /// An automation can continue one session across runs.
    pub automation_session_modes: bool,
    /// The Usage page.
    pub usage: bool,
    /// Archiving can also remove a session's git worktree.
    #[uniffi(default)]
    pub archive_worktree_cleanup: bool,
    /// Sessions can be shared with other users.
    #[uniffi(default)]
    pub sharing: bool,
    /// A multi-user server turned sharing off: Share shows disabled with the reason.
    #[uniffi(default)]
    pub sharing_disabled: bool,
    /// The server offers Gadgets.
    #[uniffi(default)]
    pub gadgets: bool,
    /// Shared gadgets can reach this viewer.
    #[uniffi(default)]
    pub gadget_shared_list: bool,
    /// Shared gadgets appear after this viewer opens their link.
    #[uniffi(default)]
    pub gadget_shared_from_opened: bool,
    /// The Canvas page.
    #[uniffi(default)]
    pub canvas: bool,
    /// Custom schedules, run-count endings and the run history page (`automations_v2`).
    #[uniffi(default)]
    pub automations_v2: bool,
    /// An automation can file its sessions into a project.
    #[uniffi(default)]
    pub automation_projects: bool,
    /// An automation can run in a new sandbox each time.
    #[uniffi(default)]
    pub managed_sandboxes: bool,
    /// The Jira, Slack and GitHub trigger templates.
    #[uniffi(default)]
    pub automation_triggers: bool,
    /// The caller can add nested agents to a session family (`sibling_sessions`).
    #[uniffi(default)]
    pub sibling_sessions: bool,
    /// An owned session moves into another nest or out of its own (`session_nest_moves`).
    #[uniffi(default)]
    pub session_nest_moves: bool,
    /// Where a nested agent may start (`sibling_session_destinations`). The core always sets
    /// it; `nil` (a record built without it) reads as `.anyHost`.
    #[uniffi(default)]
    pub sibling_session_destinations: Option<crate::sessions::SiblingSessionDestinations>,
    /// Agents post items to the caller's Inbox (`inbox_items_available`).
    #[uniffi(default)]
    pub inbox_items: bool,
    /// The server marks a batch of unread suggestions in one operation.
    #[uniffi(default)]
    pub inbox_mark_all_read: bool,
    /// The Inbox lists automation failures that made no session (`scheduled_task_inbox`).
    #[uniffi(default)]
    pub automation_inbox: bool,
    /// Omni Advisor can post suggestions to the caller's Inbox (`proactive_agent_available`).
    #[uniffi(default)]
    pub advisor: bool,
    /// The operator's branding, when it sets any.
    #[uniffi(default)]
    pub branding: Option<ServerBranding>,
    /// A session can be opened to anyone with the link (`public_sharing_enabled`).
    #[uniffi(default = true)]
    pub public_sharing: bool,
    /// Grants are Read only (`sharing_mode` `read_only` or `restricted_read_only`).
    #[uniffi(default)]
    pub sharing_read_only: bool,
    /// Home and root folders are not shared (`sharing_mode` `restricted_read_only`).
    #[uniffi(default)]
    pub sharing_restricted: bool,
    /// A public link may let anyone with it edit (`public_sharing_max_level` `edit`).
    #[uniffi(default)]
    pub public_edit: bool,
    /// New project can start from a repository (`project_repository_creation`).
    #[uniffi(default)]
    pub project_repository_creation: bool,
    /// A project opens its sessions board (`project_kanban`).
    #[uniffi(default)]
    pub project_kanban: bool,
    /// A cost chip opens the session's overview, and agents show their costs
    /// (`session_overview`).
    #[uniffi(default)]
    pub session_overview: bool,
    /// Desktop onboarding reviews what a new host carries over (`import_review`).
    #[uniffi(default)]
    pub import_review: bool,
    /// The Mac's system-wide shortcut opens a floating New Agent panel (`floating_composer`).
    #[uniffi(default)]
    pub floating_composer: bool,
    /// A session's Terminal view splits into shell panes (`splittable_terminal_view_ui`).
    #[uniffi(default)]
    pub splittable_terminal_view: bool,
    /// Hosts and continued sessions run schedules under an hour (`scheduled_task_subhour`).
    #[uniffi(default)]
    pub automation_subhour: bool,
    /// The server supports fresh sandbox sessions at intervals shorter than an hour.
    #[uniffi(default)]
    pub automation_subhour_new_sandbox: bool,
    /// Runs drop a trigger prompt's header before dispatch, so triggers save one.
    #[uniffi(default)]
    pub automation_trigger_headers: bool,
    /// How often a trigger checks its service, in minutes.
    #[uniffi(default = 10)]
    pub automation_trigger_poll_minutes: u32,
    /// The longest message the server delivers; 0 on older servers (8,000 characters).
    #[uniffi(default)]
    pub session_message_max_chars: u32,
    /// Runs can start with MCP services.
    #[uniffi(default)]
    pub automation_mcp_services: bool,
    /// An automation can start each run from a copy of a session.
    #[uniffi(default)]
    pub automation_source_sessions: bool,
    /// Automations can be shared.
    #[uniffi(default)]
    pub automation_sharing: bool,
    /// The Shared with me list.
    #[uniffi(default)]
    pub automation_shared_with_me: bool,
    /// An automation can be copied under a new id.
    #[uniffi(default)]
    pub automation_clone: bool,
    /// Agent-created automations take the zone the apps record for the caller.
    #[uniffi(default)]
    pub automation_default_timezone: bool,
    /// The PRs each run created or worked on.
    #[uniffi(default)]
    pub automation_run_pull_requests: bool,
    /// Every native harness takes a permission mode.
    #[uniffi(default)]
    pub automation_harness_settings: bool,
    /// Modes that skip approval are accepted.
    #[uniffi(default)]
    pub automation_approval_skipping_modes: bool,
    /// A trigger's workers can take a permission mode.
    #[uniffi(default)]
    pub session_create_permission_modes: bool,
    /// Saved workflows, their pages and Run a workflow (`features.workflows` and `workflows`).
    #[uniffi(default)]
    pub workflows: bool,
    /// A workflow can be shared, and the Workflows page lists those shared with the caller.
    #[uniffi(default)]
    pub workflow_sharing: bool,
    /// A trigger's workers can start as runs of the saved workflow their instructions run.
    #[uniffi(default)]
    pub session_create_workflow_id: bool,
    /// Schedules accept a saved workflow and its run details as structured fields.
    #[uniffi(default)]
    pub scheduled_task_workflow_id: bool,
    /// The server keeps each viewer's mute to themselves, so Mute is offered (`session_mute`).
    #[uniffi(default)]
    pub session_mute: bool,
    /// The server reports which projects the viewer muted.
    #[uniffi(default)]
    pub project_mute: bool,
    /// Desktop grids of independent sessions are offered.
    #[uniffi(default)]
    pub session_grids: bool,
    /// The sidebar offers device-local named views and filters.
    pub sidebar_saved_views: bool,
}

/// One run in an automation's history.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct AutomationRun {
    /// Id.
    pub id: String,
    /// What it did.
    pub status: AutomationRunStatus,
    /// `Queued`, `Starting` or `Running` while it has not finished.
    pub in_flight_label: Option<String>,
    /// When it fired, else when it was due, Unix seconds.
    pub started_at: i64,
    /// How long it ran (`1m 42s`), once it finished.
    pub duration: Option<String>,
    /// The session it started or continued.
    pub session_id: Option<String>,
    /// Where it stopped (`Host`).
    pub failure_stage: Option<String>,
    /// Why it did not succeed.
    pub failure_reason: Option<String>,
    /// Its session has news the caller has not seen.
    pub unread: bool,
    /// "Session cost $1.23".
    #[uniffi(default)]
    pub session_cost: Option<String>,
    /// Its session waits on an approval or a question.
    #[uniffi(default)]
    pub needs_approval: bool,
    /// The server's description of the failure.
    #[uniffi(default)]
    pub error_detail: Option<String>,
    /// It succeeded but its session is still working.
    #[uniffi(default)]
    pub session_running: bool,
}

/// One PR a run created or worked on.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct RunPullRequest {
    /// Its page.
    pub url: String,
    /// `owner/repo`.
    pub repository: String,
    /// `#212`.
    pub number: String,
    /// Title, when known.
    pub title: Option<String>,
    /// Its state.
    pub status: RunPullRequestStatus,
    /// "Open", "Closed without merging".
    pub status_label: String,
    /// The run opened it, rather than worked on it.
    pub created_by_run: bool,
}

/// The PRs one run created or worked on.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct RunPullRequests {
    /// The run.
    pub run_id: String,
    /// Its PRs.
    pub pull_requests: Vec<RunPullRequest>,
    /// "PR #212 merged", "PRs: 2 merged, 1 closed".
    pub summary: String,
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

impl From<core::AutomationRun> for AutomationRun {
    fn from(run: core::AutomationRun) -> Self {
        let in_flight_label = run.status.in_flight_label().map(str::to_owned);
        map_struct!(run => Self {
            same: [
                id, status, started_at, duration, session_id, failure_stage, failure_reason,
                unread, session_cost, needs_approval, error_detail, session_running,
            ],
            set: { in_flight_label: in_flight_label },
        })
    }
}

/// Why an automation's offered Share shows disabled, or `None` while it works: sharing off
/// wins over a legacy automation the server can't keep grants for, which `can_clone` offers to
/// copy and share instead.
#[must_use]
#[uniffi::export]
pub fn automation_share_disabled_reason(
    sharing_disabled: bool,
    shareable: bool,
    can_clone: bool,
) -> Option<String> {
    core::automation_share_disabled_reason(sharing_disabled, shareable, can_clone)
        .map(str::to_owned)
}

/// The note after a clone: the copy is paused like the original, its schedule has no runs
/// left, or both now run.
#[must_use]
#[uniffi::export]
pub fn automation_clone_message(clone: Automation) -> String {
    core::automation_clone_message(&clone).to_owned()
}

/// Why the cost limit typed into the editor can't be saved, or `None`.
#[must_use]
#[uniffi::export]
pub fn cost_limit_problem(text: String) -> Option<String> {
    core::parse_cost_limit(&text).err()
}

/// A cost limit as the page shows it: `$5.00`, or "No limit" for `None` or unreadable text.
#[must_use]
#[uniffi::export]
pub fn describe_cost_limit(max_cost_usd: Option<String>) -> String {
    max_cost_usd
        .and_then(|text| text.parse::<f64>().ok())
        .map_or_else(|| "No limit".to_owned(), core::format_cost_usd)
}

/// What decides how short a minute schedule may be.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ScheduleLimits {
    /// The server runs schedules under an hour (`scheduled_task_subhour`).
    pub subhour_supported: bool,
    /// Every run continues one session.
    pub continues_session: bool,
    /// Runs go to a connected host rather than a new sandbox.
    pub on_connected_host: bool,
    /// The subhour capability also covers runs in a new sandbox.
    #[uniffi(default)]
    pub new_sandbox_subhour_supported: bool,
}

impl From<ScheduleLimits> for rules::ScheduleLimits {
    fn from(limits: ScheduleLimits) -> Self {
        Self {
            subhour_supported: limits.subhour_supported,
            opens_new_sandbox: !limits.continues_session && !limits.on_connected_host,
            new_sandbox_subhour_supported: limits.new_sandbox_subhour_supported,
        }
    }
}

/// Why the editor cannot save `model`, or `None`. `now` is Unix seconds; an unchanged schedule
/// may keep an end in the past; `limits` bound minute intervals.
#[must_use]
#[uniffi::export]
pub fn validate_schedule(
    model: ScheduleModel,
    now: i64,
    allow_past_end: bool,
    limits: ScheduleLimits,
) -> Option<String> {
    rules::validate_schedule(&model, now, allow_past_end, limits.into())
}

/// The smallest interval `frequency` allows: 1, or 10 or 60 minutes.
#[must_use]
#[uniffi::export]
pub fn minimum_schedule_interval(frequency: ScheduleFrequency, limits: ScheduleLimits) -> u16 {
    rules::minimum_schedule_interval(frequency, limits.into())
}

/// The editor's default schedule: every day at 9:00 AM.
#[must_use]
#[uniffi::export]
pub fn default_schedule_model() -> ScheduleModel {
    ScheduleModel::default()
}

session_methods! {
    /// A branding logo's bytes, by the path the server's branding gave.
    async fn branding_logo(path: String) -> Vec<u8> => |s| s.branding_logo(&path);
    /// One page of the automations other users shared with the caller, after `after`.
    async fn shared_automations(after: Option<String>) -> SharedAutomationsPage
        => |s| s.shared_automations(after.as_deref());
    /// The PRs the newest runs of automation `id` created or worked on.
    async fn automation_run_pull_requests(id: String) -> Vec<RunPullRequests>
        => vec |s| s.automation_run_pull_requests(&id);
    /// Everyone automation `id` is shared with; only its owner may list them.
    async fn automation_grants(id: String) -> Vec<AutomationGrant> => |s| s.automation_grants(&id);
    /// Shares automation `id` with `user_id` at read access. Never retried.
    async fn grant_automation_access(id: String, user_id: String) -> ()
        => |s| s.grant_automation_access(&id, &user_id);
    /// Stops sharing automation `id` with `user_id`. Never retried.
    async fn revoke_automation_access(id: String, user_id: String) -> ()
        => |s| s.revoke_automation_access(&id, &user_id);
    /// The hosts that deliver long session messages, for a trigger's message budget.
    async fn long_message_hosts() -> Vec<String> => |s| s.long_message_hosts();
    /// The caller's automations.
    async fn automations() -> Vec<Automation> => |s| s.automations();
    /// Creates an automation.
    async fn create_automation(draft: AutomationDraft) -> Automation
        => |s| s.create_automation(&draft);
    /// Saves the edits of `saved`, sending only what changed.
    async fn update_automation(saved: Automation, draft: AutomationDraft) -> Automation
        => |s| s.update_automation(&saved, &draft);
    /// An automation's runs, newest first.
    async fn automation_runs(id: String) -> Vec<AutomationRun> => vec |s| s.automation_runs(&id);
    /// Pauses or resumes an automation.
    async fn set_automation_paused(id: String, paused: bool) -> Automation
        => |s| s.set_automation_paused(&id, paused);
    /// Starts a run now.
    async fn run_automation(id: String) -> () => |s| s.run_automation(&id);
    /// Starts a run now and returns its id; `nil` from servers that don't say.
    async fn start_automation_run(id: String) -> Option<String> => |s| s.start_automation_run(&id);
    /// Deletes an automation; its sessions stay.
    async fn delete_automation(id: String) -> () => |s| s.delete_automation(&id);
    /// Deletes the automation that runs from a session about to be deleted.
    async fn delete_source_automation(id: String) -> () => |s| s.delete_source_automation(&id);
    /// Records this device's IANA time zone as the one agent-created automations run in.
    async fn report_automation_timezone(timezone: String) -> ()
        => |s| s.report_automation_timezone(&timezone);
    /// The plans the newest runs of automation `id` follow; a viewer gets none.
    async fn automation_run_steps(id: String) -> Vec<AutomationRunSteps>
        => |s| s.automation_run_steps(&id);
}

/// What a run's agent last wrote about its work.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct RunStatusText {
    /// The status it wrote.
    pub status: StepStatus,
    /// The status's label: "Done", "Waiting for you".
    pub label: String,
    /// Its words, e.g. "Opened 2 PRs".
    pub text: String,
}

/// The newest status words a run's agent wrote; `nil` when none gave any.
#[uniffi::export]
#[must_use]
pub fn automation_run_status_text(steps: AutomationRunSteps) -> Option<RunStatusText> {
    run_steps::latest_status_text(&steps.statuses).map(|found| RunStatusText {
        status: found.status,
        label: found.status.label().to_owned(),
        text: found.text,
    })
}

/// Whether the run stops, continues or acts on its tasks.
#[uniffi::export]
#[must_use]
pub fn automation_run_takes_actions(steps: AutomationRunSteps) -> bool {
    steps.takes_actions()
}

/// The run as a workflow run of `session_id`, for its strip, graph and plan control.
#[uniffi::export]
#[must_use]
pub fn automation_run_workflow_run(
    steps: AutomationRunSteps,
    session_id: String,
    started_at: i64,
    session_working: bool,
) -> WorkflowRun {
    steps.as_workflow_run(&session_id, started_at, session_working)
}

#[uniffi::export]
impl ClientCore {
    /// Which top-level pages the server offers.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors and `MalformedResponse`.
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

    /// Copies an automation under a new id, with its settings and schedule and none of its runs.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`], its message the web's "Couldn't clone the automation" with the
    /// server's reason when it refused: `InvalidIdentifier`; `Rejected` or `Forbidden` for a
    /// reminder or another owner's automation; the write errors; `MalformedResponse`.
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
