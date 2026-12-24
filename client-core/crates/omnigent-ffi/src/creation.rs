//! Session creation.
//!
//! The host and agent catalog, the workspace picker, the host's model preview, and
//! `POST /v1/sessions` with an optional first message. The rules are `omnigent_core::creation`'s;
//! the REST calls are the core client's.

use omnigent_core::create as core_create;
use omnigent_core::creation as core;
pub use omnigent_core::creation::{
    AgentPickerSection, CreationGit, CreationSelection, CreationWorkspace, HostDirectoryListing,
    HostEntry, HostWorktree,
};

use crate::client::{ClientCore, MessageSent};
use crate::configuration::{
    ApprovalModeMenu, HarnessStatus, ModelChoice, harness_map, harness_statuses,
};
use crate::engine::Msg;
use crate::errors::CoreError;
use crate::macros::{bidi_struct_from, map_struct, map_vec, session_methods};
use crate::sessions::SessionSummary;

/// One `GET /v1/hosts` row.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct CreationHost {
    /// Host id.
    pub host_id: String,
    /// Display name.
    pub name: String,
    /// `online`, `offline`, ...
    pub status: String,
    /// Set for managed sandbox hosts, which this client cannot create sessions on.
    pub sandbox_provider: Option<String>,
    /// Per-harness readiness, when reported.
    pub configured_harnesses: Option<Vec<HarnessStatus>>,
    /// Online and not a managed sandbox.
    #[uniffi(default)]
    pub is_available: bool,
}

/// One `GET /v1/agents` row.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct CreationAgent {
    /// Durable agent id.
    pub id: String,
    /// Display name.
    pub name: String,
    /// Harness as sent (aliases included).
    pub harness: Option<String>,
    /// Description.
    pub description: Option<String>,
    /// The canonical harness id.
    #[uniffi(default)]
    pub harness_id: String,
    /// The harness display label.
    #[uniffi(default)]
    pub harness_label: String,
    /// This app can create a session for the agent's harness.
    #[uniffi(default)]
    pub supports_creation: bool,
    /// The host can preview models for the agent's harness.
    #[uniffi(default)]
    pub supports_model_preview: bool,
    /// The server's `builtin` flag; `None` from servers that predate it.
    #[uniffi(default)]
    pub builtin: Option<bool>,
    /// One of the caller's own agents.
    #[uniffi(default)]
    pub mine: bool,
    /// Last change, in seconds since 1970.
    #[uniffi(default)]
    pub changed_at: Option<u64>,
    /// Where the new-session picker lists it.
    pub picker_section: AgentPickerSection,
    /// A harness listed inline rather than under "Other…".
    #[uniffi(default)]
    pub is_primary_harness: bool,
    /// The order within its section, lowest first.
    #[uniffi(default)]
    pub picker_rank: u32,
}

