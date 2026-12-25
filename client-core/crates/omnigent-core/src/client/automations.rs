//! The caller's automations (scheduled tasks): `/v1/scheduled-tasks` lists, creates, edits, pauses, runs and deletes them.

use serde_json::{Map, Value, json};

use super::json::Obj;
use super::requests::{bad_request, cursor_query, malformed, resource_path};
use super::{ClientCore, SessionError};
use crate::automation_triggers::is_trigger_prompt;
use crate::http::HttpTransport;
use crate::macros::{enum_table, pub_structs, str_table};
use crate::schedule::{describe_schedule_in, parse_iso8601};
use crate::session_families::{SiblingDestinations, sibling_sessions_enabled};

const UI_FEATURE_NAMES: [&str; 11] = [
    "quick_pick_palette",
    "pull-request-stacks",
    "sidebar_grouping_ui",
    "grid_sessions_display_ui",
    "splittable_terminal_view_ui",
    "canvas",
    "session_overview",
    "project_kanban",
    "project_repository_creation",
    "floating_composer",
    "import_review",
];

/// Advertised defaults for native device-local UI preferences.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
pub struct UiFeatureDefaults([Option<bool>; UI_FEATURE_NAMES.len()]);

impl UiFeatureDefaults {
    fn from_features(features: Option<&Map<String, Value>>) -> Self {
        Self(UI_FEATURE_NAMES.map(|name| features?.get(name)?.as_bool()))
    }

    /// Features present on the server, including those it turned off.
    pub fn advertised(self) -> impl Iterator<Item = (&'static str, bool)> {
        UI_FEATURE_NAMES
            .into_iter()
            .zip(self.0)
            .filter_map(|(name, value)| Some((name, value?)))
    }
}

pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)] pub struct ServerPages => "Top-level pages `GET /v1/info` advertises." {
        pub ui_feature_defaults: UiFeatureDefaults,
        pub automations: bool, pub automation_session_modes: bool, pub usage: bool,
        pub archive_worktree_cleanup: bool, pub sharing: bool, pub sharing_disabled: bool,
        pub gadgets: bool, pub gadget_shared_list: bool, pub gadget_shared_from_opened: bool,
        pub canvas: bool, pub automations_v2: bool, pub automation_projects: bool,
        pub managed_sandboxes: bool, pub automation_triggers: bool, pub sibling_sessions: bool,
        pub session_nest_moves: bool, pub sibling_destinations: SiblingDestinations,
        pub inbox_items: bool, pub inbox_mark_all_read: bool, pub automation_inbox: bool,
        pub advisor: bool, pub public_sharing: bool, pub sharing_read_only: bool,
        pub sharing_restricted: bool, pub public_edit: bool, pub project_repository_creation: bool,
        pub project_kanban: bool, pub session_overview: bool, pub import_review: bool,
        pub floating_composer: bool, pub splittable_terminal_view: bool, pub automation_subhour: bool,
        pub automation_subhour_new_sandbox: bool, pub automation_trigger_headers: bool,
        pub automation_trigger_poll_minutes: u32, pub session_message_max_chars: u32,
        pub automation_mcp_services: bool, pub automation_source_sessions: bool,
        pub automation_sharing: bool, pub automation_shared_with_me: bool, pub automation_clone: bool,
        pub automation_default_timezone: bool, pub automation_run_pull_requests: bool,
        pub automation_harness_settings: bool, pub automation_approval_skipping_modes: bool,
        pub session_create_permission_modes: bool, pub workflows: bool, pub workflow_sharing: bool,
        pub session_create_workflow_id: bool, pub scheduled_task_workflow_id: bool,
        pub session_mute: bool, pub project_mute: bool, pub session_grids: bool,
        pub sidebar_saved_views: bool,
    }
}

pub(super) fn has_connection(info: &Map<String, Value>, name: &str) -> Result<bool, String> {
    Ok(Obj(info)
        .opt_arr("enabled_connections")?
        .is_some_and(|connections| connections.iter().any(|entry| entry.as_str() == Some(name))))
}

