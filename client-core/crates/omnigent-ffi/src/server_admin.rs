//! Server settings, policy registry, custom agents, extensions bridge, and gadgets.

use std::collections::{BTreeMap, HashMap};

use omnigent_core::custom_agents as agents_core;
pub use omnigent_core::custom_agents::{
    AgentConfig, AgentConfigEdit, AgentMcpServer, AgentRemoval, CredentialAction, CredentialEdit,
    McpServerEdit,
};
pub use omnigent_core::extension_reads::ExtensionAsset;
use omnigent_core::extensions as ext_core;
pub use omnigent_core::extensions::{
    Extension, ExtensionBundle, ExtensionIdentity, ExtensionNavigation, ExtensionNavigationEntry,
    ExtensionPage, ExtensionSessionRow, SessionPageRequest as ExtensionSessionPageRequest,
    SessionRows as ExtensionSessionRows, StorageWrite as ExtensionStorageWrite,
};
use omnigent_core::gadgets as gadgets_core;
pub use omnigent_core::gadgets::{GadgetDirectoryPage, GadgetEntry};
pub use omnigent_core::import_review::{ImportReview, ImportReviewHarness};
use omnigent_core::policy_registry as policy_core;
pub use omnigent_core::policy_registry::{MemberInvite, PolicyParam, PolicyParamKind};
use omnigent_core::server_admin::{self as core, McpService as CoreMcpService};
pub use omnigent_core::server_admin::{
    DefaultPolicy as DefaultPolicyRecord, ImportResult as ImportResultRecord,
    Member as ServerMemberRecord, ProviderConnection as ProviderConnectionRecord,
    SharingSettings as SharingSettingsRecord, SharingUpdate as SharingUpdateRecord,
};
pub use omnigent_core::user_settings::SessionTitleInstructions as SessionTitleInstructionsRecord;
use serde_json::Value;

use crate::client::ClientCore;
use crate::creation::{CreationReceipt, CreationSelection, RunnerLaunch};
use crate::errors::CoreError;
use crate::macros::{bidi_struct_from, export_fns, ffi_records, session_methods, struct_from};
use crate::sessions::{ProjectSummary, SessionSummary};

ffi_records! {
    /// Server settings capabilities and permissions for the caller.
    [Clone, PartialEq, Eq]
    pub struct ServerSettingsInfo {
        user_id: String, is_admin: bool, single_user: bool, accounts_enabled: bool,
        mcp_registry: bool, connections: Vec<String>, archive_worktree_cleanup: bool,
        #[uniffi(default)] has_login_session: bool,
        #[uniffi(default)] custom_agents: bool,
        #[uniffi(default)] agent_detail: bool,
        #[uniffi(default)] agent_config_edit: bool,
        #[uniffi(default)] session_title_instructions: bool,
        #[uniffi(default)] nested_agents: bool,
        #[uniffi(default)] advisor: bool,
        #[uniffi(default)] admin_view: bool,
        #[uniffi(default = true)] admin_view_on: bool,
    }
    /// One MCP registry service.
    pub struct McpServiceRecord {
        id: String, title: String, description: Option<String>, connected: bool,
        tools: Vec<String>, accepts_token: bool, can_disconnect: bool, connects_in_browser: bool,
    }
    /// A host that can import local sessions.
    pub struct ImportHostRecord { host_id: String, name: String }
    /// A harness source selectable for local session import.
    pub struct ImportSourceRecord { id: String, title: String }
    /// One page of archived sessions.
    [Clone, PartialEq, Eq]
    pub struct ArchivedSessionPage { sessions: Vec<SessionSummary>, next_cursor: Option<String> }
    /// Project memberships discovered from archived session rows.
    [Clone, PartialEq, Eq]
    pub struct ArchivedProjectMembershipPage {
        labels: Vec<String>, ids: Vec<String>, next_cursor: Option<String>,
    }
    /// A built-in policy handler in the registry.
    pub struct PolicyRegistryEntry {
        handler: String, name: String, description: String, is_factory: bool,
        params: Vec<PolicyParam>, suggested_name: String,
    }
    /// A harness selectable for custom agents.
    pub struct AgentHarnessChoice { id: String, label: String }
    /// An MCP server entry in the custom-agent form.
    pub struct McpServerForm {
        name: String, transport: McpTransport, command: String, arguments: String,
        environment: String, url: String, headers: String,
    }
    /// Custom agent creation form input.
    pub struct AgentDraft {
        name: String, description: String, instructions: String, harness: String,
        model: String, mcp_servers: Vec<McpServerForm>,
    }
    /// A managed agent listed in Settings.
    pub struct ManagedAgent {
        id: String, name: String, description: Option<String>, harness: Option<String>,
        harness_label: String, created_at: Option<u64>, updated_at: Option<u64>, builtin: bool,
    }
    /// A session created with an unsaved custom agent and its launch outcome.
    [Clone, PartialEq, Eq]
    pub struct BundledSession { receipt: CreationReceipt, launch: RunnerLaunch }
    /// A project row passed to the extension bridge.
    pub struct ExtensionProjectRow { id: Option<String>, name: String, icon: Option<String> }
}

