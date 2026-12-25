//! Server settings for the native Settings window, over the web `SettingsPage`'s routes.

use serde_json::{Map, Value, json};

use super::json::Obj;
use super::requests::{
    bad_request, decode_list_field, invalid_identifier, malformed, resource_path, uncertain,
    validate_identifier,
};
use super::{ClientCore, SessionError};
use crate::creation::CreationHost;
use crate::http::HttpTransport;
use crate::macros::pub_structs;

const MCP_CONNECTION: &str = "mcp";
const KNOWN_PROVIDERS: [&str; 2] = ["github", "databricks"];
/// The shortest password the server accepts.
pub const MIN_PASSWORD_CHARS: usize = 8;

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct ServerSettingsInfo => "Server capabilities and caller roles from `/v1/info` and `/v1/me`." {
        pub user_id: String, pub is_admin: bool, pub single_user: bool, pub accounts_enabled: bool,
        pub mcp_registry: bool, pub connections: Vec<String>, pub archive_worktree_cleanup: bool,
        pub has_login_session: bool, pub custom_agents: bool, pub agent_detail: bool,
        pub agent_config_edit: bool, pub session_title_instructions: bool, pub nested_agents: bool,
        pub advisor: bool, pub admin_view_supported: bool, pub admin_view_off: bool, pub workspace_hosted: bool,
    }
}

impl ServerSettingsInfo {
    /// Whether Settings offers the Admin view switch, as the web's: to admins where the server supports it, and always while it is off so it can be turned back on; not on a single-user server or in a workspace.
    #[must_use]
    pub const fn offers_admin_view(&self) -> bool {
        self.admin_view_supported
            && self.is_admin
            && (self.admin_view_off || (!self.single_user && !self.workspace_hosted))
    }

    /// Decodes `/v1/info` and `/v1/me` bodies.
    pub fn from_values(info: &Value, me: &Value) -> Result<Self, String> {
        let info = Obj::of(info, "/v1/info")?;
        let me = Obj::of(me, "/v1/me")?;
        let enabled = info.strs("enabled_connections")?;
        decode_obj! { info => Self {
            user_id = me.req_str("user_id")?, is_admin = me.bool("is_admin")?,
            single_user: bool, accounts_enabled: bool,
            mcp_registry = enabled.iter().any(|name| name == MCP_CONNECTION),
            connections = enabled.into_iter().filter(|n| KNOWN_PROVIDERS.contains(&n.as_str())).collect(),
            archive_worktree_cleanup: bool, has_login_session = info.non_empty("login_url")?.is_some(),
            custom_agents: bool("agent_install"), agent_detail: bool, agent_config_edit: bool,
            session_title_instructions: bool,
            nested_agents = crate::session_families::sibling_sessions_enabled(info.0),
            advisor: bool("proactive_agent_available"), admin_view_supported: bool("admin_view"),
            admin_view_off = false, workspace_hosted = false,
        }}
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "ServerMemberRecord"))] pub struct Member => "Account on the server (`GET /auth/users`)." {
        pub id: String, pub is_admin: bool, pub created_at: Option<i64>,
        pub last_login_at: Option<i64>, pub has_password: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "DefaultPolicyRecord"))] pub struct DefaultPolicy => "Server-wide default policy (`GET /v1/policies`)." {
        pub id: Option<String>, pub name: String, pub handler: String, pub enabled: bool, pub from_config: bool,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "SharingSettingsRecord"))] pub struct SharingSettings => "Server-wide sharing settings (`GET /v1/sharing`)." {
        pub mode: String, pub mode_editable: bool, pub mode_options: Vec<String>,
        pub public_sharing: bool, pub public_sharing_editable: bool,
        pub public_max_level: Option<String>, pub public_max_level_editable: bool, pub public_max_level_options: Vec<String>,
        pub default_public_sessions: Option<String>, pub default_public_sessions_editable: bool, pub default_public_sessions_options: Vec<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub nested_agent_destinations: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub nested_agent_destinations_editable: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub nested_agent_destinations_options: Vec<String>,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "SharingUpdateRecord"))] pub struct SharingUpdate => "Partial update for `PUT /v1/sharing`." {
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub mode: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub public_sharing: Option<bool>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub public_max_level: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub default_public_sessions: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub nested_agent_destinations: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct McpService => "One MCP registry service (`GET /v1/mcp-registry/services`)." {
        pub id: String, pub title: String, pub description: Option<String>,
        pub auth: String, pub connected: bool, pub tools: Vec<String>,
    }
}