impl ServerPages {
    /// Decodes the page fields of a `/v1/info` body.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let obj = Obj::of(value, "/v1/info")?;
        let features = obj.obj("features")?;
        let feature = |name: &str| features.map_or(Ok(false), |map| map.bool(name));
        let flag = |name: &str| obj.bool(name);
        let count = |name: &str| {
            obj.opt_u64(name)
                .map(|val| val.map(|n| u32::try_from(n).unwrap_or(u32::MAX)))
        };
        let session_modes = flag("scheduled_task_session_modes")?;
        let single_user = flag("single_user")?;
        let sharing_mode = obj.str("sharing_mode")?;
        let sharing_off = sharing_mode.as_deref() == Some("off");
        let sharing_restricted = sharing_mode.as_deref() == Some("restricted_read_only");
        let gadgets = feature("gadgets")?;
        let workflows = feature("workflows")? && flag("workflows")?;
        decode_obj! { obj => Self {
            ui_feature_defaults = UiFeatureDefaults::from_features(features.map(|f| f.0)),
            = workflows, workflow_sharing = workflows && flag("workflow_sharing")? && !single_user,
            session_create_workflow_id = workflows && flag("session_create_workflow_id")?,
            scheduled_task_workflow_id: bool,
            automation_subhour: bool("scheduled_task_subhour"),
            automation_subhour_new_sandbox: bool("scheduled_task_subhour_new_sandbox"),
            automation_trigger_headers: bool("scheduled_task_trigger_headers"),
            automation_trigger_poll_minutes = count("automation_trigger_poll_minutes")?.unwrap_or(10),
            session_message_max_chars = count("session_message_max_chars")?.unwrap_or(0),
            automation_mcp_services = flag("scheduled_task_mcp_services")? && has_connection(obj.0, "mcp")?,
            automation_source_sessions: bool("scheduled_task_source_sessions"),
            automation_sharing = flag("scheduled_task_sharing")? && !single_user,
            automation_shared_with_me = flag("scheduled_task_shared_with_me")? && !single_user,
            automation_clone: bool("scheduled_task_clone"),
            automation_default_timezone: bool("scheduled_task_default_timezone"),
            automation_run_pull_requests: bool("scheduled_task_run_pull_requests"),
            automation_harness_settings: bool("scheduled_task_harness_settings"),
            automation_approval_skipping_modes: bool("scheduled_task_approval_skipping_modes"),
            session_create_permission_modes: bool,
            automations: bool("automations_enabled"), automation_session_modes = session_modes,
            usage = feature("usage_page")?, automations_v2 = feature("automations_v2")?,
            automation_projects: bool("scheduled_task_projects"),
            managed_sandboxes: bool("managed_sandboxes_enabled"),
            automation_triggers = session_modes && feature("session_orchestration")?,
            archive_worktree_cleanup: bool,
            sharing = !single_user && !sharing_off, sharing_disabled = !single_user && sharing_off,
            = gadgets,
            gadget_shared_list = gadgets && (flag("gadget_shared_list")? || (flag("gadget_sharing")? && !single_user)),
            gadget_shared_from_opened = obj.opt_bool("gadget_shared_listing")? == Some(false),
            canvas = feature("canvas")?, sibling_sessions = sibling_sessions_enabled(obj.0),
            session_nest_moves: bool, sibling_destinations = SiblingDestinations::from_info(obj.0),
            inbox_items: bool("inbox_items_available"), inbox_mark_all_read: bool,
            automation_inbox: bool("scheduled_task_inbox"), advisor: bool("proactive_agent_available"),
            public_sharing = obj.opt_bool("public_sharing_enabled")? != Some(false),
            sharing_read_only = sharing_restricted || sharing_mode.as_deref() == Some("read_only"),
            = sharing_restricted, public_edit = obj.str("public_sharing_max_level")?.as_deref() == Some("edit"),
            project_repository_creation = feature("project_repository_creation")?,
            project_kanban = feature("project_kanban")?, session_overview = feature("session_overview")?,
            import_review = feature("import_review")?, session_mute: bool, project_mute: bool,
            session_grids = feature("grid_sessions_display_ui")?,
            sidebar_saved_views = feature("sidebar_saved_views")?,
            floating_composer = feature("floating_composer")?,
            splittable_terminal_view = feature("splittable_terminal_view_ui")?,
        }}
    }
}

client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AutomationState => "Whether an automation fires." {
        Active, Paused, Unknown { value: String },
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct Automation => "One automation." {
        pub id: String, pub name: String, pub prompt: String,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub workflow_id: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub workflow_details: Option<String>,
        pub rrule: String, pub schedule_text: String, pub agent_id: String, pub timezone: String,
        pub continues_session: bool, pub state: AutomationState,
        pub next_run_at: Option<i64>, pub last_run_at: Option<i64>,
        pub last_run_status: Option<String>, pub last_run_session_id: Option<String>, pub updated_at: i64,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub model_override: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub reasoning_effort: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub permission_mode: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub session_id: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub host_id: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub workspace: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub base_branch: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub runs_in_sandbox: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub project_id: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub is_trigger: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub mcp_services: Vec<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub max_cost_usd: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub source_session_id: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub shared_with_me: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub owner_name: String,
        #[cfg_attr(feature = "uniffi", uniffi(default = true))] pub shareable: bool,
    }
}

impl Automation {
    /// Whether it is paused.
    #[must_use]
    pub fn is_paused(&self) -> bool {
        self.state == AutomationState::Paused
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct AutomationDraft => "Automation editor payload." {
        pub name: String, pub prompt: String,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub workflow: Option<AutomationWorkflowChange>,
        pub rrule: String, pub agent_id: String, pub timezone: String, pub continues_session: Option<bool>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub host_id: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub workspace: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub base_branch: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub runs_in_sandbox: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub project_id: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub sends_overrides: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub model_override: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub reasoning_effort: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub permission_mode: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub start_new_session: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub mcp_services: Option<Vec<String>>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub max_cost_usd: String,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub source_session_id: Option<String>,
    }
}

client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AutomationWorkflowChange => "Workflow association change." {
        Run { id: String, details: String }, Clear,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AutomationRunStatus => "Outcome of one automation run." {
        Scheduled, Starting, Running, Succeeded, Failed, Skipped, Incomplete, Unknown { value: String },
    }
}

impl AutomationRunStatus {
    fn from_wire(value: &str) -> Self {
        str_table! { value;
            "scheduled" => Self::Scheduled, "starting" => Self::Starting, "running" => Self::Running,
            "succeeded" => Self::Succeeded, "failed" => Self::Failed, "skipped" => Self::Skipped,
            "incomplete" => Self::Incomplete,
        }
        .unwrap_or_else(|| Self::Unknown {
            value: value.to_owned(),
        })
    }