/// Transport mode of an MCP server in the custom-agent form.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
#[allow(missing_docs, reason = "variants name MCP server transport modes")]
pub enum McpTransport {
    Stdio,
    Http,
}

/// Inbound message sent by an extension page.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror extension bridge messages")]
pub enum ExtensionInbound {
    Ready,
    Incompatible {
        sdk_api_version: f64,
    },
    Failed {
        message: String,
    },
    Request {
        request_id: String,
        method: String,
        params_json: Option<String>,
    },
    Cancel {
        request_id: String,
    },
}

/// Error reported back to an extension host call.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
#[allow(
    missing_docs,
    reason = "single error variant described by its display text"
)]
pub enum ExtensionHostFault {
    #[error("{code}: {message}")]
    Failed { code: String, message: String },
}

/// A gadget directory scope the viewer may browse.
#[derive(Debug, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror gadget directory scopes")]
pub enum GadgetDirectory {
    Owned,
    Shared,
    Pinned,
    Session { id: String },
}

struct_from!(core::ServerSettingsInfo => ServerSettingsInfo {
    same: [
        user_id, single_user, accounts_enabled, mcp_registry, connections,
        archive_worktree_cleanup, has_login_session, custom_agents, agent_detail,
        agent_config_edit, session_title_instructions, nested_agents, advisor,
    ],
    pre(info): { admin_view: info.offers_admin_view() },
    set(info): {
        admin_view_on: !info.admin_view_off,
        is_admin: info.is_admin && !info.admin_view_off,
    },
});

struct_from!(CoreMcpService => McpServiceRecord {
    same: [id, title, description, connected, tools],
    pre(service): {
        accepts_token: service.accepts_token(),
        can_disconnect: service.can_disconnect(),
        connects_in_browser: !service.connected && !service.accepts_token() && service.auth != "none",
    },
});

struct_from!(omnigent_core::creation::CreationHost => ImportHostRecord { same: [host_id, name] });
struct_from!(omnigent_core::sessions::SessionPage => ArchivedSessionPage {
    same: [next_cursor], vec_into: [sessions],
});
struct_from!(omnigent_core::sessions::ArchivedProjectMemberships => ArchivedProjectMembershipPage {
    same: [next_cursor],
    set(page): {
        labels: page.labels.into_iter().collect(),
        ids: page.ids.into_iter().collect(),
    },
});
bidi_struct_from!(policy_core::PolicyRegistryEntry, PolicyRegistryEntry {
    same: [handler, name, description, is_factory, params],
    pre_b(entry): { suggested_name: policy_core::suggested_policy_name(entry) },
});
struct_from!(agents_core::ManagedAgent => ManagedAgent {
    same: [id, name, description, harness, created_at, updated_at, builtin],
    pre(agent): { harness_label: agent.harness_label() },
});

