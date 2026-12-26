//! Server settings, custom agent launches, extensions bridge, and gadgets.

use omnigent_core::custom_agents as agents_core;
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
use omnigent_core::server_admin::{self as core, McpService as CoreMcpService};
pub use omnigent_core::user_settings::SessionTitleInstructions as SessionTitleInstructionsRecord;
use serde_json::Value;

use crate::client::ClientCore;
use crate::creation::{CreationReceipt, CreationSelection, RunnerLaunch};
use crate::macros::{enum_from, export_fns, ffi_enums, ffi_records, session_methods, struct_from};

ffi_records! {
    [Clone, PartialEq, Eq]
    pub struct ServerSettingsInfo {
        user_id: String, is_admin: bool, single_user: bool, accounts_enabled: bool,
        mcp_registry: bool, connections: Vec<String>, archive_worktree_cleanup: bool,
        ?has_login_session: bool, ?custom_agents: bool, ?session_title_instructions: bool,
        ?nested_agents: bool, ?advisor: bool, ?admin_view: bool,
        #[uniffi(default = true)] admin_view_on: bool,
    }
    pub struct McpServiceRecord {
        id: String, title: String, description: Option<String>, connected: bool,
        accepts_token: bool,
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

struct_from! {
    core::ServerSettingsInfo => ServerSettingsInfo {
        same: [
            user_id, single_user, accounts_enabled, mcp_registry, connections,
            archive_worktree_cleanup, has_login_session, custom_agents,
            session_title_instructions, nested_agents, advisor,
        ],
        pre(i): { admin_view: i.offers_admin_view() },
        set(i): { admin_view_on: !i.admin_view_off, is_admin: i.is_admin && !i.admin_view_off },
    };
    CoreMcpService => McpServiceRecord {
        same: [id, title, description, connected],
        pre(s): { accepts_token: s.accepts_token() },
    };
    agents_core::ManagedAgent => ManagedAgent {
        same: [id, name, description, harness, created_at, updated_at, builtin],
        pre(a): { harness_label: a.harness_label() },
    };
    AgentDraft => agents_core::AgentDraft {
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
    };
}

enum_from! {
    ext_core::ExtensionInbound => ExtensionInbound {
        unit: [Ready],
        S::Incompatible { sdk_api_version } => Self::Incompatible { sdk_api_version },
        S::Failed { message } => Self::Failed { message },
        S::Request { request_id, method, params } => Self::Request { request_id, method, params_json: params.map(|p| p.to_string()) },
        S::Cancel { request_id } => Self::Cancel { request_id },
    };
}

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
    fn agent_harness_choices() -> Vec<AgentHarnessChoice>
        => agents_core::AGENT_HARNESSES.iter().map(|(id, label)| AgentHarnessChoice { id: (*id).to_owned(), label: (*label).to_owned() }).collect();
    fn agent_draft_problem(draft: AgentDraft) -> Option<String> => agents_core::AgentDraft::from(draft).problem();
    fn extension_inbound(text: String, identity: ExtensionIdentity) -> Option<ExtensionInbound>
        => ext_core::parse_inbound(&text, &identity).map(Into::into);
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
    fwd change_password(current: String = r, new: String = r) -> ();
    fwd mcp_services() -> Vec<McpServiceRecord> => vec;
    fwd import_review(host_id: String = r) -> ImportReview;
    fwd extensions() -> Vec<Extension>;
    fwd extension_asset(extension_id: String = r, url: String = r) -> ExtensionAsset;
    fn set_admin_view(enabled: bool) -> () => raw |this| {
        crate::engine::lock(&this.inner.auth).admin_view_off = !enabled;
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
