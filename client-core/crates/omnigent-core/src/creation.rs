//! Session creation: the host and agent catalog, readiness, and selection validation.

use std::collections::BTreeMap;

use serde_json::{Map, Value};

use crate::client::fork::agent_root_name;
use crate::client::json::{as_object, opt_array, opt_bool, opt_object, opt_str, opt_u64, req_str};
use crate::client::sessions::SessionSummary;
use crate::config::approval::{
    CODEX_BYPASS_LABEL, is_codex_bypass, launch_approval_args, launch_approval_mode_menu,
};
use crate::config::session::{ModelChoice, canonical_harness, harness_label, is_sdk_harness};
use crate::macros::{pub_enums, pub_structs, table};

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum HarnessReadiness {
        Ready, NotReady, NeedsAuthentication, Unknown, BinaryMissing, VersionTooLow, TmuxUnavailable, CliUnresponsive
    }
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

/// What a harness the host reports as `"needs-auth"` blocks with (the web's "Authentication required"), unless it is an in-process SDK harness.
pub const AUTHENTICATION_REQUIRED: &str = "Authentication required. Sign in or add credentials on the selected host before using this harness.";

/// The warning an in-process SDK harness reported as `"needs-auth"` carries instead (the web's "Authentication may be required"): the agent may supply credentials the host cannot see.
pub const AUTHENTICATION_MAY_BE_REQUIRED: &str = "Authentication may be required. The selected host reports no credentials for this harness. Launching may fail unless the agent supplies its own.";

pub(crate) fn needs_authentication_reason(harness: Option<&str>) -> Option<String> {
    (!is_sdk_harness(harness)).then(|| AUTHENTICATION_REQUIRED.to_owned())
}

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

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct CreationHost { pub host_id: String, pub name: String, pub status: String, pub sandbox_provider: Option<String>, pub configured_harnesses: Option<BTreeMap<String, HarnessReadiness>> }
}

impl CreationHost {
    /// Decodes one host row.
    /// # Errors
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

    fn agent_readiness(&self, agent: &CreationAgent) -> Option<HarnessReadiness> {
        self.readiness(&agent.harness_id())
            .or_else(|| agent.harness.as_deref().and_then(|raw| self.readiness(raw)))
    }
}

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct CreationAgent { pub id: String, pub name: String, pub harness: Option<String>, pub description: Option<String>, pub builtin: Option<bool>, pub mine: bool, pub changed_at: Option<u64> }
}

