//! Server settings for the native Settings window, over the web `SettingsPage`'s routes.
use super::SessionError;
use super::json::Obj;
use super::requests::{
    bad_request, decode_list_field, invalid_identifier, malformed, resource_path, uncertain,
    validate_identifier,
};
use crate::creation::CreationHost;
use serde_json::{Map, Value, json};
const MCP_CONNECTION: &str = "mcp";
const KNOWN_PROVIDERS: [&str; 2] = ["github", "databricks"];
pub const MIN_PASSWORD_CHARS: usize = 8;
pub const MAX_IMPORT_LIMIT: u32 = 1000;
pub const MAX_IMPORT_SESSION_ID_CHARS: usize = 128;
client_records! {
    [Clone, Default, PartialEq, Eq] pub struct ServerSettingsInfo {
        user_id: String, is_admin: bool, single_user: bool, accounts_enabled: bool,
        mcp_registry: bool, connections: Vec<String>, archive_worktree_cleanup: bool,
        has_login_session: bool, custom_agents: bool, agent_detail: bool,
        agent_config_edit: bool, session_title_instructions: bool, nested_agents: bool,
        advisor: bool, admin_view_supported: bool, admin_view_off: bool, workspace_hosted: bool,
    }
    uniffi("ServerMemberRecord") pub struct Member {
        id: String, is_admin: bool, created_at: Option<i64>, last_login_at: Option<i64>, has_password: bool,
    }
    uniffi("DefaultPolicyRecord") pub struct DefaultPolicy {
        id: Option<String>, name: String, handler: String, enabled: bool, from_config: bool,
    }
    [Clone, Default, PartialEq, Eq] uniffi("SharingSettingsRecord") pub struct SharingSettings {
        mode: String, mode_editable: bool, mode_options: Vec<String>,
        public_sharing: bool, public_sharing_editable: bool,
        public_max_level: Option<String>, public_max_level_editable: bool, public_max_level_options: Vec<String>,
        default_public_sessions: Option<String>, default_public_sessions_editable: bool, default_public_sessions_options: Vec<String>,
        ?nested_agent_destinations: Option<String>, ?nested_agent_destinations_editable: bool, ?nested_agent_destinations_options: Vec<String>,
    }
    [Clone, Default, PartialEq, Eq] uniffi("SharingUpdateRecord") pub struct SharingUpdate {
        ?mode: Option<String>, ?public_sharing: Option<bool>, ?public_max_level: Option<String>,
        ?default_public_sessions: Option<String>, ?nested_agent_destinations: Option<String>,
    }
    [Clone, PartialEq, Eq] pub struct McpService {
        id: String, title: String, description: Option<String>, auth: String, connected: bool, tools: Vec<String>,
    }
    uniffi("ProviderConnectionRecord") pub struct ProviderConnection { provider: String, connected: bool, account: Option<String> }
    [Clone, Copy, PartialEq, Eq] pub struct ImportSource { id: &'static str, title: &'static str }
    [Clone, Default, PartialEq, Eq] uniffi("ImportResultRecord") pub struct ImportResult {
        imported: u64, already_imported: u64, failed: u64, failures: Vec<String>,
    }
}
const fn import_source(id: &'static str, title: &'static str) -> ImportSource {
    ImportSource { id, title }
}
pub const IMPORT_SOURCES: [ImportSource; 8] = crate::macros::table!(
    import_source("all", "All harnesses"),
    import_source("claude", "Claude Code"),
    import_source("codex", "Codex"),
    import_source("kimi", "Kimi"),
    import_source("kiro", "Kiro"),
    import_source("opencode", "OpenCode"),
    import_source("pi", "Pi"),
    import_source("qwen", "Qwen")
);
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
                custom_agents: bool("agent_install"), agent_detail: bool, agent_config_edit: bool,
                session_title_instructions: bool, nested_agents = crate::session_families::sibling_sessions_enabled(info.0),
                advisor: bool("proactive_agent_available"), admin_view_supported: bool("admin_view"),
                admin_view_off = false, workspace_hosted = false,
            }}
        };
    }
    McpService {
        #[must_use] pub fn accepts_token(&self) -> bool => self.auth == "bearer";
        #[must_use] pub fn can_disconnect(&self) -> bool => self.connected && matches!(self.auth.as_str(), "bearer" | "oauth");
    }
}
decoders! {
    fn member_from(obj, "user") -> Member {
        id: req_str, is_admin: bool, created_at = opt_seconds(obj.0, "created_at")?,
        last_login_at = opt_seconds(obj.0, "last_login_at")?, has_password: bool,
    }
    pub(super) fn policy_from(obj, "policy") -> DefaultPolicy {
        id: non_empty, name: req_str, handler: str_or, enabled: bool,
        from_config = obj.str("source")?.as_deref() == Some("config"),
    }
    pub fn sharing_from(obj, "/v1/sharing") -> SharingSettings {
        mode: req_str("sharing_mode"), mode_editable: bool("editable"), mode_options: strs("options"),
        public_sharing: bool("public_sharing_enabled"), public_sharing_editable: bool,
        public_max_level: str("public_sharing_max_level"), public_max_level_editable: bool("public_sharing_max_level_editable"),
        public_max_level_options: strs("public_sharing_max_level_options"),
        default_public_sessions: str, default_public_sessions_editable: bool, default_public_sessions_options: strs,
        nested_agent_destinations: str("sibling_session_destinations"),
        nested_agent_destinations_editable: bool("sibling_session_destinations_editable"),
        nested_agent_destinations_options: strs("sibling_session_destinations_options"),
    }
    fn mcp_service_from(obj, "service") -> McpService {
        id: req_str, title: str_or, description: non_empty,
        auth = obj.str("auth")?.unwrap_or_else(|| "none".to_owned()), connected: bool, tools: strs,
    }
}
fns! {
    #[allow(clippy::as_conversions, clippy::cast_possible_truncation, reason = "float-to-int `as` saturates, and whole seconds are all a timestamp label shows")]
    fn opt_seconds(object: &Map<String, Value>, key: &str) -> Result<Option<i64>, String> => match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Number(n)) => Ok(n.as_i64().or_else(|| n.as_f64().map(|s| s.floor() as i64))),
        Some(_) => Err(format!("`{key}` is not a number")),
    };
    fn connection_from(provider: &str, value: &Value) -> Result<ProviderConnection, String> => {
        let obj = Obj::of(value, "connection status")?;
        let connected = obj.bool("connected")?;
        let account = match provider {
            "github" => obj.str("login")?,
            _ => match (obj.str("databricks_user")?, obj.str("workspace_host")?) {
                (Some(u), Some(h)) => Some(format!("{u} at {h}")),
                (u, h) => u.or(h),
            },
        };
        Ok(ProviderConnection { provider: provider.to_owned(), connected, account: account.filter(|_| connected) })
    };
    pub fn import_result_from(value: &Value) -> Result<ImportResult, String> => {
        let obj = Obj::of(value, "/v1/imports/local")?;
        let failures = obj.map_objs("failures", |row| {
            let reason = row.req_str("reason")?;
            Ok(row.str("external_session_id")?.map_or_else(|| reason.clone(), |id| format!("{id}: {reason}")))
        })?;
        decode_obj! { obj => ImportResult { imported: u64, already_imported: u64, failed: u64, = failures } }
    };
    fn user_segment(user_id: &str) -> Result<&str, SessionError> => {
        let plain = !user_id.is_empty() && user_id != "." && user_id != ".."
            && !user_id.chars().any(|c| c.is_whitespace() || c.is_control() || matches!(c, '/' | '?' | '#' | '%' | '\\'));
        if plain { Ok(user_id) } else { Err(invalid_identifier(user_id)) }
    };
    fn import_session_id<'a>(session_id: &'a str, source: &str) -> Result<&'a str, SessionError> => {
        let trimmed = session_id.trim();
        if trimmed.is_empty() { return Err(bad_request("Enter a session ID.")); }
        if trimmed.chars().count() > MAX_IMPORT_SESSION_ID_CHARS {
            return Err(bad_request(format!("A session ID has at most {MAX_IMPORT_SESSION_ID_CHARS} characters.")));
        }
        if source == "all" { return Err(bad_request("Choose the harness the session belongs to.")); }
        Ok(trimmed)
    };
    fn validate_provider(provider: &str) -> Result<(), SessionError> =>
        if KNOWN_PROVIDERS.contains(&provider) { Ok(()) } else { Err(invalid_identifier(provider)) };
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
    pub get_list members(&self) -> Member => ("/auth/users", &[], "users", member_from);
    pub delete remove_member(&self, user_id: &str) => &format!("/auth/users/{}", user_segment(user_id)?);
    pub async fn reset_member_password(&self, user_id: &str) -> String => {
        let path = format!("/auth/users/{}/reset", user_segment(user_id)?);
        dispatch!(self, self.write_json("POST", &path, &json!({})).await)?
            .get("new_password").and_then(Value::as_str).map(str::to_owned)
            .ok_or_else(|| uncertain(format!("{path} returned no password")))
    };
    pub async fn change_password(&self, current: &str, new: &str) -> () => {
        if current.is_empty() { return Err(bad_request("Enter your current password.")); }
        if new.chars().count() < MIN_PASSWORD_CHARS { return Err(bad_request(format!("Use at least {MIN_PASSWORD_CHARS} characters."))); }
        self.write_empty("POST", "/auth/users/me/password", Some(&json!({"old_password": current, "new_password": new}))).await
    };
    pub get_list default_policies(&self) -> DefaultPolicy => ("/v1/policies", &[], "data", policy_from);
    pub write_ack set_default_policy_enabled(&self, policy_id: &str, enabled: bool) -> DefaultPolicy =>
        ("PATCH", &resource_path("/v1/policies", policy_id, "")?, &json!({"enabled": enabled}), policy_from);
    pub delete delete_default_policy(&self, policy_id: &str) => &resource_path("/v1/policies", policy_id, "")?;
    pub get sharing_settings(&self) -> SharingSettings => ("/v1/sharing", &[], sharing_from);
    pub async fn update_sharing(&self, update: &SharingUpdate) -> SharingSettings => {
        let body = json_fields!(;
            "sharing_mode" => update.mode.as_ref(), "public_sharing" => update.public_sharing,
            "public_sharing_max_level" => update.public_max_level.as_ref(),
            "default_public_sessions" => update.default_public_sessions.as_ref(),
            "sibling_session_destinations" => update.nested_agent_destinations.as_ref(),
        );
        if body.is_empty() { return Err(bad_request("No sharing settings to update.")); }
        self.write_acked("PUT", "/v1/sharing", &Value::Object(body), sharing_from).await
    };
    pub dispatched mcp_services(&self) -> Vec<McpService> => {
        const PATH: &str = "/v1/mcp-registry/services";
        self.collect_pages(PATH, &[("limit", "100".to_owned())], usize::MAX, |page, _| {
            let rows = decode_list_field(page, PATH, "data", mcp_service_from)?;
            let next = page.get("next_cursor").and_then(Value::as_str).filter(|c| !c.is_empty()).map(str::to_owned);
            Ok((rows, next))
        }).await
    };
    pub async fn connect_mcp_service(&self, service_id: &str, token: &str) -> () => {
        let token = token.trim();
        if token.is_empty() || token.chars().any(char::is_whitespace) { return Err(bad_request("Paste a token without spaces.")); }
        let path = resource_path("/v1/mcp-registry/services", service_id, "/connection")?;
        self.write_json_empty("PUT", &path, &json!({"token": token})).await
    };
    pub delete disconnect_mcp_service(&self, service_id: &str) => &resource_path("/v1/mcp-registry/services", service_id, "/connection")?;
    pub async fn test_mcp_service(&self, service_id: &str) -> Vec<String> => {
        let path = resource_path("/v1/mcp-registry/services", service_id, "/test")?;
        self.write_decoded("POST", &path, &json!({}), |reply| Obj::of(reply, &path)?.strs("tools")).await
    };
    pub async fn provider_connection(&self, provider: &str) -> ProviderConnection => {
        validate_provider(provider)?;
        self.get_decoded(&format!("/v1/connections/{provider}/status"), &[], |v| connection_from(provider, v)).await
    };
    pub async fn disconnect_provider(&self, provider: &str) -> () => {
        validate_provider(provider)?;
        self.write_json_empty("POST", &format!("/v1/connections/{provider}/disconnect"), &json!({})).await
    };
    pub async fn import_hosts(&self) -> Vec<CreationHost> => {
        let mut hosts = dispatch!(self, self.decoded_hosts(CreationHost::from_value).await)?;
        hosts.retain(|h| h.status == "online" && h.sandbox_provider.is_none());
        hosts.sort_by(|l, r| l.name.cmp(&r.name));
        Ok(hosts)
    };
    pub async fn import_local_sessions(&self, host_id: &str, source: &str, limit: u32, session_id: Option<&str>) -> ImportResult => {
        validate_identifier(host_id)?;
        if !IMPORT_SOURCES.iter().any(|k| k.id == source) { return Err(invalid_identifier(source)); }
        if !(1..=MAX_IMPORT_LIMIT).contains(&limit) { return Err(SessionError::InvalidPageLimit { limit }); }
        let body = json_map!(
            "host_id" => host_id, "source" => source, "limit" => limit;
            "session_id" => session_id.map(|id| import_session_id(id, source)).transpose()?,
        );
        import_result_from(&dispatch!(self, self.write_json("POST", "/v1/imports/local", &body).await)?)
            .map_err(|detail| uncertain(format!("unreadable /v1/imports/local tally: {detail}")))
    };
}
#[cfg(test)]
#[path = "server_admin_tests.rs"]
mod server_admin_tests;
