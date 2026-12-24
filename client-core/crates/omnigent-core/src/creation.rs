//! Session creation: the host and agent catalog, readiness, and selection validation.
//!
//! Port of `NativeLab`'s `SessionCreation.swift`. Everything here is pure; the REST calls
//! (`GET /v1/hosts`, `GET /v1/agents`, `GET /v1/hosts/{id}/filesystem`, model options and
//! `POST /v1/sessions`) are [`crate::ClientCore`] methods in `client::create`.
//!
//! The rules:
//!
//! - An online host without a readiness report can launch a supported harness. Once it
//!   reports a nonempty inventory, a missing or broken harness is unavailable.
//! - A timed-out CLI probe and an SDK harness that may supply its own credentials are advisory.
//! - Offline hosts and managed-sandbox hosts are unavailable here.
//! - The workspace must be an absolute path, without NUL, and is never guessed.
//! - A model must be one the host advertises for the agent's harness, by its wire value, and not
//!   hidden. Leaving the model unset needs no model catalog at all.

use std::collections::BTreeMap;

use serde_json::{Map, Value};

use crate::client::fork::agent_root_name;
use crate::client::json::{as_object, opt_array, opt_bool, opt_object, opt_str, opt_u64, req_str};
use crate::client::sessions::SessionSummary;
use crate::config::approval::{
    CODEX_BYPASS_LABEL, is_codex_bypass, launch_approval_args, launch_approval_mode_menu,
};
use crate::config::session::{ModelChoice, canonical_harness, harness_label, is_sdk_harness};

/// What a host reports for one harness in `configured_harnesses`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum HarnessReadiness {
    /// `true`.
    Ready,
    /// `false`.
    NotReady,
    /// `"needs-auth"`: the harness needs a sign-in on the host.
    NeedsAuthentication,
    /// Any other value. Never treated as ready.
    Unknown,
    /// The CLI is not installed on the host.
    BinaryMissing,
    /// The installed CLI version is too old.
    VersionTooLow,
    /// The terminal multiplexer is unavailable on the host.
    TmuxUnavailable,
    /// The CLI did not respond to its version check.
    CliUnresponsive,
}

impl HarnessReadiness {
    /// A reported problem in the defaults picker and whether it prevents choosing that harness.
    #[must_use]
    pub fn picker_notice(self, harness: &str) -> Option<(&'static str, bool)> {
        Some(match self {
            Self::Ready => return None,
            Self::NotReady => ("Needs setup", true),
            Self::NeedsAuthentication if is_sdk_harness(Some(harness)) => {
                ("May need sign-in", false)
            }
            Self::NeedsAuthentication => ("Needs sign-in", true),
            Self::BinaryMissing => ("Not installed", true),
            Self::VersionTooLow => ("Outdated", true),
            Self::TmuxUnavailable => ("Needs tmux", true),
            Self::CliUnresponsive => ("CLI not responding", false),
            Self::Unknown => ("Readiness error", true),
        })
    }

    /// Maps one `configured_harnesses` value.
    #[must_use]
    pub fn from_value(value: &Value) -> Self {
        use crate::harness_setup::HarnessAvailability;
        match HarnessAvailability::from_value(value) {
            HarnessAvailability::Ready => Self::Ready,
            HarnessAvailability::NotConfigured => Self::NotReady,
            HarnessAvailability::NeedsAuth => Self::NeedsAuthentication,
            HarnessAvailability::BinaryMissing => Self::BinaryMissing,
            HarnessAvailability::VersionTooLow => Self::VersionTooLow,
            HarnessAvailability::TmuxUnavailable => Self::TmuxUnavailable,
            HarnessAvailability::Other { value: status } if status == "cli-unresponsive" => {
                Self::CliUnresponsive
            }
            HarnessAvailability::Other { .. } => Self::Unknown,
        }
    }
}

/// What a harness the host reports as `"needs-auth"` blocks with (the web's "Authentication
/// required"), unless it is an in-process SDK harness.
pub const AUTHENTICATION_REQUIRED: &str = "Authentication required. Sign in or add credentials on \
     the selected host before using this harness.";

/// The warning an in-process SDK harness reported as `"needs-auth"` carries instead (the web's
/// "Authentication may be required"): the agent may supply credentials the host cannot see.
pub const AUTHENTICATION_MAY_BE_REQUIRED: &str = "Authentication may be required. The selected \
     host reports no credentials for this harness. Launching may fail unless the agent supplies \
     its own.";

/// Why `harness`, reported as `"needs-auth"`, cannot be chosen; `None` for an in-process SDK
/// harness, which stays selectable with [`AUTHENTICATION_MAY_BE_REQUIRED`].
pub(crate) fn needs_authentication_reason(harness: Option<&str>) -> Option<String> {
    (!is_sdk_harness(harness)).then(|| AUTHENTICATION_REQUIRED.to_owned())
}

/// Decodes a `configured_harnesses` object. `Ok(None)` when absent or null.
pub(crate) fn configured_harnesses(
    object: &Map<String, Value>,
) -> Result<Option<BTreeMap<String, HarnessReadiness>>, String> {
    Ok(
        opt_object(object, "configured_harnesses")?.map(|harnesses| {
            harnesses
                .iter()
                .map(|(name, value)| (name.clone(), HarnessReadiness::from_value(value)))
                .collect()
        }),
    )
}

/// One `GET /v1/hosts` row.
#[derive(Debug, Clone, PartialEq, Eq)]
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
    pub configured_harnesses: Option<BTreeMap<String, HarnessReadiness>>,
}

impl CreationHost {
    /// Decodes one host row.
    ///
    /// # Errors
    ///
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, "host")?;
        Ok(Self {
            host_id: req_str(object, "host_id")?,
            name: req_str(object, "name")?,
            status: req_str(object, "status")?,
            sandbox_provider: opt_str(object, "sandbox_provider")?,
            configured_harnesses: configured_harnesses(object)?,
        })
    }

    /// Online and not a managed sandbox.
    #[must_use]
    pub fn is_available(&self) -> bool {
        self.status == "online" && self.sandbox_provider.is_none()
    }

    fn readiness(&self, harness: &str) -> Option<HarnessReadiness> {
        self.configured_harnesses
            .as_ref()
            .and_then(|harnesses| harnesses.get(harness).copied())
    }

    /// The readiness reported for `agent`'s harness, by its canonical id, else as sent.
    fn agent_readiness(&self, agent: &CreationAgent) -> Option<HarnessReadiness> {
        self.readiness(&agent.harness_id())
            .or_else(|| agent.harness.as_deref().and_then(|raw| self.readiness(raw)))
    }
}

/// One `GET /v1/agents` row.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CreationAgent {
    /// Durable agent id.
    pub id: String,
    /// Display name.
    pub name: String,
    /// Harness as sent (aliases included).
    pub harness: Option<String>,
    /// Description.
    pub description: Option<String>,
    /// The server's `builtin` flag; `None` from servers that predate it.
    pub builtin: Option<bool>,
    /// One of the caller's own agents (`GET /v1/agents?scope=user`).
    pub mine: bool,
    /// Last change, in seconds: `updated_at`, else `created_at`.
    pub changed_at: Option<u64>,
}

/// Where the new-session picker lists an agent, as the web groups it.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, PartialOrd, Ord, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum AgentPickerSection {
    /// A native coding CLI or an ACP harness ("Harnesses"), never one of the caller's own agents.
    Harness,
    /// A built-in composed agent such as Polly ("Agents").
    Agent,
    /// A user-registered or uploaded agent ("Agents", under "Other…").
    #[default]
    Custom,
}

/// Built-in agents by name, for servers that do not send `builtin` (the web's `BUILTIN_AGENTS`).
const BUILTIN_AGENT_NAMES: [&str; 13] = [
    "claude-native-ui",
    "codex-native-ui",
    "opencode-native-ui",
    "pi-native-ui",
    "cursor-native-ui",
    "kiro-native-ui",
    "antigravity-native-ui",
    "goose-native-ui",
    "qwen-native-ui",
    "kimi-native-ui",
    "devin-native-ui",
    "polly",
    "debby",
];

/// Harnesses listed inline in the picker, in order; the rest fold into "Other…".
const PRIMARY_HARNESSES: [&str; 3] = ["claude-native", "cursor-native", "codex-native"];

/// ACP CLI harnesses from before the `acp:` prefix.
const LEGACY_ACP_HARNESSES: [&str; 2] = ["devin", "grok"];

/// Native harnesses whose wrapper carries chat and approvals through the session API.
const WRAPPED_NATIVE: [&str; 5] = [
    "codex-native",
    "cursor-native",
    "kiro-native",
    "pi-native",
    "opencode-native",
];

/// Non-native harnesses the app can create sessions for.
const CREATABLE: [&str; 5] = ["codex", "claude-sdk", "openai-agents", "pi", "antigravity"];