pub_enums! {
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq, PartialOrd, Ord, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AgentPickerSection { Harness, Agent, #[default] Custom }
}

const BUILTIN_AGENT_NAMES: [&str; 13] = table! {
    "claude-native-ui", "codex-native-ui", "opencode-native-ui", "pi-native-ui",
    "cursor-native-ui", "kiro-native-ui", "antigravity-native-ui", "goose-native-ui",
    "qwen-native-ui", "kimi-native-ui", "devin-native-ui", "polly", "debby"
};
const PRIMARY_HARNESSES: [&str; 3] = ["claude-native", "cursor-native", "codex-native"];
const LEGACY_ACP_HARNESSES: [&str; 2] = ["devin", "grok"];
const WRAPPED_NATIVE: [&str; 5] =
    table! { "codex-native", "cursor-native", "kiro-native", "pi-native", "opencode-native" };
const CREATABLE: [&str; 5] = ["codex", "claude-sdk", "openai-agents", "pi", "antigravity"];

impl CreationAgent {
    /// Decodes one agent row.
    /// # Errors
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

    /// The picker section: harness-backed rows unless the agent is the caller's own, then built-ins (the server's flag, else the known names), then everything else.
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

    /// The picker's order within a section: primary harnesses first in their order, then the rest as listed.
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

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct CreationWorkspace { pub path: String, pub name: String }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct CreationSelection {
        pub host_id: String, pub agent_id: String, pub workspace: String, pub model: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub reasoning_effort: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub approval_mode: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub git: Option<CreationGit>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub plan_mode: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub project_id: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub smart_routing: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub mcp_registry_services: Vec<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub workflow_id: Option<String>,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct CreationGit {
        pub branch_name: String, #[cfg_attr(feature = "uniffi", uniffi(default))] pub base_branch: Option<String>, #[cfg_attr(feature = "uniffi", uniffi(default))] pub existing_worktree: bool,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct SandboxTarget { pub provider: Option<String>, pub profile: Option<(String, String)>, pub workspaces: Vec<String>, pub host_id: Option<String> }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct HostWorktree { pub path: String, pub branch: Option<String>, pub is_main: bool }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct HostEntry { pub path: String, pub name: String, pub is_directory: bool }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct HostDirectoryListing { pub path: Option<String>, pub parent: Option<String>, pub directories: Vec<CreationWorkspace> }
}

/// The MCP services a launch sends (the web's `servicesForLaunch`).
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn launch_mcp_services(selected: &[String], offered: &[String]) -> Vec<String> {
    let mut sent = Vec::new();
    for id in selected {
        if offered.contains(id) && !sent.contains(id) {
            sent.push(id.clone());
        }
    }
    sent
}

/// Why a launch with MCP services `selected` waits: registry loading or failure.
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
        Some("Loading MCP services\u{2026}".into())
    } else if registry_failed {
        Some("Could not load MCP services. Open MCPs to retry or turn them off.".into())
    } else {
        None
    }
}

impl HostWorktree {
    /// Decodes one worktree row.
    /// # Errors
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

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum CreationError {
        #[error("{0}")] Unavailable(String),
        #[error("{message}")] Rejected { status: u16, message: String },
        #[error("The server may have created this session, but confirmation was lost. Close this form and refresh Sessions before starting another. Your first message has not been sent.")] Uncertain
    }
}

pub_structs! {
    #[allow(clippy::struct_excessive_bools, reason = "independent server capability flags, mirrored one to one from /v1/info")] #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct CreationCapabilities {
        pub agent_install: bool, pub managed_sandboxes: bool, pub sandbox_providers: Vec<String>,
        pub codex_plan_at_launch: bool, pub default_sandbox_provider: Option<String>,
        pub sandbox_moves: SandboxMoves, pub multi_repo_providers: Vec<String>,
        pub model_preview_providers: Vec<String>, pub default_model_providers: Vec<String>,
        pub sandbox_profiles: bool, pub mints_sandbox_host_id: bool, pub github_connection: bool,
        pub fork_workspaces: bool, pub agent_detail: bool, pub smart_routing: bool,
        pub sibling_sessions: bool, pub sibling_destinations: crate::session_families::SiblingDestinations,
        pub mcp_registry: bool, pub automation_notice: Option<String>,
        pub restrict_to_agent_names: Vec<String>, pub default_agent_name: Option<String>,
    }
}

impl CreationCapabilities {
    /// The sandbox rows the new-session host menu offers, the default first: each configured provider, else the one default (`None` for the generic "New Sandbox").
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

    /// The sandbox rows Switch Host offers, as the web's: the providers that take a session moved in (`accepts_session_move`), when the server moves sessions into sandboxes at all.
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

    /// Whether Settings lists and edits custom agents (the web's `customAgentsSettingsEnabled`: `agent_install` alone).
    #[must_use]
    pub const fn custom_agents_settings_enabled(&self) -> bool {
        self.agent_install
    }

