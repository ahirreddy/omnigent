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
use crate::macros::{
    bidi_struct_from, export_fns, ffi_enums, ffi_records, session_methods, struct_from,
};
use crate::sessions::{ProjectSummary, SessionSummary};

ffi_records! {
    [Clone, PartialEq, Eq]
    pub struct ServerSettingsInfo {
        user_id: String, is_admin: bool, single_user: bool, accounts_enabled: bool,
        mcp_registry: bool, connections: Vec<String>, archive_worktree_cleanup: bool,
        ?has_login_session: bool, ?custom_agents: bool, ?agent_detail: bool,
        ?agent_config_edit: bool, ?session_title_instructions: bool, ?nested_agents: bool,
        ?advisor: bool, ?admin_view: bool, #[uniffi(default = true)] admin_view_on: bool,
    }
    pub struct McpServiceRecord {
        id: String, title: String, description: Option<String>, connected: bool,
        tools: Vec<String>, accepts_token: bool, can_disconnect: bool, connects_in_browser: bool,
    }
    pub struct ImportHostRecord { host_id: String, name: String }
    pub struct ImportSourceRecord { id: String, title: String }
    [Clone, PartialEq, Eq]
    pub struct ArchivedSessionPage { sessions: Vec<SessionSummary>, next_cursor: Option<String> }
    [Clone, PartialEq, Eq]
    pub struct ArchivedProjectMembershipPage {
        labels: Vec<String>, ids: Vec<String>, next_cursor: Option<String>,
    }
    pub struct PolicyRegistryEntry {
        handler: String, name: String, description: String, is_factory: bool,
        params: Vec<PolicyParam>, suggested_name: String,
    }
    pub struct AgentHarnessChoice { id: String, label: String }
    pub struct McpServerForm {
        name: String, transport: McpTransport, command: String, arguments: String,
        environment: String, url: String, headers: String,
    }
    pub struct AgentDraft {
        name: String, description: String, instructions: String, harness: String,
        model: String, mcp_servers: Vec<McpServerForm>,
    }
    pub struct ManagedAgent {
        id: String, name: String, description: Option<String>, harness: Option<String>,
        harness_label: String, created_at: Option<u64>, updated_at: Option<u64>, builtin: bool,
    }
    [Clone, PartialEq, Eq]
    pub struct BundledSession { receipt: CreationReceipt, launch: RunnerLaunch }
    pub struct ExtensionProjectRow { id: Option<String>, name: String, icon: Option<String> }
}