    /// The label of a run that has not finished: `Queued`, `Starting`, `Running`.
    #[must_use]
    pub const fn in_flight_label(&self) -> Option<&'static str> {
        match self {
            Self::Scheduled => Some("Queued"),
            Self::Starting => Some("Starting"),
            Self::Running => Some("Running"),
            _ => None,
        }
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct AutomationRun => "One run in an automation's history." {
        pub id: String, pub status: AutomationRunStatus, pub started_at: i64,
        pub duration: Option<String>, pub session_id: Option<String>,
        pub failure_stage: Option<String>, pub failure_reason: Option<String>,
        pub unread: bool, pub session_cost: Option<String>, pub needs_approval: bool,
        pub error_detail: Option<String>, pub session_running: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SharedAutomationsPage => "One page of shared automations." {
        pub automations: Vec<Automation>, pub next_cursor: Option<String>,
    }
}

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum RunPullRequestStatus => "A PR's state as last fetched." {
        Open, Draft, Merged, Closed, Unknown,
    }
}

enum_table! {
    impl RunPullRequestStatus;
    const ALL: [Self; 5];
    /// The summary's word: `open`, `draft`, `merged`, `closed`, `unknown`.
    #[must_use] pub const fn word;
    /// The list's label: "Open", "Closed without merging".
    #[must_use] pub const fn label;
    {
        Open => ("open", "Open"),
        Draft => ("draft", "Draft"),
        Merged => ("merged", "Merged"),
        Closed => ("closed", "Closed without merging"),
        Unknown => ("unknown", "Status unknown"),
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct RunPullRequest => "One PR a run created or worked on." {
        pub url: String, pub repository: String, pub number: String,
        pub title: Option<String>, pub status: RunPullRequestStatus, pub created_by_run: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct RunPullRequests => "The PRs one run created or worked on." {
        pub run_id: String, pub pull_requests: Vec<RunPullRequest>,
    }
}

/// One line for a run's PRs: `PR #212 merged`, or `PRs: 2 merged, 1 closed`.
#[must_use]
pub fn run_pull_requests_summary(pull_requests: &[RunPullRequest]) -> String {
    if let [only] = pull_requests {
        return if only.status == RunPullRequestStatus::Unknown {
            format!("PR {}", only.number)
        } else {
            format!("PR {} {}", only.number, only.status.word())
        };
    }
    let parts: Vec<String> = RunPullRequestStatus::ALL
        .into_iter()
        .filter_map(|status| {
            let count = pull_requests
                .iter()
                .filter(|pr| pr.status == status)
                .count();
            (count > 0).then(|| format!("{count} {}", status.word()))
        })
        .collect();
    format!("PRs: {}", parts.join(", "))
}

/// Why Share shows disabled on a server whose admin turned sharing off (web `SHARING_OFF_REASON`).
pub const SHARING_OFF_REASON: &str = "Sharing has been disabled for this Omnigent server.";
/// Why Share shows disabled on an automation the server can't keep grants for, where the server can clone it; the server says the same when it refuses one.
pub const LEGACY_AUTOMATION_SHARE_REASON: &str =
    "This is a legacy automation. Clone it, then share the copy.";
/// The same reason on a server that can't clone automations.
pub const LEGACY_AUTOMATION_RECREATE_REASON: &str =
    "This is a legacy automation. Recreate it to share it.";

/// Why an automation's offered Share shows disabled, or `None` while it works.
#[must_use]
pub const fn automation_share_disabled_reason(
    sharing_disabled: bool,
    shareable: bool,
    can_clone: bool,
) -> Option<&'static str> {
    if sharing_disabled {
        Some(SHARING_OFF_REASON)
    } else if shareable {
        None
    } else if can_clone {
        Some(LEGACY_AUTOMATION_SHARE_REASON)
    } else {
        Some(LEGACY_AUTOMATION_RECREATE_REASON)
    }
}

/// The note after a clone: what the copy is, and what's left to do (web `cloneCreatedMessage`).
#[must_use]
pub fn automation_clone_message(clone: &Automation) -> &'static str {
    if clone.is_paused() {
        "Automation cloned. The copy is paused like the original."
    } else if clone.next_run_at.is_none() {
        // An active copy is always armed, so no next run means a finite schedule ran out.
        "Automation cloned. Its schedule has no runs left."
    } else {
        "Automation cloned. Pause or delete the original so they don't both run."
    }
}

/// The note when a clone fails, with the server's reason when it refused (web `cloneFailedMessage`).
#[must_use]
pub fn automation_clone_failure(error: &SessionError) -> String {
    match error {
        SessionError::Rejected { status, message } if *status < 500 && !message.is_empty() => {
            format!("Couldn\u{2019}t clone the automation: {message}")
        }
        SessionError::Forbidden => {
            "Couldn\u{2019}t clone the automation: Only the automation\u{2019}s owner can clone it."
                .to_owned()
        }
        _ => "Couldn\u{2019}t clone the automation".to_owned(),
    }
}

/// Session spend as the web writes it: `$x.xx`, or `<$0.01` under a cent.
#[must_use]
pub fn format_cost_usd(cost: f64) -> String {
    super::usage::format_cost_usd(cost)
}

/// The cost limit typed into the editor: `Ok(None)` when blank, or the problem.
pub fn parse_cost_limit(text: &str) -> Result<Option<f64>, String> {
    let text = text.trim();
    if text.is_empty() {
        return Ok(None);
    }
    text.parse::<f64>()
        .ok()
        .filter(|value| value.is_finite() && *value > 0.0)
        .map(Some)
        .ok_or_else(|| "Enter a cost limit greater than zero, or leave it blank.".to_owned())
}

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AutomationFilter => "Automations filter." {
        All, Active, Paused,
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AutomationSort => "Automations sort order." {
        #[default] NextRun, Name,
    }
}

/// `automations` matching `filter` and `search` (name, case-insensitive), in `sort` order.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn arrange_automations(
    automations: &[Automation],
    filter: AutomationFilter,
    sort: AutomationSort,
    search: &str,
) -> Vec<Automation> {
    let query = search.trim().to_lowercase();
    let mut matches: Vec<Automation> = automations
        .iter()
        .filter(|automation| match filter {
            AutomationFilter::All => true,
            AutomationFilter::Active => automation.state == AutomationState::Active,
            AutomationFilter::Paused => automation.is_paused(),
        })
        .filter(|automation| query.is_empty() || automation.name.to_lowercase().contains(&query))
        .cloned()
        .collect();
    if sort == AutomationSort::Name {
        matches.sort_by(|left, right| {
            left.name
                .to_lowercase()
                .cmp(&right.name.to_lowercase())
                .then_with(|| left.name.cmp(&right.name))
        });
        return matches;
    }
    matches.sort_by(|left, right| {
        left.is_paused()
            .cmp(&right.is_paused())
            .then_with(|| {
                if left.is_paused() {
                    return std::cmp::Ordering::Equal;
                }
                match (left.next_run_at, right.next_run_at) {
                    (Some(left), Some(right)) => left.cmp(&right),
                    (Some(_), None) => std::cmp::Ordering::Less,
                    (None, Some(_)) => std::cmp::Ordering::Greater,
                    (None, None) => std::cmp::Ordering::Equal,
                }
            })
            .then_with(|| left.name.cmp(&right.name))
    });
    matches
}

