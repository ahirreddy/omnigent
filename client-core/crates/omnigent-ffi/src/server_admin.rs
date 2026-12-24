//! Server settings for the Settings window (`omnigent_core::server_admin`).
//!
//! Capabilities, members, default policies, sharing, archived sessions, the MCP registry,
//! provider connections, password change and local session import.

pub use omnigent_core::import_review::{ImportReview, ImportReviewHarness};
use omnigent_core::server_admin::{self as core, McpService as CoreMcpService};
pub use omnigent_core::server_admin::{
    DefaultPolicy as DefaultPolicyRecord, ImportResult as ImportResultRecord,
    Member as ServerMemberRecord, ProviderConnection as ProviderConnectionRecord,
    SharingSettings as SharingSettingsRecord, SharingUpdate as SharingUpdateRecord,
};
pub use omnigent_core::user_settings::SessionTitleInstructions as SessionTitleInstructionsRecord;

use crate::client::ClientCore;
use crate::macros::{map_struct, map_vec, session_methods};
use crate::sessions::SessionSummary;

/// What the server offers and the caller may manage. Missing fields mean unsupported.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ServerSettingsInfo {
    /// The confirmed user id.
    pub user_id: String,
    /// The caller administers the server (Members, Policies, Sharing).
    pub is_admin: bool,
    /// A single-user server: no other members and no sharing.
    pub single_user: bool,
    /// Password accounts: members can be removed and passwords reset or changed.
    pub accounts_enabled: bool,
    /// The MCP registry is configured.
    pub mcp_registry: bool,
    /// Provider connections to show (`github`, `databricks`).
    pub connections: Vec<String>,
    /// Archiving can remove a session's git worktree.
    pub archive_worktree_cleanup: bool,
    /// Sign-in has a session to end (accounts or SSO): Settings shows the identity and Sign out.
    #[uniffi(default)]
    pub has_login_session: bool,
    /// Settings shows Custom agents (`agent_install`).
    #[uniffi(default)]
    pub custom_agents: bool,
    /// Agents can be listed and read (`agent_detail`).
    #[uniffi(default)]
    pub agent_detail: bool,
    /// An agent's configuration can be edited (`agent_config_edit`).
    #[uniffi(default)]
    pub agent_config_edit: bool,
    /// The caller can save guidance for automatic session titles.
    #[uniffi(default)]
    pub session_title_instructions: bool,
    /// Sessions can have nested agents, so Admin › General says where they may start.
    #[uniffi(default)]
    pub nested_agents: bool,
    /// Omni Advisor is offered: the caller's switch, and the admin's controls.
    #[uniffi(default)]
    pub advisor: bool,
    /// Settings offers the Admin view switch.
    #[uniffi(default)]
    pub admin_view: bool,
    /// The admin view is on: an admin's requests have admin access.
    #[uniffi(default = true)]
    pub admin_view_on: bool,
}

impl From<core::ServerSettingsInfo> for ServerSettingsInfo {
    fn from(info: core::ServerSettingsInfo) -> Self {
        let admin_view = info.offers_admin_view();
        map_struct!(info => Self {
            same: [
                user_id, single_user, accounts_enabled, mcp_registry, connections,
                archive_worktree_cleanup, has_login_session, custom_agents, agent_detail,
                agent_config_edit, session_title_instructions, nested_agents, advisor,
            ],
            set: {
                admin_view: admin_view,
                admin_view_on: !info.admin_view_off,
                // With the admin view off, an admin has their own access, so no Admin panes show.
                is_admin: info.is_admin && !info.admin_view_off,
            },
        })
    }
}

/// One MCP registry service.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct McpServiceRecord {
    /// Id.
    pub id: String,
    /// Title.
    pub title: String,
    /// Description.
    pub description: Option<String>,
    /// The caller has an account connected.
    pub connected: bool,
    /// Tools the service offers.
    pub tools: Vec<String>,
    /// Connects with a personal token.
    pub accepts_token: bool,
    /// The caller's own account can be disconnected here.
    pub can_disconnect: bool,
    /// Connects through the browser (OAuth or a provider account in Integrations).
    pub connects_in_browser: bool,
}

