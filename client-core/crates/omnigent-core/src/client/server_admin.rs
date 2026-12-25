//! Server settings for the native Settings window, over the web `SettingsPage`'s routes.

use serde_json::{Map, Value, json};

use super::json::{
    as_object, opt_array, opt_bool_or, opt_str, opt_str_non_empty, opt_strings, opt_u64, req_str,
};
use super::requests::{
    bad_request, decode_list_field, invalid_identifier, malformed, uncertain, validate_identifier,
};
use super::{ClientCore, SessionError};
use crate::creation::CreationHost;
use crate::http::HttpTransport;

const MCP_CONNECTION: &str = "mcp";
const KNOWN_PROVIDERS: [&str; 2] = ["github", "databricks"];
/// The shortest password the server accepts.
pub const MIN_PASSWORD_CHARS: usize = 8;

/// What the server offers and the caller may manage, from `/v1/info` and `/v1/me`.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
#[allow(
    clippy::struct_excessive_bools,
    reason = "one flag per independent server capability"
)]
pub struct ServerSettingsInfo {
    /// The confirmed user id.
    pub user_id: String,
    /// The caller administers the server (Members, Policies, Sharing).
    pub is_admin: bool,
    /// A single-user server: no other members and no sharing.
    pub single_user: bool,
    /// Password accounts: members can be removed and passwords reset or changed.
    pub accounts_enabled: bool,
    /// The MCP registry is configured (`enabled_connections` lists `mcp`).
    pub mcp_registry: bool,
    /// Provider connections this client can show (`github`, `databricks`), in server order.
    pub connections: Vec<String>,
    /// Archiving can remove a session's git worktree (`archive_worktree_cleanup`).
    pub archive_worktree_cleanup: bool,
    /// Sign-in has a session to end (accounts or SSO; `login_url` is set), so Settings shows the caller's identity and Sign out.
    pub has_login_session: bool,
    /// Settings shows Custom agents: `agent_install` (the web's `customAgentsSettingsEnabled`).
    pub custom_agents: bool,
    /// Agents can be listed and read (`agent_detail`); without it the pane says the server needs an update.
    pub agent_detail: bool,
    /// An agent's configuration can be edited (`agent_config_edit`).
    pub agent_config_edit: bool,
    /// The caller can save guidance for automatic session titles (`session_title_instructions`).
    pub session_title_instructions: bool,
    /// Sessions can have nested agents (`sibling_sessions`), so Admin › General says where they may start.
    pub nested_agents: bool,
    /// Omni Advisor is offered (`proactive_agent_available`): the caller's switch, and for admins its workspace switch, prompt and Run now.
    pub advisor: bool,
    /// `/v1/info.admin_view`: an admin can turn the admin view off for their normal access.
    pub admin_view_supported: bool,
    /// This connection turned the admin view off (its requests carry the off cookie).
    pub admin_view_off: bool,
    /// The server sits in a Databricks workspace, where the web offers no admin view switch.
    pub workspace_hosted: bool,
}

impl ServerSettingsInfo {
    /// Whether Settings offers the Admin view switch, as the web's: to admins where the server supports it, and always while it is off so it can be turned back on; not on a single-user server or in a workspace.
    #[must_use]
    pub const fn offers_admin_view(&self) -> bool {
        self.admin_view_supported
            && self.is_admin
            && (self.admin_view_off || (!self.single_user && !self.workspace_hosted))
    }
}