fn opt_i64(object: &Map<String, Value>, key: &str) -> Result<Option<i64>, String> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Number(number)) => number
            .to_string()
            .split('.')
            .next()
            .and_then(|whole| whole.parse().ok())
            .map(Some)
            .ok_or_else(|| format!("`{key}` is not a whole-second time")),
        Some(_) => Err(format!("`{key}` is not a number")),
    }
}

fn automation_from(value: &Value) -> Result<Automation, String> {
    let obj = Obj::of(value, "an automation")?;
    let rrule = match obj.get("rrule") {
        Some(Value::Null) => String::new(),
        _ => obj.req_str("rrule")?,
    };
    let state = match obj.req_str("state")?.as_str() {
        "active" => AutomationState::Active,
        "paused" => AutomationState::Paused,
        other => AutomationState::Unknown {
            value: other.to_owned(),
        },
    };
    let next_run_at = obj
        .str("next_run_at")?
        .map(|text| {
            parse_iso8601(&text).ok_or_else(|| format!("`next_run_at` {text:?} is not a date"))
        })
        .transpose()?;
    let prompt = obj.str_or("prompt")?;
    let continues_session = obj.str("session_mode")?.as_deref() == Some("continue");
    let owner_name = obj
        .non_empty("owner_display_name")?
        .or(obj.non_empty("owner_user_id")?)
        .unwrap_or_else(|| "another user".to_owned());
    let timezone = obj.str("timezone")?.unwrap_or_else(|| "UTC".to_owned());
    decode_obj! { obj => Automation {
        id: req_str, name: req_str, is_trigger = continues_session && is_trigger_prompt(&prompt),
        workflow_id: non_empty, workflow_details: str, = prompt,
        schedule_text = describe_schedule_in(&rrule, Some(&timezone)), = rrule,
        agent_id: str_or, = timezone, = continues_session, mcp_services: strs,
        max_cost_usd = obj.opt_f64("max_cost_usd")?.map(|cost| cost.to_string()),
        source_session_id: str, shared_with_me = obj.str("viewer_role")?.as_deref() == Some("viewer"),
        = owner_name, shareable: bool_or("shareable", true), = state, = next_run_at,
        last_run_at = opt_i64(obj.0, "last_run_at")?, last_run_status: str,
        last_run_session_id: str("last_run_conversation_id"),
        updated_at = opt_i64(obj.0, "updated_at")?.unwrap_or_default(),
        model_override: str, reasoning_effort: str, permission_mode: str, session_id: str,
        host_id: str, workspace: str, base_branch: str,
        runs_in_sandbox = obj.str("execution_target")?.as_deref() == Some(MANAGED_SANDBOX),
        project_id: str,
    }}
}

const MANAGED_SANDBOX: &str = "managed_sandbox";

fn filled(value: Option<&String>) -> Option<&str> {
    value
        .map(|text| text.trim())
        .filter(|text| !text.is_empty())
}

const fn session_mode(continues: bool) -> &'static str {
    if continues { "continue" } else { "new" }
}

fn draft_body(draft: &AutomationDraft, saved: Option<&Automation>) -> Result<Value, SessionError> {
    let name = draft.name.trim();
    let from_session = draft.source_session_id.is_some()
        || saved.is_some_and(|saved| saved.source_session_id.is_some());
    let runs_workflow = matches!(&draft.workflow, Some(AutomationWorkflowChange::Run { id, .. }) if !id.trim().is_empty());
    if name.is_empty()
        || (draft.prompt.trim().is_empty() && !from_session && !runs_workflow)
        || draft.agent_id.is_empty()
    {
        return Err(bad_request(
            "Give the automation a name, a prompt and an agent.",
        ));
    }
    let max_cost = parse_cost_limit(&draft.max_cost_usd).map_err(bad_request)?;
    let host = filled(draft.host_id.as_ref()).filter(|_| !draft.runs_in_sandbox);
    let workspace = filled(draft.workspace.as_ref()).filter(|_| !draft.runs_in_sandbox);
    if workspace.is_some() && host.is_none() {
        return Err(bad_request("Pick a host before pinning a workspace."));
    }
    if saved.is_none() && host.is_none() && !draft.runs_in_sandbox {
        return Err(bad_request("Pick the host this automation runs on."));
    }
    let mut body = json_fields!(
        "name" => name, "timezone" => draft.timezone;
        "rrule" => saved.is_none_or(|task| !task.rrule.is_empty()).then_some(&draft.rrule),
        // The server rejects clearing a pinned host or folder, so only new pins are sent.
        "host_id" => host, "workspace" => workspace,
    );
    write_workflow_or_prompt(draft, saved, &mut body)?;
    let saved_cost = saved
        .and_then(|saved| saved.max_cost_usd.as_deref())
        .and_then(|cost| cost.parse::<f64>().ok());
    if saved.is_none() {
        if let Some(cost) = max_cost {
            body.insert("max_cost_usd".into(), json!(cost));
        }
    } else if max_cost != saved_cost {
        // `null` removes the limit for future runs.
        body.insert("max_cost_usd".into(), json!(max_cost));
    }
    if let Some(services) = &draft.mcp_services {
        let unchanged = saved.is_some_and(|saved| {
            saved.mcp_services.len() == services.len()
                && services
                    .iter()
                    .all(|service| saved.mcp_services.contains(service))
        });
        if !unchanged && (saved.is_some() || !services.is_empty()) {
            body.insert("mcp_services".into(), json!(services));
        }
    }
    // A worktree needs a repository folder on a host; an edit sends a change, `null` clearing it.
    let base_branch = filled(draft.base_branch.as_ref()).filter(|_| workspace.is_some());
    if base_branch != saved.and_then(|saved| saved.base_branch.as_deref()) {
        body.insert("base_branch".into(), json!(base_branch));
    }
    match saved {
        None => create_fields(draft, &mut body),
        Some(saved) => edit_fields(draft, saved, &mut body),
    }
    Ok(Value::Object(body))
}

