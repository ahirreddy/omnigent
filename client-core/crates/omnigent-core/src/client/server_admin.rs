//! Server settings info, password changes, and MCP registry listing.

use serde_json::{Value, json};

use super::json::Obj;
use super::requests::{bad_request, decode_list_field, malformed};

const MCP_CONNECTION: &str = "mcp";
const KNOWN_PROVIDERS: [&str; 2] = ["github", "databricks"];
pub const MIN_PASSWORD_CHARS: usize = 8;

client_records! {
    [Clone, Default, PartialEq, Eq] pub struct ServerSettingsInfo {
        user_id: String, is_admin: bool, single_user: bool, accounts_enabled: bool,
        mcp_registry: bool, connections: Vec<String>, archive_worktree_cleanup: bool,
        has_login_session: bool, custom_agents: bool, session_title_instructions: bool,
        nested_agents: bool, advisor: bool, admin_view_supported: bool,
        admin_view_off: bool, workspace_hosted: bool,
    }
    [Clone, PartialEq, Eq] pub struct McpService {
        id: String, title: String, description: Option<String>, auth: String, connected: bool,
    }
}

impl_fns! {
    ServerSettingsInfo {
        #[must_use] pub const fn offers_admin_view(&self) -> bool =>
            self.admin_view_supported && self.is_admin && (self.admin_view_off || (!self.single_user && !self.workspace_hosted));
        pub fn from_values(info: &Value, me: &Value) -> Result<Self, String> => {
            let (info, me) = (Obj::of(info, "/v1/info")?, Obj::of(me, "/v1/me")?);
            let enabled = info.strs("enabled_connections")?;
            decode_obj! { info => Self {
                user_id = me.req_str("user_id")?, is_admin = me.bool("is_admin")?,
                single_user: bool, accounts_enabled: bool,
                mcp_registry = enabled.iter().any(|n| n == MCP_CONNECTION),
                connections = enabled.into_iter().filter(|n| KNOWN_PROVIDERS.contains(&n.as_str())).collect(),
                archive_worktree_cleanup: bool, has_login_session = info.non_empty("login_url")?.is_some(),
                custom_agents: bool("agent_install"), session_title_instructions: bool,
                nested_agents = crate::session_families::sibling_sessions_enabled(info.0),
                advisor: bool("proactive_agent_available"), admin_view_supported: bool("admin_view"),
                admin_view_off = false, workspace_hosted = false,
            }}
        };
    }
    McpService {
        #[must_use] pub fn accepts_token(&self) -> bool => self.auth == "bearer";
    }
}

decoders! {
    fn mcp_service_from(obj, "service") -> McpService {
        id: req_str, title: str_or, description: non_empty,
        auth = obj.str("auth")?.unwrap_or_else(|| "none".to_owned()), connected: bool,
    }
}

client_methods! {
    pub dispatched server_settings_info(&self) -> ServerSettingsInfo => {
        let info = self.server_info(super::requests::InfoReadMode::Refresh).await?;
        let me = self.get_json("/v1/me", &[]).await?;
        let mut settings = ServerSettingsInfo::from_values(&info, &me).map_err(malformed("/v1/info"))?;
        if let Some(c) = super::lock(&self.state).connection.as_ref() {
            let ep = c.endpoint();
            settings.admin_view_off = ep.admin_view_off();
            settings.workspace_hosted = ep.databricks_org_id().is_some() || ep.routes_by_host();
        }
        Ok(settings)
    };
    pub async fn change_password(&self, current: &str, new: &str) -> () => {
        if current.is_empty() { return Err(bad_request("Enter your current password.")); }
        if new.chars().count() < MIN_PASSWORD_CHARS { return Err(bad_request(format!("Use at least {MIN_PASSWORD_CHARS} characters."))); }
        self.write_empty("POST", "/auth/users/me/password", Some(&json!({"old_password": current, "new_password": new}))).await
    };
    pub dispatched mcp_services(&self) -> Vec<McpService> => {
        const PATH: &str = "/v1/mcp-registry/services";
        self.collect_pages(PATH, &[("limit", "100".to_owned())], usize::MAX, |page, _| {
            let rows = decode_list_field(page, PATH, "data", mcp_service_from)?;
            let next = page.get("next_cursor").and_then(Value::as_str).filter(|c| !c.is_empty()).map(str::to_owned);
            Ok((rows, next))
        }).await
    };
}

#[cfg(test)]
#[path = "server_admin_tests.rs"]
mod server_admin_tests;
