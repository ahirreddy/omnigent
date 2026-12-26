//! Session creation: the host and agent catalog, readiness, and selection validation.

use serde_json::{Map, Value};

use crate::client::fork::agent_root_name;
use crate::client::sessions::SessionSummary;
use crate::config::approval::{
    CODEX_BYPASS_LABEL, is_codex_bypass, launch_approval_args, launch_approval_mode_menu,
};
use crate::config::session::{ModelChoice, canonical_harness, harness_label, is_sdk_harness};
use crate::http::ErrorBody;
use crate::json::Obj;
use crate::macros::{choose, decode_obj, lut, methods, pub_consts, pub_enums, pub_structs, table};
use crate::session_families::SiblingDestinations;

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum HarnessReadiness {
        Ready, NotReady, NeedsAuthentication, Unknown, BinaryMissing, VersionTooLow, TmuxUnavailable, CliUnresponsive
    }
}

impl HarnessReadiness {
    methods! {
        #[must_use] pub fn picker_notice(self, harness: &str) -> Option<(&'static str, bool)> => "A reported problem in the defaults picker and whether it prevents choosing that harness." {
            Some(lut! { self;
                Self::Ready => return None; Self::NotReady => ("Needs setup", true);
                Self::NeedsAuthentication if is_sdk_harness(Some(harness)) => ("May need sign-in", false);
                Self::NeedsAuthentication => ("Needs sign-in", true); Self::BinaryMissing => ("Not installed", true);
                Self::VersionTooLow => ("Outdated", true); Self::TmuxUnavailable => ("Needs tmux", true);
                Self::CliUnresponsive => ("CLI not responding", false); Self::Unknown => ("Readiness error", true);
            })
        }
        #[must_use] pub fn from_value(value: &Value) -> Self => "Maps one `configured_harnesses` value." {
            use crate::harness_setup::HarnessAvailability as A;
            lut! { A::from_value(value);
                A::Ready => Self::Ready; A::NotConfigured => Self::NotReady; A::NeedsAuth => Self::NeedsAuthentication;
                A::BinaryMissing => Self::BinaryMissing; A::VersionTooLow => Self::VersionTooLow; A::TmuxUnavailable => Self::TmuxUnavailable;
                A::Other { value: s } if s == "cli-unresponsive" => Self::CliUnresponsive; A::Other { .. } => Self::Unknown;
            }
        }
    }
}
pub_consts! {
    pub const AUTHENTICATION_REQUIRED: &str = "Authentication required. Sign in or add credentials on the selected host before using this harness." => "What a harness reported as `\"needs-auth\"` blocks with, unless it is an in-process SDK harness.";
    pub const AUTHENTICATION_MAY_BE_REQUIRED: &str = "Authentication may be required. The selected host reports no credentials for this harness. Launching may fail unless the agent supplies its own." => "The warning an in-process SDK harness reported as `\"needs-auth\"` carries instead.";
    const BUILTIN_AGENT_NAMES: [&str; 13] = table! {
        "claude-native-ui", "codex-native-ui", "opencode-native-ui", "pi-native-ui",
        "cursor-native-ui", "kiro-native-ui", "antigravity-native-ui", "goose-native-ui",
        "qwen-native-ui", "kimi-native-ui", "devin-native-ui", "polly", "debby"
    };
    const PRIMARY_HARNESSES: [&str; 3] = ["claude-native", "cursor-native", "codex-native"];
    const LEGACY_ACP_HARNESSES: [&str; 2] = ["devin", "grok"];
    const WRAPPED_NATIVE: [&str; 5] = table! { "codex-native", "cursor-native", "kiro-native", "pi-native", "opencode-native" };
    const CREATABLE: [&str; 5] = ["codex", "claude-sdk", "openai-agents", "pi", "antigravity"];
    const CODEX_NATIVE: &str = "codex-native";
    const CODEX_COLLABORATION_MODE_LABEL: &str = "omnigent.codex_native.collaboration_mode";
    pub const MAX_TITLE_CHARS: usize = 120 => "The title limit, in characters.";
}
methods! {
    pub(crate) fn needs_authentication_reason(harness: Option<&str>) -> Option<String> { (!is_sdk_harness(harness)).then(|| AUTHENTICATION_REQUIRED.to_owned()) }
    pub(crate) fn configured_harnesses(object: Obj<'_>) -> Result<Option<Vec<HarnessStatus>>, String> {
        Ok(object.obj("configured_harnesses")?.map(|h| h.0.iter().map(|(n, v)| HarnessStatus { harness: n.clone(), readiness: HarnessReadiness::from_value(v) }).collect()))
    }
    pub(crate) fn harness_readiness(statuses: Option<&[HarnessStatus]>, harness: &str) -> Option<HarnessReadiness> {
        statuses?.iter().find(|s| s.harness == harness).map(|s| s.readiness)
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)] pub fn harness_picker_notice(readiness: HarnessReadiness, harness: &str) -> Option<HarnessPickerNotice> => "A reported problem in the defaults picker and whether it prevents choosing that harness." {
        readiness.picker_notice(harness).map(|(label, blocks_selection)| HarnessPickerNotice { label: label.to_owned(), blocks_selection })
    }
}
pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct HarnessStatus { pub harness: String, pub readiness: HarnessReadiness }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct HarnessPickerNotice { pub label: String, pub blocks_selection: bool }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct CreationHost {
        pub host_id: String, pub name: String, pub status: String, pub sandbox_provider: Option<String>,
        pub configured_harnesses: Option<Vec<HarnessStatus>>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub is_available: bool,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct CreationAgent {
        pub id: String, pub name: String, pub harness: Option<String>, pub description: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub harness_id: String,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub harness_label: String,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub supports_creation: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub supports_model_preview: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub builtin: Option<bool>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub mine: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub changed_at: Option<u64>,
        pub picker_section: AgentPickerSection,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub is_primary_harness: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub picker_rank: u32,
    }
}
impl CreationHost {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes one host row.\n# Errors\nA description of the first field with the wrong shape." {
            let obj = Obj::of(value, "host")?;
            let (status, sandbox_provider) = (obj.req_str("status")?, obj.str("sandbox_provider")?);
            let is_available = status == "online" && sandbox_provider.is_none();
            decode_obj! { obj => Self { host_id: req_str, name: req_str, = status, = sandbox_provider, configured_harnesses = configured_harnesses(obj)?, = is_available } }
        }
        #[must_use] pub fn is_available(&self) -> bool => "Online and not a managed sandbox." { self.status == "online" && self.sandbox_provider.is_none() }
        fn readiness(&self, harness: &str) -> Option<HarnessReadiness> { harness_readiness(self.configured_harnesses.as_deref(), harness) }
        fn agent_readiness(&self, agent: &CreationAgent) -> Option<HarnessReadiness> { self.readiness(&agent.harness_id()).or_else(|| agent.harness.as_deref().and_then(|r| self.readiness(r))) }
    }
}
pub_enums! {
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq, PartialOrd, Ord, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AgentPickerSection { Harness, Agent, #[default] Custom }
}
impl CreationAgent {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes one agent row.\n# Errors\nA description of the first field with the wrong shape." {
            let obj = Obj::of(value, "agent")?;
            let agent = decode_obj! { obj => Self {
                id: req_str, name: str_or, harness: str, description: str, builtin: opt_bool,
                mine = false, changed_at = obj.opt_u64("updated_at")?.or(obj.opt_u64("created_at")?),
                ..Self::default()
            } }?;
            Ok(agent.with_derived())
        }
        #[must_use] pub fn with_derived(mut self) -> Self => "Populates the precomputed display and picker fields." {
            self.harness_id = self.harness_id();
            self.harness_label = self.harness_label();
            self.supports_creation = self.supports_creation();
            self.supports_model_preview = self.supports_model_preview();
            self.picker_section = self.picker_section();
            self.is_primary_harness = self.is_primary_harness();
            self.picker_rank = u32::try_from(self.picker_rank()).unwrap_or(u32::MAX);
            self
        }
        #[must_use] pub fn picker_section(&self) -> AgentPickerSection => "The picker section: harness-backed rows unless the agent is the caller's own, then built-ins, then everything else." {
            let h = self.harness_id();
            if (h.ends_with("-native") || h.starts_with("acp:") || LEGACY_ACP_HARNESSES.contains(&h.as_str())) && !self.mine { return AgentPickerSection::Harness; }
            let builtin = !self.mine && self.builtin.unwrap_or_else(|| BUILTIN_AGENT_NAMES.contains(&self.name.as_str()));
            choose! { builtin => AgentPickerSection::Agent; AgentPickerSection::Custom }
        }
        #[must_use] pub fn is_primary_harness(&self) -> bool => "A harness listed inline rather than under \"Other…\"." { self.picker_section() == AgentPickerSection::Harness && PRIMARY_HARNESSES.contains(&self.harness_id().as_str()) }
        #[must_use] pub fn picker_rank(&self) -> usize => "The picker's order within a section." { let h = self.harness_id(); PRIMARY_HARNESSES.iter().position(|p| *p == h).unwrap_or(PRIMARY_HARNESSES.len()) }
        #[must_use] pub fn harness_id(&self) -> String => "The canonical harness id." { canonical_harness(self.harness.as_deref()) }
        #[must_use] pub fn harness_label(&self) -> String => "The harness display label." { harness_label(self.harness.as_deref()) }
        #[must_use] pub fn wrapper(&self) -> Option<String> => "The `omnigent.wrapper` label for native harnesses with a session-API wrapper." {
            let h = self.harness_id();
            if h == "claude-native" { return Some("claude-code-native-ui".to_owned()); }
            WRAPPED_NATIVE.contains(&h.as_str()).then(|| format!("{h}-ui"))
        }
        #[must_use] pub fn supports_creation(&self) -> bool => "Whether this app can create a session for the agent's harness." { self.wrapper().is_some() || CREATABLE.contains(&self.harness_id().as_str()) }
        #[must_use] pub fn supports_model_preview(&self) -> bool => "Whether the host can preview models for the agent's harness." { self.wrapper().is_some() }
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
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes one worktree row.\n# Errors\nA description of the first field with the wrong shape." {
            let obj = Obj::of(value, "worktree")?;
            decode_obj! { obj => Self { path: req_str, branch: str, is_main: bool } }
        }
    }
}
methods! {
    #[must_use] pub fn parent_directory(path: &str) -> Option<String> => "The parent of an absolute `path`; `None` at `/`." {
        let (parent, _) = path.trim_end_matches('/').rsplit_once('/')?;
        Some(choose! { parent.is_empty() => "/".to_owned(); parent.to_owned() })
    }
}
pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum CreationError {
        #[error("{0}")] Unavailable(String),
        #[error("{message}")] Rejected { status: u16, message: String },
        #[error("The server may have created this session, but confirmation was lost. Close this form and refresh Sessions before starting another. Your first message has not been sent.")] Uncertain
    }
}
pub_structs! {
    #[allow(clippy::struct_excessive_bools, reason = "mirrored from /v1/info")] #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct CreationCatalog {
        pub hosts: Vec<CreationHost>, pub agents: Vec<CreationAgent>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub agent_install: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub managed_sandboxes: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub sandbox_providers: Vec<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub codex_plan_at_launch: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub default_sandbox_provider: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub move_to_managed_sandbox: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub session_move_providers: Vec<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub multi_repo_providers: Vec<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub model_preview_providers: Vec<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub default_model_providers: Vec<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub sandbox_profiles: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub mints_sandbox_host_id: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub github_connection: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub fork_workspaces: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub smart_routing: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub sibling_sessions: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub sibling_session_destinations: Option<SiblingDestinations>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub mcp_registry: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub automation_sandbox_notice: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub default_agent_name: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub restrict_to_agent_names: Vec<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct CreationReceipt { pub session_id: String, pub summary: Option<SessionSummary> }
}
methods! {
    fn automation_notice(obj: Obj<'_>, provider: Option<&str>) -> Result<Option<String>, String> {
        let notices = obj.obj("sandbox_provider_automation_notices")?;
        Ok(provider.and_then(|p| notices.and_then(|n| n.get(p)).and_then(Value::as_str).map(str::trim).filter(|n| !n.is_empty()).map(str::to_owned)))
    }
    fn picker_curation(object: &Map<String, Value>) -> (Vec<String>, Option<String>) {
        let Some(picker) = object.get("picker").and_then(Value::as_object) else { return (Vec::new(), None); };
        let names: Vec<String> = picker.get("restrict_to_agent_names").and_then(Value::as_array)
            .filter(|ns| ns.iter().all(Value::is_string))
            .map(|ns| ns.iter().filter_map(Value::as_str).map(str::trim).filter(|n| !n.is_empty()).map(str::to_owned).collect())
            .unwrap_or_default();
        let default = picker.get("default_agent_name").and_then(Value::as_str).map(str::trim).filter(|n| !n.is_empty())
            .filter(|n| names.is_empty() || names.iter().any(|a| a == n)).map(str::to_owned);
        (names, default)
    }
    fn provider_flag(flags: &Value, name: &str) -> bool { flags.get(name).and_then(Value::as_bool) == Some(true) }
    #[must_use] pub fn merge_user_agents(catalog: &[CreationAgent], user: Vec<CreationAgent>) -> Vec<CreationAgent> => "The caller's own agents to list after `catalog`." {
        let taken_names: std::collections::BTreeSet<&str> = catalog.iter().filter(|a| a.builtin != Some(false)).map(|a| agent_root_name(&a.name)).collect();
        let taken_ids: std::collections::BTreeSet<&str> = catalog.iter().map(|a| a.id.as_str()).collect();
        let (mut by_name, mut order): (std::collections::BTreeMap<String, CreationAgent>, Vec<String>) = (std::collections::BTreeMap::new(), Vec::new());
        for mut agent in user {
            let root = agent_root_name(&agent.name).to_owned();
            if taken_ids.contains(agent.id.as_str()) || taken_names.contains(root.as_str()) { continue; }
            agent.mine = true;
            let agent = agent.with_derived();
            lut! { by_name.get(&root);
                Some(existing) if existing.changed_at.unwrap_or(0) > agent.changed_at.unwrap_or(0) => {};
                Some(_) => { by_name.insert(root, agent); };
                None => { order.push(root.clone()); by_name.insert(root, agent); };
            }
        }
        order.into_iter().filter_map(|r| by_name.remove(&r)).collect()
    }
}
impl CreationCatalog {
    methods! {
        pub fn from_info(value: &Value) -> Result<Self, String> => "Decodes the creation capability fields of a `/v1/info` body.\n# Errors\nA description of the first field with the wrong shape." {
            let obj = Obj::of(value, "/v1/info")?;
            let (restrict_to_agent_names, default_agent_name) = picker_curation(obj.0);
            let features = obj.obj("features")?;
            let feature = |name: &str| features.and_then(|f| f.get(name)).and_then(Value::as_bool).unwrap_or(false);
            let provider_flags = obj.obj("sandbox_provider_capabilities")?;
            let providers_where = |wanted: fn(&Value) -> bool| -> Vec<String> { provider_flags.map(|ps| ps.0.iter().filter(|(_, f)| wanted(f)).map(|(p, _)| p.clone()).collect()).unwrap_or_default() };
            let connections = obj.opt_arr("enabled_connections")?;
            let connection = |w: &str| connections.is_some_and(|ns| ns.iter().any(|n| n.as_str() == Some(w)));
            let default_sandbox_provider = obj.non_empty("sandbox_provider")?;
            let automation_sandbox_notice = automation_notice(obj, default_sandbox_provider.as_deref())?;
            let slash = crate::slash::SlashOptions::from_info(value)?;
            decode_obj! { obj => Self {
                hosts = Vec::new(), agents = Vec::new(),
                agent_install: bool, managed_sandboxes: bool("managed_sandboxes_enabled"),
                sandbox_providers: strs, codex_plan_at_launch = feature("codex_plan_at_launch"),
                = default_sandbox_provider,
                move_to_managed_sandbox: bool,
                session_move_providers = providers_where(|f| provider_flag(f, "accepts_session_move")),
                multi_repo_providers = providers_where(|f| provider_flag(f, "multi_repo")),
                model_preview_providers = providers_where(|f| provider_flag(f, "default_models") || provider_flag(f, "inference_models")),
                default_model_providers = providers_where(|f| provider_flag(f, "default_models") && !provider_flag(f, "inference_models")),
                sandbox_profiles = feature("sandbox_profiles"), mints_sandbox_host_id: bool("request_managed_sandbox_host_id"),
                github_connection = connection("github"), fork_workspaces: bool("session_fork_workspaces"),
                smart_routing = slash.smart_routing && slash.routes_native_panes && restrict_to_agent_names.is_empty(),
                sibling_sessions = crate::session_families::sibling_sessions_enabled(obj.0),
                sibling_session_destinations = Some(SiblingDestinations::from_info(obj.0)),
                mcp_registry = connection("mcp"), = automation_sandbox_notice, = default_agent_name, = restrict_to_agent_names,
            } }
        }
        #[must_use] pub fn sibling_destinations(&self) -> SiblingDestinations => "The effective nested-session destination policy." {
            self.sibling_session_destinations.unwrap_or_default()
        }
        #[must_use] pub fn sandbox_provider_options(&self) -> Vec<Option<String>> => "The sandbox rows the new-session host menu offers." {
            if !self.managed_sandboxes { Vec::new() }
            else if self.sandbox_providers.is_empty() { vec![self.default_sandbox_provider.clone()] }
            else { self.sandbox_providers.iter().cloned().map(Some).collect() }
        }
        #[must_use] pub fn sandbox_move_options(&self) -> Vec<String> => "The sandbox rows Switch Host offers." {
            if !self.move_to_managed_sandbox { return Vec::new(); }
            self.sandbox_provider_options().into_iter().filter_map(|p| p.or_else(|| self.default_sandbox_provider.clone())).filter(|p| self.session_move_providers.contains(p)).collect()
        }
        #[must_use] pub fn max_sandbox_repos(&self, provider: Option<&str>) -> usize => "How many repositories a sandbox of `provider` clones." {
            choose! { provider.or(self.default_sandbox_provider.as_deref()).is_some_and(|n| self.multi_repo_providers.iter().any(|p| p == n)) => crate::sandbox::MAX_SANDBOX_REPOS; 1 }
        }
        #[must_use] pub fn curated(&self, agents: Vec<CreationAgent>) -> Vec<CreationAgent> => "`agents` as the deployment's picker curation offers them." {
            if self.restrict_to_agent_names.is_empty() { return agents; }
            let mut kept: Vec<(usize, CreationAgent)> = agents.into_iter().filter_map(|a| self.restrict_to_agent_names.iter().position(|n| *n == a.name).map(|p| (p, a))).collect();
            kept.sort_by_key(|(p, _)| *p);
            kept.into_iter().map(|(_, a)| a).collect()
        }
        #[must_use] pub fn starts_in_plan_mode(&self, agent_id: &str) -> bool => "Whether a session of `agent_id` can start in Plan mode." {
            self.codex_plan_at_launch && self.agent(agent_id).is_some_and(|a| a.harness_id() == CODEX_NATIVE)
        }
        #[must_use] pub fn offers_smart_routing(&self, agent_id: &str) -> bool => "Whether a new session of `agent_id` can turn Smart Routing on." {
            self.smart_routing && self.agent(agent_id).is_some_and(|a| crate::slash::ROUTED_NATIVE_HARNESSES.contains(&a.harness_id().as_str()))
        }
        #[must_use] pub fn agent(&self, agent_id: &str) -> Option<&CreationAgent> => "The agent with `agent_id`." { self.agents.iter().find(|a| a.id == agent_id) }
        #[must_use] pub fn unavailable_reason(&self, agent_id: &str, host_id: &str) -> Option<String> => "Why `agent_id` cannot be created on `host_id`, or `None` when it can." { self.host_unavailable_reason(agent_id, host_id, None) }
        #[must_use] pub fn readiness_warning(&self, agent_id: &str, host_id: &str) -> Option<String> => "A warning for a selectable harness whose version probe timed out or which may need credentials." {
            let (agent, host) = (self.agent(agent_id)?, self.hosts.iter().find(|h| h.host_id == host_id)?);
            if !host.is_available() || !agent.supports_creation() { return None; }
            lut! { host.agent_readiness(agent)?;
                HarnessReadiness::CliUnresponsive => Some("The harness CLI did not respond to its version check. You can still start a session.".to_owned());
                HarnessReadiness::NeedsAuthentication if is_sdk_harness(agent.harness.as_deref()) => Some(AUTHENTICATION_MAY_BE_REQUIRED.to_owned());
                _ => None;
            }
        }
        pub(crate) fn host_unavailable_reason(&self, agent_id: &str, host_id: &str, reusable_sandbox: Option<&str>) -> Option<String> {
            let reason = |t: &str| Some(t.to_owned());
            let Some(host) = self.hosts.iter().find(|h| h.host_id == host_id) else { return reason("Choose an existing host."); };
            if host.sandbox_provider.is_some() && reusable_sandbox != Some(host_id) { return reason("Managed sandbox creation is not available here."); }
            if host.status != "online" { return reason("Connect this host before starting a session."); }
            let Some(agent) = self.agent(agent_id) else { return reason("Choose a registered agent."); };
            if !agent.supports_creation() { return reason("This agent's harness is not supported for creation in this app."); }
            let empty = host.configured_harnesses.as_ref().is_none_or(Vec::is_empty);
            lut! { host.agent_readiness(agent);
                Some(HarnessReadiness::Ready | HarnessReadiness::CliUnresponsive) => None;
                Some(HarnessReadiness::NeedsAuthentication) => needs_authentication_reason(agent.harness.as_deref());
                None if empty => None;
                None => reason("This host does not list this harness. Choose another agent or host.");
                Some(_) => reason("Configure this harness on the host before starting a session.");
            }
        }
        pub fn validate(&self, selection: &CreationSelection, models: &[ModelChoice]) -> Result<(), CreationError> => "Checks `selection` against this catalog and `models`.\n# Errors\n[`CreationError::Unavailable`] with the reason." {
            self.validate_on(selection, models, None)
        }
        pub(crate) fn validate_on(&self, selection: &CreationSelection, models: &[ModelChoice], reusable_sandbox: Option<&str>) -> Result<(), CreationError> {
            let err = |msg: &str| Err(CreationError::Unavailable(msg.to_owned()));
            if let Some(reason) = self.host_unavailable_reason(&selection.agent_id, &selection.host_id, reusable_sandbox) { return Err(CreationError::Unavailable(reason)); }
            let path = selection.workspace.trim();
            if !path.starts_with('/') || path.contains('\0') { return err("Enter an absolute workspace path beginning with /."); }
            if selection.git.as_ref().is_some_and(|g| !is_branch_name(&g.branch_name)) { return err("Enter a branch name without spaces, `..` or a leading `-`."); }
            self.approval_mode_offered(selection)?;
            if selection.smart_routing && !self.offers_smart_routing(&selection.agent_id) { return err("Smart Routing is not available for this agent."); }
            if let Some(model) = selection.model.as_ref().filter(|_| !selection.smart_routing) {
                let ok = self.agent(&selection.agent_id).is_some_and(CreationAgent::supports_model_preview) && models.iter().any(|c| c.value() == model && c.hidden != Some(true));
                if !ok { return err("This model is not currently advertised by the selected host."); }
            }
            Ok(())
        }
        pub fn validate_sandbox(&self, selection: &CreationSelection, target: &SandboxTarget) -> Result<(), CreationError> => "Checks a session on a new sandbox.\n# Errors\n[`CreationError::Unavailable`] with the reason." {
            let unavail = |t: String| Err(CreationError::Unavailable(t));
            let offered = self.sandbox_provider_options();
            if offered.is_empty() || target.provider.as_ref().is_some_and(|p| !offered.contains(&Some(p.clone()))) { return unavail("This server does not offer that sandbox.".into()); }
            if self.agent(&selection.agent_id).is_none() { return unavail("Choose a registered agent.".into()); }
            self.approval_mode_offered(selection)?;
            let repos: Vec<_> = target.workspaces.iter().map(|w| crate::sandbox::split_sandbox_workspace(w)).collect();
            if let Some(problem) = crate::sandbox::sandbox_repos_problem(&repos, self.max_sandbox_repos(target.provider.as_deref())) { return unavail(problem); }
            Ok(())
        }
        fn approval_mode_offered(&self, selection: &CreationSelection) -> Result<(), CreationError> {
            let Some(mode) = &selection.approval_mode else { return Ok(()); };
            let wrapper = self.agent(&selection.agent_id).and_then(CreationAgent::wrapper);
            choose! { launch_approval_mode_menu(wrapper.as_deref()).is_some_and(|m| m.options.iter().any(|o| &o.value == mode)) => Ok(()); Err(CreationError::Unavailable("This agent cannot start in that approval mode.".to_owned())) }
        }
    }
}
methods! {
    fn put_str(map: &mut Map<String, Value>, key: &str, value: impl Into<String>) { map.insert(key.into(), Value::String(value.into())); }
    fn put_opt_str(map: &mut Map<String, Value>, key: &str, value: Option<&str>) { if let Some(v) = value { put_str(map, key, v); } }
    fn put_strs(map: &mut Map<String, Value>, key: &str, values: impl IntoIterator<Item = String>) { map.insert(key.into(), Value::Array(values.into_iter().map(Value::String).collect())); }
    pub(crate) fn creation_body(selection: &CreationSelection, title: &str, agent: &CreationAgent, first_message: Option<&str>) -> Value {
        let mut body = Map::new();
        for (k, v) in [("agent_id", selection.agent_id.as_str()), ("host_id", selection.host_id.as_str()), ("host_type", "external"), ("workspace", selection.workspace.trim())] {
            put_str(&mut body, k, v);
        }
        put_opt_str(&mut body, "title", (!title.is_empty()).then_some(title));
        insert_run_configuration(&mut body, selection, agent);
        put_opt_str(&mut body, "smart_routing_message", first_message.filter(|t| selection.smart_routing && !t.trim().is_empty()));
        if let Some(git) = &selection.git {
            let mut block = Map::new();
            put_str(&mut block, "branch_name", git.branch_name.trim());
            if git.existing_worktree { block.insert("existing_worktree".into(), Value::Bool(true)); }
            else { put_opt_str(&mut block, "base_branch", git.base_branch.as_deref().map(str::trim).filter(|b| !b.is_empty())); }
            body.insert("git".into(), Value::Object(block));
        }
        Value::Object(body)
    }
    pub(crate) fn insert_run_configuration(body: &mut Map<String, Value>, selection: &CreationSelection, agent: &CreationAgent) {
        put_opt_str(body, "project_id", selection.project_id.as_deref());
        put_opt_str(body, "workflow_id", selection.workflow_id.as_deref());
        if !selection.mcp_registry_services.is_empty() { put_strs(body, "mcp_registry_services", selection.mcp_registry_services.iter().cloned()); }
        if selection.smart_routing { put_str(body, "cost_control_mode_override", "on"); }
        else { put_opt_str(body, "model_override", selection.model.as_deref()); put_opt_str(body, "reasoning_effort", selection.reasoning_effort.as_deref()); }
        let wrapper = agent.wrapper();
        if let Some(args) = selection.approval_mode.as_deref().and_then(|m| launch_approval_args(wrapper.as_deref(), m)) { put_strs(body, "terminal_launch_args", args); }
        if let Some(wrapper) = wrapper {
            let mut labels = Map::new();
            put_str(&mut labels, "omnigent.ui", "terminal");
            if is_codex_bypass(Some(&wrapper), selection.approval_mode.as_deref()) { put_str(&mut labels, CODEX_BYPASS_LABEL, "1"); }
            put_str(&mut labels, "omnigent.wrapper", wrapper);
            if selection.plan_mode && agent.harness_id() == CODEX_NATIVE { put_str(&mut labels, CODEX_COLLABORATION_MODE_LABEL, "plan"); }
            body.insert("labels".into(), Value::Object(labels));
        }
    }
    pub(crate) fn sandbox_creation_body(selection: &CreationSelection, target: &SandboxTarget, title: &str, agent: &CreationAgent) -> Value {
        let mut body = Map::new();
        put_str(&mut body, "agent_id", &selection.agent_id);
        put_str(&mut body, "host_type", "managed");
        put_strs(&mut body, "workspaces", target.workspaces.iter().cloned());
        put_opt_str(&mut body, "sandbox_provider", target.provider.as_deref());
        if let Some((id, rev)) = &target.profile { put_str(&mut body, "sandbox_profile_id", id); put_str(&mut body, "sandbox_profile_revision", rev); }
        put_opt_str(&mut body, "host_id", target.host_id.as_deref());
        put_opt_str(&mut body, "title", (!title.is_empty()).then_some(title));
        if selection.project_id.is_some() { body.insert("workspace".into(), Value::Null); body.insert("git".into(), Value::Null); }
        insert_run_configuration(&mut body, selection, agent);
        Value::Object(body)
    }
    pub(crate) fn creation_rejection(body: &[u8], status: u16) -> String {
        let parsed = ErrorBody::from_bytes(body);
        parsed.message.or(parsed.detail_messages)
            .unwrap_or_else(|| format!("The server rejected session creation (HTTP {status}). Review your choices."))
    }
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
#[cfg(test)]
mod tests {
    use super::*;
    use crate::macros::build;
    use crate::testing::{eqs, for_cases};
    use serde_json::json;
    methods! {
        fn sel() -> CreationSelection { build! { CreationSelection { host_id: "host_a".into(), agent_id: "ag_codex".into(), workspace: "/work/project".into(), ..CreationSelection::default() } } }
        fn host(status: &str, h: Option<&[(&str, HarnessReadiness)]>) -> CreationHost { build! { CreationHost { host_id: "host_a".into(), name: "Mac".into(), status: status.into(), sandbox_provider: None, configured_harnesses: h.map(|e| e.iter().map(|(k, r)| HarnessStatus { harness: (*k).to_owned(), readiness: *r }).collect()), is_available: status == "online" } } }
        fn agent(id: &str, harness: Option<&str>) -> CreationAgent { build! { CreationAgent { id: id.into(), name: "Custom Codex".into(), harness: harness.map(str::to_owned), ..CreationAgent::default() } } }
        fn catalog() -> CreationCatalog { build! { CreationCatalog { hosts: vec![host("online", Some(&[("codex-native", HarnessReadiness::Ready)]))], agents: vec![agent("ag_codex", Some("codex-native"))], ..CreationCatalog::default() } } }
        #[test] fn capabilities_curation_mcp_and_launch_bodies() {
            let parse = |v: Value| CreationCatalog::from_info(&v).unwrap();
            let cur = parse(json!({"smart_routing_enabled": true, "sandbox_provider": "cloud", "sandbox_provider_automation_notices": {"cloud": " Keep on. "}, "picker": {"restrict_to_agent_names": [" codex ", "claude"], "default_agent_name": "claude"}}));
            let mut cat = parse(json!({"features": {"codex_plan_at_launch": true}, "smart_routing_enabled": true}));
            (cat.hosts, cat.agents) = (catalog().hosts, catalog().agents);
            assert!(!cur.smart_routing && cat.starts_in_plan_mode("ag_codex") && cat.offers_smart_routing("ag_codex"));
            let codex = agent("ag_codex", Some("codex-native"));
            let mut routed = sel();
            (routed.smart_routing, routed.plan_mode, routed.mcp_registry_services) = (true, true, vec!["docs".into()]);
            let body = creation_body(&routed, "", &codex, Some("Fix"));
            let ids = |xs: &[&str]| xs.iter().copied().map(str::to_owned).collect::<Vec<_>>();
            assert!(body.get("model_override").is_none() && launch_mcp_problem(&ids(&["d"]), true, false).is_some());
            eqs! {
                (cur.automation_sandbox_notice.as_deref(), cur.default_agent_name.as_deref()) => (Some("Keep on."), Some("claude"));
                (body["cost_control_mode_override"].as_str(), body["smart_routing_message"].as_str(), body["labels"][CODEX_COLLABORATION_MODE_LABEL].as_str()) => (Some("on"), Some("Fix"), Some("plan"));
                body["mcp_registry_services"] => json!(["docs"]);
                launch_mcp_services(&ids(&["w", "gone", "d", "w"]), &ids(&["d", "w"])) => ids(&["w", "d"]);
            }
        }
        #[test] fn readiness_validation_rejection_and_picker_sections() {
            use AgentPickerSection::{Agent as A, Custom as C, Harness as H};
            use HarnessReadiness as R;
            for_cases! { (w, want) in { (json!(true), R::Ready); (json!("needs-auth"), R::NeedsAuthentication); (json!("cli-unresponsive"), R::CliUnresponsive); (json!("future"), R::Unknown); } { assert_eq!(R::from_value(&w), want); }}
            let sdk = build! { CreationCatalog { hosts: vec![host("online", Some(&[("claude-sdk", R::NeedsAuthentication)]))], agents: vec![agent("ag_codex", Some("claude-sdk"))], ..CreationCatalog::default() } };
            let base = catalog();
            for bad in ["", "relative", "/work\0project"] { let mut s = sel(); s.workspace = bad.into(); assert!(base.validate(&s, &[]).is_err()); }
            let mut pick = sel();
            pick.model = Some("wire".into());
            let vis = [build! { ModelChoice { id: "id".into(), model: Some("wire".into()), ..ModelChoice::default() } }];
            assert!(base.validate(&pick, &[]).is_err() && base.validate(&pick, &vis).is_ok());
            eqs! {
                R::NeedsAuthentication.picker_notice("claude-sdk") => Some(("May need sign-in", false));
                (sdk.validate(&sel(), &[]), sdk.readiness_warning("ag_codex", "host_a").as_deref()) => (Ok(()), Some(AUTHENTICATION_MAY_BE_REQUIRED));
                creation_rejection(br#"{"error":{"message":"missing"}}"#, 400) => "missing";
                creation_rejection(br#"{"detail":[{"msg":"a"},{"msg":"b"}]}"#, 422) => "a; b";
                creation_rejection(b"<html>", 415) => "The server rejected session creation (HTTP 415). Review your choices.";
            }
            for_cases! { (name, h, bi, mine, sec) in { ("claude-native-ui", "claude-native", Some(true), false, H); ("polly", "claude-sdk", Some(true), false, A); ("reviewer", "claude-native", Some(false), true, C); } {
                let mut a = agent("a", Some(h)); (a.name, a.builtin, a.mine) = (name.into(), bi, mine); assert_eq!(a.picker_section(), sec);
            }}
        }
    }
}