impl CreationAgent {
    /// Decodes one agent row.
    ///
    /// # Errors
    ///
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, "agent")?;
        Ok(Self {
            id: req_str(object, "id")?,
            name: opt_str(object, "name")?.unwrap_or_default(),
            harness: opt_str(object, "harness")?,
            description: opt_str(object, "description")?,
            builtin: opt_bool(object, "builtin")?,
            mine: false,
            changed_at: opt_u64(object, "updated_at")?.or(opt_u64(object, "created_at")?),
        })
    }

    /// The picker section: harness-backed rows unless the agent is the caller's own, then
    /// built-ins (the server's flag, else the known names), then everything else.
    #[must_use]
    pub fn picker_section(&self) -> AgentPickerSection {
        let harness = self.harness_id();
        let harness_backed = harness.ends_with("-native")
            || harness.starts_with("acp:")
            || LEGACY_ACP_HARNESSES.contains(&harness.as_str());
        if harness_backed && !self.mine {
            return AgentPickerSection::Harness;
        }
        let builtin = !self.mine
            && self
                .builtin
                .unwrap_or_else(|| BUILTIN_AGENT_NAMES.contains(&self.name.as_str()));
        if builtin {
            AgentPickerSection::Agent
        } else {
            AgentPickerSection::Custom
        }
    }

    /// A harness listed inline rather than under "Other…" (Claude Code, Cursor, Codex).
    #[must_use]
    pub fn is_primary_harness(&self) -> bool {
        self.picker_section() == AgentPickerSection::Harness
            && PRIMARY_HARNESSES.contains(&self.harness_id().as_str())
    }

    /// The picker's order within a section: primary harnesses first in their order, then the
    /// rest as listed.
    #[must_use]
    pub fn picker_rank(&self) -> usize {
        let harness = self.harness_id();
        PRIMARY_HARNESSES
            .iter()
            .position(|primary| *primary == harness)
            .unwrap_or(PRIMARY_HARNESSES.len())
    }

    /// The canonical harness id.
    #[must_use]
    pub fn harness_id(&self) -> String {
        canonical_harness(self.harness.as_deref())
    }

    /// The harness display label.
    #[must_use]
    pub fn harness_label(&self) -> String {
        harness_label(self.harness.as_deref())
    }

    /// The `omnigent.wrapper` label for native harnesses with a session-API wrapper.
    #[must_use]
    pub fn wrapper(&self) -> Option<String> {
        let harness = self.harness_id();
        if harness == "claude-native" {
            return Some("claude-code-native-ui".to_owned());
        }
        WRAPPED_NATIVE
            .contains(&harness.as_str())
            .then(|| format!("{harness}-ui"))
    }

    /// Whether this app can create a session for the agent's harness.
    #[must_use]
    pub fn supports_creation(&self) -> bool {
        self.wrapper().is_some() || CREATABLE.contains(&self.harness_id().as_str())
    }

    /// Whether the host can preview models for the agent's harness.
    #[must_use]
    pub fn supports_model_preview(&self) -> bool {
        self.wrapper().is_some()
    }
}

/// A directory offered as a session workspace.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct CreationWorkspace {
    /// Absolute path.
    pub path: String,
    /// Display name.
    pub name: String,
}

/// What the user chose in the new-session form.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct CreationSelection {
    /// Host id.
    pub host_id: String,
    /// Agent id.
    pub agent_id: String,
    /// Workspace path, as typed.
    pub workspace: String,
    /// The model's wire value, or `None` for the harness default.
    pub model: Option<String>,
    /// The reasoning effort, or `None` for the model default.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub reasoning_effort: Option<String>,
    /// The approval mode to launch in (a value of [`launch_approval_mode_menu`]), or `None` for
    /// the harness default.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub approval_mode: Option<String>,
    /// A git worktree to create or start in, or `None` to start in the workspace itself.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub git: Option<CreationGit>,
    /// Start a Codex session in Plan mode (see [`CreationCatalog::starts_in_plan_mode`]).
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub plan_mode: bool,
    /// The first-class project the session is filed in from its creation (`project_id`).
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub project_id: Option<String>,
    /// Smart Routing picks the model and effort each turn (see
    /// [`CreationCatalog::offers_smart_routing`]); no model or effort is pinned with it.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub smart_routing: bool,
    /// Server-configured MCP services the session starts with (`mcp_registry_services`), from
    /// [`launch_mcp_services`]; empty sends none.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub mcp_registry_services: Vec<String>,
    /// The saved workflow the session runs (`workflow_id`), so it lists among the workflow's
    /// runs.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub workflow_id: Option<String>,
}

/// The MCP services a launch sends (the web's `servicesForLaunch`).
///
/// The remembered or toggled `selected` ids that the registry still `offered` (its services'
/// ids), in selection order. A service no longer offered stays remembered but is not sent.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn launch_mcp_services(selected: &[String], offered: &[String]) -> Vec<String> {
    let mut sent: Vec<String> = Vec::new();
    for id in selected {
        if offered.contains(id) && !sent.contains(id) {
            sent.push(id.clone());
        }
    }
    sent
}

/// Why a launch with MCP services `selected` waits (the web's `selectionError`): the registry
/// is still loading, or could not be read. `None` lets it go.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn launch_mcp_problem(
    selected: &[String],
    registry_loading: bool,
    registry_failed: bool,
) -> Option<String> {
    if selected.is_empty() {
        None
    } else if registry_loading {
        Some("Loading MCP services\u{2026}".to_owned())
    } else if registry_failed {
        Some("Could not load MCP services. Open MCPs to retry or turn them off.".to_owned())
    } else {
        None
    }
}

/// The `git` block of a new external-host session.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct CreationGit {
    /// The branch: a new worktree's, or an existing worktree's.
    pub branch_name: String,
    /// What a new worktree branches from; `None` for the repository default.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub base_branch: Option<String>,
    /// Start in an existing worktree (records its branch) instead of creating one.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub existing_worktree: bool,
}

/// A new sandbox the server provisions for a session (`host_type: "managed"`).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SandboxTarget {
    /// The provider; `None` takes the server's default.
    pub provider: Option<String>,
    /// The profile to launch with, by id and the revision the user chose.
    pub profile: Option<(String, String)>,
    /// `<url>[#<branch>]` repositories to clone; empty for an empty sandbox.
    pub workspaces: Vec<String>,
    /// A fresh 32-hex id for the sandbox host, sent when the server asks clients to name it
    /// (`request_managed_sandbox_host_id`).
    pub host_id: Option<String>,
}

/// One git worktree of a repository on a host (`GET /v1/hosts/{id}/worktrees`).
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct HostWorktree {
    /// Absolute path.
    pub path: String,
    /// Checked-out branch; `None` when detached.
    pub branch: Option<String>,
    /// The repository's main worktree.
    pub is_main: bool,
}

impl HostWorktree {
    /// Decodes one worktree row.
    ///
    /// # Errors
    ///
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, "worktree")?;
        Ok(Self {
            path: req_str(object, "path")?,
            branch: opt_str(object, "branch")?,
            is_main: opt_bool(object, "is_main")?.unwrap_or(false),
        })
    }
}

/// A file or folder on a host, for the new-session `@` menu.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct HostEntry {
    /// Absolute path.
    pub path: String,
    /// Display name.
    pub name: String,
    /// A folder rather than a file.
    pub is_directory: bool,
}

/// A directory on a host and the directories in it, for the folder browser.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct HostDirectoryListing {
    /// The listed directory; `None` when the host's home was listed and it held nothing.
    pub path: Option<String>,
    /// Its parent; `None` at `/`.
    pub parent: Option<String>,
    /// Directories in it, by name.
    pub directories: Vec<CreationWorkspace>,
}

/// The parent of an absolute `path`; `None` at `/`.
#[must_use]
pub fn parent_directory(path: &str) -> Option<String> {
    let trimmed = path.trim_end_matches('/');
    let (parent, _) = trimmed.rsplit_once('/')?;
    Some(if parent.is_empty() {
        "/".to_owned()
    } else {
        parent.to_owned()
    })
}

/// Why a session cannot be created, or what happened to a creation request.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum CreationError {
    /// The selection cannot be created; nothing was sent.
    #[error("{0}")]
    Unavailable(String),
    /// The server rejected the request (400, 415 or 422) and created nothing.
    #[error("{message}")]
    Rejected {
        /// HTTP status.
        status: u16,
        /// The server's explanation, or a generic one.
        message: String,
    },
    /// The server may have created the session, but confirmation was lost. Never retried.
    #[error(
        "The server may have created this session, but confirmation was lost. Close this form and refresh Sessions before starting another. Your first message has not been sent."
    )]
    Uncertain,
}