/// The hosts and agents a session can be created with.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct CreationCatalog {
    /// Hosts, de-duplicated by id.
    pub hosts: Vec<CreationHost>,
    /// Agents, de-duplicated by id: the server's catalog, then the caller's own.
    pub agents: Vec<CreationAgent>,
    /// `/v1/info.agent_install`: the caller's own agents are listed.
    #[uniffi(default)]
    pub agent_install: bool,
    /// `/v1/info.managed_sandboxes_enabled`: sessions can start on a new sandbox.
    #[uniffi(default)]
    pub managed_sandboxes: bool,
    /// `/v1/info.sandbox_providers`, the default first.
    #[uniffi(default)]
    pub sandbox_providers: Vec<String>,
    /// `/v1/info.features.codex_plan_at_launch`: a Codex session can start in Plan mode.
    #[uniffi(default)]
    pub codex_plan_at_launch: bool,
    /// `/v1/info.sandbox_provider`: the default sandbox provider.
    #[uniffi(default)]
    pub default_sandbox_provider: Option<String>,
    /// `/v1/info.move_to_managed_sandbox`: a session on a host can move into a new sandbox.
    #[uniffi(default)]
    pub move_to_managed_sandbox: bool,
    /// Providers that take a session moved in (`accepts_session_move`).
    #[uniffi(default)]
    pub session_move_providers: Vec<String>,
    /// Providers that clone several repositories.
    #[uniffi(default)]
    pub multi_repo_providers: Vec<String>,
    /// Providers whose sandboxes preview a model catalog.
    #[uniffi(default)]
    pub model_preview_providers: Vec<String>,
    /// Providers whose catalog is the gateway's default list: any harness takes a model there,
    /// with the model's own efforts.
    #[uniffi(default)]
    pub default_model_providers: Vec<String>,
    /// `features.sandbox_profiles`.
    #[uniffi(default)]
    pub sandbox_profiles: bool,
    /// `request_managed_sandbox_host_id`.
    #[uniffi(default)]
    pub mints_sandbox_host_id: bool,
    /// GitHub is an enabled connection: the repository picker lists the caller's repos.
    #[uniffi(default)]
    pub github_connection: bool,
    /// `session_fork_workspaces`.
    #[uniffi(default)]
    pub fork_workspaces: bool,
    /// Settings lists and edits custom agents (`agent_install`).
    #[uniffi(default)]
    pub custom_agents_settings: bool,
    /// `agent_detail`: an agent's configuration can be read.
    #[uniffi(default)]
    pub agent_detail: bool,
    /// `smart_routing_enabled` with a router for native Claude Code and Codex panes.
    #[uniffi(default)]
    pub smart_routing: bool,
    /// `sibling_sessions`: the caller can add nested agents (anything but `true` is off).
    #[uniffi(default)]
    pub sibling_sessions: bool,
    /// `sibling_session_destinations`: where a nested agent may start. The core always sets it;
    /// `nil` (a record built without it) reads as `.anyHost`, as a server that omits it means.
    #[uniffi(default)]
    pub sibling_session_destinations: Option<crate::sessions::SiblingSessionDestinations>,
    /// `enabled_connections` has `mcp`: a session can start with server-configured MCP
    /// services.
    #[uniffi(default)]
    pub mcp_registry: bool,
    /// What an automation running in the default provider's sandboxes should know.
    #[uniffi(default)]
    pub automation_sandbox_notice: Option<String>,
    /// `picker.default_agent_name`: the agent a new session starts with when none was picked.
    #[uniffi(default)]
    pub default_agent_name: Option<String>,
    /// `picker.restrict_to_agent_names`: the only agents offered; the core already left the
    /// rest out of `agents`.
    #[uniffi(default)]
    pub restrict_to_agent_names: Vec<String>,
}

/// A new sandbox for a session.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SandboxTarget {
    /// The provider; `None` takes the server's default.
    pub provider: Option<String>,
    /// The profile to launch with.
    pub profile: Option<crate::sandbox::SandboxProfile>,
    /// `<url>[#<branch>]` repositories; empty for an empty sandbox.
    pub workspaces: Vec<String>,
}

/// What a successful `POST /v1/sessions` returned.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CreationReceipt {
    /// The created session.
    pub session_id: String,
    /// Its summary, when the body is a snapshot this client can read.
    pub summary: Option<SessionSummary>,
}

/// How the first message of a newly created session went.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FirstMessage {
    /// Sent.
    Sent {
        /// The acknowledgement and the composer text.
        sent: MessageSent,
    },
    /// Not sent, or its outcome is unknown (`delivery_uncertain`). The session exists: retry the
    /// send to it, never the creation.
    Failed {
        /// Why.
        error: CoreError,
    },
}

/// A created session and its first message.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CreatedSession {
    /// The creation acknowledgement.
    pub receipt: CreationReceipt,
    /// The first message's outcome.
    pub first_message: FirstMessage,
}