impl From<CoreMcpService> for McpServiceRecord {
    fn from(service: CoreMcpService) -> Self {
        let accepts_token = service.accepts_token();
        let can_disconnect = service.can_disconnect();
        let connects_in_browser = !service.connected && !accepts_token && service.auth != "none";
        Self {
            id: service.id,
            title: service.title,
            description: service.description,
            connected: service.connected,
            tools: service.tools,
            accepts_token,
            can_disconnect,
            connects_in_browser,
        }
    }
}

/// A host that can import its local sessions.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ImportHostRecord {
    /// Host id.
    pub host_id: String,
    /// Name.
    pub name: String,
}

/// A harness whose local sessions can be imported.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ImportSourceRecord {
    /// The request value; `all` reads every harness.
    pub id: String,
    /// The display name.
    pub title: String,
}

/// One page of archived sessions.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ArchivedSessionPage {
    /// Archived sessions, most recently updated first.
    pub sessions: Vec<SessionSummary>,
    /// The cursor of the next page, if any.
    pub next_cursor: Option<String>,
}

impl From<omnigent_core::creation::CreationHost> for ImportHostRecord {
    fn from(host: omnigent_core::creation::CreationHost) -> Self {
        Self {
            host_id: host.host_id,
            name: host.name,
        }
    }
}

impl From<omnigent_core::sessions::SessionPage> for ArchivedSessionPage {
    fn from(page: omnigent_core::sessions::SessionPage) -> Self {
        Self {
            sessions: map_vec(page.sessions),
            next_cursor: page.next_cursor,
        }
    }
}

impl From<omnigent_core::sessions::ArchivedProjectMemberships> for ArchivedProjectMembershipPage {
    fn from(page: omnigent_core::sessions::ArchivedProjectMemberships) -> Self {
        Self {
            labels: page.labels.into_iter().collect(),
            ids: page.ids.into_iter().collect(),
            next_cursor: page.next_cursor,
        }
    }
}

/// Project names and first-class IDs from archived rows, keeping the archive itself paged.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ArchivedProjectMembershipPage {
    /// Legacy project names.
    pub labels: Vec<String>,
    /// First-class project IDs to resolve against the caller's project directory.
    pub ids: Vec<String>,
    /// Raw cursor, including pages containing only active rows on an older host.
    pub next_cursor: Option<String>,
}

/// The import sources, in menu order.
#[must_use]
#[uniffi::export]
pub fn import_sources() -> Vec<ImportSourceRecord> {
    core::IMPORT_SOURCES
        .iter()
        .map(|source| ImportSourceRecord {
            id: source.id.to_owned(),
            title: source.title.to_owned(),
        })
        .collect()
}

/// The most recent sessions one import reads.
#[must_use]
#[uniffi::export]
pub const fn max_import_limit() -> u32 {
    core::MAX_IMPORT_LIMIT
}

/// The shortest password the server accepts.
#[must_use]
#[uniffi::export]
pub fn min_password_length() -> u32 {
    u32::try_from(core::MIN_PASSWORD_CHARS).unwrap_or(u32::MAX)
}

#[uniffi::export]
impl ClientCore {
    /// Turns the admin view on (the server's default) or off for the next connect, as the web's
    /// Settings switch sets its cookie; reconnect for it to apply.
    pub fn set_admin_view(&self, enabled: bool) {
        crate::engine::lock(&self.inner.auth).admin_view_off = !enabled;
    }
}