/// What `GET /v1/info` says the server offers for session creation. Missing fields mean
/// unsupported.
#[allow(
    clippy::struct_excessive_bools,
    reason = "independent server capability flags, mirrored one to one from /v1/info"
)]
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CreationCapabilities {
    /// `agent_install`: the caller's own agents are listed with `GET /v1/agents?scope=user`.
    pub agent_install: bool,
    /// `managed_sandboxes_enabled`: sessions can start on a new sandbox the server provisions.
    pub managed_sandboxes: bool,
    /// `sandbox_providers`: the configured sandbox providers, the default first.
    pub sandbox_providers: Vec<String>,
    /// `features.codex_plan_at_launch`: a Codex session can start in Plan mode.
    pub codex_plan_at_launch: bool,
    /// `sandbox_provider`: the default sandbox provider; `None` when the server names none.
    pub default_sandbox_provider: Option<String>,
    /// Which sandboxes a session on a host can move into.
    pub sandbox_moves: SandboxMoves,
    /// Providers whose `sandbox_provider_capabilities` report `multi_repo`.
    pub multi_repo_providers: Vec<String>,
    /// Providers whose sandboxes preview a model catalog (`default_models` or
    /// `inference_models`).
    pub model_preview_providers: Vec<String>,
    /// Providers whose catalog is the gateway's default list (`default_models` without
    /// `inference_models`): any harness takes a model there, with the model's own efforts.
    pub default_model_providers: Vec<String>,
    /// `features.sandbox_profiles`: sandboxes launch with a server-defined profile.
    pub sandbox_profiles: bool,
    /// `request_managed_sandbox_host_id`: a sandbox create names its new host's id.
    pub mints_sandbox_host_id: bool,
    /// `enabled_connections` has `github`: the repository picker lists the caller's repos.
    pub github_connection: bool,
    /// `session_fork_workspaces`: a sandbox fork can change several repositories.
    pub fork_workspaces: bool,
    /// `agent_detail`: an agent's configuration can be read.
    pub agent_detail: bool,
    /// `smart_routing_enabled`, with a router that answers for native Claude Code and Codex
    /// panes (`smart_routing_sources`).
    pub smart_routing: bool,
    /// `sibling_sessions`: the caller can add nested agents to a session family.
    pub sibling_sessions: bool,
    /// `sibling_session_destinations`: where a nested agent may start.
    pub sibling_destinations: crate::session_families::SiblingDestinations,
    /// `enabled_connections` has `mcp`: sessions can start with server-configured MCP
    /// services (the web's `McpRegistryLaunchPicker`).
    pub mcp_registry: bool,
    /// The default sandbox provider's `sandbox_provider_automation_notices` entry: what an
    /// automation running in its sandboxes should know.
    pub automation_notice: Option<String>,
    /// `picker.restrict_to_agent_names`: the only agents the deployment offers, in its order;
    /// empty offers every agent.
    pub restrict_to_agent_names: Vec<String>,
    /// `picker.default_agent_name`: the agent a new session starts with when the user picked
    /// none; never one the restriction leaves out.
    pub default_agent_name: Option<String>,
}

impl CreationCapabilities {
    /// The sandbox rows the new-session host menu offers, the default first: each configured
    /// provider, else the one default (`None` for the generic "New Sandbox"). Empty when the
    /// server provisions no sandboxes.
    #[must_use]
    pub fn sandbox_provider_options(&self) -> Vec<Option<String>> {
        if !self.managed_sandboxes {
            Vec::new()
        } else if self.sandbox_providers.is_empty() {
            vec![self.default_sandbox_provider.clone()]
        } else {
            self.sandbox_providers.iter().cloned().map(Some).collect()
        }
    }

    /// The sandbox rows Switch Host offers, as the web's: the providers that take a session
    /// moved in (`accepts_session_move`), when the server moves sessions into sandboxes at all.
    /// A provider the server doesn't name is left out.
    #[must_use]
    pub fn sandbox_move_options(&self) -> Vec<String> {
        if !self.sandbox_moves.enabled {
            return Vec::new();
        }
        self.sandbox_provider_options()
            .into_iter()
            .filter_map(|provider| provider.or_else(|| self.default_sandbox_provider.clone()))
            .filter(|provider| self.sandbox_moves.providers.contains(provider))
            .collect()
    }

    /// How many repositories a sandbox of `provider` (`None` for the default) clones.
    #[must_use]
    pub fn max_sandbox_repos(&self, provider: Option<&str>) -> usize {
        let provider = provider.or(self.default_sandbox_provider.as_deref());
        if provider.is_some_and(|name| self.multi_repo_providers.iter().any(|p| p == name)) {
            crate::sandbox::MAX_SANDBOX_REPOS
        } else {
            1
        }
    }

    /// Whether sandboxes launch with a server-defined profile.
    #[must_use]
    pub const fn sandbox_profiles_enabled(&self) -> bool {
        self.sandbox_profiles && self.managed_sandboxes
    }

    /// Whether Settings lists and edits custom agents (the web's `customAgentsSettingsEnabled`:
    /// `agent_install` alone).
    #[must_use]
    pub const fn custom_agents_settings_enabled(&self) -> bool {
        self.agent_install
    }

    /// `agents` as the deployment's picker curation offers them: only the restricted names, in
    /// the restriction's order; all of them without a restriction (the web's
    /// `selectableSessionAgents`).
    #[must_use]
    pub fn curated(&self, agents: Vec<CreationAgent>) -> Vec<CreationAgent> {
        if self.restrict_to_agent_names.is_empty() {
            return agents;
        }
        let rank = |agent: &CreationAgent| {
            self.restrict_to_agent_names
                .iter()
                .position(|name| *name == agent.name)
        };
        let mut kept: Vec<(usize, CreationAgent)> = agents
            .into_iter()
            .filter_map(|agent| rank(&agent).map(|position| (position, agent)))
            .collect();
        kept.sort_by_key(|(position, _)| *position);
        kept.into_iter().map(|(_, agent)| agent).collect()
    }

    /// Decodes the creation fields of a `/v1/info` body.
    ///
    /// # Errors
    ///
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, "/v1/info")?;
        let (restrict_to_agent_names, default_agent_name) = picker_curation(object);
        let sandbox_providers = opt_array(object, "sandbox_providers")?
            .map(|providers| {
                providers
                    .iter()
                    .map(|provider| {
                        provider
                            .as_str()
                            .map(str::to_owned)
                            .ok_or_else(|| "`sandbox_providers` holds a non-string".to_owned())
                    })
                    .collect::<Result<Vec<_>, String>>()
            })
            .transpose()?
            .unwrap_or_default();
        let features = opt_object(object, "features")?;
        let feature = |name: &str| {
            features
                .and_then(|features| features.get(name))
                .and_then(Value::as_bool)
                .unwrap_or(false)
        };
        let provider_flags = opt_object(object, "sandbox_provider_capabilities")?;
        let providers_where = |wanted: fn(&Value) -> bool| -> Vec<String> {
            provider_flags
                .map(|providers| {
                    providers
                        .iter()
                        .filter(|(_, flags)| wanted(flags))
                        .map(|(provider, _)| provider.clone())
                        .collect()
                })
                .unwrap_or_default()
        };
        let multi_repo_providers = providers_where(|flags| provider_flag(flags, "multi_repo"));
        let model_preview_providers = providers_where(|flags| {
            provider_flag(flags, "default_models") || provider_flag(flags, "inference_models")
        });
        let default_model_providers = providers_where(|flags| {
            provider_flag(flags, "default_models") && !provider_flag(flags, "inference_models")
        });
        let connections = opt_array(object, "enabled_connections")?;
        let connection = |wanted: &str| {
            connections.is_some_and(|names| names.iter().any(|name| name.as_str() == Some(wanted)))
        };
        let github_connection = connection("github");
        let default_sandbox_provider =
            opt_str(object, "sandbox_provider")?.filter(|provider| !provider.is_empty());
        let automation_notice = automation_notice(object, default_sandbox_provider.as_deref())?;
        Ok(Self {
            agent_install: opt_bool(object, "agent_install")?.unwrap_or(false),
            managed_sandboxes: opt_bool(object, "managed_sandboxes_enabled")?.unwrap_or(false),
            sandbox_providers,
            codex_plan_at_launch: feature("codex_plan_at_launch"),
            default_sandbox_provider,
            sandbox_moves: SandboxMoves::from_info(object)?,
            multi_repo_providers,
            model_preview_providers,
            default_model_providers,
            sandbox_profiles: feature("sandbox_profiles"),
            mints_sandbox_host_id: opt_bool(object, "request_managed_sandbox_host_id")?
                .unwrap_or(false),
            github_connection,
            fork_workspaces: opt_bool(object, "session_fork_workspaces")?.unwrap_or(false),
            agent_detail: opt_bool(object, "agent_detail")?.unwrap_or(false),
            // A curated picker has no Smart Routing row.
            smart_routing: {
                let options = crate::slash::SlashOptions::from_info(value)?;
                options.smart_routing
                    && options.routes_native_panes
                    && restrict_to_agent_names.is_empty()
            },
            sibling_sessions: crate::session_families::sibling_sessions_enabled(object),
            sibling_destinations: crate::session_families::SiblingDestinations::from_info(object),
            mcp_registry: connection("mcp"),
            automation_notice,
            restrict_to_agent_names,
            default_agent_name,
        })
    }
}