impl From<AgentDraft> for agents_core::AgentDraft {
    fn from(draft: AgentDraft) -> Self {
        Self {
            name: draft.name,
            description: draft.description,
            instructions: draft.instructions,
            harness: draft.harness,
            model: draft.model,
            mcp_servers: draft
                .mcp_servers
                .into_iter()
                .map(|server| match server.transport {
                    McpTransport::Stdio => agents_core::McpServerDraft::Stdio {
                        name: server.name,
                        command: server.command,
                        args: server
                            .arguments
                            .split_whitespace()
                            .map(str::to_owned)
                            .collect(),
                        env: agents_core::key_value_lines(&server.environment),
                    },
                    McpTransport::Http => agents_core::McpServerDraft::Http {
                        name: server.name,
                        url: server.url,
                        headers: agents_core::key_value_lines(&server.headers),
                    },
                })
                .collect(),
        }
    }
}

impl From<ext_core::ExtensionHostError> for ExtensionHostFault {
    fn from(error: ext_core::ExtensionHostError) -> Self {
        Self::Failed {
            code: error.code,
            message: error.message,
        }
    }
}

fn parsed_params(params_json: Option<&str>) -> Option<Value> {
    params_json.and_then(|text| serde_json::from_str(text).ok())
}

fn ext_param<T>(
    params_json: Option<String>,
    parse: impl FnOnce(Option<&Value>) -> Result<T, ext_core::ExtensionHostError>,
) -> Result<T, ExtensionHostFault> {
    Ok(parse(parsed_params(params_json.as_deref()).as_ref())?)
}