impl SandboxTarget {
    pub(crate) fn into_core(self, host_id: String) -> core::SandboxTarget {
        core::SandboxTarget {
            provider: self.provider,
            profile: self.profile.map(|profile| (profile.id, profile.revision)),
            workspaces: self.workspaces,
            // Sent only to servers that ask clients to name a new sandbox's host.
            host_id: Some(host_id),
        }
    }
}

bidi_struct_from!(core::CreationHost, CreationHost {
    same: [host_id, name, status, sandbox_provider],
    pre_b(host): { is_available: host.is_available() },
    to_b(host): { configured_harnesses: host.configured_harnesses.map(harness_statuses) },
    to_a(host): { configured_harnesses: host.configured_harnesses.map(harness_map) },
});

bidi_struct_from!(core::CreationAgent, CreationAgent {
    same: [id, name, harness, description, builtin, mine, changed_at],
    pre_b(agent): {
        harness_id: agent.harness_id(),
        harness_label: agent.harness_label(),
        supports_creation: agent.supports_creation(),
        supports_model_preview: agent.supports_model_preview(),
        picker_section: agent.picker_section(),
        is_primary_harness: agent.is_primary_harness(),
        picker_rank: u32::try_from(agent.picker_rank()).unwrap_or(u32::MAX),
    },
});

impl From<core::CreationCatalog> for CreationCatalog {
    fn from(catalog: core::CreationCatalog) -> Self {
        let caps = catalog.capabilities;
        let custom_agents_settings = caps.custom_agents_settings_enabled();
        map_struct!(caps => Self {
            same: [
                agent_install, managed_sandboxes, codex_plan_at_launch, sandbox_providers,
                default_sandbox_provider, multi_repo_providers, model_preview_providers,
                default_model_providers, sandbox_profiles, mints_sandbox_host_id,
                github_connection, fork_workspaces, agent_detail, smart_routing,
                sibling_sessions, mcp_registry, default_agent_name, restrict_to_agent_names,
            ],
            set: {
                hosts: map_vec(catalog.hosts),
                agents: map_vec(catalog.agents),
                custom_agents_settings: custom_agents_settings,
                move_to_managed_sandbox: caps.sandbox_moves.enabled,
                session_move_providers: caps.sandbox_moves.providers,
                sibling_session_destinations: Some(caps.sibling_destinations),
                automation_sandbox_notice: caps.automation_notice,
            },
        })
    }
}

impl From<CreationCatalog> for core::CreationCatalog {
    fn from(catalog: CreationCatalog) -> Self {
        let capabilities = map_struct!(catalog => core::CreationCapabilities {
            same: [
                agent_install, managed_sandboxes, sandbox_providers, codex_plan_at_launch,
                default_sandbox_provider, multi_repo_providers, model_preview_providers,
                default_model_providers, sandbox_profiles, mints_sandbox_host_id,
                github_connection, fork_workspaces, agent_detail, smart_routing,
                sibling_sessions, mcp_registry, restrict_to_agent_names, default_agent_name,
            ],
            set: {
                sandbox_moves: core::SandboxMoves {
                    enabled: catalog.move_to_managed_sandbox,
                    providers: catalog.session_move_providers,
                },
                sibling_destinations: catalog.sibling_session_destinations.unwrap_or_default(),
                automation_notice: catalog.automation_sandbox_notice,
            },
        });
        Self {
            hosts: map_vec(catalog.hosts),
            agents: map_vec(catalog.agents),
            capabilities,
        }
    }
}

impl From<core::CreationReceipt> for CreationReceipt {
    fn from(receipt: core::CreationReceipt) -> Self {
        map_struct!(receipt => Self { same: [session_id], opt_into: [summary] })
    }
}

impl From<omnigent_core::events::MessageSent> for MessageSent {
    fn from(sent: omnigent_core::events::MessageSent) -> Self {
        Self {
            queued: sent.submission.queued,
            item_id: sent.submission.item_id,
            pending_id: sent.submission.pending_id,
            draft: sent.draft,
        }
    }
}