/// Which sandboxes a session on a host can move into (Switch Host's sandbox rows).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SandboxMoves {
    /// `move_to_managed_sandbox`: the server moves sessions into new sandboxes.
    pub enabled: bool,
    /// Providers whose `sandbox_provider_capabilities` report `accepts_session_move`.
    pub providers: Vec<String>,
}

impl SandboxMoves {
    /// Reads them from a `/v1/info` body.
    ///
    /// # Errors
    ///
    /// A description of the first field with the wrong shape.
    pub fn from_info(object: &Map<String, Value>) -> Result<Self, String> {
        let providers = opt_object(object, "sandbox_provider_capabilities")?
            .map(|providers| {
                providers
                    .iter()
                    .filter(|(_, flags)| provider_flag(flags, "accepts_session_move"))
                    .map(|(provider, _)| provider.clone())
                    .collect()
            })
            .unwrap_or_default();
        Ok(Self {
            enabled: opt_bool(object, "move_to_managed_sandbox")?.unwrap_or(false),
            providers,
        })
    }
}

/// The default provider's `sandbox_provider_automation_notices` entry, when it says something.
fn automation_notice(
    object: &Map<String, Value>,
    provider: Option<&str>,
) -> Result<Option<String>, String> {
    let notices = opt_object(object, "sandbox_provider_automation_notices")?;
    Ok(provider.and_then(|provider| {
        notices
            .and_then(|notices| notices.get(provider))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|notice| !notice.is_empty())
            .map(str::to_owned)
    }))
}

/// `/v1/info.picker`, as the web's `parsePicker` reads it: blank names are unset, a list with a
/// non-string member is ignored whole, and a default outside the restriction is dropped.
fn picker_curation(object: &Map<String, Value>) -> (Vec<String>, Option<String>) {
    let Some(picker) = object.get("picker").and_then(Value::as_object) else {
        return (Vec::new(), None);
    };
    let names: Vec<String> = picker
        .get("restrict_to_agent_names")
        .and_then(Value::as_array)
        .filter(|names| names.iter().all(Value::is_string))
        .map(|names| {
            names
                .iter()
                .filter_map(Value::as_str)
                .map(str::trim)
                .filter(|name| !name.is_empty())
                .map(str::to_owned)
                .collect()
        })
        .unwrap_or_default();
    let default = picker
        .get("default_agent_name")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .filter(|name| names.is_empty() || names.iter().any(|allowed| allowed == name))
        .map(str::to_owned);
    (names, default)
}

/// Whether a provider's `sandbox_provider_capabilities` entry sets `name` to `true`.
fn provider_flag(flags: &Value, name: &str) -> bool {
    flags.get(name).and_then(Value::as_bool) == Some(true)
}

/// The native Codex harness, which can start in Plan mode.
const CODEX_NATIVE: &str = "codex-native";

/// The label that starts a Codex session in Plan mode (the web's
/// `CODEX_NATIVE_COLLABORATION_MODE_LABEL_KEY`).
const CODEX_COLLABORATION_MODE_LABEL: &str = "omnigent.codex_native.collaboration_mode";

/// The hosts and agents a session can be created with.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CreationCatalog {
    /// Hosts, de-duplicated by id.
    pub hosts: Vec<CreationHost>,
    /// Agents, de-duplicated by id: the server's catalog, then the caller's own.
    pub agents: Vec<CreationAgent>,
    /// What the server offers.
    pub capabilities: CreationCapabilities,
}

/// The caller's own agents to list after `catalog`: one per root name, the one changed last,
/// skipping names and ids the catalog already has (the web's `mergeAvailableAgents`).
#[must_use]
pub fn merge_user_agents(
    catalog: &[CreationAgent],
    user: Vec<CreationAgent>,
) -> Vec<CreationAgent> {
    let taken_names: std::collections::BTreeSet<&str> = catalog
        .iter()
        .filter(|agent| agent.builtin != Some(false))
        .map(|agent| agent_root_name(&agent.name))
        .collect();
    let taken_ids: std::collections::BTreeSet<&str> =
        catalog.iter().map(|agent| agent.id.as_str()).collect();
    let mut by_name: BTreeMap<String, CreationAgent> = BTreeMap::new();
    let mut order: Vec<String> = Vec::new();
    for mut agent in user {
        let root = agent_root_name(&agent.name).to_owned();
        if taken_ids.contains(agent.id.as_str()) || taken_names.contains(root.as_str()) {
            continue;
        }
        agent.mine = true;
        match by_name.get(&root) {
            Some(existing) if existing.changed_at.unwrap_or(0) > agent.changed_at.unwrap_or(0) => {}
            Some(_) => {
                by_name.insert(root, agent);
            }
            None => {
                order.push(root.clone());
                by_name.insert(root, agent);
            }
        }
    }
    order
        .into_iter()
        .filter_map(|root| by_name.remove(&root))
        .collect()
}

/// The title limit, in characters.
pub const MAX_TITLE_CHARS: usize = 120;

impl CreationCatalog {
    /// Whether a session of `agent_id` can start in Plan mode through
    /// [`CreationSelection::plan_mode`]: a native Codex agent on a server that supports it.
    /// (Claude Code starts in Plan mode through its `plan` approval mode instead.)
    #[must_use]
    pub fn starts_in_plan_mode(&self, agent_id: &str) -> bool {
        self.capabilities.codex_plan_at_launch
            && self
                .agent(agent_id)
                .is_some_and(|agent| agent.harness_id() == CODEX_NATIVE)
    }

    /// Whether a new session of `agent_id` can turn Smart Routing on (the web's per-harness
    /// `smartRoutingEligible`): the server routes native panes and the agent runs Claude Code or
    /// Codex natively.
    #[must_use]
    pub fn offers_smart_routing(&self, agent_id: &str) -> bool {
        self.capabilities.smart_routing
            && self.agent(agent_id).is_some_and(|agent| {
                crate::slash::ROUTED_NATIVE_HARNESSES.contains(&agent.harness_id().as_str())
            })
    }

    /// The agent with `agent_id`.
    #[must_use]
    pub fn agent(&self, agent_id: &str) -> Option<&CreationAgent> {
        self.agents.iter().find(|agent| agent.id == agent_id)
    }

    /// Why `agent_id` cannot be created on `host_id`, or `None` when it can.
    #[must_use]
    pub fn unavailable_reason(&self, agent_id: &str, host_id: &str) -> Option<String> {
        self.host_unavailable_reason(agent_id, host_id, None)
    }

    /// A warning for a selectable harness whose version probe timed out or which may need credentials.
    #[must_use]
    pub fn readiness_warning(&self, agent_id: &str, host_id: &str) -> Option<String> {
        let agent = self.agent(agent_id)?;
        let host = self.hosts.iter().find(|host| host.host_id == host_id)?;
        if !host.is_available() || !agent.supports_creation() {
            return None;
        }
        match host.agent_readiness(agent)? {
            HarnessReadiness::CliUnresponsive => Some(
                "The harness CLI did not respond to its version check. You can still start a session."
                    .to_owned(),
            ),
            HarnessReadiness::NeedsAuthentication if is_sdk_harness(agent.harness.as_deref()) => {
                Some(AUTHENTICATION_MAY_BE_REQUIRED.to_owned())
            }
            _ => None,
        }
    }

    /// As [`Self::unavailable_reason`], also allowing the sandbox host `reusable_sandbox` (a
    /// nested agent's source's own).
    pub(crate) fn host_unavailable_reason(
        &self,
        agent_id: &str,
        host_id: &str,
        reusable_sandbox: Option<&str>,
    ) -> Option<String> {
        let reason = |text: &str| Some(text.to_owned());
        let Some(host) = self.hosts.iter().find(|host| host.host_id == host_id) else {
            return reason("Choose an existing host.");
        };
        if host.sandbox_provider.is_some() && reusable_sandbox != Some(host_id) {
            return reason("Managed sandbox creation is not available here.");
        }
        if host.status != "online" {
            return reason("Connect this host before starting a session.");
        }
        let Some(agent) = self.agent(agent_id) else {
            return reason("Choose a registered agent.");
        };
        if !agent.supports_creation() {
            return reason("This agent's harness is not supported for creation in this app.");
        }
        let report_is_empty = host
            .configured_harnesses
            .as_ref()
            .is_none_or(BTreeMap::is_empty);
        match host.agent_readiness(agent) {
            Some(HarnessReadiness::Ready | HarnessReadiness::CliUnresponsive) => None,
            Some(HarnessReadiness::NeedsAuthentication) => {
                needs_authentication_reason(agent.harness.as_deref())
            }
            None if report_is_empty => None,
            None => reason("This host does not list this harness. Choose another agent or host."),
            Some(_) => reason("Configure this harness on the host before starting a session."),
        }
    }