macro_rules! extension_param_fns {
    ($( $(#[$meta:meta])* $name:ident -> $ret:ty : $parser:path; )+) => {
        $(
            $(#[$meta])*
            ///
            /// # Errors
            ///
            /// Returns [`ExtensionHostFault`] for invalid parameters.
            #[uniffi::export]
            pub fn $name(params_json: Option<String>) -> Result<$ret, ExtensionHostFault> {
                ext_param(params_json, $parser)
            }
        )+
    };
}

extension_param_fns! {
    /// Parses the session id parameter for extension navigation and PR calls.
    extension_session_id -> String : ext_core::session_id_param;
    /// Parses the optional project parameter for `navigation.openNewSession`.
    extension_new_session_project -> Option<String> : ext_core::new_session_project_param;
    /// Parses the URL parameter for `navigation.openExternal`.
    extension_external_url -> String : ext_core::external_url_param;
    /// Parses the trimmed project name for `projects.create`.
    extension_project_name -> String : ext_core::project_name_param;
    /// Parses the storage key for `storage.user.get` and `storage.user.delete`.
    extension_storage_key -> String : ext_core::storage_key_param;
    /// Parses key and value for `storage.user.set`.
    extension_storage_write -> ExtensionStorageWrite : ext_core::storage_write_param;
    /// Parses session page parameters for `sessions.listPage` and `sessions.getCached`.
    extension_session_page_request -> ExtensionSessionPageRequest : ext_core::session_page_request;
}

export_fns! {
    /// Lists local session import sources in menu order.
    fn import_sources() -> Vec<ImportSourceRecord> => core::IMPORT_SOURCES
        .iter()
        .map(|source| ImportSourceRecord { id: source.id.to_owned(), title: source.title.to_owned() })
        .collect();
    /// Returns the maximum recent sessions read by one import.
    const fn max_import_limit() -> u32 => core::MAX_IMPORT_LIMIT;
    /// Returns the shortest password accepted by the server.
    fn min_password_length() -> u32 => u32::try_from(core::MIN_PASSWORD_CHARS).unwrap_or(u32::MAX);
    /// Lists harnesses selectable for custom agents in menu order.
    fn agent_harness_choices() -> Vec<AgentHarnessChoice> => agents_core::AGENT_HARNESSES
        .iter()
        .map(|(id, label)| AgentHarnessChoice { id: (*id).to_owned(), label: (*label).to_owned() })
        .collect();
    /// Returns why `draft` cannot be saved, if invalid.
    fn agent_draft_problem(draft: AgentDraft) -> Option<String>
        => agents_core::AgentDraft::from(draft).problem();
    /// Parses an inbound message from an extension page.
    fn extension_inbound(text: String, identity: ExtensionIdentity) -> Option<ExtensionInbound> => {
        Some(match ext_core::parse_inbound(&text, &identity)? {
            ext_core::ExtensionInbound::Ready => ExtensionInbound::Ready,
            ext_core::ExtensionInbound::Incompatible { sdk_api_version } => {
                ExtensionInbound::Incompatible { sdk_api_version }
            }
            ext_core::ExtensionInbound::Failed { message } => ExtensionInbound::Failed { message },
            ext_core::ExtensionInbound::Request { request_id, method, params } => {
                ExtensionInbound::Request {
                    request_id,
                    method,
                    params_json: params.map(|params| params.to_string()),
                }
            }
            ext_core::ExtensionInbound::Cancel { request_id } => {
                ExtensionInbound::Cancel { request_id }
            }
        })
    };
    /// Serializes an extension response message from `result_json`.
    fn extension_response_message(
        identity: ExtensionIdentity,
        request_id: String,
        method: String,
        result_json: String,
    ) -> String => serde_json::from_str::<Value>(&result_json).map_or_else(
        |_| ext_core::error_response_message(&identity, &request_id, "HostError", "Host call failed"),
        |result| ext_core::response_message(&identity, &request_id, &method, &result),
    );
    /// Serializes an event message for extension subscribers.
    fn extension_event_message(
        identity: ExtensionIdentity,
        event: String,
        value_json: String,
    ) -> Option<String> => {
        let value: Value = serde_json::from_str(&value_json).ok()?;
        ext_core::event_message(&identity, &event, &value)
    };
    /// Resolves the owned page route for `navigation.openPage`.
    fn extension_page_route(
        params_json: Option<String>,
        pages: Vec<ExtensionPage>,
    ) -> Result<String, ExtensionHostFault> => Ok(ext_core::page_route_param(
        parsed_params(params_json.as_deref()).as_ref(),
        &pages,
    )?);
    /// Encodes `sessions.listPage` output as JSON.
    fn extension_session_page_result(page: ExtensionSessionRows) -> Result<String, ExtensionHostFault>
        => Ok(ext_core::session_page_result(&page)?.to_string());
    /// Encodes `sessions.getCached` output as JSON.
    fn extension_cached_sessions_result(rows: Vec<ExtensionSessionRow>, limit: u32) -> String
        => ext_core::cached_sessions_result(&rows, limit).to_string();
    /// Encodes `projects.list` output as JSON.
    fn extension_projects_result(projects: Vec<ExtensionProjectRow>) -> String => {
        let projects: Vec<_> = projects.into_iter().map(|p| (p.id, p.name, p.icon)).collect();
        ext_core::cached_projects_result(&projects).to_string()
    };
    /// Encodes `projects.create` output as JSON.
    fn extension_project_result(project: ExtensionProjectRow) -> Result<String, ExtensionHostFault>
        => Ok(ext_core::project_result(project.id.as_deref(), &project.name, project.icon.as_deref())?
            .to_string());
    /// Encodes `sessions.pullRequest` output as JSON.
    fn extension_pull_request_result(number: u64, title: String, state: String, url: String) -> String
        => ext_core::pull_request_result(number, &title, &state, &url).to_string();
    /// Encodes `theme.getCurrent` and `theme.changed` payload as JSON.
    fn extension_theme_result(dark: bool) -> String => ext_core::theme_result(dark).to_string();
}

impl ClientCore {
    pub(crate) fn multipart_boundary(&self) -> Result<String, CoreError> {
        let bytes = omnigent_core::auth::EntropySource::random_bytes(self.inner.entropy()?, 16)
            .map_err(CoreError::from)?;
        Ok(format!(
            "omnigent-{}",
            omnigent_core::auth::pkce::base64url(&bytes)
        ))
    }

    pub(crate) fn random_host_id(&self) -> Result<String, CoreError> {
        let bytes = omnigent_core::auth::EntropySource::random_bytes(self.inner.entropy()?, 16)
            .map_err(CoreError::from)?;
        Ok(bytes
            .iter()
            .flat_map(|byte| [byte >> 4, byte & 0xf])
            .filter_map(|nibble| char::from_digit(u32::from(nibble), 16))
            .collect())
    }
}

session_methods! {
    /// Reads server settings capabilities for the caller.
    fwd server_settings_info() -> ServerSettingsInfo => into;
    /// Reads the caller's session title instructions.
    fwd session_title_instructions() -> SessionTitleInstructionsRecord;
    /// Saves or clears the caller's session title instructions.
    fwd save_session_title_instructions(instructions: Option<String> = d) -> SessionTitleInstructionsRecord;
    /// Lists all accounts (admins only).
    fwd server_members = members() -> Vec<ServerMemberRecord>;
    /// Removes an account by user id.
    fwd remove_server_member = remove_member(user_id: String = r) -> ();
    /// Resets an account's password and returns the new password.
    fwd reset_server_member_password = reset_member_password(user_id: String = r) -> String;
    /// Changes the caller's password.
    fwd change_password(current: String = r, new: String = r) -> ();
    /// Lists server-wide default policies.
    fwd default_policies() -> Vec<DefaultPolicyRecord>;
    /// Enables or disables a default policy.
    fwd set_default_policy_enabled(policy_id: String = r, enabled: bool) -> DefaultPolicyRecord;
    /// Deletes a default policy.
    fwd delete_default_policy(policy_id: String = r) -> ();
    /// Reads server-wide sharing settings (admins only).
    fwd sharing_settings() -> SharingSettingsRecord;
    /// Updates server-wide sharing settings.
    fwd update_sharing(update: SharingUpdateRecord = r) -> SharingSettingsRecord;
    /// Reads one page of archived sessions.
    fwd archived_sessions = archived_session_page(after: Option<String> = d, limit: u32) -> ArchivedSessionPage => into;
    /// Reads one page of archived sessions in `project`.
    fwd archived_sessions_in_project = archived_project_page(
        project: ProjectSummary = r,
        after: Option<String> = d,
        limit: u32,
    ) -> ArchivedSessionPage => into;
    /// Reads archived project memberships from one discovery page.
    fwd archived_project_memberships(
        after: Option<String> = d,
        limit: u32,
    ) -> ArchivedProjectMembershipPage => into;
    /// Lists available MCP registry services.
    fwd mcp_services() -> Vec<McpServiceRecord> => vec;
    /// Connects an MCP service with a personal token.
    fwd connect_mcp_service(service_id: String = r, token: String = r) -> ();
    /// Disconnects the caller from an MCP service.
    fwd disconnect_mcp_service(service_id: String = r) -> ();
    /// Lists tools offered by an MCP service for the caller.
    fwd test_mcp_service(service_id: String = r) -> Vec<String>;
    /// Reads the caller's connection to `provider`.
    fwd provider_connection(provider: String = r) -> ProviderConnectionRecord;
    /// Disconnects the caller's `provider` account.
    fwd disconnect_provider(provider: String = r) -> ();
    /// Lists online hosts able to import local sessions.
    fwd import_hosts() -> Vec<ImportHostRecord> => vec;
    /// Imports recent local sessions of `source` from `host_id`.
    fwd import_local_sessions(
        host_id: String = r,
        source: String = r,
        limit: u32,
        session_id: Option<String> = d,
    ) -> ImportResultRecord;
    /// Reads onboarding import review details for `host_id`.
    fwd import_review(host_id: String = r) -> ImportReview;
}

session_methods! {
    /// Lists built-in policy registry handlers.
    fwd policy_registry() -> Vec<PolicyRegistryEntry> => vec;
    /// Adds a default policy from a registry entry.
    async fn add_default_policy(
        entry: PolicyRegistryEntry,
        name: String,
        values: HashMap<String, String>,
    ) -> DefaultPolicyRecord => |s| async move {
        let values: BTreeMap<String, String> = values.into_iter().collect();
        s.add_default_policy(&entry.into(), &name, &values).await
    };
    /// Mints a single-use invite link for a new account.
    fwd invite_member(is_admin: bool) -> MemberInvite;
    /// Lists built-in or caller-owned managed agents.
    fwd managed_agents(mine: bool) -> Vec<ManagedAgent> => vec;
    /// Reads a caller-owned agent's configuration.
    fwd agent_config(agent_id: String = r) -> AgentConfig;
    /// Removes a caller-owned agent.
    fwd remove_agent(agent_id: String = r, force: bool) -> AgentRemoval;
    /// Lists enabled server extensions.
    fwd extensions() -> Vec<Extension>;
    /// Reads one bundle asset of `extension_id`.
    fwd extension_asset(extension_id: String = r, url: String = r) -> ExtensionAsset;
}

#[uniffi::export]
impl ClientCore {
    /// Sets whether the admin view cookie is active on the next connect.
    pub fn set_admin_view(&self, enabled: bool) {
        crate::engine::lock(&self.inner.auth).admin_view_off = !enabled;
    }

    /// Bundles and installs a custom agent from `draft`.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`] or [`CoreError::Entropy`].
    pub async fn install_agent(&self, draft: AgentDraft) -> Result<ManagedAgent, CoreError> {
        let draft = agents_core::AgentDraft::from(draft);
        if let Some(reason) = draft.problem() {
            return Err(omnigent_core::SessionError::InvalidInput { reason }.into());
        }
        let boundary = self.multipart_boundary()?;
        self.sessions()
            .install_agent_bundle(&draft.bundle(), "agent.tar.gz", &boundary)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// Creates and starts a session with an unsaved custom agent bundle.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`] or [`CoreError::Entropy`].
    pub async fn create_session_with_agent(
        &self,
        draft: AgentDraft,
        selection: CreationSelection,
        title: String,
    ) -> Result<BundledSession, CoreError> {
        let boundary = self.multipart_boundary()?;
        let created = self
            .sessions()
            .create_session_with_agent(&draft.into(), &selection, &title, &boundary)
            .await
            .map_err(CoreError::from)?;
        Ok(BundledSession {
            receipt: created.receipt.into(),
            launch: created.launch.into(),
        })
    }

    /// Installs a user-supplied `.tar.gz` agent bundle.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`] or [`CoreError::Entropy`].
    pub async fn install_agent_bundle(
        &self,
        bundle: Vec<u8>,
        filename: String,
    ) -> Result<ManagedAgent, CoreError> {
        let boundary = self.multipart_boundary()?;
        self.sessions()
            .install_agent_bundle(&bundle, &filename, &boundary)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// Saves changed fields of `edit` over `current` agent config.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub async fn update_agent_config(
        &self,
        current: AgentConfig,
        edit: AgentConfigEdit,
    ) -> Result<AgentConfig, CoreError> {
        let patch = agents_core::config_patch(&current, &edit)
            .map_err(|reason| omnigent_core::SessionError::InvalidInput { reason })?;
        if patch.as_object().is_some_and(serde_json::Map::is_empty) {
            return Ok(current);
        }
        self.sessions()
            .update_agent_config(&current.id, current.etag.as_deref(), &patch)
            .await
            .map_err(CoreError::from)
    }

    /// Reads one session page for extension `sessions.listPage`.
    ///
    /// # Errors
    ///
    /// Returns [`ExtensionHostFault`].
    pub async fn extension_session_rows(
        &self,
        request: ExtensionSessionPageRequest,
    ) -> Result<ExtensionSessionRows, ExtensionHostFault> {
        self.sessions()
            .extension_session_rows(&request)
            .await
            .map_err(ExtensionHostFault::from)
    }

    /// Reads a gadget directory page for the signed-in viewer.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub async fn gadget_directory(
        &self,
        directory: GadgetDirectory,
        after: Option<String>,
    ) -> Result<GadgetDirectoryPage, CoreError> {
        let scope = match &directory {
            GadgetDirectory::Owned => gadgets_core::GadgetDirectory::Owned,
            GadgetDirectory::Pinned => gadgets_core::GadgetDirectory::Pinned,
            GadgetDirectory::Shared => gadgets_core::GadgetDirectory::Shared,
            GadgetDirectory::Session { id } => gadgets_core::GadgetDirectory::Session(id),
        };
        self.sessions()
            .gadget_directory(scope, after.as_deref())
            .await
            .map_err(CoreError::from)
    }
}