impl McpService {
    /// The caller can connect with a personal token.
    #[must_use]
    pub fn accepts_token(&self) -> bool {
        self.auth == "bearer"
    }

    /// The caller's own account can be disconnected here (provider accounts are in Integrations).
    #[must_use]
    pub fn can_disconnect(&self) -> bool {
        self.connected && matches!(self.auth.as_str(), "bearer" | "oauth")
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "ProviderConnectionRecord"))] pub struct ProviderConnection => "Provider account connection status." {
        pub provider: String, pub connected: bool, pub account: Option<String>,
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub struct ImportSource => "A harness whose local sessions a host can import." {
        pub id: &'static str, pub title: &'static str,
    }
}

const fn import_source(id: &'static str, title: &'static str) -> ImportSource {
    ImportSource { id, title }
}

/// The import sources, as the web's Import sessions panel lists them.
pub const IMPORT_SOURCES: [ImportSource; 8] = [
    import_source("all", "All harnesses"),
    import_source("claude", "Claude Code"),
    import_source("codex", "Codex"),
    import_source("kimi", "Kimi"),
    import_source("kiro", "Kiro"),
    import_source("opencode", "OpenCode"),
    import_source("pi", "Pi"),
    import_source("qwen", "Qwen"),
];

/// The most recent sessions one import reads.
pub const MAX_IMPORT_LIMIT: u32 = 1000;
/// The longest harness session id an exact import accepts.
pub const MAX_IMPORT_SESSION_ID_CHARS: usize = 128;

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "ImportResultRecord"))] pub struct ImportResult => "Result of `POST /v1/imports/local`." {
        pub imported: u64, pub already_imported: u64, pub failed: u64, pub failures: Vec<String>,
    }
}

#[allow(
    clippy::as_conversions,
    clippy::cast_possible_truncation,
    reason = "float-to-int `as` saturates, and whole seconds are all a timestamp label shows"
)]
fn opt_seconds(object: &Map<String, Value>, key: &str) -> Result<Option<i64>, String> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Number(number)) => Ok(number
            .as_i64()
            .or_else(|| number.as_f64().map(|seconds| seconds.floor() as i64))),
        Some(_) => Err(format!("`{key}` is not a number")),
    }
}

fn member_from(value: &Value) -> Result<Member, String> {
    let obj = Obj::of(value, "user")?;
    decode_obj! { obj => Member {
        id: req_str, is_admin: bool, created_at = opt_seconds(obj.0, "created_at")?,
        last_login_at = opt_seconds(obj.0, "last_login_at")?, has_password: bool,
    }}
}

pub(super) fn policy_from(value: &Value) -> Result<DefaultPolicy, String> {
    let obj = Obj::of(value, "policy")?;
    decode_obj! { obj => DefaultPolicy {
        id: non_empty, name: req_str, handler: str_or, enabled: bool,
        from_config = obj.str("source")?.as_deref() == Some("config"),
    }}
}