impl ServerSettingsInfo {
    /// Decodes `/v1/info` and `/v1/me` bodies.
    ///
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn from_values(info: &Value, me: &Value) -> Result<Self, String> {
        let info = as_object(info, "/v1/info")?;
        let me = as_object(me, "/v1/me")?;
        let enabled: Vec<String> = opt_strings(info, "enabled_connections")?;
        let flag = |obj: &Map<String, Value>, key: &str| opt_bool_or(obj, key, false);
        Ok(Self {
            user_id: req_str(me, "user_id")?,
            is_admin: flag(me, "is_admin")?,
            single_user: flag(info, "single_user")?,
            accounts_enabled: flag(info, "accounts_enabled")?,
            mcp_registry: enabled.iter().any(|name| name == MCP_CONNECTION),
            connections: enabled
                .into_iter()
                .filter(|name| KNOWN_PROVIDERS.contains(&name.as_str()))
                .collect(),
            archive_worktree_cleanup: flag(info, "archive_worktree_cleanup")?,
            has_login_session: opt_str_non_empty(info, "login_url")?.is_some(),
            custom_agents: flag(info, "agent_install")?,
            agent_detail: flag(info, "agent_detail")?,
            agent_config_edit: flag(info, "agent_config_edit")?,
            session_title_instructions: flag(info, "session_title_instructions")?,
            nested_agents: crate::session_families::sibling_sessions_enabled(info),
            advisor: flag(info, "proactive_agent_available")?,
            admin_view_supported: flag(info, "admin_view")?,
            admin_view_off: false,
            workspace_hosted: false,
        })
    }
}

/// One account on the server (`GET /auth/users`).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(
    feature = "uniffi",
    derive(uniffi::Record),
    uniffi(name = "ServerMemberRecord")
)]
pub struct Member {
    /// User id (a username or email).
    pub id: String,
    /// An administrator.
    pub is_admin: bool,
    /// Created, Unix seconds.
    pub created_at: Option<i64>,
    /// Last sign-in, Unix seconds.
    pub last_login_at: Option<i64>,
    /// Signs in with a password (it can be reset).
    pub has_password: bool,
}

/// A server-wide default policy (`GET /v1/policies`).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(
    feature = "uniffi",
    derive(uniffi::Record),
    uniffi(name = "DefaultPolicyRecord")
)]
pub struct DefaultPolicy {
    /// Id; `None` for a policy from the server's config file.
    pub id: Option<String>,
    /// Name.
    pub name: String,
    /// The handler path or URL.
    pub handler: String,
    /// Applies to new sessions.
    pub enabled: bool,
    /// From the config file: read-only here.
    pub from_config: bool,
}

/// Server-wide sharing (`GET /v1/sharing`), each setting with whether it is editable here.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
#[cfg_attr(
    feature = "uniffi",
    derive(uniffi::Record),
    uniffi(name = "SharingSettingsRecord")
)]
#[allow(
    clippy::struct_excessive_bools,
    reason = "each setting carries its own editable flag"
)]
pub struct SharingSettings {
    /// `on`, `read_only`, `restricted_read_only` or `off`.
    pub mode: String,
    /// The mode can be changed here.
    pub mode_editable: bool,
    /// Modes, most permissive first.
    pub mode_options: Vec<String>,
    /// Anyone with the link may be granted access.
    pub public_sharing: bool,
    /// Public sharing can be changed here.
    pub public_sharing_editable: bool,
    /// The most a public link grants: `read` or `edit`.
    pub public_max_level: Option<String>,
    /// The public level can be changed here.
    pub public_max_level_editable: bool,
    /// Public levels.
    pub public_max_level_options: Vec<String>,
    /// Which new sessions start public: `off`, `sandbox` or `all`.
    pub default_public_sessions: Option<String>,
    /// The default can be changed here.
    pub default_public_sessions_editable: bool,
    /// Defaults.
    pub default_public_sessions_options: Vec<String>,
    /// Where a nested agent may start: `current_host`, `current_host_or_new_sandbox` or `any_host` (Admin › General); `None` on a server that predates the setting.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub nested_agent_destinations: Option<String>,
    /// The destinations can be changed here.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub nested_agent_destinations_editable: bool,
    /// Destinations, as the server lists them.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub nested_agent_destinations_options: Vec<String>,
}

/// A partial `PUT /v1/sharing`; at least one field must be set.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
#[cfg_attr(
    feature = "uniffi",
    derive(uniffi::Record),
    uniffi(name = "SharingUpdateRecord")
)]
pub struct SharingUpdate {
    /// A new mode.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub mode: Option<String>,
    /// Allow or disallow public links.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub public_sharing: Option<bool>,
    /// A new public level.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub public_max_level: Option<String>,
    /// A new default for new sessions.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub default_public_sessions: Option<String>,
    /// Where nested agents may start.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub nested_agent_destinations: Option<String>,
}

