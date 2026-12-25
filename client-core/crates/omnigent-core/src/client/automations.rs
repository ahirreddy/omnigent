//! The caller's automations (scheduled tasks): `/v1/scheduled-tasks`.
use super::SessionError;
use super::json::Obj;
use super::requests::{bad_request, cursor_query, malformed, resource_path};
use crate::automation_triggers::is_trigger_prompt;
use crate::macros::{enum_table, str_table, table};
use crate::schedule::{describe_schedule_in, parse_iso8601};
use crate::session_families::{SiblingDestinations, sibling_sessions_enabled};
use serde_json::{Map, Value, json};

const UI_FEATURE_NAMES: [&str; 11] = table!(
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
    "import_review"
);
const MANAGED_SANDBOX: &str = "managed_sandbox";
const LEVEL_READ: u8 = 1;
const MAX_GRANT_PAGES: usize = 10;
const SHARED_PAGE_SIZE: u32 = 50;
const RUN_PULL_REQUEST_PAGE_SIZE: u32 = 50;
const RUN_PULL_REQUEST_PAGES: usize = 2;
pub const SHARING_OFF_REASON: &str = "Sharing has been disabled for this Omnigent server.";
pub const LEGACY_AUTOMATION_SHARE_REASON: &str =
    "This is a legacy automation. Clone it, then share the copy.";
pub const LEGACY_AUTOMATION_RECREATE_REASON: &str =
    "This is a legacy automation. Recreate it to share it.";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