/// Decodes a `/v1/sharing` body.
pub fn sharing_from(value: &Value) -> Result<SharingSettings, String> {
    let obj = Obj::of(value, "/v1/sharing")?;
    decode_obj! { obj => SharingSettings {
        mode: req_str("sharing_mode"), mode_editable: bool("editable"), mode_options: strs("options"),
        public_sharing: bool("public_sharing_enabled"), public_sharing_editable: bool,
        public_max_level: str("public_sharing_max_level"),
        public_max_level_editable: bool("public_sharing_max_level_editable"),
        public_max_level_options: strs("public_sharing_max_level_options"),
        default_public_sessions: str, default_public_sessions_editable: bool,
        default_public_sessions_options: strs,
        nested_agent_destinations: str("sibling_session_destinations"),
        nested_agent_destinations_editable: bool("sibling_session_destinations_editable"),
        nested_agent_destinations_options: strs("sibling_session_destinations_options"),
    }}
}

fn mcp_service_from(value: &Value) -> Result<McpService, String> {
    let obj = Obj::of(value, "service")?;
    decode_obj! { obj => McpService {
        id: req_str, title: str_or, description: non_empty,
        auth = obj.str("auth")?.unwrap_or_else(|| "none".to_owned()),
        connected: bool, tools: strs,
    }}
}

fn connection_from(provider: &str, value: &Value) -> Result<ProviderConnection, String> {
    let obj = Obj::of(value, "connection status")?;
    let connected = obj.bool("connected")?;
    let account = match provider {
        "github" => obj.str("login")?,
        _ => match (obj.str("databricks_user")?, obj.str("workspace_host")?) {
            (Some(user), Some(host)) => Some(format!("{user} at {host}")),
            (user, host) => user.or(host),
        },
    };
    Ok(ProviderConnection {
        provider: provider.to_owned(),
        connected,
        account: account.filter(|_| connected),
    })
}

/// Decodes a `/v1/imports/local` body.
pub fn import_result_from(value: &Value) -> Result<ImportResult, String> {
    let obj = Obj::of(value, "/v1/imports/local")?;
    let failures = obj.map_objs("failures", |row| {
        let reason = row.req_str("reason")?;
        Ok(match row.str("external_session_id")? {
            Some(id) => format!("{id}: {reason}"),
            None => reason,
        })
    })?;
    decode_obj! { obj => ImportResult { imported: u64, already_imported: u64, failed: u64, = failures } }
}

fn user_segment(user_id: &str) -> Result<&str, SessionError> {
    let plain = !user_id.is_empty()
        && user_id != "."
        && user_id != ".."
        && !user_id.chars().any(|character| {
            character.is_whitespace()
                || character.is_control()
                || matches!(character, '/' | '?' | '#' | '%' | '\\')
        });
    if plain {
        Ok(user_id)
    } else {
        Err(invalid_identifier(user_id))
    }
}

fn import_session_id<'a>(session_id: &'a str, source: &str) -> Result<&'a str, SessionError> {
    let trimmed = session_id.trim();
    if trimmed.is_empty() {
        return Err(bad_request("Enter a session ID."));
    }
    if trimmed.chars().count() > MAX_IMPORT_SESSION_ID_CHARS {
        return Err(bad_request(format!(
            "A session ID has at most {MAX_IMPORT_SESSION_ID_CHARS} characters."
        )));
    }
    if source == "all" {
        return Err(bad_request("Choose the harness the session belongs to."));
    }
    Ok(trimmed)
}