/// One MCP registry service (`GET /v1/mcp-registry/services`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct McpService {
    /// Id.
    pub id: String,
    /// Title.
    pub title: String,
    /// Description.
    pub description: Option<String>,
    /// `none`, `bearer`, `oauth`, `github` or `databricks`.
    pub auth: String,
    /// The caller has an account connected (always true for `none`).
    pub connected: bool,
    /// Tools the service offers.
    pub tools: Vec<String>,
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

/// A provider account connection (`GET /v1/connections/{provider}/status`).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(
    feature = "uniffi",
    derive(uniffi::Record),
    uniffi(name = "ProviderConnectionRecord")
)]
pub struct ProviderConnection {
    /// `github` or `databricks`.
    pub provider: String,
    /// Connected.
    pub connected: bool,
    /// The connected account: a GitHub login, or a Databricks user at its workspace.
    pub account: Option<String>,
}

/// A harness whose local sessions a host can import.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ImportSource {
    /// The request value; `all` reads every harness.
    pub id: &'static str,
    /// The display name.
    pub title: &'static str,
}

/// The import sources, as the web's Import sessions panel lists them.
pub const IMPORT_SOURCES: [ImportSource; 8] = [
    ImportSource {
        id: "all",
        title: "All harnesses",
    },
    ImportSource {
        id: "claude",
        title: "Claude Code",
    },
    ImportSource {
        id: "codex",
        title: "Codex",
    },
    ImportSource {
        id: "kimi",
        title: "Kimi",
    },
    ImportSource {
        id: "kiro",
        title: "Kiro",
    },
    ImportSource {
        id: "opencode",
        title: "OpenCode",
    },
    ImportSource {
        id: "pi",
        title: "Pi",
    },
    ImportSource {
        id: "qwen",
        title: "Qwen",
    },
];

/// The most recent sessions one import reads.
pub const MAX_IMPORT_LIMIT: u32 = 1000;
/// The longest harness session id an exact import accepts.
pub const MAX_IMPORT_SESSION_ID_CHARS: usize = 128;

/// What `POST /v1/imports/local` imported.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
#[cfg_attr(
    feature = "uniffi",
    derive(uniffi::Record),
    uniffi(name = "ImportResultRecord")
)]
pub struct ImportResult {
    /// Newly imported.
    pub imported: u64,
    /// Skipped: imported before.
    pub already_imported: u64,
    /// Not imported.
    pub failed: u64,
    /// Why each failure happened.
    pub failures: Vec<String>,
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
    let object = as_object(value, "user")?;
    Ok(Member {
        id: req_str(object, "id")?,
        is_admin: opt_bool_or(object, "is_admin", false)?,
        created_at: opt_seconds(object, "created_at")?,
        last_login_at: opt_seconds(object, "last_login_at")?,
        has_password: opt_bool_or(object, "has_password", false)?,
    })
}

pub(super) fn policy_from(value: &Value) -> Result<DefaultPolicy, String> {
    let object = as_object(value, "policy")?;
    Ok(DefaultPolicy {
        id: opt_str_non_empty(object, "id")?,
        name: req_str(object, "name")?,
        handler: opt_str(object, "handler")?.unwrap_or_default(),
        enabled: opt_bool_or(object, "enabled", false)?,
        from_config: opt_str(object, "source")?.as_deref() == Some("config"),
    })
}