fn write_workflow_or_prompt(
    draft: &AutomationDraft,
    saved: Option<&Automation>,
    body: &mut Map<String, Value>,
) -> Result<(), SessionError> {
    match &draft.workflow {
        Some(AutomationWorkflowChange::Run { id, details }) => {
            if id.trim().is_empty() {
                return Err(bad_request("Pick a saved workflow."));
            }
            let details = details.trim();
            if saved.is_none_or(|task| {
                task.workflow_id.as_deref() != Some(id.as_str())
                    || task.workflow_details.as_deref().unwrap_or_default() != details
            }) {
                body.insert("workflow_id".into(), json!(id));
                body.insert("workflow_details".into(), json!(details));
            }
            return Ok(());
        }
        Some(AutomationWorkflowChange::Clear)
            if saved.and_then(|task| task.workflow_id.as_ref()).is_some() =>
        {
            body.insert("workflow_id".into(), Value::Null);
        }
        _ => {}
    }
    // A rendered template prompt is sent as it is; a typed one trimmed. An edit leaves an
    // unchanged prompt out, so the server doesn't re-check one it already holds.
    let prompt = if is_trigger_prompt(&draft.prompt) {
        draft.prompt.as_str()
    } else {
        draft.prompt.trim()
    };
    if saved.is_none_or(|saved| saved.prompt != prompt && saved.prompt.trim() != prompt) {
        body.insert("prompt".into(), json!(prompt));
    }
    Ok(())
}

fn create_fields(draft: &AutomationDraft, body: &mut Map<String, Value>) {
    body.extend(json_fields!(
        "agent_id" => draft.agent_id;
        "session_mode" => draft.continues_session.map(session_mode),
        "execution_target" => draft.runs_in_sandbox.then_some(MANAGED_SANDBOX),
        "project_id" => filled(draft.project_id.as_ref()),
        "source_session_id" => filled(draft.source_session_id.as_ref()),
    ));
    if draft.sends_overrides {
        for (key, value) in overrides(draft) {
            if let Some(value) = value {
                body.insert(key.into(), json!(value));
            }
        }
    }
}

fn edit_fields(draft: &AutomationDraft, saved: &Automation, body: &mut Map<String, Value>) {
    // Sending the unchanged agent is a server no-op; leaving it out keeps the edit honest.
    if draft.agent_id != saved.agent_id {
        body.insert("agent_id".into(), json!(draft.agent_id));
    }
    if let Some(continues) = draft.continues_session
        && continues != saved.continues_session
    {
        body.insert("session_mode".into(), json!(session_mode(continues)));
    }
    if draft.runs_in_sandbox != saved.runs_in_sandbox {
        let target = if draft.runs_in_sandbox {
            MANAGED_SANDBOX
        } else {
            "connected_host"
        };
        body.insert("execution_target".into(), json!(target));
    }
    let project = filled(draft.project_id.as_ref());
    if project != saved.project_id.as_deref() {
        body.insert("project_id".into(), json!(project));
    }
    // Each override is sent, `null` clearing it, so Default really means the agent's.
    if draft.sends_overrides {
        for (key, value) in overrides(draft) {
            body.insert(key.into(), json!(value));
        }
    }
    let continues = draft.continues_session.unwrap_or(saved.continues_session);
    if continues && draft.start_new_session && saved.session_id.is_some() {
        body.insert("session_id".into(), Value::Null);
    }
}