fn validate_provider(provider: &str) -> Result<(), SessionError> {
    if KNOWN_PROVIDERS.contains(&provider) {
        Ok(())
    } else {
        Err(invalid_identifier(provider))
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// What the server offers and the caller may manage (`GET /v1/info`, `GET /v1/me`).
    pub async fn server_settings_info(&self) -> Result<ServerSettingsInfo, SessionError> {
        dispatched!(self, {
            let info = self
                .server_info(super::requests::InfoReadMode::Refresh)
                .await?;
            let me = self.get_json("/v1/me", &[]).await?;
            let mut settings =
                ServerSettingsInfo::from_values(&info, &me).map_err(malformed("/v1/info"))?;
            if let Some(connection) = super::lock(&self.state).connection.as_ref() {
                let endpoint = connection.endpoint();
                settings.admin_view_off = endpoint.admin_view_off();
                settings.workspace_hosted =
                    endpoint.databricks_org_id().is_some() || endpoint.routes_by_host();
            }
            Ok(settings)
        })
    }

    /// Every account (`GET /auth/users`, admins only).
    pub async fn members(&self) -> Result<Vec<Member>, SessionError> {
        self.get_list("/auth/users", &[], "users", member_from)
            .await
    }

    /// Removes an account (`DELETE /auth/users/{id}`); the server refuses the caller's own and the last admin.
    pub async fn remove_member(&self, user_id: &str) -> Result<(), SessionError> {
        self.delete(&format!("/auth/users/{}", user_segment(user_id)?))
            .await
    }

    /// Resets an account's password and returns the new one, shown once (`POST /auth/users/{id}/reset`).
    pub async fn reset_member_password(&self, user_id: &str) -> Result<String, SessionError> {
        let path = format!("/auth/users/{}/reset", user_segment(user_id)?);
        dispatch!(self, self.write_json("POST", &path, &json!({})).await)?
            .get("new_password")
            .and_then(Value::as_str)
            .map(str::to_owned)
            .ok_or_else(|| uncertain(format!("{path} returned no password")))
    }

    /// Changes the caller's own password (`POST /auth/users/me/password`).
    pub async fn change_password(&self, current: &str, new: &str) -> Result<(), SessionError> {
        if current.is_empty() {
            return Err(bad_request("Enter your current password."));
        }
        if new.chars().count() < MIN_PASSWORD_CHARS {
            return Err(bad_request(format!(
                "Use at least {MIN_PASSWORD_CHARS} characters."
            )));
        }
        self.write_empty(
            "POST",
            "/auth/users/me/password",
            Some(&json!({"old_password": current, "new_password": new})),
        )
        .await
    }

    /// Server-wide default policies (`GET /v1/policies`).
    pub async fn default_policies(&self) -> Result<Vec<DefaultPolicy>, SessionError> {
        self.get_list("/v1/policies", &[], "data", policy_from)
            .await
    }

    /// Turns a default policy on or off (`PATCH /v1/policies/{id}`).
    pub async fn set_default_policy_enabled(
        &self,
        policy_id: &str,
        enabled: bool,
    ) -> Result<DefaultPolicy, SessionError> {
        self.write_acked(
            "PATCH",
            &resource_path("/v1/policies", policy_id, "")?,
            &json!({"enabled": enabled}),
            policy_from,
        )
        .await
    }

    /// Deletes a default policy (`DELETE /v1/policies/{id}`).
    pub async fn delete_default_policy(&self, policy_id: &str) -> Result<(), SessionError> {
        self.delete(&resource_path("/v1/policies", policy_id, "")?)
            .await
    }

    /// Server-wide sharing (`GET /v1/sharing`, admins only).
    pub async fn sharing_settings(&self) -> Result<SharingSettings, SessionError> {
        self.get_decoded("/v1/sharing", &[], sharing_from).await
    }

    /// Changes sharing (`PUT /v1/sharing`) and returns the new settings.
    pub async fn update_sharing(
        &self,
        update: &SharingUpdate,
    ) -> Result<SharingSettings, SessionError> {
        let body = json_fields!(;
            "sharing_mode" => update.mode.as_ref(),
            "public_sharing" => update.public_sharing,
            "public_sharing_max_level" => update.public_max_level.as_ref(),
            "default_public_sessions" => update.default_public_sessions.as_ref(),
            "sibling_session_destinations" => update.nested_agent_destinations.as_ref(),
        );
        if body.is_empty() {
            return Err(bad_request("No sharing settings to update."));
        }
        self.write_acked("PUT", "/v1/sharing", &Value::Object(body), sharing_from)
            .await
    }

    /// Every MCP registry service the caller may use, following pages.
    pub async fn mcp_services(&self) -> Result<Vec<McpService>, SessionError> {
        dispatched!(self, {
            const PATH: &str = "/v1/mcp-registry/services";
            let query = [("limit", "100".to_owned())];
            self.collect_pages(PATH, &query, usize::MAX, |page, _| {
                let rows = decode_list_field(page, PATH, "data", mcp_service_from)?;
                let next = page
                    .get("next_cursor")
                    .and_then(Value::as_str)
                    .filter(|cursor| !cursor.is_empty())
                    .map(str::to_owned);
                Ok((rows, next))
            })
            .await
        })
    }

    /// Connects an MCP service with a personal bearer token.
    pub async fn connect_mcp_service(
        &self,
        service_id: &str,
        token: &str,
    ) -> Result<(), SessionError> {
        let token = token.trim();
        if token.is_empty() || token.chars().any(char::is_whitespace) {
            return Err(bad_request("Paste a token without spaces."));
        }
        let path = resource_path("/v1/mcp-registry/services", service_id, "/connection")?;
        self.write_json_empty("PUT", &path, &json!({"token": token}))
            .await
    }

    /// Disconnects the caller's own account from an MCP service.
    pub async fn disconnect_mcp_service(&self, service_id: &str) -> Result<(), SessionError> {
        self.delete(&resource_path(
            "/v1/mcp-registry/services",
            service_id,
            "/connection",
        )?)
        .await
    }

    /// Lists an MCP service's tools over the caller's account, to check the connection.
    pub async fn test_mcp_service(&self, service_id: &str) -> Result<Vec<String>, SessionError> {
        let path = resource_path("/v1/mcp-registry/services", service_id, "/test")?;
        self.write_decoded("POST", &path, &json!({}), |reply| {
            Obj::of(reply, &path)?.strs("tools")
        })
        .await
    }

    /// The caller's account connection to `provider` (`github` or `databricks`).
    pub async fn provider_connection(
        &self,
        provider: &str,
    ) -> Result<ProviderConnection, SessionError> {
        validate_provider(provider)?;
        let path = format!("/v1/connections/{provider}/status");
        self.get_decoded(&path, &[], |value| connection_from(provider, value))
            .await
    }

    /// Removes the caller's account connection to `provider`.
    pub async fn disconnect_provider(&self, provider: &str) -> Result<(), SessionError> {
        validate_provider(provider)?;
        self.write_json_empty(
            "POST",
            &format!("/v1/connections/{provider}/disconnect"),
            &json!({}),
        )
        .await
    }

    /// Online hosts that can read their local sessions for import, by name.
    pub async fn import_hosts(&self) -> Result<Vec<CreationHost>, SessionError> {
        let mut hosts = dispatch!(self, self.decoded_hosts(CreationHost::from_value).await)?;
        hosts.retain(|host| host.status == "online" && host.sandbox_provider.is_none());
        hosts.sort_by(|left, right| left.name.cmp(&right.name));
        Ok(hosts)
    }

    /// Imports up to `limit` recent local sessions of `source` (an [`IMPORT_SOURCES`] id) from `host_id`, or with `session_id` that one harness session; sessions imported before are skipped.
    pub async fn import_local_sessions(
        &self,
        host_id: &str,
        source: &str,
        limit: u32,
        session_id: Option<&str>,
    ) -> Result<ImportResult, SessionError> {
        validate_identifier(host_id)?;
        if !IMPORT_SOURCES.iter().any(|known| known.id == source) {
            return Err(invalid_identifier(source));
        }
        if !(1..=MAX_IMPORT_LIMIT).contains(&limit) {
            return Err(SessionError::InvalidPageLimit { limit });
        }
        let body = json_map!(
            "host_id" => host_id, "source" => source, "limit" => limit;
            "session_id" => session_id.map(|id| import_session_id(id, source)).transpose()?,
        );
        import_result_from(&dispatch!(
            self,
            self.write_json("POST", "/v1/imports/local", &body).await
        )?)
        .map_err(|detail| uncertain(format!("unreadable /v1/imports/local tally: {detail}")))
    }
}

#[cfg(test)]
#[path = "server_admin_tests.rs"]
mod server_admin_tests;