/// Decodes a `/v1/sharing` body.
///
/// # Errors
/// A description of the first field with the wrong shape.
pub fn sharing_from(value: &Value) -> Result<SharingSettings, String> {
    let object = as_object(value, "/v1/sharing")?;
    let flag = |key: &str| opt_bool_or(object, key, false);
    Ok(SharingSettings {
        mode: req_str(object, "sharing_mode")?,
        mode_editable: flag("editable")?,
        mode_options: opt_strings(object, "options")?,
        public_sharing: flag("public_sharing_enabled")?,
        public_sharing_editable: flag("public_sharing_editable")?,
        public_max_level: opt_str(object, "public_sharing_max_level")?,
        public_max_level_editable: flag("public_sharing_max_level_editable")?,
        public_max_level_options: opt_strings(object, "public_sharing_max_level_options")?,
        default_public_sessions: opt_str(object, "default_public_sessions")?,
        default_public_sessions_editable: flag("default_public_sessions_editable")?,
        default_public_sessions_options: opt_strings(object, "default_public_sessions_options")?,
        nested_agent_destinations: opt_str(object, "sibling_session_destinations")?,
        nested_agent_destinations_editable: flag("sibling_session_destinations_editable")?,
        nested_agent_destinations_options: opt_strings(
            object,
            "sibling_session_destinations_options",
        )?,
    })
}

fn mcp_service_from(value: &Value) -> Result<McpService, String> {
    let object = as_object(value, "service")?;
    Ok(McpService {
        id: req_str(object, "id")?,
        title: opt_str(object, "title")?.unwrap_or_default(),
        description: opt_str_non_empty(object, "description")?,
        auth: opt_str(object, "auth")?.unwrap_or_else(|| "none".to_owned()),
        connected: opt_bool_or(object, "connected", false)?,
        tools: opt_strings(object, "tools")?,
    })
}