impl From<core_create::FirstMessage> for FirstMessage {
    fn from(first: core_create::FirstMessage) -> Self {
        match first {
            core_create::FirstMessage::Sent(sent) => Self::Sent { sent: sent.into() },
            core_create::FirstMessage::Failed(error) => Self::Failed {
                error: error.into(),
            },
        }
    }
}

impl From<core_create::CreatedSession> for CreatedSession {
    fn from(created: core_create::CreatedSession) -> Self {
        map_struct!(created => Self { into: [receipt, first_message] })
    }
}

/// Why `agent_id` cannot be created on `host_id` in `catalog`, or `None` when it can.
#[must_use]
#[uniffi::export]
pub fn creation_unavailable_reason(
    catalog: CreationCatalog,
    agent_id: String,
    host_id: String,
) -> Option<String> {
    core::CreationCatalog::from(catalog).unavailable_reason(&agent_id, &host_id)
}

/// The host's advisory warning about a selectable agent's CLI probe or credentials.
#[must_use]
#[uniffi::export]
pub fn creation_readiness_warning(
    catalog: CreationCatalog,
    agent_id: String,
    host_id: String,
) -> Option<String> {
    core::CreationCatalog::from(catalog).readiness_warning(&agent_id, &host_id)
}

/// A host-reported warning to show beside an agent in a defaults picker.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct HarnessPickerNotice {
    /// Short text for the menu row.
    pub label: String,
    /// The host reports that this harness cannot run.
    pub blocks_selection: bool,
}

/// The selected host's reported readiness for one harness.
#[must_use]
#[uniffi::export]
pub fn harness_picker_notice(
    readiness: crate::configuration::HarnessReadiness,
    harness: String,
) -> Option<HarnessPickerNotice> {
    readiness
        .picker_notice(&harness)
        .map(|(label, blocks_selection)| HarnessPickerNotice {
            label: label.to_owned(),
            blocks_selection,
        })
}

/// Why `selection` cannot be created with the host's advertised `models`, or `None` when it can:
/// readiness, an absolute workspace path, and an advertised, visible model.
#[must_use]
#[uniffi::export]
pub fn creation_validation_error(
    catalog: CreationCatalog,
    selection: CreationSelection,
    models: Vec<ModelChoice>,
) -> Option<String> {
    let models: Vec<omnigent_core::config::session::ModelChoice> =
        models.into_iter().map(Into::into).collect();
    core::CreationCatalog::from(catalog)
        .validate(&selection, &models)
        .err()
        .map(|error| error.to_string())
}

/// The approval modes a new session of `agent` can launch in, its default selected; `None` when
/// its harness takes no launch mode.
#[must_use]
#[uniffi::export]
pub fn creation_approval_mode_menu(agent: CreationAgent) -> Option<ApprovalModeMenu> {
    crate::configuration::launch_approval_mode_menu(core::CreationAgent::from(agent).wrapper())
}

/// Whether a session of `agent_id` can start in Plan mode through `plan_mode`: a native Codex
/// agent on a server that supports it. Claude Code uses its `plan` approval mode instead.
#[must_use]
#[uniffi::export]
pub fn creation_starts_in_plan_mode(catalog: CreationCatalog, agent_id: String) -> bool {
    core::CreationCatalog::from(catalog).starts_in_plan_mode(&agent_id)
}

/// Whether a new session of `agent_id` can turn Smart Routing on: the server routes native
/// panes and the agent runs Claude Code or Codex natively.
#[must_use]
#[uniffi::export]
pub fn creation_offers_smart_routing(catalog: CreationCatalog, agent_id: String) -> bool {
    core::CreationCatalog::from(catalog).offers_smart_routing(&agent_id)
}

/// The longest session title, in characters.
#[must_use]
#[uniffi::export]
pub fn max_session_title_chars() -> u32 {
    u32::try_from(core::MAX_TITLE_CHARS).unwrap_or(u32::MAX)
}