    /// Checks `selection` against this catalog and the host's advertised `models`.
    ///
    /// # Errors
    ///
    /// [`CreationError::Unavailable`] with the reason.
    pub fn validate(
        &self,
        selection: &CreationSelection,
        models: &[ModelChoice],
    ) -> Result<(), CreationError> {
        self.validate_on(selection, models, None)
    }

    /// As [`Self::validate`], also allowing the sandbox host `reusable_sandbox`.
    pub(crate) fn validate_on(
        &self,
        selection: &CreationSelection,
        models: &[ModelChoice],
        reusable_sandbox: Option<&str>,
    ) -> Result<(), CreationError> {
        if let Some(reason) =
            self.host_unavailable_reason(&selection.agent_id, &selection.host_id, reusable_sandbox)
        {
            return Err(CreationError::Unavailable(reason));
        }
        let path = selection.workspace.trim();
        if !path.starts_with('/') || path.contains('\0') {
            return Err(CreationError::Unavailable(
                "Enter an absolute workspace path beginning with /.".to_owned(),
            ));
        }
        if let Some(git) = &selection.git
            && !is_branch_name(&git.branch_name)
        {
            return Err(CreationError::Unavailable(
                "Enter a branch name without spaces, `..` or a leading `-`.".to_owned(),
            ));
        }
        self.approval_mode_offered(selection)?;
        if selection.smart_routing && !self.offers_smart_routing(&selection.agent_id) {
            return Err(CreationError::Unavailable(
                "Smart Routing is not available for this agent.".to_owned(),
            ));
        }
        if let Some(model) = selection
            .model
            .as_ref()
            .filter(|_| !selection.smart_routing)
        {
            let previewable = self
                .agent(&selection.agent_id)
                .is_some_and(CreationAgent::supports_model_preview);
            let advertised = models
                .iter()
                .any(|choice| choice.value() == model && choice.hidden != Some(true));
            if !previewable || !advertised {
                return Err(CreationError::Unavailable(
                    "This model is not currently advertised by the selected host.".to_owned(),
                ));
            }
        }
        Ok(())
    }

    /// Checks a session on a new sandbox: the server provisions them (and `target`'s provider),
    /// the agent is registered and its approval mode offered, and the repositories fit the
    /// provider. The host, workspace and model of `selection` are not used.
    ///
    /// # Errors
    ///
    /// [`CreationError::Unavailable`] with the reason.
    pub fn validate_sandbox(
        &self,
        selection: &CreationSelection,
        target: &SandboxTarget,
    ) -> Result<(), CreationError> {
        let unavailable = |text: String| Err(CreationError::Unavailable(text));
        let offered = self.capabilities.sandbox_provider_options();
        if offered.is_empty()
            || target
                .provider
                .as_ref()
                .is_some_and(|provider| !offered.contains(&Some(provider.clone())))
        {
            return unavailable("This server does not offer that sandbox.".into());
        }
        if self.agent(&selection.agent_id).is_none() {
            return unavailable("Choose a registered agent.".into());
        }
        self.approval_mode_offered(selection)?;
        let repos: Vec<_> = target
            .workspaces
            .iter()
            .map(|workspace| crate::sandbox::split_sandbox_workspace(workspace))
            .collect();
        let max = self
            .capabilities
            .max_sandbox_repos(target.provider.as_deref());
        if let Some(problem) = crate::sandbox::sandbox_repos_problem(&repos, max) {
            return unavailable(problem);
        }
        Ok(())
    }

    fn approval_mode_offered(&self, selection: &CreationSelection) -> Result<(), CreationError> {
        let Some(mode) = &selection.approval_mode else {
            return Ok(());
        };
        let wrapper = self
            .agent(&selection.agent_id)
            .and_then(CreationAgent::wrapper);
        let offered = launch_approval_mode_menu(wrapper.as_deref())
            .is_some_and(|menu| menu.options.iter().any(|option| &option.value == mode));
        if offered {
            Ok(())
        } else {
            Err(CreationError::Unavailable(
                "This agent cannot start in that approval mode.".to_owned(),
            ))
        }
    }
}

/// What a successful `POST /v1/sessions` returned.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CreationReceipt {
    /// The created session. A usable id is the acknowledgement, whatever else the body holds.
    pub session_id: String,
    /// The created session's summary, when the body is a snapshot this client can read.
    pub summary: Option<SessionSummary>,
}

/// The `POST /v1/sessions` body for an external-host session: no initial prompt, no harness
/// override and no launch args.
pub(crate) fn creation_body(
    selection: &CreationSelection,
    title: &str,
    agent: &CreationAgent,
    first_message: Option<&str>,
) -> Value {
    let mut body = Map::new();
    body.insert("agent_id".into(), Value::String(selection.agent_id.clone()));
    body.insert("host_id".into(), Value::String(selection.host_id.clone()));
    body.insert("host_type".into(), Value::String("external".into()));
    body.insert(
        "workspace".into(),
        Value::String(selection.workspace.trim().to_owned()),
    );
    if !title.is_empty() {
        body.insert("title".into(), Value::String(title.to_owned()));
    }
    insert_run_configuration(&mut body, selection, agent);
    // A native pane launches with the row, so Smart Routing picks its model from the first
    // message at creation or not at all.
    if let Some(message) =
        first_message.filter(|text| selection.smart_routing && !text.trim().is_empty())
    {
        body.insert(
            "smart_routing_message".into(),
            Value::String(message.to_owned()),
        );
    }
    if let Some(git) = &selection.git {
        let mut block = Map::new();
        block.insert(
            "branch_name".into(),
            Value::String(git.branch_name.trim().to_owned()),
        );
        if git.existing_worktree {
            block.insert("existing_worktree".into(), Value::Bool(true));
        } else if let Some(base) = git.base_branch.as_deref().map(str::trim)
            && !base.is_empty()
        {
            block.insert("base_branch".into(), Value::String(base.to_owned()));
        }
        body.insert("git".into(), Value::Object(block));
    }
    Value::Object(body)
}

/// The project, model, effort, approval launch flags and the native wrapper's labels of a new
/// session. Codex's launch-only bypass rides a label instead of flags.
pub(crate) fn insert_run_configuration(
    body: &mut Map<String, Value>,
    selection: &CreationSelection,
    agent: &CreationAgent,
) {
    if let Some(project) = &selection.project_id {
        body.insert("project_id".into(), Value::String(project.clone()));
    }
    if let Some(workflow) = &selection.workflow_id {
        body.insert("workflow_id".into(), Value::String(workflow.clone()));
    }
    if !selection.mcp_registry_services.is_empty() {
        body.insert(
            "mcp_registry_services".into(),
            Value::Array(
                selection
                    .mcp_registry_services
                    .iter()
                    .cloned()
                    .map(Value::String)
                    .collect(),
            ),
        );
    }
    if selection.smart_routing {
        // The router owns the model: a pinned one would turn routing off for the session.
        body.insert(
            "cost_control_mode_override".into(),
            Value::String("on".into()),
        );
    } else {
        if let Some(model) = &selection.model {
            body.insert("model_override".into(), Value::String(model.clone()));
        }
        if let Some(effort) = &selection.reasoning_effort {
            body.insert("reasoning_effort".into(), Value::String(effort.clone()));
        }
    }
    let wrapper = agent.wrapper();
    if let Some(args) = selection
        .approval_mode
        .as_deref()
        .and_then(|mode| launch_approval_args(wrapper.as_deref(), mode))
    {
        body.insert(
            "terminal_launch_args".into(),
            Value::Array(args.into_iter().map(Value::String).collect()),
        );
    }
    if let Some(wrapper) = wrapper {
        let mut labels = Map::new();
        labels.insert("omnigent.ui".into(), Value::String("terminal".into()));
        if is_codex_bypass(Some(&wrapper), selection.approval_mode.as_deref()) {
            labels.insert(CODEX_BYPASS_LABEL.into(), Value::String("1".into()));
        }
        labels.insert("omnigent.wrapper".into(), Value::String(wrapper));
        if selection.plan_mode && agent.harness_id() == CODEX_NATIVE {
            labels.insert(
                CODEX_COLLABORATION_MODE_LABEL.into(),
                Value::String("plan".into()),
            );
        }
        body.insert("labels".into(), Value::Object(labels));
    }
}