    /// `agents` as the deployment's picker curation offers them: only the restricted names, in the restriction's order; all of them without a restriction (the web's `selectableSessionAgents`).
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
    /// # Errors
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
        let flag = |key: &str| Ok::<_, String>(opt_bool(object, key)?.unwrap_or(false));
        let default_sandbox_provider =
            opt_str(object, "sandbox_provider")?.filter(|provider| !provider.is_empty());
        let automation_notice = automation_notice(object, default_sandbox_provider.as_deref())?;
        Ok(Self {
            agent_install: flag("agent_install")?,
            managed_sandboxes: flag("managed_sandboxes_enabled")?,
            sandbox_providers,
            codex_plan_at_launch: feature("codex_plan_at_launch"),
            default_sandbox_provider,
            sandbox_moves: SandboxMoves::from_info(object)?,
            multi_repo_providers,
            model_preview_providers,
            default_model_providers,
            sandbox_profiles: feature("sandbox_profiles"),
            mints_sandbox_host_id: flag("request_managed_sandbox_host_id")?,
            github_connection,
            fork_workspaces: flag("session_fork_workspaces")?,
            agent_detail: flag("agent_detail")?,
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

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct SandboxMoves { pub enabled: bool, pub providers: Vec<String> }
}

impl SandboxMoves {
    /// Reads them from a `/v1/info` body.
    /// # Errors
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

fn provider_flag(flags: &Value, name: &str) -> bool {
    flags.get(name).and_then(Value::as_bool) == Some(true)
}

const CODEX_NATIVE: &str = "codex-native";

const CODEX_COLLABORATION_MODE_LABEL: &str = "omnigent.codex_native.collaboration_mode";

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct CreationCatalog { pub hosts: Vec<CreationHost>, pub agents: Vec<CreationAgent>, pub capabilities: CreationCapabilities }
}

/// The caller's own agents to list after `catalog`: one per root name, the one changed last, skipping names and ids the catalog already has (the web's `mergeAvailableAgents`).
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
    /// Whether a session of `agent_id` can start in Plan mode through [`CreationSelection::plan_mode`]: a native Codex agent on a server that supports it.
    #[must_use]
    pub fn starts_in_plan_mode(&self, agent_id: &str) -> bool {
        self.capabilities.codex_plan_at_launch
            && self
                .agent(agent_id)
                .is_some_and(|agent| agent.harness_id() == CODEX_NATIVE)
    }

    /// Whether a new session of `agent_id` can turn Smart Routing on (the web's per-harness `smartRoutingEligible`): the server routes native panes and the agent runs Claude Code or Codex natively.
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
    /// # Errors
    /// [`CreationError::Unavailable`] with the reason.
    pub fn validate(
        &self,
        selection: &CreationSelection,
        models: &[ModelChoice],
    ) -> Result<(), CreationError> {
        self.validate_on(selection, models, None)
    }

    pub(crate) fn validate_on(
        &self,
        selection: &CreationSelection,
        models: &[ModelChoice],
        reusable_sandbox: Option<&str>,
    ) -> Result<(), CreationError> {
        let err = |msg: &str| Err(CreationError::Unavailable(msg.to_owned()));
        if let Some(reason) =
            self.host_unavailable_reason(&selection.agent_id, &selection.host_id, reusable_sandbox)
        {
            return Err(CreationError::Unavailable(reason));
        }
        let path = selection.workspace.trim();
        if !path.starts_with('/') || path.contains('\0') {
            return err("Enter an absolute workspace path beginning with /.");
        }
        if selection
            .git
            .as_ref()
            .is_some_and(|g| !is_branch_name(&g.branch_name))
        {
            return err("Enter a branch name without spaces, `..` or a leading `-`.");
        }
        self.approval_mode_offered(selection)?;
        if selection.smart_routing && !self.offers_smart_routing(&selection.agent_id) {
            return err("Smart Routing is not available for this agent.");
        }
        if let Some(model) = selection
            .model
            .as_ref()
            .filter(|_| !selection.smart_routing)
        {
            let ok = self
                .agent(&selection.agent_id)
                .is_some_and(CreationAgent::supports_model_preview)
                && models
                    .iter()
                    .any(|c| c.value() == model && c.hidden != Some(true));
            if !ok {
                return err("This model is not currently advertised by the selected host.");
            }
        }
        Ok(())
    }

    /// Checks a session on a new sandbox: the server provisions them (and `target`'s provider), the agent is registered and its approval mode offered, and the repositories fit the provider.
    /// # Errors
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

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct CreationReceipt { pub session_id: String, pub summary: Option<SessionSummary> }
}

fn put_str(map: &mut Map<String, Value>, key: &str, value: impl Into<String>) {
    map.insert(key.into(), Value::String(value.into()));
}

fn put_opt_str(map: &mut Map<String, Value>, key: &str, value: Option<&str>) {
    if let Some(v) = value {
        put_str(map, key, v);
    }
}

fn put_strs(map: &mut Map<String, Value>, key: &str, values: impl IntoIterator<Item = String>) {
    map.insert(
        key.into(),
        Value::Array(values.into_iter().map(Value::String).collect()),
    );
}

pub(crate) fn creation_body(
    selection: &CreationSelection,
    title: &str,
    agent: &CreationAgent,
    first_message: Option<&str>,
) -> Value {
    let mut body = Map::new();
    for (k, v) in [
        ("agent_id", selection.agent_id.as_str()),
        ("host_id", selection.host_id.as_str()),
        ("host_type", "external"),
        ("workspace", selection.workspace.trim()),
    ] {
        put_str(&mut body, k, v);
    }
    put_opt_str(&mut body, "title", (!title.is_empty()).then_some(title));
    insert_run_configuration(&mut body, selection, agent);
    // Smart Routing picks the native pane model from the first message at creation or not at all.
    put_opt_str(
        &mut body,
        "smart_routing_message",
        first_message.filter(|t| selection.smart_routing && !t.trim().is_empty()),
    );
    if let Some(git) = &selection.git {
        let mut block = Map::new();
        put_str(&mut block, "branch_name", git.branch_name.trim());
        if git.existing_worktree {
            block.insert("existing_worktree".into(), Value::Bool(true));
        } else {
            put_opt_str(
                &mut block,
                "base_branch",
                git.base_branch
                    .as_deref()
                    .map(str::trim)
                    .filter(|b| !b.is_empty()),
            );
        }
        body.insert("git".into(), Value::Object(block));
    }
    Value::Object(body)
}

pub(crate) fn insert_run_configuration(
    body: &mut Map<String, Value>,
    selection: &CreationSelection,
    agent: &CreationAgent,
) {
    put_opt_str(body, "project_id", selection.project_id.as_deref());
    put_opt_str(body, "workflow_id", selection.workflow_id.as_deref());
    if !selection.mcp_registry_services.is_empty() {
        put_strs(
            body,
            "mcp_registry_services",
            selection.mcp_registry_services.iter().cloned(),
        );
    }
    if selection.smart_routing {
        put_str(body, "cost_control_mode_override", "on");
    } else {
        put_opt_str(body, "model_override", selection.model.as_deref());
        put_opt_str(
            body,
            "reasoning_effort",
            selection.reasoning_effort.as_deref(),
        );
    }
    let wrapper = agent.wrapper();
    if let Some(args) = selection
        .approval_mode
        .as_deref()
        .and_then(|mode| launch_approval_args(wrapper.as_deref(), mode))
    {
        put_strs(body, "terminal_launch_args", args);
    }
    if let Some(wrapper) = wrapper {
        let mut labels = Map::new();
        put_str(&mut labels, "omnigent.ui", "terminal");
        if is_codex_bypass(Some(&wrapper), selection.approval_mode.as_deref()) {
            put_str(&mut labels, CODEX_BYPASS_LABEL, "1");
        }
        put_str(&mut labels, "omnigent.wrapper", wrapper);
        if selection.plan_mode && agent.harness_id() == CODEX_NATIVE {
            put_str(&mut labels, CODEX_COLLABORATION_MODE_LABEL, "plan");
        }
        body.insert("labels".into(), Value::Object(labels));
    }
}

pub(crate) fn sandbox_creation_body(
    selection: &CreationSelection,
    target: &SandboxTarget,
    title: &str,
    agent: &CreationAgent,
) -> Value {
    let mut body = Map::new();
    put_str(&mut body, "agent_id", &selection.agent_id);
    put_str(&mut body, "host_type", "managed");
    put_strs(&mut body, "workspaces", target.workspaces.iter().cloned());
    put_opt_str(&mut body, "sandbox_provider", target.provider.as_deref());
    if let Some((id, revision)) = &target.profile {
        put_str(&mut body, "sandbox_profile_id", id);
        put_str(&mut body, "sandbox_profile_revision", revision);
    }
    put_opt_str(&mut body, "host_id", target.host_id.as_deref());
    put_opt_str(&mut body, "title", (!title.is_empty()).then_some(title));
    if selection.project_id.is_some() {
        body.insert("workspace".into(), Value::Null);
        body.insert("git".into(), Value::Null);
    }
    insert_run_configuration(&mut body, selection, agent);
    Value::Object(body)
}

/// A git branch name the server accepts: non-empty, no whitespace, control characters, `..`, `~^:?*[\\`, no leading `-` or `/`, no trailing `/`, `.` or `.lock`.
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
    use crate::testing::{eqs, for_cases};
    use serde_json::json;
    fn sel() -> CreationSelection {
        CreationSelection {
            host_id: "host_a".into(),
            agent_id: "ag_codex".into(),
            workspace: "/work/project".into(),
            ..CreationSelection::default()
        }
    }
    fn host(status: &str, h: Option<&[(&str, HarnessReadiness)]>) -> CreationHost {
        CreationHost {
            host_id: "host_a".into(),
            name: "Mac".into(),
            status: status.into(),
            sandbox_provider: None,
            configured_harnesses: h.map(|e| e.iter().map(|(k, r)| ((*k).to_owned(), *r)).collect()),
        }
    }
    fn agent(id: &str, harness: Option<&str>) -> CreationAgent {
        CreationAgent {
            id: id.into(),
            name: "Custom Codex".into(),
            harness: harness.map(str::to_owned),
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

    #[test]
    fn capabilities_curation_mcp_and_launch_bodies() {
        let parse = |v: Value| CreationCapabilities::from_value(&v).unwrap();
        let cur = parse(
            json!({"smart_routing_enabled": true, "sandbox_provider": "cloud", "sandbox_provider_automation_notices": {"cloud": " Keep on. "}, "picker": {"restrict_to_agent_names": [" codex ", "claude"], "default_agent_name": "claude"}}),
        );
        let mut cat = catalog();
        cat.capabilities = parse(
            json!({"features": {"codex_plan_at_launch": true}, "smart_routing_enabled": true}),
        );
        assert!(
            !cur.smart_routing
                && cat.starts_in_plan_mode("ag_codex")
                && cat.offers_smart_routing("ag_codex")
        );
        let codex = agent("ag_codex", Some("codex-native"));
        let mut routed = sel();
        (
            routed.smart_routing,
            routed.plan_mode,
            routed.mcp_registry_services,
        ) = (true, true, vec!["docs".into()]);
        let body = creation_body(&routed, "", &codex, Some("Fix"));
        assert!(body.get("model_override").is_none());
        let ids = |xs: &[&str]| xs.iter().copied().map(str::to_owned).collect::<Vec<_>>();
        assert!(launch_mcp_problem(&ids(&["d"]), true, false).is_some());
        eqs! {
            (cur.automation_notice.as_deref(), cur.default_agent_name.as_deref()) => (Some("Keep on."), Some("claude"));
            (body["cost_control_mode_override"].as_str(), body["smart_routing_message"].as_str(), body["labels"][CODEX_COLLABORATION_MODE_LABEL].as_str()) => (Some("on"), Some("Fix"), Some("plan"));
            body["mcp_registry_services"] => json!(["docs"]);
            launch_mcp_services(&ids(&["w", "gone", "d", "w"]), &ids(&["d", "w"])) => ids(&["w", "d"]);
        }
    }

    #[test]
    fn readiness_validation_rejection_and_picker_sections() {
        use AgentPickerSection::{Agent as A, Custom as C, Harness as H};
        use HarnessReadiness as R;
        for_cases! { (w, want) in {
            (json!(true), R::Ready); (json!("needs-auth"), R::NeedsAuthentication);
            (json!("cli-unresponsive"), R::CliUnresponsive); (json!("future"), R::Unknown);
        } { assert_eq!(R::from_value(&w), want); }}
        let sdk = CreationCatalog {
            hosts: vec![host(
                "online",
                Some(&[("claude-sdk", R::NeedsAuthentication)]),
            )],
            agents: vec![agent("ag_codex", Some("claude-sdk"))],
            ..CreationCatalog::default()
        };
        let base = catalog();
        for bad_path in ["", "relative", "/work\0project"] {
            let mut s = sel();
            s.workspace = bad_path.into();
            assert!(base.validate(&s, &[]).is_err());
        }
        let mut pick = sel();
        pick.model = Some("wire".into());
        let vis = [ModelChoice {
            id: "id".into(),
            model: Some("wire".into()),
            ..ModelChoice::default()
        }];
        assert!(base.validate(&pick, &[]).is_err() && base.validate(&pick, &vis).is_ok());
        eqs! {
            R::NeedsAuthentication.picker_notice("claude-sdk") => Some(("May need sign-in", false));
            (sdk.validate(&sel(), &[]), sdk.readiness_warning("ag_codex", "host_a").as_deref()) => (Ok(()), Some(AUTHENTICATION_MAY_BE_REQUIRED));
            creation_rejection(br#"{"error":{"message":"missing"}}"#, 400) => "missing";
            creation_rejection(br#"{"detail":[{"msg":"a"},{"msg":"b"}]}"#, 422) => "a; b";
            creation_rejection(b"<html>", 415) => "The server rejected session creation (HTTP 415). Review your choices.";
        }
        for_cases! { (name, h, bi, mine, sec) in {
            ("claude-native-ui", "claude-native", Some(true), false, H);
            ("polly", "claude-sdk", Some(true), false, A);
            ("reviewer", "claude-native", Some(false), true, C);
        } {
            let mut a = agent("a", Some(h));
            (a.name, a.builtin, a.mine) = (name.into(), bi, mine);
            assert_eq!(a.picker_section(), sec);
        }}
    }
}
