//! Server capability flags (`/v1/info`) and minimal automation hooks used by native chrome.
use super::SessionError;
use super::json::Obj;
use super::requests::{bad_request, malformed, resource_path};
use crate::macros::table;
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
pub const SHARING_OFF_REASON: &str = "Sharing has been disabled for this Omnigent server.";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
pub struct UiFeatureDefaults([Option<bool>; UI_FEATURE_NAMES.len()]);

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
}

fns! {
    pub(super) fn has_connection(info: &Map<String, Value>, name: &str) -> Result<bool, String> =>
        Ok(Obj(info).opt_arr("enabled_connections")?.is_some_and(|c| c.iter().any(|e| e.as_str() == Some(name))));
    #[must_use] pub const fn sharing_disabled_reason(sharing_disabled: bool) -> Option<&'static str> =>
        if sharing_disabled { Some(SHARING_OFF_REASON) } else { None };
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
    pub async fn report_automation_timezone(&self, timezone: &str) -> () => {
        let zone = timezone.trim();
        if zone.is_empty() { return Err(bad_request("This device reports no time zone.")); }
        self.write_empty("PUT", "/v1/scheduled-tasks/default-timezone", Some(&json!({"timezone": zone}))).await
    };
    pub async fn delete_source_automation(&self, id: &str) -> () => {
        let path = resource_path("/v1/scheduled-tasks", id, "")?;
        match self.write_empty("DELETE", &path, None).await {
            Err(SessionError::Rejected { status: 404, .. }) => Ok(()),
            other => other,
        }
    };
}

#[cfg(test)]
#[path = "automations_tests.rs"]
mod tests;