/// The `POST /v1/sessions` body for a session on a new sandbox the server provisions: the
/// agent and its run configuration, `host_type: "managed"`, the repositories to clone (`[]` for
/// an empty sandbox), and the provider, profile and host id when chosen.
pub(crate) fn sandbox_creation_body(
    selection: &CreationSelection,
    target: &SandboxTarget,
    title: &str,
    agent: &CreationAgent,
) -> Value {
    let mut body = Map::new();
    body.insert("agent_id".into(), Value::String(selection.agent_id.clone()));
    body.insert("host_type".into(), Value::String("managed".into()));
    body.insert(
        "workspaces".into(),
        Value::Array(
            target
                .workspaces
                .iter()
                .cloned()
                .map(Value::String)
                .collect(),
        ),
    );
    if let Some(provider) = &target.provider {
        body.insert("sandbox_provider".into(), Value::String(provider.clone()));
    }
    if let Some((id, revision)) = &target.profile {
        body.insert("sandbox_profile_id".into(), Value::String(id.clone()));
        body.insert(
            "sandbox_profile_revision".into(),
            Value::String(revision.clone()),
        );
    }
    if let Some(host_id) = &target.host_id {
        body.insert("host_id".into(), Value::String(host_id.clone()));
    }
    if !title.is_empty() {
        body.insert("title".into(), Value::String(title.to_owned()));
    }
    if selection.project_id.is_some() {
        // A project's configured path workspace or git block would be filled in otherwise, and
        // a managed create refuses both.
        body.insert("workspace".into(), Value::Null);
        body.insert("git".into(), Value::Null);
    }
    insert_run_configuration(&mut body, selection, agent);
    Value::Object(body)
}

/// A git branch name the server accepts: non-empty, no whitespace, control characters, `..`,
/// `~^:?*[\\`, no leading `-` or `/`, no trailing `/`, `.` or `.lock`.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "is_valid_branch_name"))]
pub fn is_branch_name(name: &str) -> bool {
    let name = name.trim();
    !name.is_empty()
        && !name.starts_with(['-', '/'])
        && !name.ends_with(['/', '.'])
        && !name.to_ascii_lowercase().ends_with(".lock")
        && !name.contains("..")
        && !name.contains("//")
        && !name.contains("@{")
        && !name
            .chars()
            .any(|c| c.is_whitespace() || c.is_control() || "~^:?*[\\".contains(c))
}