ffi_enums! {
    [Clone, Copy, PartialEq, Eq, Hash]
    pub enum McpTransport { Stdio, Http }
    [Clone, PartialEq]
    pub enum ExtensionInbound {
        Ready, Incompatible { sdk_api_version: f64 }, Failed { message: String },
        Request { request_id: String, method: String, params_json: Option<String> },
        Cancel { request_id: String },
    }
    []
    pub enum GadgetDirectory { Owned, Shared, Pinned, Session { id: String } }
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum ExtensionHostFault {
    #[error("{code}: {message}")]
    Failed { code: String, message: String },
}

struct_from!(core::ServerSettingsInfo => ServerSettingsInfo {
    same: [
        user_id, single_user, accounts_enabled, mcp_registry, connections,
        archive_worktree_cleanup, has_login_session, custom_agents, agent_detail,
        agent_config_edit, session_title_instructions, nested_agents, advisor,
    ],
    pre(i): { admin_view: i.offers_admin_view() },
    set(i): { admin_view_on: !i.admin_view_off, is_admin: i.is_admin && !i.admin_view_off },
});
struct_from!(CoreMcpService => McpServiceRecord {
    same: [id, title, description, connected, tools],
    pre(s): {
        accepts_token: s.accepts_token(),
        can_disconnect: s.can_disconnect(),
        connects_in_browser: !s.connected && !s.accepts_token() && s.auth != "none",
    },
});
struct_from!(omnigent_core::creation::CreationHost => ImportHostRecord { same: [host_id, name] });
struct_from!(omnigent_core::sessions::SessionPage => ArchivedSessionPage {
    same: [next_cursor], vec_into: [sessions],
});
struct_from!(omnigent_core::sessions::ArchivedProjectMemberships => ArchivedProjectMembershipPage {
    same: [next_cursor],
    set(p): { labels: p.labels.into_iter().collect(), ids: p.ids.into_iter().collect() },
});
bidi_struct_from!(policy_core::PolicyRegistryEntry, PolicyRegistryEntry {
    same: [handler, name, description, is_factory, params],
    pre_b(e): { suggested_name: policy_core::suggested_policy_name(e) },
});
struct_from!(agents_core::ManagedAgent => ManagedAgent {
    same: [id, name, description, harness, created_at, updated_at, builtin],
    pre(a): { harness_label: a.harness_label() },
});
struct_from!(AgentDraft => agents_core::AgentDraft {
    same: [name, description, instructions, harness, model],
    set(d): {
        mcp_servers: d.mcp_servers.into_iter().map(|s| match s.transport {
            McpTransport::Stdio => agents_core::McpServerDraft::Stdio {
                name: s.name, command: s.command,
                args: s.arguments.split_whitespace().map(str::to_owned).collect(),
                env: agents_core::key_value_lines(&s.environment),
            },
            McpTransport::Http => agents_core::McpServerDraft::Http {
                name: s.name, url: s.url, headers: agents_core::key_value_lines(&s.headers),
            },
        }).collect(),
    },
});

impl From<ext_core::ExtensionHostError> for ExtensionHostFault {
    fn from(e: ext_core::ExtensionHostError) -> Self {
        Self::Failed {
            code: e.code,
            message: e.message,
        }
    }
}

fn parsed_params(params_json: Option<&str>) -> Option<Value> {
    params_json.and_then(|t| serde_json::from_str(t).ok())
}

macro_rules! extension_param_fns {
    ($( $n:ident -> $r:ty : $p:path; )+) => {
        $(#[uniffi::export]
            pub fn $n(params_json: Option<String>) -> Result<$r, ExtensionHostFault> {
                Ok($p(parsed_params(params_json.as_deref()).as_ref())?)
            }
        )+
    };
}

extension_param_fns! {
    extension_session_id -> String : ext_core::session_id_param;
    extension_new_session_project -> Option<String> : ext_core::new_session_project_param;
    extension_external_url -> String : ext_core::external_url_param;
    extension_project_name -> String : ext_core::project_name_param;
    extension_storage_key -> String : ext_core::storage_key_param;
    extension_storage_write -> ExtensionStorageWrite : ext_core::storage_write_param;
    extension_session_page_request -> ExtensionSessionPageRequest : ext_core::session_page_request;
}

export_fns! {
    fn import_sources() -> Vec<ImportSourceRecord>
        => core::IMPORT_SOURCES.iter().map(|s| ImportSourceRecord { id: s.id.to_owned(), title: s.title.to_owned() }).collect();
    fn agent_harness_choices() -> Vec<AgentHarnessChoice>
        => agents_core::AGENT_HARNESSES.iter().map(|(id, label)| AgentHarnessChoice { id: (*id).to_owned(), label: (*label).to_owned() }).collect();
    fn agent_draft_problem(draft: AgentDraft) -> Option<String> => agents_core::AgentDraft::from(draft).problem();
    fn extension_inbound(text: String, identity: ExtensionIdentity) -> Option<ExtensionInbound> => Some(match ext_core::parse_inbound(&text, &identity)? {
        ext_core::ExtensionInbound::Ready => ExtensionInbound::Ready,
        ext_core::ExtensionInbound::Incompatible { sdk_api_version } => ExtensionInbound::Incompatible { sdk_api_version },
        ext_core::ExtensionInbound::Failed { message } => ExtensionInbound::Failed { message },
        ext_core::ExtensionInbound::Request { request_id, method, params } => ExtensionInbound::Request {
            request_id, method, params_json: params.map(|p| p.to_string()),
        },
        ext_core::ExtensionInbound::Cancel { request_id } => ExtensionInbound::Cancel { request_id },
    });
    fn extension_response_message(identity: ExtensionIdentity, request_id: String, method: String, result_json: String) -> String
        => serde_json::from_str::<Value>(&result_json).map_or_else(
            |_| ext_core::error_response_message(&identity, &request_id, "HostError", "Host call failed"),
            |result| ext_core::response_message(&identity, &request_id, &method, &result),
        );
    fn extension_event_message(identity: ExtensionIdentity, event: String, value_json: String) -> Option<String>
        => ext_core::event_message(&identity, &event, &serde_json::from_str::<Value>(&value_json).ok()?);
    fn extension_page_route(params_json: Option<String>, pages: Vec<ExtensionPage>) -> Result<String, ExtensionHostFault>
        => Ok(ext_core::page_route_param(parsed_params(params_json.as_deref()).as_ref(), &pages)?);
    fn extension_session_page_result(page: ExtensionSessionRows) -> Result<String, ExtensionHostFault>
        => Ok(ext_core::session_page_result(&page)?.to_string());
    fn extension_cached_sessions_result(rows: Vec<ExtensionSessionRow>, limit: u32) -> String
        => ext_core::cached_sessions_result(&rows, limit).to_string();
    fn extension_projects_result(projects: Vec<ExtensionProjectRow>) -> String => {
        let rows: Vec<_> = projects.into_iter().map(|p| (p.id, p.name, p.icon)).collect();
        ext_core::cached_projects_result(&rows).to_string()
    };
    fn extension_project_result(project: ExtensionProjectRow) -> Result<String, ExtensionHostFault>
        => Ok(ext_core::project_result(project.id.as_deref(), &project.name, project.icon.as_deref())?.to_string());
    fn extension_pull_request_result(number: u64, title: String, state: String, url: String) -> String
        => ext_core::pull_request_result(number, &title, &state, &url).to_string();
    fn extension_theme_result(dark: bool) -> String => ext_core::theme_result(dark).to_string();
}

impl ClientCore {
    pub(crate) fn random_host_id(&self) -> Result<String, crate::errors::CoreError> {
        Ok(self
            .inner
            .random_bytes(16)?
            .iter()
            .flat_map(|b| [b >> 4, b & 0xf])
            .filter_map(|n| char::from_digit(u32::from(n), 16))
            .collect())
    }
}

session_methods! {
    fwd server_settings_info() -> ServerSettingsInfo => into;
    fwd session_title_instructions() -> SessionTitleInstructionsRecord;
    fwd save_session_title_instructions(instructions: Option<String> = d) -> SessionTitleInstructionsRecord;
    fwd server_members = members() -> Vec<ServerMemberRecord>;
    fwd remove_server_member = remove_member(user_id: String = r) -> ();
    fwd reset_server_member_password = reset_member_password(user_id: String = r) -> String;
    fwd change_password(current: String = r, new: String = r) -> ();
    fwd default_policies() -> Vec<DefaultPolicyRecord>;
    fwd set_default_policy_enabled(policy_id: String = r, enabled: bool) -> DefaultPolicyRecord;
    fwd delete_default_policy(policy_id: String = r) -> ();
    fwd sharing_settings() -> SharingSettingsRecord;
    fwd update_sharing(update: SharingUpdateRecord = r) -> SharingSettingsRecord;
    fwd archived_sessions = archived_session_page(after: Option<String> = d, limit: u32) -> ArchivedSessionPage => into;
    fwd archived_sessions_in_project = archived_project_page(project: ProjectSummary = r, after: Option<String> = d, limit: u32) -> ArchivedSessionPage => into;
    fwd archived_project_memberships(after: Option<String> = d, limit: u32) -> ArchivedProjectMembershipPage => into;
    fwd mcp_services() -> Vec<McpServiceRecord> => vec;
    fwd connect_mcp_service(service_id: String = r, token: String = r) -> ();
    fwd disconnect_mcp_service(service_id: String = r) -> ();
    fwd test_mcp_service(service_id: String = r) -> Vec<String>;
    fwd provider_connection(provider: String = r) -> ProviderConnectionRecord;
    fwd disconnect_provider(provider: String = r) -> ();
    fwd import_hosts() -> Vec<ImportHostRecord> => vec;
    fwd import_local_sessions(host_id: String = r, source: String = r, limit: u32, session_id: Option<String> = d) -> ImportResultRecord;
    fwd import_review(host_id: String = r) -> ImportReview;
}

session_methods! {
    fwd policy_registry() -> Vec<PolicyRegistryEntry> => vec;
    async fn add_default_policy(entry: PolicyRegistryEntry, name: String, values: HashMap<String, String>) -> DefaultPolicyRecord => |s| async move {
        let values: BTreeMap<_, _> = values.into_iter().collect();
        s.add_default_policy(&entry.into(), &name, &values).await
    };
    fwd invite_member(is_admin: bool) -> MemberInvite;
    fwd managed_agents(mine: bool) -> Vec<ManagedAgent> => vec;
    fwd agent_config(agent_id: String = r) -> AgentConfig;
    fwd remove_agent(agent_id: String = r, force: bool) -> AgentRemoval;
    fwd extensions() -> Vec<Extension>;
    fwd extension_asset(extension_id: String = r, url: String = r) -> ExtensionAsset;
    fn set_admin_view(enabled: bool) -> () => raw |this| {
        crate::engine::lock(&this.inner.auth).admin_view_off = !enabled;
    };
    async fn install_agent(draft: AgentDraft) -> ManagedAgent => raw |this| {
        let draft = agents_core::AgentDraft::from(draft);
        if let Some(reason) = draft.problem() {
            return Err(omnigent_core::SessionError::InvalidInput { reason }.into());
        }
        let boundary = this.inner.multipart_boundary()?;
        Ok(this.sessions().install_agent_bundle(&draft.bundle(), "agent.tar.gz", &boundary).await?.into())
    };
    async fn create_session_with_agent(draft: AgentDraft, selection: CreationSelection, title: String) -> BundledSession => raw |this| {
        let boundary = this.inner.multipart_boundary()?;
        let c = this.sessions().create_session_with_agent(&draft.into(), &selection, &title, &boundary).await?;
        Ok(BundledSession { receipt: c.receipt.into(), launch: c.launch.into() })
    };
    async fn install_agent_bundle(bundle: Vec<u8>, filename: String) -> ManagedAgent => raw |this| {
        let boundary = this.inner.multipart_boundary()?;
        Ok(this.sessions().install_agent_bundle(&bundle, &filename, &boundary).await?.into())
    };
    async fn update_agent_config(current: AgentConfig, edit: AgentConfigEdit) -> AgentConfig => raw |this| {
        let patch = agents_core::config_patch(&current, &edit)
            .map_err(|reason| omnigent_core::SessionError::InvalidInput { reason })?;
        if patch.as_object().is_some_and(serde_json::Map::is_empty) {
            return Ok(current);
        }
        Ok(this.sessions().update_agent_config(&current.id, current.etag.as_deref(), &patch).await?)
    };
    async fn extension_session_rows(request: ExtensionSessionPageRequest) -> Result<ExtensionSessionRows, ExtensionHostFault> => raw |this|
        this.sessions().extension_session_rows(&request).await.map_err(ExtensionHostFault::from);
    async fn gadget_directory(directory: GadgetDirectory, after: Option<String>) -> GadgetDirectoryPage => raw |this| {
        let scope = match &directory {
            GadgetDirectory::Owned => gadgets_core::GadgetDirectory::Owned,
            GadgetDirectory::Pinned => gadgets_core::GadgetDirectory::Pinned,
            GadgetDirectory::Shared => gadgets_core::GadgetDirectory::Shared,
            GadgetDirectory::Session { id } => gadgets_core::GadgetDirectory::Session(id),
        };
        Ok(this.sessions().gadget_directory(scope, after.as_deref()).await?)
    };
}