session_methods! {
    /// The hosts and agents a session can be created with.
    async fn creation_catalog() -> CreationCatalog => into |s| s.creation_catalog();
    /// Directories on `host_id` to offer as workspaces.
    async fn creation_workspaces(host_id: String) -> Vec<CreationWorkspace>
        => |s| s.creation_workspaces(&host_id);
    /// The directories in `path` on `host_id` (its home when `None`), for the folder browser.
    async fn host_directory(host_id: String, path: Option<String>) -> HostDirectoryListing
        => |s| s.host_directory(&host_id, path.as_deref());
    /// Checks a directory with one listing entry, returning the home path when available.
    async fn probe_host_directory(host_id: String, path: Option<String>) -> Option<String>
        => |s| s.probe_host_directory(&host_id, path.as_deref());
    /// The files and folders in the absolute `path` on `host_id`, for the new-session `@` menu.
    async fn host_entries(host_id: String, path: String) -> Vec<HostEntry>
        => |s| s.host_entries(&host_id, &path);
    /// The git worktrees of the repository at `path` on `host_id`, main first.
    async fn host_worktrees(host_id: String, path: String) -> Vec<HostWorktree>
        => |s| s.host_worktrees(&host_id, &path);
    /// The models `host_id` advertises for `agent_id`'s harness.
    async fn creation_models(agent_id: String, host_id: String) -> Vec<ModelChoice>
        => vec |s| s.creation_models(&agent_id, &host_id);
    /// The models `agent_id` can run on a new sandbox of `provider`.
    async fn sandbox_creation_models(agent_id: String, provider: String) -> Vec<ModelChoice>
        => vec |s| s.sandbox_creation_models(&agent_id, &provider);
    /// Creates a session for `selection` without a first message. Never retried.
    async fn create_session(selection: CreationSelection, title: String) -> CreationReceipt
        => into |s| s.create_session(&selection, &title);
    /// Creates a session whose first message, `text`, the caller sends next.
    async fn create_session_for_message(
        selection: CreationSelection,
        title: String,
        text: String,
    ) -> CreationReceipt
        => into |s| s.create_session_for_message(&selection, &title, &text);
    /// Sends the first message of a session just created with `create_session`. Never retried.
    async fn send_first_message(session_id: String, text: String) -> MessageSent
        => into |s| s.send_first_message(&session_id, &text);
}

#[uniffi::export]
impl ClientCore {
    /// Creates a session for `selection`'s agent and run configuration on a new sandbox the
    /// server provisions, as `target` describes (provider, profile, repositories). Returns once
    /// the session exists; its host binds when the sandbox registers. Never retried.
    ///
    /// # Errors
    ///
    /// As [`Self::create_session`].
    pub async fn create_sandbox_session(
        &self,
        selection: CreationSelection,
        target: SandboxTarget,
        title: String,
    ) -> Result<CreationReceipt, CoreError> {
        let target = target.into_core(self.random_host_id()?);
        self.sessions()
            .create_sandbox_session(&selection, &target, &title)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// Creates a session, then sends `text` to it. Once the session exists this returns `Ok`: a
    /// failed first message is [`FirstMessage::Failed`], to be retried with `send_message` to the
    /// new session, never by creating again.
    ///
    /// # Errors
    ///
    /// As [`Self::create_session`].
    pub async fn create_session_and_send(
        &self,
        selection: CreationSelection,
        title: String,
        text: String,
    ) -> Result<CreatedSession, CoreError> {
        let created = self
            .sessions()
            .create_session_and_send(&selection, &title, &text)
            .await
            .map_err(CoreError::from)?;
        if self.is_demo() && matches!(created.first_message, core_create::FirstMessage::Sent(_)) {
            self.post(Msg::DemoKick);
        }
        Ok(created.into())
    }
}