/// The server's explanation for a rejected creation: `error.message`, `detail`, or the joined
/// `detail[].msg` of a validation error, at most 1000 characters.
pub(crate) fn creation_rejection(body: &[u8], status: u16) -> String {
    let fallback =
        || format!("The server rejected session creation (HTTP {status}). Review your choices.");
    let Ok(Value::Object(object)) = serde_json::from_slice::<Value>(body) else {
        return fallback();
    };
    let message = object
        .get("error")
        .and_then(|error| error.get("message"))
        .and_then(Value::as_str)
        .map(str::to_owned)
        .or_else(|| {
            let detail = object.get("detail")?;
            // A coded refusal: `{"detail": {"code": …, "message": …}}`.
            detail
                .as_str()
                .or_else(|| detail.get("message").and_then(Value::as_str))
                .map(str::to_owned)
        })
        .or_else(|| {
            object.get("detail").and_then(Value::as_array).map(|items| {
                items
                    .iter()
                    .filter_map(|item| item.get("msg").and_then(Value::as_str))
                    .collect::<Vec<_>>()
                    .join("; ")
            })
        });
    message
        .filter(|text| !text.is_empty())
        .map_or_else(fallback, |text| text.chars().take(1000).collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn selection() -> CreationSelection {
        CreationSelection {
            host_id: "host_a".into(),
            agent_id: "ag_codex".into(),
            workspace: "/work/project".into(),
            model: None,
            ..CreationSelection::default()
        }
    }

    fn host(status: &str, harnesses: Option<&[(&str, HarnessReadiness)]>) -> CreationHost {
        CreationHost {
            host_id: "host_a".into(),
            name: "Mac".into(),
            status: status.into(),
            sandbox_provider: None,
            configured_harnesses: harnesses.map(|entries| {
                entries
                    .iter()
                    .map(|(name, readiness)| ((*name).to_owned(), *readiness))
                    .collect()
            }),
        }
    }

    fn agent(id: &str, harness: Option<&str>) -> CreationAgent {
        CreationAgent {
            id: id.into(),
            name: "Custom Codex".into(),
            harness: harness.map(str::to_owned),
            description: None,
            ..CreationAgent::default()
        }
    }

    fn catalog() -> CreationCatalog {
        CreationCatalog {
            hosts: vec![host(
                "online",
                Some(&[("codex-native", HarnessReadiness::Ready)]),
            )],
            agents: vec![agent("ag_codex", Some("codex-native"))],
            ..CreationCatalog::default()
        }
    }

    fn model(id: &str, wire: Option<&str>, hidden: Option<bool>) -> ModelChoice {
        ModelChoice {
            id: id.into(),
            model: wire.map(str::to_owned),
            hidden,
            ..ModelChoice::default()
        }
    }

    #[test]
    fn parents_of_top_level_paths_and_the_sandbox_rows_follow_the_server() {
        assert_eq!(parent_directory("/top").as_deref(), Some("/"));
        assert_eq!(parent_directory("/a/b/").as_deref(), Some("/a"));
        assert_eq!(parent_directory("/"), None);

        let mut features = CreationCapabilities::default();
        assert_eq!(features.sandbox_provider_options().len(), 0);
        assert!(!features.sandbox_profiles_enabled());
        features.managed_sandboxes = true;
        features.default_sandbox_provider = Some("modal".to_owned());
        assert_eq!(
            features.sandbox_provider_options(),
            vec![Some("modal".to_owned())]
        );
        features.sandbox_profiles = true;
        assert!(features.sandbox_profiles_enabled());
    }

    #[test]
    fn an_unknown_host_cannot_create() {
        assert_eq!(
            catalog()
                .unavailable_reason("demo-codex", "no-such-host")
                .as_deref(),
            Some("Choose an existing host.")
        );
    }

    #[test]
    fn codex_starts_in_plan_mode_only_when_the_server_supports_it() {
        let mut catalog = catalog();
        assert!(!catalog.starts_in_plan_mode("ag_codex"));
        catalog.capabilities = CreationCapabilities::from_value(&serde_json::json!({
            "features": {"codex_plan_at_launch": true}
        }))
        .unwrap();
        assert!(catalog.starts_in_plan_mode("ag_codex"));
        let planned = CreationSelection {
            plan_mode: true,
            ..selection()
        };
        let codex = agent("ag_codex", Some("codex-native"));
        let body = creation_body(&planned, "", &codex, None);
        assert_eq!(
            body["labels"][CODEX_COLLABORATION_MODE_LABEL],
            Value::String("plan".into())
        );
        let claude = agent("ag_claude", Some("claude-native"));
        assert!(
            creation_body(&planned, "", &claude, None)["labels"]
                .get(CODEX_COLLABORATION_MODE_LABEL)
                .is_none()
        );
    }

    #[test]
    fn the_default_providers_automation_notice_is_read_and_others_are_not() {
        let notices = serde_json::json!({
            "sandbox_provider": "cloud",
            "sandbox_provider_automation_notices": {
                "cloud": " Keep your laptop signed in. ", "other": "Not this one."
            }
        });
        let capabilities = CreationCapabilities::from_value(&notices).unwrap();
        assert_eq!(
            capabilities.automation_notice.as_deref(),
            Some("Keep your laptop signed in.")
        );
        let unnamed = CreationCapabilities::from_value(&serde_json::json!({
            "sandbox_provider_automation_notices": {"cloud": "Not without a default."}
        }))
        .unwrap();
        assert_eq!(unnamed.automation_notice, None);
        assert!(
            CreationCapabilities::from_value(&serde_json::json!({
                "sandbox_provider_automation_notices": []
            }))
            .is_err()
        );
    }

    #[test]
    fn smart_routing_is_offered_for_native_panes_and_owns_the_model() {
        let mut catalog = catalog();
        catalog
            .agents
            .push(agent("ag_claude", Some("claude-native")));
        catalog.agents.push(agent("ag_sdk", Some("claude-sdk")));
        assert!(!catalog.offers_smart_routing("ag_codex"));
        catalog.capabilities = CreationCapabilities::from_value(&serde_json::json!({
            "smart_routing_enabled": true,
            "smart_routing_sources": {"external": false, "oss": false}
        }))
        .unwrap();
        assert!(
            !catalog.offers_smart_routing("ag_codex"),
            "no router answers"
        );
        catalog.capabilities = CreationCapabilities::from_value(&serde_json::json!({
            "smart_routing_enabled": true
        }))
        .unwrap();
        assert!(catalog.offers_smart_routing("ag_codex"));
        assert!(catalog.offers_smart_routing("ag_claude"));
        assert!(!catalog.offers_smart_routing("ag_sdk"));
        let routed = CreationSelection {
            smart_routing: true,
            model: Some("gpt-5".into()),
            reasoning_effort: Some("high".into()),
            ..selection()
        };
        // A routed session pins no model, so a stale one is not checked.
        assert_eq!(catalog.validate(&routed, &[]), Ok(()));
        let mut unrouted = catalog.clone();
        unrouted.capabilities = CreationCapabilities::from_value(&serde_json::json!({})).unwrap();
        assert_eq!(
            unrouted.validate(&routed, &[]),
            Err(CreationError::Unavailable(
                "Smart Routing is not available for this agent.".into()
            ))
        );
        let codex = agent("ag_codex", Some("codex-native"));
        let body = creation_body(&routed, "", &codex, Some("Fix the build"));
        assert_eq!(body["cost_control_mode_override"], "on");
        assert_eq!(body["smart_routing_message"], "Fix the build");
        assert!(body.get("model_override").is_none());
        assert!(body.get("reasoning_effort").is_none());
        let blank = creation_body(&routed, "", &codex, Some("  "));
        assert!(blank.get("smart_routing_message").is_none());
        let pinned = creation_body(&selection(), "", &codex, Some("Fix the build"));
        assert!(pinned.get("cost_control_mode_override").is_none());
        assert!(pinned.get("smart_routing_message").is_none());
    }

    #[test]
    fn picker_distinguishes_host_readiness_reports() {
        for (wire, notice) in [
            (serde_json::json!(true), None),
            (serde_json::json!(false), Some(("Needs setup", true))),
            (
                serde_json::json!("needs-auth"),
                Some(("Needs sign-in", true)),
            ),
            (
                serde_json::json!("binary-missing"),
                Some(("Not installed", true)),
            ),
            (
                serde_json::json!("version-too-low"),
                Some(("Outdated", true)),
            ),
            (
                serde_json::json!("tmux-unavailable"),
                Some(("Needs tmux", true)),
            ),
            (
                serde_json::json!("cli-unresponsive"),
                Some(("CLI not responding", false)),
            ),
            (
                serde_json::json!("new-report"),
                Some(("Readiness error", true)),
            ),
        ] {
            assert_eq!(
                HarnessReadiness::from_value(&wire).picker_notice("codex-native"),
                notice
            );
        }
        assert_eq!(
            HarnessReadiness::NeedsAuthentication.picker_notice("claude-sdk"),
            Some(("May need sign-in", false))
        );
    }

    #[test]
    fn explicitly_unready_harnesses_block_creation() {
        for readiness in [
            HarnessReadiness::NotReady,
            HarnessReadiness::Unknown,
            HarnessReadiness::NeedsAuthentication,
        ] {
            let catalog = CreationCatalog {
                hosts: vec![host("online", Some(&[("codex-native", readiness)]))],
                agents: vec![agent("ag_codex", Some("codex-native"))],
                ..CreationCatalog::default()
            };
            assert!(
                catalog.validate(&selection(), &[]).is_err(),
                "{readiness:?}"
            );
            if readiness == HarnessReadiness::NeedsAuthentication {
                assert!(
                    catalog
                        .unavailable_reason("ag_codex", "host_a")
                        .unwrap()
                        .contains("Sign in")
                );
            }
        }
        assert_eq!(catalog().validate(&selection(), &[]), Ok(()));
        for (value, expected) in [
            (serde_json::json!(true), HarnessReadiness::Ready),
            (serde_json::json!(false), HarnessReadiness::NotReady),
            (
                serde_json::json!("needs-auth"),
                HarnessReadiness::NeedsAuthentication,
            ),
            (serde_json::json!("future"), HarnessReadiness::Unknown),
            (serde_json::json!(1), HarnessReadiness::Unknown),
        ] {
            assert_eq!(HarnessReadiness::from_value(&value), expected, "{value}");
        }
    }

    #[test]
    fn needs_auth_blocks_cli_harnesses_and_only_warns_for_sdk_ones() {
        let catalog =
            |harness: &str, reported: &str, readiness: HarnessReadiness| CreationCatalog {
                hosts: vec![host("online", Some(&[(reported, readiness)]))],
                agents: vec![agent("ag_codex", Some(harness))],
                ..CreationCatalog::default()
            };
        // Each SDK spelling the app creates, reported by the host as sent or canonical.
        for (harness, reported) in [
            ("claude-sdk", "claude-sdk"),
            ("claude_sdk", "claude_sdk"),
            ("openai-agents", "openai-agents"),
            ("openai-agents-sdk", "openai-agents-sdk"),
            ("agents_sdk", "openai-agents"),
            ("antigravity", "antigravity"),
        ] {
            let sdk = catalog(harness, reported, HarnessReadiness::NeedsAuthentication);
            assert_eq!(
                sdk.unavailable_reason("ag_codex", "host_a"),
                None,
                "{harness}"
            );
            assert_eq!(sdk.validate(&selection(), &[]), Ok(()), "{harness}");
            assert_eq!(
                sdk.readiness_warning("ag_codex", "host_a").as_deref(),
                Some(AUTHENTICATION_MAY_BE_REQUIRED),
                "{harness}"
            );
            let ready = catalog(harness, reported, HarnessReadiness::Ready);
            assert_eq!(ready.readiness_warning("ag_codex", "host_a"), None);
        }
        for harness in ["codex-native", "claude-native", "codex", "pi"] {
            let cli = catalog(harness, harness, HarnessReadiness::NeedsAuthentication);
            assert_eq!(
                cli.unavailable_reason("ag_codex", "host_a").as_deref(),
                Some(AUTHENTICATION_REQUIRED),
                "{harness}"
            );
            assert!(cli.validate(&selection(), &[]).is_err(), "{harness}");
            assert_eq!(cli.readiness_warning("ag_codex", "host_a"), None);
        }
        // No warning for an agent or host the catalog lacks, nor one that cannot be chosen.
        let mut sdk = catalog(
            "openai-agents",
            "openai-agents",
            HarnessReadiness::NeedsAuthentication,
        );
        assert_eq!(sdk.readiness_warning("ag_missing", "host_a"), None);
        assert_eq!(sdk.readiness_warning("ag_codex", "no-such-host"), None);
        sdk.hosts[0].status = "offline".into();
        assert_eq!(sdk.readiness_warning("ag_codex", "host_a"), None);
    }

    #[test]
    fn offline_managed_and_unknown_harnesses_are_unavailable() {
        let ready = [("codex-native", HarnessReadiness::Ready)];
        let mut managed = host("online", Some(&ready));
        managed.sandbox_provider = Some("modal".into());
        for host in [host("offline", Some(&ready)), managed] {
            let catalog = CreationCatalog {
                hosts: vec![host],
                agents: catalog().agents,
                ..CreationCatalog::default()
            };
            assert!(catalog.validate(&selection(), &[]).is_err());
        }
        let unknown = CreationCatalog {
            hosts: catalog().hosts,
            agents: vec![CreationAgent {
                name: "codex-native-ui".into(),
                ..agent("ag_codex", None)
            }],
            ..CreationCatalog::default()
        };
        assert!(unknown.validate(&selection(), &[]).is_err());
        assert!(!agent("ag_future", Some("future-native")).supports_creation());
    }

    #[test]
    fn missing_readiness_only_blocks_when_the_host_reports_other_harnesses() {
        let mut catalog = catalog();
        for report in [None, Some(BTreeMap::new())] {
            catalog.hosts[0].configured_harnesses = report;
            assert_eq!(catalog.validate(&selection(), &[]), Ok(()));
            assert_eq!(catalog.readiness_warning("ag_codex", "host_a"), None);
        }
        catalog.hosts[0].configured_harnesses = Some(BTreeMap::from([(
            "claude-native".to_owned(),
            HarnessReadiness::Ready,
        )]));
        assert!(catalog.validate(&selection(), &[]).is_err());
    }

    #[test]
    fn workspace_and_model_are_validated_without_guessing() {
        for path in ["", "~/project", "relative", "/work\0project"] {
            let value = CreationSelection {
                workspace: path.into(),
                ..selection()
            };
            assert!(catalog().validate(&value, &[]).is_err(), "{path:?}");
        }
        let mut value = CreationSelection {
            model: Some("wire-value".into()),
            ..selection()
        };
        assert!(catalog().validate(&value, &[]).is_err());
        assert!(
            catalog()
                .validate(&value, &[model("id", Some("wire-value"), Some(true))])
                .is_err()
        );
        assert_eq!(
            catalog().validate(&value, &[model("id", Some("wire-value"), None)]),
            Ok(())
        );
        value.model = Some("id".into());
        assert!(
            catalog()
                .validate(&value, &[model("id", Some("wire-value"), None)])
                .is_err()
        );
    }

    #[test]
    fn an_agent_without_a_native_wrapper_gets_no_terminal_labels_or_launch_arguments() {
        let selection = CreationSelection {
            approval_mode: Some("bypassPermissions".into()),
            plan_mode: true,
            ..selection()
        };
        let body = creation_body(
            &selection,
            "",
            &agent("ag_sdk", Some("openai-agents")),
            None,
        );
        assert_eq!(body["agent_id"], Value::String("ag_codex".into()));
        assert!(body.get("labels").is_none());
        assert!(body.get("terminal_launch_args").is_none());
    }

    #[test]
    fn canonical_native_aliases_preserve_wrapper_contract() {
        for (harness, wrapper) in [
            ("claude-native", "claude-code-native-ui"),
            ("codex-native", "codex-native-ui"),
            ("native-pi", "pi-native-ui"),
            ("native-cursor", "cursor-native-ui"),
            ("native-kiro", "kiro-native-ui"),
            ("native-opencode", "opencode-native-ui"),
        ] {
            assert_eq!(
                agent("a", Some(harness)).wrapper().as_deref(),
                Some(wrapper),
                "{harness}"
            );
        }
    }

    #[test]
    fn rejection_text_prefers_server_explanations() {
        assert_eq!(
            creation_rejection(br#"{"error":{"message":"workspace does not exist"}}"#, 400),
            "workspace does not exist"
        );
        assert_eq!(
            creation_rejection(br#"{"detail":"bad host"}"#, 422),
            "bad host"
        );
        assert_eq!(
            creation_rejection(br#"{"detail":[{"msg":"a"},{"msg":"b"}]}"#, 422),
            "a; b"
        );
        assert_eq!(
            creation_rejection(b"<html>", 415),
            "The server rejected session creation (HTTP 415). Review your choices."
        );
        let long = format!(r#"{{"detail":"{}"}}"#, "x".repeat(2000));
        assert_eq!(
            creation_rejection(long.as_bytes(), 400).chars().count(),
            1000
        );
    }

    #[test]
    fn picker_sections_follow_the_web_grouping() {
        use AgentPickerSection::{Agent, Custom, Harness};
        let row = |name: &str, harness: &str, builtin: Option<bool>, mine: bool| CreationAgent {
            name: name.into(),
            harness: Some(harness.into()),
            builtin,
            mine,
            ..agent("a", None)
        };
        for (agent, section, primary) in [
            (
                row("claude-native-ui", "claude-native", Some(true), false),
                Harness,
                true,
            ),
            (
                row("pi-native-ui", "native-pi", None, false),
                Harness,
                false,
            ),
            (
                row("kilocode", "acp:kilocode", Some(true), false),
                Harness,
                false,
            ),
            (row("grok", "grok", Some(true), false), Harness, false),
            (row("polly", "claude-sdk", Some(true), false), Agent, false),
            (row("debby", "claude-sdk", None, false), Agent, false),
            (
                row("mock-model", "openai-agents", Some(false), false),
                Custom,
                false,
            ),
            (
                row("reviewer", "claude-native", Some(false), true),
                Custom,
                false,
            ),
            (row("bundle", "openai-agents", None, false), Custom, false),
        ] {
            assert_eq!(agent.picker_section(), section, "{}", agent.name);
            assert_eq!(agent.is_primary_harness(), primary, "{}", agent.name);
        }
        assert!(
            row("c", "claude-native", None, false).picker_rank()
                < row("x", "codex-native", None, false).picker_rank()
        );
    }

    #[test]
    fn user_agents_merge_newest_per_root_name_after_the_catalog() {
        let user = |id: &str, name: &str, changed: u64| CreationAgent {
            name: name.into(),
            changed_at: Some(changed),
            ..agent(id, Some("openai-agents"))
        };
        let catalog = vec![CreationAgent {
            name: "polly".into(),
            builtin: Some(true),
            ..agent("ag_polly", Some("claude-sdk"))
        }];
        let merged = merge_user_agents(
            &catalog,
            vec![
                user("ag_old", "mock", 1),
                user("ag_new", "mock (fork ag_1)", 5),
                user("ag_polly_copy", "polly", 9),
                user("ag_polly", "polly-renamed", 9),
            ],
        );
        let ids: Vec<_> = merged.iter().map(|agent| agent.id.as_str()).collect();
        assert_eq!(ids, ["ag_new"]);
        assert!(merged[0].mine);
    }

    #[test]
    fn capabilities_default_to_unsupported() {
        let value = serde_json::json!({"single_user": true});
        assert_eq!(
            CreationCapabilities::from_value(&value),
            Ok(CreationCapabilities::default())
        );
        let bad = serde_json::json!({"sandbox_providers": [1]});
        assert!(CreationCapabilities::from_value(&bad).is_err());
    }

    #[test]
    fn capabilities_read_nested_agents_and_their_destinations() {
        use crate::session_families::SiblingDestinations;

        let value = serde_json::json!({"sibling_sessions": true,
            "sibling_session_destinations": "current_host"});
        let capabilities = CreationCapabilities::from_value(&value).unwrap();
        assert!(capabilities.sibling_sessions);
        assert_eq!(
            capabilities.sibling_destinations,
            SiblingDestinations::CurrentHost
        );
        let older = CreationCapabilities::from_value(&serde_json::json!({})).unwrap();
        assert!(!older.sibling_sessions);
        assert_eq!(older.sibling_destinations, SiblingDestinations::AnyHost);
    }

    #[test]
    fn the_mcp_registry_offers_services_that_a_launch_sends() {
        let envelope =
            crate::client::test_support::fixture_json("sessions/ComposerParity--v1-info-main.json");
        assert!(
            CreationCapabilities::from_value(&envelope["response"])
                .unwrap()
                .mcp_registry
        );
        let github_only = serde_json::json!({"enabled_connections": ["github"]});
        let capabilities = CreationCapabilities::from_value(&github_only).unwrap();
        assert!(capabilities.github_connection && !capabilities.mcp_registry);

        let ids = |names: &[&str]| {
            names
                .iter()
                .map(|&name| name.to_owned())
                .collect::<Vec<_>>()
        };
        assert_eq!(
            launch_mcp_services(
                &ids(&["wiki", "gone", "docs", "wiki"]),
                &ids(&["docs", "wiki"])
            ),
            ids(&["wiki", "docs"])
        );
        assert_eq!(launch_mcp_problem(&[], true, true), None);
        assert_eq!(
            launch_mcp_problem(&ids(&["docs"]), true, false).as_deref(),
            Some("Loading MCP services\u{2026}")
        );
        assert!(
            launch_mcp_problem(&ids(&["docs"]), false, true)
                .is_some_and(|problem| problem.starts_with("Could not load MCP services"))
        );
        assert_eq!(launch_mcp_problem(&ids(&["docs"]), false, false), None);
        let chosen = CreationSelection {
            mcp_registry_services: ids(&["docs", "wiki"]),
            ..selection()
        };
        let codex = agent("ag_codex", Some("codex-native"));
        let body = creation_body(&chosen, "", &codex, None);
        assert_eq!(
            body["mcp_registry_services"],
            serde_json::json!(["docs", "wiki"])
        );
        let sandbox = sandbox_creation_body(&chosen, &SandboxTarget::default(), "", &codex);
        assert_eq!(
            sandbox["mcp_registry_services"],
            serde_json::json!(["docs", "wiki"])
        );
        // None chosen sends no field, as older servers expect.
        assert!(
            creation_body(&selection(), "", &codex, None)
                .get("mcp_registry_services")
                .is_none()
        );
        // A workflow's run names its workflow, on a host or a new sandbox.
        let run = CreationSelection {
            workflow_id: Some("0123456789abcdef0123456789abcdef".to_owned()),
            ..selection()
        };
        for body in [
            creation_body(&run, "", &codex, None),
            sandbox_creation_body(&run, &SandboxTarget::default(), "", &codex),
        ] {
            assert_eq!(body["workflow_id"], "0123456789abcdef0123456789abcdef");
        }
        assert!(
            creation_body(&selection(), "", &codex, None)
                .get("workflow_id")
                .is_none()
        );
    }

    #[test]
    fn a_curated_picker_offers_only_its_agents_in_its_order() {
        let value = serde_json::json!({
            "smart_routing_enabled": true,
            "picker": {"restrict_to_agent_names": [" codex ", "claude", ""],
                       "default_agent_name": "claude"},
        });
        let capabilities = CreationCapabilities::from_value(&value).unwrap();
        assert_eq!(capabilities.restrict_to_agent_names, ["codex", "claude"]);
        assert_eq!(capabilities.default_agent_name.as_deref(), Some("claude"));
        assert!(
            !capabilities.smart_routing,
            "a curated picker has no Smart Routing row"
        );
        let named = |id: &str, name: &str| CreationAgent {
            name: name.into(),
            ..agent(id, Some("claude-sdk"))
        };
        let offered = capabilities.curated(vec![
            named("a1", "claude"),
            named("a2", "polly"),
            named("a3", "codex"),
        ]);
        let ids: Vec<_> = offered.iter().map(|agent| agent.id.as_str()).collect();
        assert_eq!(ids, ["a3", "a1"]);

        let outside = serde_json::json!({"picker": {"restrict_to_agent_names": ["codex"],
                                                    "default_agent_name": "claude"}});
        let capabilities = CreationCapabilities::from_value(&outside).unwrap();
        assert_eq!(
            capabilities.default_agent_name, None,
            "a default the list leaves out"
        );
        let mixed = serde_json::json!({"picker": {"restrict_to_agent_names": ["codex", 1],
                                                  "default_agent_name": "claude"}});
        let capabilities = CreationCapabilities::from_value(&mixed).unwrap();
        assert_eq!(capabilities.restrict_to_agent_names, Vec::<String>::new());
        assert_eq!(capabilities.default_agent_name.as_deref(), Some("claude"));
        assert_eq!(capabilities.curated(vec![named("a2", "polly")]).len(), 1);
    }
}