fn connection_from(provider: &str, value: &Value) -> Result<ProviderConnection, String> {
    let object = as_object(value, "connection status")?;
    let connected = opt_bool_or(object, "connected", false)?;
    let account = match provider {
        "github" => opt_str(object, "login")?,
        _ => match (
            opt_str(object, "databricks_user")?,
            opt_str(object, "workspace_host")?,
        ) {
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
///
/// # Errors
/// A description of the first field with the wrong shape.
pub fn import_result_from(value: &Value) -> Result<ImportResult, String> {
    let object = as_object(value, "/v1/imports/local")?;
    let failures = opt_array(object, "failures")?
        .map(|rows| {
            rows.iter()
                .map(|row| {
                    let row = as_object(row, "failure")?;
                    let reason = req_str(row, "reason")?;
                    Ok(match opt_str(row, "external_session_id")? {
                        Some(id) => format!("{id}: {reason}"),
                        None => reason,
                    })
                })
                .collect::<Result<Vec<_>, String>>()
        })
        .transpose()?
        .unwrap_or_default();
    Ok(ImportResult {
        imported: opt_u64(object, "imported")?.unwrap_or(0),
        already_imported: opt_u64(object, "already_imported")?.unwrap_or(0),
        failed: opt_u64(object, "failed")?.unwrap_or(0),
        failures,
    })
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
    ///
    /// # Errors
    /// The read errors; [`SessionError::MalformedResponse`].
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
    ///
    /// # Errors
    /// `Forbidden` for a non-admin; the read errors; [`SessionError::MalformedResponse`].
    pub async fn members(&self) -> Result<Vec<Member>, SessionError> {
        self.get_list("/auth/users", &[], "users", member_from)
            .await
    }

    /// Removes an account (`DELETE /auth/users/{id}`); the server refuses the caller's own and the last admin.
    ///
    /// # Errors
    /// `InvalidIdentifier` before any request; `Rejected` with the server's reason; the write errors.
    pub async fn remove_member(&self, user_id: &str) -> Result<(), SessionError> {
        let path = format!("/auth/users/{}", user_segment(user_id)?);
        self.write_empty("DELETE", &path, None).await
    }

    /// Resets an account's password and returns the new one, shown once (`POST /auth/users/{id}/reset`).
    ///
    /// # Errors
    /// `InvalidIdentifier` before any request; the write errors; `DeliveryUncertain` when the acknowledgement has no password.
    pub async fn reset_member_password(&self, user_id: &str) -> Result<String, SessionError> {
        let path = format!("/auth/users/{}/reset", user_segment(user_id)?);
        let reply = self.write_json("POST", &path, &json!({})).await;
        self.dispatch();
        reply?
            .get("new_password")
            .and_then(Value::as_str)
            .map(str::to_owned)
            .ok_or_else(|| uncertain(format!("{path} returned no password")))
    }

    /// Changes the caller's own password (`POST /auth/users/me/password`).
    ///
    /// # Errors
    /// `Rejected` (400) before any request for an empty current password or a new one shorter than [`MIN_PASSWORD_CHARS`]; `Unauthorized` for a wrong current password; the write errors.
    pub async fn change_password(&self, current: &str, new: &str) -> Result<(), SessionError> {
        if current.is_empty() {
            return Err(bad_request("Enter your current password."));
        }
        if new.chars().count() < MIN_PASSWORD_CHARS {
            return Err(bad_request(format!(
                "Use at least {MIN_PASSWORD_CHARS} characters."
            )));
        }
        let body = json!({"old_password": current, "new_password": new});
        self.write_empty("POST", "/auth/users/me/password", Some(&body))
            .await
    }

    /// Server-wide default policies (`GET /v1/policies`).
    ///
    /// # Errors
    /// The read errors; [`SessionError::MalformedResponse`].
    pub async fn default_policies(&self) -> Result<Vec<DefaultPolicy>, SessionError> {
        self.get_list("/v1/policies", &[], "data", policy_from)
            .await
    }

    /// Turns a default policy on or off (`PATCH /v1/policies/{id}`).
    ///
    /// # Errors
    /// `InvalidIdentifier` before any request; the write errors; `DeliveryUncertain` for an unreadable acknowledgement.
    pub async fn set_default_policy_enabled(
        &self,
        policy_id: &str,
        enabled: bool,
    ) -> Result<DefaultPolicy, SessionError> {
        validate_identifier(policy_id)?;
        let path = format!("/v1/policies/{policy_id}");
        self.write_acked("PATCH", &path, &json!({"enabled": enabled}), policy_from)
            .await
    }

    /// Deletes a default policy (`DELETE /v1/policies/{id}`).
    ///
    /// # Errors
    /// `InvalidIdentifier` before any request; the write errors.
    pub async fn delete_default_policy(&self, policy_id: &str) -> Result<(), SessionError> {
        validate_identifier(policy_id)?;
        self.write_empty("DELETE", &format!("/v1/policies/{policy_id}"), None)
            .await
    }

    /// Server-wide sharing (`GET /v1/sharing`, admins only).
    ///
    /// # Errors
    /// `Forbidden` for a non-admin; the read errors; [`SessionError::MalformedResponse`].
    pub async fn sharing_settings(&self) -> Result<SharingSettings, SessionError> {
        self.get_decoded("/v1/sharing", &[], sharing_from).await
    }

    /// Changes sharing (`PUT /v1/sharing`) and returns the new settings.
    ///
    /// # Errors
    /// `Rejected` (400) before any request for an empty update; `Forbidden` for a setting the deployment manages; the write errors; `DeliveryUncertain` for an unreadable acknowledgement.
    pub async fn update_sharing(
        &self,
        update: &SharingUpdate,
    ) -> Result<SharingSettings, SessionError> {
        let mut body = Map::new();
        super::json::put_opt(
            &mut body,
            "sharing_mode",
            update.mode.as_ref().map(|v| json!(v)),
        );
        super::json::put_opt(
            &mut body,
            "public_sharing",
            update.public_sharing.map(|v| json!(v)),
        );
        super::json::put_opt(
            &mut body,
            "public_sharing_max_level",
            update.public_max_level.as_ref().map(|v| json!(v)),
        );
        super::json::put_opt(
            &mut body,
            "default_public_sessions",
            update.default_public_sessions.as_ref().map(|v| json!(v)),
        );
        super::json::put_opt(
            &mut body,
            "sibling_session_destinations",
            update.nested_agent_destinations.as_ref().map(|v| json!(v)),
        );
        if body.is_empty() {
            return Err(bad_request("No sharing settings to update."));
        }
        self.write_acked("PUT", "/v1/sharing", &Value::Object(body), sharing_from)
            .await
    }

    /// Every MCP registry service the caller may use, following pages.
    ///
    /// # Errors
    /// The read errors; [`SessionError::MalformedResponse`]; `InvalidPagination` for a cursor that repeats.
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
    ///
    /// # Errors
    /// `InvalidIdentifier` or `Rejected` (400, an empty or spaced token) before any request; the write errors.
    pub async fn connect_mcp_service(
        &self,
        service_id: &str,
        token: &str,
    ) -> Result<(), SessionError> {
        let token = token.trim();
        if token.is_empty() || token.chars().any(char::is_whitespace) {
            return Err(bad_request("Paste a token without spaces."));
        }
        validate_identifier(service_id)?;
        let path = format!("/v1/mcp-registry/services/{service_id}/connection");
        self.write_json_empty("PUT", &path, &json!({"token": token}))
            .await
    }

    /// Disconnects the caller's own account from an MCP service.
    ///
    /// # Errors
    /// `InvalidIdentifier` before any request; the write errors.
    pub async fn disconnect_mcp_service(&self, service_id: &str) -> Result<(), SessionError> {
        validate_identifier(service_id)?;
        self.write_empty(
            "DELETE",
            &format!("/v1/mcp-registry/services/{service_id}/connection"),
            None,
        )
        .await
    }

    /// Lists an MCP service's tools over the caller's account, to check the connection.
    ///
    /// # Errors
    /// `InvalidIdentifier` before any request; `Rejected` with the server's reason; the write errors.
    pub async fn test_mcp_service(&self, service_id: &str) -> Result<Vec<String>, SessionError> {
        validate_identifier(service_id)?;
        let path = format!("/v1/mcp-registry/services/{service_id}/test");
        self.write_decoded("POST", &path, &json!({}), |reply| {
            opt_strings(as_object(reply, &path)?, "tools")
        })
        .await
    }

    /// The caller's account connection to `provider` (`github` or `databricks`).
    ///
    /// # Errors
    /// `InvalidIdentifier` for another provider; the read errors; [`SessionError::MalformedResponse`].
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
    ///
    /// # Errors
    /// `InvalidIdentifier` for another provider; the write errors.
    pub async fn disconnect_provider(&self, provider: &str) -> Result<(), SessionError> {
        validate_provider(provider)?;
        let path = format!("/v1/connections/{provider}/disconnect");
        self.write_json_empty("POST", &path, &json!({})).await
    }

    /// Online hosts that can read their local sessions for import, by name.
    ///
    /// # Errors
    /// The read errors; [`SessionError::MalformedResponse`].
    pub async fn import_hosts(&self) -> Result<Vec<CreationHost>, SessionError> {
        let result = self.decoded_hosts(CreationHost::from_value).await;
        self.dispatch();
        let mut hosts = result?;
        hosts.retain(|host| host.status == "online" && host.sandbox_provider.is_none());
        hosts.sort_by(|left, right| left.name.cmp(&right.name));
        Ok(hosts)
    }

    /// Imports up to `limit` recent local sessions of `source` (an [`IMPORT_SOURCES`] id) from `host_id`, or with `session_id` that one harness session; sessions imported before are skipped.
    ///
    /// # Errors
    /// `InvalidIdentifier`, `InvalidPageLimit` outside 1 to [`MAX_IMPORT_LIMIT`], or `Rejected` (400) for a blank or overlong session id or one without a specific harness, before any request; the write errors; `DeliveryUncertain` for an unreadable tally.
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
        let body = match session_id {
            Some(session_id) => json!({
                "host_id": host_id, "source": source, "limit": limit,
                "session_id": import_session_id(session_id, source)?,
            }),
            None => json!({"host_id": host_id, "source": source, "limit": limit}),
        };
        let result = self.write_json("POST", "/v1/imports/local", &body).await;
        self.dispatch();
        import_result_from(&result?)
            .map_err(|detail| uncertain(format!("unreadable /v1/imports/local tally: {detail}")))
    }
}

#[cfg(test)]
#[path = "server_admin_tests.rs"]
mod server_admin_tests;