fn overrides(draft: &AutomationDraft) -> [(&'static str, Option<&str>); 3] {
    [
        ("model_override", filled(draft.model_override.as_ref())),
        ("reasoning_effort", filled(draft.reasoning_effort.as_ref())),
        ("permission_mode", filled(draft.permission_mode.as_ref())),
    ]
}

fn run_from(value: &Value) -> Result<AutomationRun, String> {
    let obj = Obj::of(value, "a run")?;
    let status = AutomationRunStatus::from_wire(&obj.req_str("status")?);
    let (fired_at, finished_at) = (opt_i64(obj.0, "fired_at")?, opt_i64(obj.0, "finished_at")?);
    let session_id = obj.str("conversation_id")?;
    let error_code = obj.str("error_code")?;
    let failure = matches!(
        status,
        AutomationRunStatus::Failed
            | AutomationRunStatus::Skipped
            | AutomationRunStatus::Incomplete
    )
    .then(|| describe_run_failure(error_code.as_deref(), &status));
    let error_detail = obj
        .str("error_detail")?
        .filter(|detail| failure.is_some() && !detail.trim().is_empty());
    let (failure_stage, failure_reason) = match failure {
        Some((stage, reason)) => (stage.map(str::to_owned), Some(reason.to_owned())),
        None => (None, None),
    };
    let (updated_at, last_seen) = (
        opt_i64(obj.0, "conversation_updated_at")?,
        opt_i64(obj.0, "viewer_last_seen")?,
    );
    let session_status = obj.str("conversation_status")?;
    let unread = session_id.is_some()
        && updated_at.is_some()
        && (obj.bool("viewer_unread")?
            || (session_status.as_deref().is_some_and(|s| s != "running")
                && last_seen
                    .zip(updated_at)
                    .is_some_and(|(seen, updated)| updated > seen)));
    decode_obj! { obj => AutomationRun {
        id: req_str,
        started_at = fired_at.or(opt_i64(obj.0, "scheduled_at")?).unwrap_or_default(),
        duration = fired_at.zip(finished_at).and_then(|(f, end)| format_run_duration(f, end)),
        session_cost = obj.opt_f64("session_cost_usd")?.map(|c| format!("Session cost {}", format_cost_usd(c))),
        needs_approval = obj.u64("conversation_pending_approvals")? > 0 && session_id.is_some(),
        session_running = status == AutomationRunStatus::Succeeded && session_id.is_some() && session_status.as_deref() == Some("running"),
        = error_detail, = session_id, = failure_stage, = failure_reason, = unread, = status,
    }}
}

/// A run's length as the history shows it: `3s`, `1m 42s`, `2h 5m`; `None` when it ended before it started.
#[must_use]
pub fn format_run_duration(fired_at: i64, finished_at: i64) -> Option<String> {
    let seconds = finished_at
        .checked_sub(fired_at)
        .filter(|&span| span >= 0)?;
    let total = seconds.max(1);
    let (hours, minutes, rest) = (total / 3600, total % 3600 / 60, total % 60);
    Some(match (hours, minutes, rest) {
        (0, 0, seconds) => format!("{seconds}s"),
        (0, minutes, 0) => format!("{minutes}m"),
        (0, minutes, seconds) => format!("{minutes}m {seconds}s"),
        (hours, 0, _) => format!("{hours}h"),
        (hours, minutes, _) => format!("{hours}h {minutes}m"),
    })
}

/// Where a run stopped and why, from its `error_code` (`web/src/lib/scheduleText.ts`).
#[must_use]
pub fn describe_run_failure(
    error_code: Option<&str>,
    status: &AutomationRunStatus,
) -> (Option<&'static str>, &'static str) {
    const FIX: &str = "No host or workspace is set. Edit the automation to fix it.";
    str_table! { error_code.unwrap_or_default();
        "owner_deleted" => ("Owner", "The owner's account was removed."),
        "owner_identity_unavailable" => ("Owner", "Couldn't act as the owner. A recurring automation tries again at its next run."),
        "permission_harness_unresolved" => ("Permissions", "Couldn't load the agent's permission settings. Restore access to the agent and retry."),
        "permission_mode_unsupported" => ("Permissions", "The saved permission isn't supported by this agent. Edit the automation to change or clear it."),
        "reauthorization_required" => ("Owner", "The owner's authorization for this automation is no longer valid."),
        "invalid_input" => ("Settings", "The agent, model or workspace is invalid. Edit the automation to fix it."),
        "not_found" => ("Settings", "The agent or workspace no longer exists. Edit the automation to fix it."),
        "forbidden" => ("Settings", "You no longer have access to the agent or workspace."),
        "missing_host_id" | "missing_workspace" | "missing_execution_input" => ("Settings", FIX),
        "unsupported_target" => ("Settings", "This target can't run automatically."),
        "no_online_host" => ("Host", "None of your hosts was online."),
        "host_offline" => ("Host", "The host was offline."),
        "host_not_found" => ("Host", "The host no longer exists."),
        "host_not_owned" => ("Host", "The host isn't yours."),
        "host_authority_revoked" => ("Host", "The host was registered by another account."),
        "host_registry_unavailable" => ("Host", "The server couldn't look up hosts."),
        "existing_sandbox_not_allowed" => ("Host", "Automations can't use an existing sandbox. Choose a new sandbox for each run."),
        "default_workspace_unresolved" => ("Host", "Couldn't find the host's home directory."),
        "managed_sandbox_unavailable" => ("Sandbox", "This server has no sandboxes."),
        "session_create_failed" => ("Session", "Couldn't create the session."),
        "owner_grant_failed" => ("Session", "Couldn't give the owner access to the session."),
        "sandbox_create_failed" => ("Sandbox", "Couldn't create the sandbox."),
        "sandbox_registration_timeout" => ("Sandbox", "The sandbox didn't connect in time."),
        "runner_start_failed" => ("Runner", "The agent didn't start."),
        "launch_failed" => ("Launch", "The agent session failed to launch."),
        "startup_expired" => ("Startup", "The run stopped before the agent started."),
        "incomplete" => ("Running", "The agent stopped reporting before the run finished."),
    }
    .map_or_else(
        || (None, if *status == AutomationRunStatus::Skipped { "Run skipped." } else { "Run failed." }),
        |(stage, reason)| (Some(stage), reason),
    )
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct AutomationGrant => "Read grant on an automation or workflow." {
        pub user_id: String, pub display_name: String,
    }
}

const LEVEL_READ: u8 = 1;
const MAX_GRANT_PAGES: usize = 10;
const SHARED_PAGE_SIZE: u32 = 50;
const RUN_PULL_REQUEST_PAGE_SIZE: u32 = 50;
const RUN_PULL_REQUEST_PAGES: usize = 2;

fn task_path(id: &str, suffix: &str) -> Result<String, SessionError> {
    resource_path("/v1/scheduled-tasks", id, suffix)
}

fn grant_from(value: &Value) -> Result<AutomationGrant, String> {
    let obj = Obj::of(value, "permission")?;
    let user_id = obj.req_str("user_id")?;
    Ok(AutomationGrant {
        display_name: obj
            .trimmed("display_name")?
            .unwrap_or_else(|| user_id.clone()),
        user_id,
    })
}

fn run_pull_request_from(value: &Value) -> Result<RunPullRequest, String> {
    use super::pull_requests::PullRequestStatus as S;
    let obj = Obj::of(value, "a pull request")?;
    let status = match S::of(obj.str("state")?.as_deref(), obj.bool("is_draft")?) {
        S::Open => RunPullRequestStatus::Open,
        S::Draft => RunPullRequestStatus::Draft,
        S::Merged => RunPullRequestStatus::Merged,
        S::Closed => RunPullRequestStatus::Closed,
        S::Unknown => RunPullRequestStatus::Unknown,
    };
    let prefix = obj
        .nested("provider_display", "number_prefix")?
        .unwrap_or_else(|| "#".to_owned());
    decode_obj! { obj => RunPullRequest {
        url: req_str, repository: str_or, number = format!("{prefix}{}", obj.req_u64("number")?),
        title: trimmed, = status,
        created_by_run = obj.str("relationship")?.as_deref() == Some("created"),
    }}
}

fn run_pull_requests_from(value: &Value) -> Result<RunPullRequests, String> {
    let obj = Obj::of(value, "a run's pull requests")?;
    Ok(RunPullRequests {
        run_id: obj.req_str("run_id")?,
        pull_requests: obj.list("pull_requests", run_pull_request_from)?,
    })
}

impl<T: HttpTransport> ClientCore<T> {
    /// Which top-level pages the server offers (`GET /v1/info`).
    pub async fn server_pages(&self) -> Result<ServerPages, SessionError> {
        self.server_pages_and_branding()
            .await
            .map(|(pages, _)| pages)
    }

    /// [`Self::server_pages`] with the operator's branding from the same `/v1/info` read.
    pub async fn server_pages_and_branding(
        &self,
    ) -> Result<(ServerPages, Option<crate::branding::Branding>), SessionError> {
        let (epoch, read) = {
            let mut state = super::lock(&self.state);
            state.server_pages_reads = state.server_pages_reads.wrapping_add(1);
            (state.epoch, state.server_pages_reads)
        };
        let info = dispatch!(
            self,
            self.server_info(super::requests::InfoReadMode::Refresh)
                .await
        )?;
        let pages = ServerPages::from_value(&info).map_err(malformed("/v1/info"))?;
        let mut state = super::lock(&self.state);
        if state.epoch != epoch {
            return Err(SessionError::NotConnected);
        }
        if state.server_pages_reads == read {
            let server = state.connected.as_mut().ok_or(SessionError::NotConnected)?;
            server.queue_message_event = crate::auth::mode::ServerInfo::session_event_types(&info)
                .any(|kind| kind == "queue_message");
        }
        Ok((pages, crate::branding::Branding::from_info(&info)))
    }

    /// The caller's automations (`GET /v1/scheduled-tasks`), in the server's order.
    pub async fn automations(&self) -> Result<Vec<Automation>, SessionError> {
        self.get_list(
            "/v1/scheduled-tasks",
            &[],
            "scheduled_tasks",
            automation_from,
        )
        .await
    }

    /// Creates an automation (`POST /v1/scheduled-tasks`).
    pub async fn create_automation(
        &self,
        draft: &AutomationDraft,
    ) -> Result<Automation, SessionError> {
        self.write_decoded(
            "POST",
            "/v1/scheduled-tasks",
            &draft_body(draft, None)?,
            automation_from,
        )
        .await
    }

    /// Saves the edits of `saved` (`PATCH /v1/scheduled-tasks/{id}`), sending only what changed.
    pub async fn update_automation(
        &self,
        saved: &Automation,
        draft: &AutomationDraft,
    ) -> Result<Automation, SessionError> {
        self.patch_automation(&saved.id, &draft_body(draft, Some(saved))?)
            .await
    }

    /// An automation's runs, newest first (`GET /v1/scheduled-tasks/{id}/runs`).
    pub async fn automation_runs(&self, id: &str) -> Result<Vec<AutomationRun>, SessionError> {
        self.get_list(&task_path(id, "/runs")?, &[], "runs", run_from)
            .await
    }

    /// Pauses or resumes an automation.
    pub async fn set_automation_paused(
        &self,
        id: &str,
        paused: bool,
    ) -> Result<Automation, SessionError> {
        let body = json!({"state": if paused { "paused" } else { "active" }});
        self.patch_automation(id, &body).await
    }

    async fn patch_automation(&self, id: &str, body: &Value) -> Result<Automation, SessionError> {
        self.write_decoded("PATCH", &task_path(id, "")?, body, automation_from)
            .await
    }

    /// Starts a run now (`POST /v1/scheduled-tasks/{id}/run`); the session appears in the list.
    pub async fn run_automation(&self, id: &str) -> Result<(), SessionError> {
        self.start_automation_run(id).await.map(|_| ())
    }

    /// Starts a run now and returns its id (`run_id`), which the history then highlights; `None` from servers that don't say.
    pub async fn start_automation_run(&self, id: &str) -> Result<Option<String>, SessionError> {
        let path = task_path(id, "/run")?;
        let response = dispatch!(
            self,
            self.write(self.prepare("POST", &path, &[], None)?).await
        )?;
        Ok(serde_json::from_slice::<Value>(&response.body)
            .ok()
            .and_then(|body| body.get("run_id")?.as_str().map(str::to_owned))
            .filter(|run| !run.is_empty()))
    }

    /// Deletes an automation; sessions it started stay.
    pub async fn delete_automation(&self, id: &str) -> Result<(), SessionError> {
        self.delete(&task_path(id, "")?).await
    }

    /// Copies `automation` under a new id, named "<name> (copy)", with its settings and schedule and none of its runs (`POST /v1/scheduled-tasks/{id}/clone`, where `automation_clone`).
    pub async fn clone_automation(
        &self,
        automation: &Automation,
    ) -> Result<Automation, SessionError> {
        let body = filled(automation.host_id.as_ref())
            .map_or_else(|| json!({}), |host| json!({"host_id": host}));
        self.write_decoded(
            "POST",
            &task_path(&automation.id, "/clone")?,
            &body,
            automation_from,
        )
        .await
    }

    /// Records `timezone` (IANA) as the zone the caller's agent-created automations run in (`PUT /v1/scheduled-tasks/default-timezone`, where `automation_default_timezone`).
    pub async fn report_automation_timezone(&self, timezone: &str) -> Result<(), SessionError> {
        let zone = timezone.trim();
        if zone.is_empty() {
            return Err(bad_request("This device reports no time zone."));
        }
        self.write_empty(
            "PUT",
            "/v1/scheduled-tasks/default-timezone",
            Some(&json!({"timezone": zone})),
        )
        .await
    }

    /// Deletes the automation that runs from a session about to be deleted (the web's `useDeleteSourceAutomations`); one already gone counts as deleted.
    pub async fn delete_source_automation(&self, id: &str) -> Result<(), SessionError> {
        match self.delete_automation(id).await {
            Err(SessionError::Rejected { status: 404, .. }) => Ok(()),
            other => other,
        }
    }

    /// One page of the automations other users shared with the caller (`GET /v1/scheduled-tasks/shared`), after `after`'s cursor.
    pub async fn shared_automations(
        &self,
        after: Option<&str>,
    ) -> Result<SharedAutomationsPage, SessionError> {
        let path = "/v1/scheduled-tasks/shared";
        self.get_decoded(path, &cursor_query(SHARED_PAGE_SIZE, after), |value| {
            let obj = Obj::of(value, path)?;
            let automations = obj
                .list("scheduled_tasks", automation_from)?
                .into_iter()
                .map(|automation| Automation {
                    shared_with_me: true,
                    ..automation
                })
                .collect();
            Ok(SharedAutomationsPage {
                automations,
                next_cursor: obj.str("next_cursor")?,
            })
        })
        .await
    }

    /// The PRs the newest runs of `id` created or worked on (`GET /v1/scheduled-tasks/{id}/run-pull-requests`), two pages of 50 runs at most.
    pub async fn automation_run_pull_requests(
        &self,
        id: &str,
    ) -> Result<Vec<RunPullRequests>, SessionError> {
        dispatched!(self, {
            let path = task_path(id, "/run-pull-requests")?;
            let query = [("limit", RUN_PULL_REQUEST_PAGE_SIZE.to_string())];
            let err = malformed(&path);
            self.collect_pages(&path, &query, RUN_PULL_REQUEST_PAGES, |value, after| {
                let obj = Obj::of(value, &path).map_err(&err)?;
                let rows = obj.list("runs", run_pull_requests_from).map_err(&err)?;
                let next = obj
                    .str("next_cursor")
                    .map_err(&err)?
                    .filter(|cursor| after != Some(cursor.as_str()));
                Ok((rows, next))
            })
            .await
        })
    }

    /// Everyone automation `id` is shared with (`GET /v1/scheduled-tasks/{id}/permissions`), following `next_cursor`; only its owner may list them.
    pub async fn automation_grants(&self, id: &str) -> Result<Vec<AutomationGrant>, SessionError> {
        dispatch!(
            self,
            self.read_grants(&task_path(id, "/permissions")?).await
        )
    }

    pub(super) async fn read_grants(
        &self,
        path: &str,
    ) -> Result<Vec<AutomationGrant>, SessionError> {
        let err = malformed(path);
        self.collect_pages(path, &[], MAX_GRANT_PAGES, |value, _| {
            let obj = Obj::of(value, path).map_err(&err)?;
            let mut grants = Vec::new();
            for row in obj.req_arr("permissions").map_err(&err)? {
                let level = Obj::of(row, "permission")
                    .and_then(|g| g.opt_u64("level"))
                    .map_err(&err)?;
                if level.is_none_or(|level| level < 4) {
                    grants.push(grant_from(row).map_err(&err)?);
                }
            }
            Ok((grants, obj.str("next_cursor").map_err(&err)?))
        })
        .await
    }

    /// Shares automation `id` with `user_id` at read access, as the web's dialog does; its runs' sessions follow.
    pub async fn grant_automation_access(
        &self,
        id: &str,
        user_id: &str,
    ) -> Result<(), SessionError> {
        dispatch!(
            self,
            self.grant_read_access(&task_path(id, "/permissions")?, user_id)
                .await
        )
    }

    pub(super) async fn grant_read_access(
        &self,
        path: &str,
        user_id: &str,
    ) -> Result<(), SessionError> {
        let user_id = super::share::grantee_id(user_id)?;
        self.write_json(
            "PUT",
            path,
            &json!({"user_id": user_id, "level": LEVEL_READ}),
        )
        .await
        .map(drop)
    }

    /// Stops sharing automation `id` with `user_id`.
    pub async fn revoke_automation_access(
        &self,
        id: &str,
        user_id: &str,
    ) -> Result<(), SessionError> {
        dispatch!(
            self,
            self.revoke_access(&task_path(id, "/permissions")?, user_id)
                .await
        )
    }

    pub(super) async fn revoke_access(
        &self,
        path: &str,
        user_id: &str,
    ) -> Result<(), SessionError> {
        let user_id = super::share::grantee_id(user_id)?;
        self.write(self.prepare("DELETE", &format!("{path}/{user_id}"), &[], None)?)
            .await
            .map(drop)
    }

    /// The hosts that deliver long session messages (`long_session_messages_supported` in `GET /v1/hosts`), so a trigger polling there gets the full budget.
    pub async fn long_message_hosts(&self) -> Result<Vec<String>, SessionError> {
        let rows = dispatch!(self, self.host_rows().await)?;
        let bad = malformed("/v1/hosts");
        let mut hosts = Vec::new();
        for row in &rows {
            let obj = Obj::of(row, "host").map_err(&bad)?;
            if obj.bool("long_session_messages_supported").map_err(&bad)? {
                hosts.push(obj.req_str("host_id").map_err(&bad)?);
            }
        }
        Ok(hosts)
    }
}

#[cfg(test)]
#[path = "automations_tests.rs"]
mod tests;