pub struct UiFeatureDefaults([Option<bool>; UI_FEATURE_NAMES.len()]);
client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AutomationState { Active, Paused, Unknown { value: String } }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AutomationWorkflowChange { Run { id: String, details: String }, Clear }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AutomationRunStatus { Scheduled, Starting, Running, Succeeded, Failed, Skipped, Incomplete, Unknown { value: String } }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum RunPullRequestStatus { Open, Draft, Merged, Closed, Unknown }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AutomationFilter { All, Active, Paused }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AutomationSort { #[default] NextRun, Name }
}
enum_table! {
    impl RunPullRequestStatus;
    const ALL: [Self; 5];
    #[must_use] pub const fn word;
    #[must_use] pub const fn label;
    { Open => ("open", "Open"), Draft => ("draft", "Draft"), Merged => ("merged", "Merged"), Closed => ("closed", "Closed without merging"), Unknown => ("unknown", "Status unknown") }
}
client_records! {
    [Clone, Copy, PartialEq, Eq, Hash, Default] pub struct ServerPages {
        ui_feature_defaults: UiFeatureDefaults,
        automations: bool, automation_session_modes: bool, usage: bool,
        archive_worktree_cleanup: bool, sharing: bool, sharing_disabled: bool,
        gadgets: bool, gadget_shared_list: bool, gadget_shared_from_opened: bool,
        canvas: bool, automations_v2: bool, automation_projects: bool,
        managed_sandboxes: bool, automation_triggers: bool, sibling_sessions: bool,
        session_nest_moves: bool, sibling_destinations: SiblingDestinations,
        inbox_items: bool, inbox_mark_all_read: bool, automation_inbox: bool,
        advisor: bool, public_sharing: bool, sharing_read_only: bool,
        sharing_restricted: bool, public_edit: bool, project_repository_creation: bool,
        project_kanban: bool, session_overview: bool, import_review: bool,
        floating_composer: bool, splittable_terminal_view: bool, automation_subhour: bool,
        automation_subhour_new_sandbox: bool, automation_trigger_headers: bool,
        automation_trigger_poll_minutes: u32, session_message_max_chars: u32,
        automation_mcp_services: bool, automation_source_sessions: bool,
        automation_sharing: bool, automation_shared_with_me: bool, automation_clone: bool,
        automation_default_timezone: bool, automation_run_pull_requests: bool,
        automation_harness_settings: bool, automation_approval_skipping_modes: bool,
        session_create_permission_modes: bool, workflows: bool, workflow_sharing: bool,
        session_create_workflow_id: bool, scheduled_task_workflow_id: bool,
        session_mute: bool, project_mute: bool, session_grids: bool, sidebar_saved_views: bool,
    }
    uniffi pub struct Automation {
        id: String, name: String, prompt: String, ?workflow_id: Option<String>, ?workflow_details: Option<String>,
        rrule: String, schedule_text: String, agent_id: String, timezone: String,
        continues_session: bool, state: AutomationState, next_run_at: Option<i64>, last_run_at: Option<i64>,
        last_run_status: Option<String>, last_run_session_id: Option<String>, updated_at: i64,
        ?model_override: Option<String>, ?reasoning_effort: Option<String>, ?permission_mode: Option<String>,
        ?session_id: Option<String>, ?host_id: Option<String>, ?workspace: Option<String>, ?base_branch: Option<String>,
        ?runs_in_sandbox: bool, ?project_id: Option<String>, ?is_trigger: bool, ?mcp_services: Vec<String>,
        ?max_cost_usd: Option<String>, ?source_session_id: Option<String>, ?shared_with_me: bool,
        ?owner_name: String, ?(true) shareable: bool,
    }
    [Clone, PartialEq, Eq, Hash, Default] uniffi pub struct AutomationDraft {
        name: String, prompt: String, ?workflow: Option<AutomationWorkflowChange>,
        rrule: String, agent_id: String, timezone: String, continues_session: Option<bool>,
        ?host_id: Option<String>, ?workspace: Option<String>, ?base_branch: Option<String>,
        ?runs_in_sandbox: bool, ?project_id: Option<String>, ?sends_overrides: bool,
        ?model_override: Option<String>, ?reasoning_effort: Option<String>, ?permission_mode: Option<String>,
        ?start_new_session: bool, ?mcp_services: Option<Vec<String>>, ?max_cost_usd: String, ?source_session_id: Option<String>,
    }
    pub struct AutomationRun {
        id: String, status: AutomationRunStatus, started_at: i64, duration: Option<String>,
        session_id: Option<String>, failure_stage: Option<String>, failure_reason: Option<String>,
        unread: bool, session_cost: Option<String>, needs_approval: bool, error_detail: Option<String>, session_running: bool,
    }
    uniffi pub struct SharedAutomationsPage { automations: Vec<Automation>, next_cursor: Option<String> }
    pub struct RunPullRequest { url: String, repository: String, number: String, title: Option<String>, status: RunPullRequestStatus, created_by_run: bool }
    pub struct RunPullRequests { run_id: String, pull_requests: Vec<RunPullRequest> }
    uniffi pub struct AutomationGrant { user_id: String, display_name: String }
}
impl_fns! {
    UiFeatureDefaults {
        fn from_features(features: Option<&Map<String, Value>>) -> Self => Self(UI_FEATURE_NAMES.map(|n| features?.get(n)?.as_bool()));
        pub fn advertised(self) -> impl Iterator<Item = (&'static str, bool)> => UI_FEATURE_NAMES.into_iter().zip(self.0).filter_map(|(n, v)| Some((n, v?)));
    }
    ServerPages {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, "/v1/info")?;
            let features = obj.obj("features")?;
            let feature = |n: &str| features.map_or(Ok(false), |m| m.bool(n));
            let flag = |n: &str| obj.bool(n);
            let count = |n: &str| obj.opt_u64(n).map(|v| v.map(|n| u32::try_from(n).unwrap_or(u32::MAX)));
            let (session_modes, single_user, sharing_mode) = (flag("scheduled_task_session_modes")?, flag("single_user")?, obj.str("sharing_mode")?);
            let (sharing_off, sharing_restricted) = (sharing_mode.as_deref() == Some("off"), sharing_mode.as_deref() == Some("restricted_read_only"));
            let (gadgets, workflows) = (feature("gadgets")?, feature("workflows")? && flag("workflows")?);
            decode_obj! { obj => Self {
                ui_feature_defaults = UiFeatureDefaults::from_features(features.map(|f| f.0)),
                = workflows, workflow_sharing = workflows && flag("workflow_sharing")? && !single_user,
                session_create_workflow_id = workflows && flag("session_create_workflow_id")?, scheduled_task_workflow_id: bool,
                automation_subhour: bool("scheduled_task_subhour"), automation_subhour_new_sandbox: bool("scheduled_task_subhour_new_sandbox"),
                automation_trigger_headers: bool("scheduled_task_trigger_headers"),
                automation_trigger_poll_minutes = count("automation_trigger_poll_minutes")?.unwrap_or(10),
                session_message_max_chars = count("session_message_max_chars")?.unwrap_or(0),
                automation_mcp_services = flag("scheduled_task_mcp_services")? && has_connection(obj.0, "mcp")?,
                automation_source_sessions: bool("scheduled_task_source_sessions"),
                automation_sharing = flag("scheduled_task_sharing")? && !single_user,
                automation_shared_with_me = flag("scheduled_task_shared_with_me")? && !single_user,
                automation_clone: bool("scheduled_task_clone"), automation_default_timezone: bool("scheduled_task_default_timezone"),
                automation_run_pull_requests: bool("scheduled_task_run_pull_requests"),
                automation_harness_settings: bool("scheduled_task_harness_settings"),
                automation_approval_skipping_modes: bool("scheduled_task_approval_skipping_modes"),
                session_create_permission_modes: bool, automations: bool("automations_enabled"),
                automation_session_modes = session_modes, usage = feature("usage_page")?, automations_v2 = feature("automations_v2")?,
                automation_projects: bool("scheduled_task_projects"), managed_sandboxes: bool("managed_sandboxes_enabled"),
                automation_triggers = session_modes && feature("session_orchestration")?, archive_worktree_cleanup: bool,
                sharing = !single_user && !sharing_off, sharing_disabled = !single_user && sharing_off, = gadgets,
                gadget_shared_list = gadgets && (flag("gadget_shared_list")? || (flag("gadget_sharing")? && !single_user)),
                gadget_shared_from_opened = obj.opt_bool("gadget_shared_listing")? == Some(false),
                canvas = feature("canvas")?, sibling_sessions = sibling_sessions_enabled(obj.0),
                session_nest_moves: bool, sibling_destinations = SiblingDestinations::from_info(obj.0),
                inbox_items: bool("inbox_items_available"), inbox_mark_all_read: bool,
                automation_inbox: bool("scheduled_task_inbox"), advisor: bool("proactive_agent_available"),
                public_sharing = obj.opt_bool("public_sharing_enabled")? != Some(false),
                sharing_read_only = sharing_restricted || sharing_mode.as_deref() == Some("read_only"),
                = sharing_restricted, public_edit = obj.str("public_sharing_max_level")?.as_deref() == Some("edit"),
                project_repository_creation = feature("project_repository_creation")?, project_kanban = feature("project_kanban")?,
                session_overview = feature("session_overview")?, import_review = feature("import_review")?,
                session_mute: bool, project_mute: bool, session_grids = feature("grid_sessions_display_ui")?,
                sidebar_saved_views = feature("sidebar_saved_views")?, floating_composer = feature("floating_composer")?,
                splittable_terminal_view = feature("splittable_terminal_view_ui")?,
            }}
        };
    }
    Automation { #[must_use] pub fn is_paused(&self) -> bool => self.state == AutomationState::Paused; }
    AutomationRunStatus {
        fn from_wire(value: &str) -> Self => str_table! { value;
            "scheduled" => Self::Scheduled, "starting" => Self::Starting, "running" => Self::Running,
            "succeeded" => Self::Succeeded, "failed" => Self::Failed, "skipped" => Self::Skipped, "incomplete" => Self::Incomplete,
        }.unwrap_or_else(|| Self::Unknown { value: value.to_owned() });
        #[must_use] pub const fn in_flight_label(&self) -> Option<&'static str> => match self {
            Self::Scheduled => Some("Queued"), Self::Starting => Some("Starting"), Self::Running => Some("Running"), _ => None,
        };
    }
}
fns! {
    pub(super) fn has_connection(info: &Map<String, Value>, name: &str) -> Result<bool, String> =>
        Ok(Obj(info).opt_arr("enabled_connections")?.is_some_and(|c| c.iter().any(|e| e.as_str() == Some(name))));
    #[must_use] pub fn run_pull_requests_summary(pull_requests: &[RunPullRequest]) -> String => {
        if let [only] = pull_requests {
            return if only.status == RunPullRequestStatus::Unknown { format!("PR {}", only.number) }
            else { format!("PR {} {}", only.number, only.status.word()) };
        }
        let parts: Vec<String> = RunPullRequestStatus::ALL.into_iter().filter_map(|status| {
            let count = pull_requests.iter().filter(|pr| pr.status == status).count();
            (count > 0).then(|| format!("{count} {}", status.word()))
        }).collect();
        format!("PRs: {}", parts.join(", "))
    };
    #[must_use] pub const fn automation_share_disabled_reason(sharing_disabled: bool, shareable: bool, can_clone: bool) -> Option<&'static str> =>
        if sharing_disabled { Some(SHARING_OFF_REASON) } else if shareable { None }
        else if can_clone { Some(LEGACY_AUTOMATION_SHARE_REASON) } else { Some(LEGACY_AUTOMATION_RECREATE_REASON) };
    #[must_use] pub fn automation_clone_message(clone: &Automation) -> &'static str =>
        if clone.is_paused() { "Automation cloned. The copy is paused like the original." }
        else if clone.next_run_at.is_none() { "Automation cloned. Its schedule has no runs left." }
        else { "Automation cloned. Pause or delete the original so they don't both run." };
    #[must_use] pub fn automation_clone_failure(error: &SessionError) -> String => match error {
        SessionError::Rejected { status, message } if *status < 500 && !message.is_empty() => format!("Couldn\u{2019}t clone the automation: {message}"),
        SessionError::Forbidden => "Couldn\u{2019}t clone the automation: Only the automation\u{2019}s owner can clone it.".to_owned(),
        _ => "Couldn\u{2019}t clone the automation".to_owned(),
    };
    #[must_use] pub fn format_cost_usd(cost: f64) -> String => super::usage::format_cost_usd(cost);
    pub fn parse_cost_limit(text: &str) -> Result<Option<f64>, String> => {
        let text = text.trim();
        if text.is_empty() { return Ok(None); }
        text.parse::<f64>().ok().filter(|v| v.is_finite() && *v > 0.0).map(Some)
            .ok_or_else(|| "Enter a cost limit greater than zero, or leave it blank.".to_owned())
    };
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)]
    pub fn arrange_automations(automations: &[Automation], filter: AutomationFilter, sort: AutomationSort, search: &str) -> Vec<Automation> => {
        let query = search.trim().to_lowercase();
        let mut matches: Vec<_> = automations.iter()
            .filter(|a| match filter { AutomationFilter::All => true, AutomationFilter::Active => a.state == AutomationState::Active, AutomationFilter::Paused => a.is_paused() })
            .filter(|a| query.is_empty() || a.name.to_lowercase().contains(&query))
            .cloned().collect();
        if sort == AutomationSort::Name {
            matches.sort_by(|l, r| l.name.to_lowercase().cmp(&r.name.to_lowercase()).then_with(|| l.name.cmp(&r.name)));
            return matches;
        }
        matches.sort_by(|l, r| l.is_paused().cmp(&r.is_paused()).then_with(|| {
            if l.is_paused() { return std::cmp::Ordering::Equal; }
            match (l.next_run_at, r.next_run_at) {
                (Some(l), Some(r)) => l.cmp(&r), (Some(_), None) => std::cmp::Ordering::Less,
                (None, Some(_)) => std::cmp::Ordering::Greater, (None, None) => std::cmp::Ordering::Equal,
            }
        }).then_with(|| l.name.cmp(&r.name)));
        matches
    };
    fn opt_i64(object: &Map<String, Value>, key: &str) -> Result<Option<i64>, String> => match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Number(n)) => n.to_string().split('.').next().and_then(|w| w.parse().ok()).map(Some).ok_or_else(|| format!("`{key}` is not a whole-second time")),
        Some(_) => Err(format!("`{key}` is not a number")),
    };
    fn automation_from(value: &Value) -> Result<Automation, String> => {
        let obj = Obj::of(value, "an automation")?;
        let rrule = match obj.get("rrule") { Some(Value::Null) => String::new(), _ => obj.req_str("rrule")? };
        let state = match obj.req_str("state")?.as_str() {
            "active" => AutomationState::Active, "paused" => AutomationState::Paused,
            other => AutomationState::Unknown { value: other.to_owned() },
        };
        let next_run_at = obj.str("next_run_at")?.map(|t| parse_iso8601(&t).ok_or_else(|| format!("`next_run_at` {t:?} is not a date"))).transpose()?;
        let (prompt, continues_session) = (obj.str_or("prompt")?, obj.str("session_mode")?.as_deref() == Some("continue"));
        let owner_name = obj.non_empty("owner_display_name")?.or(obj.non_empty("owner_user_id")?).unwrap_or_else(|| "another user".to_owned());
        let timezone = obj.str("timezone")?.unwrap_or_else(|| "UTC".to_owned());
        decode_obj! { obj => Automation {
            id: req_str, name: req_str, is_trigger = continues_session && is_trigger_prompt(&prompt),
            workflow_id: non_empty, workflow_details: str, = prompt, schedule_text = describe_schedule_in(&rrule, Some(&timezone)),
            = rrule, agent_id: str_or, = timezone, = continues_session, mcp_services: strs,
            max_cost_usd = obj.opt_f64("max_cost_usd")?.map(|c| c.to_string()), source_session_id: str,
            shared_with_me = obj.str("viewer_role")?.as_deref() == Some("viewer"), = owner_name,
            shareable: bool_or("shareable", true), = state, = next_run_at, last_run_at = opt_i64(obj.0, "last_run_at")?,
            last_run_status: str, last_run_session_id: str("last_run_conversation_id"),
            updated_at = opt_i64(obj.0, "updated_at")?.unwrap_or_default(),
            model_override: str, reasoning_effort: str, permission_mode: str, session_id: str,
            host_id: str, workspace: str, base_branch: str,
            runs_in_sandbox = obj.str("execution_target")?.as_deref() == Some(MANAGED_SANDBOX), project_id: str,
        }}
    };
    fn filled(value: Option<&String>) -> Option<&str> => value.map(|t| t.trim()).filter(|t| !t.is_empty());
    const fn session_mode(continues: bool) -> &'static str => if continues { "continue" } else { "new" };
    fn draft_body(draft: &AutomationDraft, saved: Option<&Automation>) -> Result<Value, SessionError> => {
        let name = draft.name.trim();
        let from_session = draft.source_session_id.is_some() || saved.is_some_and(|s| s.source_session_id.is_some());
        let runs_workflow = matches!(&draft.workflow, Some(AutomationWorkflowChange::Run { id, .. }) if !id.trim().is_empty());
        if name.is_empty() || (draft.prompt.trim().is_empty() && !from_session && !runs_workflow) || draft.agent_id.is_empty() {
            return Err(bad_request("Give the automation a name, a prompt and an agent."));
        }
        let max_cost = parse_cost_limit(&draft.max_cost_usd).map_err(bad_request)?;
        let (host, workspace) = (filled(draft.host_id.as_ref()).filter(|_| !draft.runs_in_sandbox), filled(draft.workspace.as_ref()).filter(|_| !draft.runs_in_sandbox));
        if workspace.is_some() && host.is_none() { return Err(bad_request("Pick a host before pinning a workspace.")); }
        if saved.is_none() && host.is_none() && !draft.runs_in_sandbox { return Err(bad_request("Pick the host this automation runs on.")); }
        let mut body = json_fields!(
            "name" => name, "timezone" => draft.timezone;
            "rrule" => saved.is_none_or(|t| !t.rrule.is_empty()).then_some(&draft.rrule),
            "host_id" => host, "workspace" => workspace,
        );
        write_workflow_or_prompt(draft, saved, &mut body)?;
        let saved_cost = saved.and_then(|s| s.max_cost_usd.as_deref()).and_then(|c| c.parse::<f64>().ok());
        if saved.is_none() { if let Some(cost) = max_cost { body.insert("max_cost_usd".into(), json!(cost)); } }
        else if max_cost != saved_cost { body.insert("max_cost_usd".into(), json!(max_cost)); }
        if let Some(services) = &draft.mcp_services {
            let unchanged = saved.is_some_and(|s| s.mcp_services.len() == services.len() && services.iter().all(|v| s.mcp_services.contains(v)));
            if !unchanged && (saved.is_some() || !services.is_empty()) { body.insert("mcp_services".into(), json!(services)); }
        }
        let base_branch = filled(draft.base_branch.as_ref()).filter(|_| workspace.is_some());
        if base_branch != saved.and_then(|s| s.base_branch.as_deref()) { body.insert("base_branch".into(), json!(base_branch)); }
        match saved { None => create_fields(draft, &mut body), Some(saved) => edit_fields(draft, saved, &mut body) }
        Ok(Value::Object(body))
    };
    fn write_workflow_or_prompt(draft: &AutomationDraft, saved: Option<&Automation>, body: &mut Map<String, Value>) -> Result<(), SessionError> => {
        match &draft.workflow {
            Some(AutomationWorkflowChange::Run { id, details }) => {
                if id.trim().is_empty() { return Err(bad_request("Pick a saved workflow.")); }
                let details = details.trim();
                if saved.is_none_or(|t| t.workflow_id.as_deref() != Some(id.as_str()) || t.workflow_details.as_deref().unwrap_or_default() != details) {
                    body.insert("workflow_id".into(), json!(id));
                    body.insert("workflow_details".into(), json!(details));
                }
                return Ok(());
            }
            Some(AutomationWorkflowChange::Clear) if saved.and_then(|t| t.workflow_id.as_ref()).is_some() => { body.insert("workflow_id".into(), Value::Null); }
            _ => {}
        }
        let prompt = if is_trigger_prompt(&draft.prompt) { draft.prompt.as_str() } else { draft.prompt.trim() };
        if saved.is_none_or(|s| s.prompt != prompt && s.prompt.trim() != prompt) { body.insert("prompt".into(), json!(prompt)); }
        Ok(())
    };
    fn create_fields(draft: &AutomationDraft, body: &mut Map<String, Value>) => {
        body.extend(json_fields!(
            "agent_id" => draft.agent_id;
            "session_mode" => draft.continues_session.map(session_mode),
            "execution_target" => draft.runs_in_sandbox.then_some(MANAGED_SANDBOX),
            "project_id" => filled(draft.project_id.as_ref()),
            "source_session_id" => filled(draft.source_session_id.as_ref()),
        ));
        if draft.sends_overrides { for (k, v) in overrides(draft) { if let Some(v) = v { body.insert(k.into(), json!(v)); } } }
    };
    fn edit_fields(draft: &AutomationDraft, saved: &Automation, body: &mut Map<String, Value>) => {
        if draft.agent_id != saved.agent_id { body.insert("agent_id".into(), json!(draft.agent_id)); }
        if let Some(c) = draft.continues_session && c != saved.continues_session { body.insert("session_mode".into(), json!(session_mode(c))); }
        if draft.runs_in_sandbox != saved.runs_in_sandbox {
            body.insert("execution_target".into(), json!(if draft.runs_in_sandbox { MANAGED_SANDBOX } else { "connected_host" }));
        }
        let project = filled(draft.project_id.as_ref());
        if project != saved.project_id.as_deref() { body.insert("project_id".into(), json!(project)); }
        if draft.sends_overrides { for (k, v) in overrides(draft) { body.insert(k.into(), json!(v)); } }
        if draft.continues_session.unwrap_or(saved.continues_session) && draft.start_new_session && saved.session_id.is_some() {
            body.insert("session_id".into(), Value::Null);
        }
    };
    fn overrides(draft: &AutomationDraft) -> [(&'static str, Option<&str>); 3] => [
        ("model_override", filled(draft.model_override.as_ref())),
        ("reasoning_effort", filled(draft.reasoning_effort.as_ref())),
        ("permission_mode", filled(draft.permission_mode.as_ref())),
    ];
    fn run_from(value: &Value) -> Result<AutomationRun, String> => {
        let obj = Obj::of(value, "a run")?;
        let status = AutomationRunStatus::from_wire(&obj.req_str("status")?);
        let (fired_at, finished_at, session_id, error_code) = (opt_i64(obj.0, "fired_at")?, opt_i64(obj.0, "finished_at")?, obj.str("conversation_id")?, obj.str("error_code")?);
        let failure = matches!(status, AutomationRunStatus::Failed | AutomationRunStatus::Skipped | AutomationRunStatus::Incomplete)
            .then(|| describe_run_failure(error_code.as_deref(), &status));
        let error_detail = obj.str("error_detail")?.filter(|d| failure.is_some() && !d.trim().is_empty());
        let (failure_stage, failure_reason) = failure.map_or((None, None), |(s, r)| (s.map(str::to_owned), Some(r.to_owned())));
        let (updated_at, last_seen, session_status) = (opt_i64(obj.0, "conversation_updated_at")?, opt_i64(obj.0, "viewer_last_seen")?, obj.str("conversation_status")?);
        let unread = session_id.is_some() && updated_at.is_some() && (obj.bool("viewer_unread")? || (session_status.as_deref().is_some_and(|s| s != "running") && last_seen.zip(updated_at).is_some_and(|(s, u)| u > s)));
        decode_obj! { obj => AutomationRun {
            id: req_str, started_at = fired_at.or(opt_i64(obj.0, "scheduled_at")?).unwrap_or_default(),
            duration = fired_at.zip(finished_at).and_then(|(f, end)| format_run_duration(f, end)),
            session_cost = obj.opt_f64("session_cost_usd")?.map(|c| format!("Session cost {}", format_cost_usd(c))),
            needs_approval = obj.u64("conversation_pending_approvals")? > 0 && session_id.is_some(),
            session_running = status == AutomationRunStatus::Succeeded && session_id.is_some() && session_status.as_deref() == Some("running"),
            = error_detail, = session_id, = failure_stage, = failure_reason, = unread, = status,
        }}
    };
    #[must_use] pub fn format_run_duration(fired_at: i64, finished_at: i64) -> Option<String> => {
        let total = finished_at.checked_sub(fired_at).filter(|&s| s >= 0)?.max(1);
        Some(match (total / 3600, total % 3600 / 60, total % 60) {
            (0, 0, s) => format!("{s}s"), (0, m, 0) => format!("{m}m"), (0, m, s) => format!("{m}m {s}s"),
            (h, 0, _) => format!("{h}h"), (h, m, _) => format!("{h}h {m}m"),
        })
    };
    #[must_use] pub fn describe_run_failure(error_code: Option<&str>, status: &AutomationRunStatus) -> (Option<&'static str>, &'static str) => {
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
        }.map_or_else(|| (None, if *status == AutomationRunStatus::Skipped { "Run skipped." } else { "Run failed." }), |(s, r)| (Some(s), r))
    };
    fn task_path(id: &str, suffix: &str) -> Result<String, SessionError> => resource_path("/v1/scheduled-tasks", id, suffix);
    fn grant_from(value: &Value) -> Result<AutomationGrant, String> => {
        let obj = Obj::of(value, "permission")?;
        let user_id = obj.req_str("user_id")?;
        Ok(AutomationGrant { display_name: obj.trimmed("display_name")?.unwrap_or_else(|| user_id.clone()), user_id })
    };
    fn run_pull_request_from(value: &Value) -> Result<RunPullRequest, String> => {
        use super::pull_requests::PullRequestStatus as S;
        let obj = Obj::of(value, "a pull request")?;
        let status = match S::of(obj.str("state")?.as_deref(), obj.bool("is_draft")?) {
            S::Open => RunPullRequestStatus::Open, S::Draft => RunPullRequestStatus::Draft,
            S::Merged => RunPullRequestStatus::Merged, S::Closed => RunPullRequestStatus::Closed, S::Unknown => RunPullRequestStatus::Unknown,
        };
        let prefix = obj.nested("provider_display", "number_prefix")?.unwrap_or_else(|| "#".to_owned());
        decode_obj! { obj => RunPullRequest {
            url: req_str, repository: str_or, number = format!("{prefix}{}", obj.req_u64("number")?),
            title: trimmed, = status, created_by_run = obj.str("relationship")?.as_deref() == Some("created"),
        }}
    };
    fn run_pull_requests_from(value: &Value) -> Result<RunPullRequests, String> => {
        let obj = Obj::of(value, "a run's pull requests")?;
        Ok(RunPullRequests { run_id: obj.req_str("run_id")?, pull_requests: obj.list("pull_requests", run_pull_request_from)? })
    };
}
client_methods! {
    pub async fn server_pages(&self) -> ServerPages => self.server_pages_and_branding().await.map(|(p, _)| p);
    pub async fn server_pages_and_branding(&self) -> (ServerPages, Option<crate::branding::Branding>) => {
        let (epoch, read) = {
            let mut state = super::lock(&self.state);
            state.server_pages_reads = state.server_pages_reads.wrapping_add(1);
            (state.epoch, state.server_pages_reads)
        };
        let info = dispatch!(self, self.server_info(super::requests::InfoReadMode::Refresh).await)?;
        let pages = ServerPages::from_value(&info).map_err(malformed("/v1/info"))?;
        let mut state = super::lock(&self.state);
        if state.epoch != epoch { return Err(SessionError::NotConnected); }
        if state.server_pages_reads == read {
            let server = state.connected.as_mut().ok_or(SessionError::NotConnected)?;
            server.queue_message_event = crate::auth::mode::ServerInfo::session_event_types(&info).any(|k| k == "queue_message");
        }
        Ok((pages, crate::branding::Branding::from_info(&info)))
    };
    pub get_list automations(&self) -> Automation => ("/v1/scheduled-tasks", &[], "scheduled_tasks", automation_from);
    pub write_dec create_automation(&self, draft: &AutomationDraft) -> Automation => ("POST", "/v1/scheduled-tasks", &draft_body(draft, None)?, automation_from);
    pub async fn update_automation(&self, saved: &Automation, draft: &AutomationDraft) -> Automation => self.patch_automation(&saved.id, &draft_body(draft, Some(saved))?).await;
    pub get_list automation_runs(&self, id: &str) -> AutomationRun => (&task_path(id, "/runs")?, &[], "runs", run_from);
    pub async fn set_automation_paused(&self, id: &str, paused: bool) -> Automation =>
        self.patch_automation(id, &json!({"state": if paused { "paused" } else { "active" }})).await;
    write_dec patch_automation(&self, id: &str, body: &Value) -> Automation => ("PATCH", &task_path(id, "")?, body, automation_from);
    pub async fn run_automation(&self, id: &str) -> () => self.start_automation_run(id).await.map(|_| ());
    pub async fn start_automation_run(&self, id: &str) -> Option<String> => {
        let response = dispatch!(self, self.write(self.prepare("POST", &task_path(id, "/run")?, &[], None)?).await)?;
        Ok(serde_json::from_slice::<Value>(&response.body).ok().and_then(|b| b.get("run_id")?.as_str().map(str::to_owned)).filter(|r| !r.is_empty()))
    };
    pub delete delete_automation(&self, id: &str) => &task_path(id, "")?;
    pub write_dec clone_automation(&self, automation: &Automation) -> Automation => (
        "POST", &task_path(&automation.id, "/clone")?,
        &filled(automation.host_id.as_ref()).map_or_else(|| json!({}), |h| json!({"host_id": h})), automation_from,
    );
    pub async fn report_automation_timezone(&self, timezone: &str) -> () => {
        let zone = timezone.trim();
        if zone.is_empty() { return Err(bad_request("This device reports no time zone.")); }
        self.write_empty("PUT", "/v1/scheduled-tasks/default-timezone", Some(&json!({"timezone": zone}))).await
    };
    pub async fn delete_source_automation(&self, id: &str) -> () => match self.delete_automation(id).await {
        Err(SessionError::Rejected { status: 404, .. }) => Ok(()),
        other => other,
    };
    pub async fn shared_automations(&self, after: Option<&str>) -> SharedAutomationsPage => {
        const PATH: &str = "/v1/scheduled-tasks/shared";
        self.get_decoded(PATH, &cursor_query(SHARED_PAGE_SIZE, after), |v| {
            let o = Obj::of(v, PATH)?;
            let automations = o.list("scheduled_tasks", automation_from)?.into_iter().map(|a| Automation { shared_with_me: true, ..a }).collect();
            Ok(SharedAutomationsPage { automations, next_cursor: o.str("next_cursor")? })
        }).await
    };
    pub dispatched automation_run_pull_requests(&self, id: &str) -> Vec<RunPullRequests> => {
        let path = task_path(id, "/run-pull-requests")?;
        let err = malformed(&path);
        self.collect_pages(&path, &[("limit", RUN_PULL_REQUEST_PAGE_SIZE.to_string())], RUN_PULL_REQUEST_PAGES, |v, after| {
            let o = Obj::of(v, &path).map_err(&err)?;
            let rows = o.list("runs", run_pull_requests_from).map_err(&err)?;
            let next = o.str("next_cursor").map_err(&err)?.filter(|c| after != Some(c.as_str()));
            Ok((rows, next))
        }).await
    };
    pub async fn automation_grants(&self, id: &str) -> Vec<AutomationGrant> => dispatch!(self, self.read_grants(&task_path(id, "/permissions")?).await);
    pub(super) async fn read_grants(&self, path: &str) -> Vec<AutomationGrant> => {
        let err = malformed(path);
        self.collect_pages(path, &[], MAX_GRANT_PAGES, |v, _| {
            let o = Obj::of(v, path).map_err(&err)?;
            let mut grants = Vec::new();
            for row in o.req_arr("permissions").map_err(&err)? {
                if Obj::of(row, "permission").and_then(|g| g.opt_u64("level")).map_err(&err)?.is_none_or(|l| l < 4) {
                    grants.push(grant_from(row).map_err(&err)?);
                }
            }
            Ok((grants, o.str("next_cursor").map_err(&err)?))
        }).await
    };
    pub async fn grant_automation_access(&self, id: &str, user_id: &str) -> () => dispatch!(self, self.grant_read_access(&task_path(id, "/permissions")?, user_id).await);
    pub(super) async fn grant_read_access(&self, path: &str, user_id: &str) -> () =>
        self.write_json("PUT", path, &json!({"user_id": super::share::grantee_id(user_id)?, "level": LEVEL_READ})).await.map(drop);
    pub async fn revoke_automation_access(&self, id: &str, user_id: &str) -> () => dispatch!(self, self.revoke_access(&task_path(id, "/permissions")?, user_id).await);
    pub(super) async fn revoke_access(&self, path: &str, user_id: &str) -> () =>
        self.write(self.prepare("DELETE", &format!("{path}/{}", super::share::grantee_id(user_id)?), &[], None)?).await.map(drop);
    pub async fn long_message_hosts(&self) -> Vec<String> => {
        let (rows, bad, mut hosts) = (dispatch!(self, self.host_rows().await)?, malformed("/v1/hosts"), Vec::new());
        for row in &rows {
            let obj = Obj::of(row, "host").map_err(&bad)?;
            if obj.bool("long_session_messages_supported").map_err(&bad)? { hosts.push(obj.req_str("host_id").map_err(&bad)?); }
        }
        Ok(hosts)
    };
}
#[cfg(test)]
#[path = "automations_tests.rs"]
mod tests;