session_methods! {
    /// What the server offers and the caller may manage.
    async fn server_settings_info() -> ServerSettingsInfo => into |s| s.server_settings_info();
    /// The caller's title instructions.
    async fn session_title_instructions() -> SessionTitleInstructionsRecord
        => |s| s.session_title_instructions();
    /// Saves the caller's title instructions, trimmed; blank or `None` clears them.
    async fn save_session_title_instructions(
        instructions: Option<String>,
    ) -> SessionTitleInstructionsRecord
        => |s| s.save_session_title_instructions(instructions.as_deref());
    /// Every account (admins only).
    async fn server_members() -> Vec<ServerMemberRecord> => |s| s.members();
    /// Removes an account.
    async fn remove_server_member(user_id: String) -> () => |s| s.remove_member(&user_id);
    /// Resets an account's password; returns the new one, shown once.
    async fn reset_server_member_password(user_id: String) -> String
        => |s| s.reset_member_password(&user_id);
    /// Changes the caller's password.
    async fn change_password(current: String, new: String) -> ()
        => |s| s.change_password(&current, &new);
    /// Server-wide default policies.
    async fn default_policies() -> Vec<DefaultPolicyRecord> => |s| s.default_policies();
    /// Turns a default policy on or off.
    async fn set_default_policy_enabled(
        policy_id: String,
        enabled: bool,
    ) -> DefaultPolicyRecord => |s| s.set_default_policy_enabled(&policy_id, enabled);
    /// Deletes a default policy.
    async fn delete_default_policy(policy_id: String) -> ()
        => |s| s.delete_default_policy(&policy_id);
    /// Server-wide sharing (admins only).
    async fn sharing_settings() -> SharingSettingsRecord => |s| s.sharing_settings();
    /// Changes sharing and returns the new settings.
    async fn update_sharing(update: SharingUpdateRecord) -> SharingSettingsRecord
        => |s| s.update_sharing(&update);
    /// One page of archived sessions.
    async fn archived_sessions(after: Option<String>, limit: u32) -> ArchivedSessionPage
        => into |s| s.archived_session_page(after.as_deref(), limit);
    /// An owner-scoped archive page, with active and unrelated rows removed.
    async fn archived_sessions_in_project(
        project: crate::sessions::ProjectSummary,
        after: Option<String>,
        limit: u32,
    ) -> ArchivedSessionPage => into |s| s.archived_project_page(&project, after.as_deref(), limit);
    /// Archived project memberships from one page of the discovery scan.
    async fn archived_project_memberships(
        after: Option<String>,
        limit: u32,
    ) -> ArchivedProjectMembershipPage
        => into |s| s.archived_project_memberships(after.as_deref(), limit);
    /// Every MCP registry service the caller may use.
    async fn mcp_services() -> Vec<McpServiceRecord> => vec |s| s.mcp_services();
    /// Connects an MCP service with a personal token.
    async fn connect_mcp_service(service_id: String, token: String) -> ()
        => |s| s.connect_mcp_service(&service_id, &token);
    /// Disconnects the caller's account from an MCP service.
    async fn disconnect_mcp_service(service_id: String) -> ()
        => |s| s.disconnect_mcp_service(&service_id);
    /// Lists an MCP service's tools over the caller's account.
    async fn test_mcp_service(service_id: String) -> Vec<String>
        => |s| s.test_mcp_service(&service_id);
    /// The caller's account connection to `provider`.
    async fn provider_connection(provider: String) -> ProviderConnectionRecord
        => |s| s.provider_connection(&provider);
    /// Removes the caller's account connection to `provider`.
    async fn disconnect_provider(provider: String) -> () => |s| s.disconnect_provider(&provider);
    /// Online hosts that can import their local sessions.
    async fn import_hosts() -> Vec<ImportHostRecord> => vec |s| s.import_hosts();
    /// Imports up to `limit` recent local sessions of `source` from `host_id`.
    async fn import_local_sessions(
        host_id: String,
        source: String,
        limit: u32,
        session_id: Option<String>,
    ) -> ImportResultRecord
        => |s| s.import_local_sessions(&host_id, &source, limit, session_id.as_deref());
    /// What `host_id`'s Claude Code, Codex and Cursor carry over.
    async fn import_review(host_id: String) -> ImportReview
        => |s| s.import_review(&host_id);
}
