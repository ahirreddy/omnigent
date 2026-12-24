//! Session creation, nested agents, managed sandboxes, and session forking.

use std::sync::Arc;

use omnigent_core::create as core_create;
use omnigent_core::creation as core;
pub use omnigent_core::creation::{
    AgentPickerSection, CreationGit, CreationSelection, CreationWorkspace, HostDirectoryListing,
    HostEntry, HostWorktree,
};
use omnigent_core::fork as fork_core;
pub use omnigent_core::fork::{ForkHost, ForkStart};
use omnigent_core::nested_creation as nested_core;
pub use omnigent_core::nested_creation::{NestedHostChoices, NestedRequest};
use omnigent_core::sandbox as sandbox_core;
pub use omnigent_core::sandbox::{
    GithubRepo, GithubRepoList, SandboxModelStatus, SandboxProfile, SandboxProfilePage,
    SandboxRepo, SandboxRepoField, SandboxRepoProblem,
};
pub use omnigent_core::sandbox_state::{
    LaunchStage as SandboxLaunchStage, SandboxLaunch, SandboxOperation, SandboxOperationOutcome,
    SandboxOperationState, SandboxPhase, SandboxProfileName, SandboxSignals, SandboxState,
};
use omnigent_core::sessions::SessionSummary as CoreSummary;

use crate::client::{ClientCore, MessageSent};
use crate::configuration::{
    ApprovalModeMenu, HarnessReadiness, HarnessStatus, ModelChoice, SessionConfiguration,
    harness_map, harness_statuses, launch_approval_mode_menu,
};
use crate::engine::Msg;
use crate::errors::CoreError;
use crate::macros::{
    bidi_struct_from, export_fns, ffi_records, map_struct, map_vec, session_methods, struct_from,
};
use crate::sessions::{SessionSummary, SiblingSessionDestinations};

ffi_records! {
    /// One `GET /v1/hosts` row.
    pub struct CreationHost {
        host_id: String, name: String, status: String, sandbox_provider: Option<String>,
        configured_harnesses: Option<Vec<HarnessStatus>>,
        #[uniffi(default)] is_available: bool,
    }
    /// One `GET /v1/agents` row.
    pub struct CreationAgent {
        id: String, name: String, harness: Option<String>, description: Option<String>,
        #[uniffi(default)] harness_id: String,
        #[uniffi(default)] harness_label: String,
        #[uniffi(default)] supports_creation: bool,
        #[uniffi(default)] supports_model_preview: bool,
        #[uniffi(default)] builtin: Option<bool>,
        #[uniffi(default)] mine: bool,
        #[uniffi(default)] changed_at: Option<u64>,
        picker_section: AgentPickerSection,
        #[uniffi(default)] is_primary_harness: bool,
        #[uniffi(default)] picker_rank: u32,
    }
    /// Hosts, agents, and capabilities available for session creation.
    pub struct CreationCatalog {
        hosts: Vec<CreationHost>, agents: Vec<CreationAgent>,
        #[uniffi(default)] agent_install: bool,
        #[uniffi(default)] managed_sandboxes: bool,
        #[uniffi(default)] sandbox_providers: Vec<String>,
        #[uniffi(default)] codex_plan_at_launch: bool,
        #[uniffi(default)] default_sandbox_provider: Option<String>,
        #[uniffi(default)] move_to_managed_sandbox: bool,
        #[uniffi(default)] session_move_providers: Vec<String>,
        #[uniffi(default)] multi_repo_providers: Vec<String>,
        #[uniffi(default)] model_preview_providers: Vec<String>,
        #[uniffi(default)] default_model_providers: Vec<String>,
        #[uniffi(default)] sandbox_profiles: bool,
        #[uniffi(default)] mints_sandbox_host_id: bool,
        #[uniffi(default)] github_connection: bool,
        #[uniffi(default)] fork_workspaces: bool,
        #[uniffi(default)] custom_agents_settings: bool,
        #[uniffi(default)] agent_detail: bool,
        #[uniffi(default)] smart_routing: bool,
        #[uniffi(default)] sibling_sessions: bool,
        #[uniffi(default)] sibling_session_destinations: Option<SiblingSessionDestinations>,
        #[uniffi(default)] mcp_registry: bool,
        #[uniffi(default)] automation_sandbox_notice: Option<String>,
        #[uniffi(default)] default_agent_name: Option<String>,
        #[uniffi(default)] restrict_to_agent_names: Vec<String>,
    }
    /// Target configuration for a newly provisioned sandbox.
    [Clone, Default, PartialEq, Eq, Hash]
    pub struct SandboxTarget {
        provider: Option<String>, profile: Option<SandboxProfile>, workspaces: Vec<String>,
    }
    /// Acknowledgement from `POST /v1/sessions`.
    [Clone, PartialEq, Eq]
    pub struct CreationReceipt { session_id: String, summary: Option<SessionSummary> }
    /// A created session and its first message outcome.
    [Clone, PartialEq, Eq]
    pub struct CreatedSession { receipt: CreationReceipt, first_message: FirstMessage }
    /// Host-reported readiness notice for a defaults picker row.
    [Clone, PartialEq, Eq]
    pub struct HarnessPickerNotice { label: String, blocks_selection: bool }
    /// Previewed models for a new sandbox harness.
    pub struct SandboxModelPreview {
        models: Vec<ModelChoice>, configured: bool, status: SandboxModelStatus, error: Option<String>,
    }
    /// Note on a repository branch during sandbox fork preparation.
    pub struct SandboxRepoNote { url: String, note: String }
    /// Starting repositories and profile for a sandbox fork.
    pub struct ForkSandboxDefaults {
        repos: Vec<SandboxRepo>, notes: Vec<SandboxRepoNote>,
        profile: Option<SandboxProfile>, branch_check_error: Option<String>,
    }
    /// A sandbox entry in the host picker menu.
    pub struct SandboxProviderOption {
        provider: Option<String>, label: String, max_repos: u32,
    }
    /// Sandbox parameters for forking onto a new managed sandbox.
    pub struct ForkSandbox {
        provider: Option<String>, workspaces: Option<Vec<String>>,
        #[uniffi(default)] profile: Option<SandboxProfile>,
    }
    /// Parameters for forking a session.
    pub struct ForkRequest {
        source_id: String, up_to_response_id: Option<String>, agent_id: Option<String>,
        title: Option<String>, start: Option<ForkStart>,
        #[uniffi(default)] sandbox: Option<ForkSandbox>,
        #[uniffi(default)] model: Option<String>,
        #[uniffi(default)] reasoning_effort: Option<String>,
        #[uniffi(default)] approval_mode: Option<String>,
        #[uniffi(default)] agent: Option<CreationAgent>,
    }
    /// A created fork and its runner launch outcome.
    [Clone, PartialEq, Eq]
    pub struct ForkedSession { receipt: CreationReceipt, launch: RunnerLaunch }
    /// Preselected choices for the fork sheet.
    pub struct ForkPlan {
        agents: Vec<CreationAgent>, agent_id: String, directory: String,
        host_id: Option<String>, start_unavailable_reason: Option<String>,
        #[uniffi(default)] hosts: Vec<ForkHost>,
        #[uniffi(default)] offers_sandbox: bool,
        #[uniffi(default)] is_coding: bool,
        #[uniffi(default)] source_sandbox_provider: Option<String>,
    }
    /// Model and reasoning choices for a fork's destination.
    [Clone, PartialEq, Eq]
    pub struct ForkModelCatalog {
        models: Vec<ModelChoice>, selected_model: Option<String>, selected_effort: Option<String>,
        default_efforts: Vec<String>, notice: Option<String>, blocked_reason: Option<String>,
    }
}

/// Outcome of the first message on a newly created session.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror core first-message outcomes")]
pub enum FirstMessage {
    Sent { sent: MessageSent },
    Failed { error: CoreError },
}

/// Outcome of launching a forked or bundled session's runner.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror core runner-launch outcomes")]
pub enum RunnerLaunch {
    NotRequested,
    Launched { runner_id: String },
    Failed { error: CoreError },
}

/// Notified once a forked session has been created on the server.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait ForkListener: Send + Sync {
    /// Called once after the server acknowledges the copy.
    async fn created(&self, session_id: String);
}

impl SandboxTarget {
    pub(crate) fn into_core(self, host_id: String) -> core::SandboxTarget {
        core::SandboxTarget {
            provider: self.provider,
            profile: self.profile.map(|profile| (profile.id, profile.revision)),
            workspaces: self.workspaces,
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
        harness_id: agent.harness_id(), harness_label: agent.harness_label(),
        supports_creation: agent.supports_creation(),
        supports_model_preview: agent.supports_model_preview(),
        picker_section: agent.picker_section(), is_primary_harness: agent.is_primary_harness(),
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

struct_from!(core::CreationReceipt => CreationReceipt { same: [session_id], opt_into: [summary] });
struct_from!(core_create::CreatedSession => CreatedSession { into: [receipt, first_message] });
struct_from!(sandbox_core::SandboxModelPreview => SandboxModelPreview {
    same: [configured, status, error], vec_into: [models],
});
struct_from!(fork_core::ForkedSession => ForkedSession { into: [receipt, launch] });
struct_from!(fork_core::ForkPlan => ForkPlan {
    same: [
        agent_id, directory, host_id, start_unavailable_reason, hosts, offers_sandbox,
        is_coding, source_sandbox_provider,
    ],
    vec_into: [agents],
});
struct_from!(fork_core::ForkModelCatalog => ForkModelCatalog {
    same: [selected_model, selected_effort, default_efforts, notice, blocked_reason],
    vec_into: [models],
});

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

impl From<sandbox_core::ForkSandboxDefaults> for ForkSandboxDefaults {
    fn from(defaults: sandbox_core::ForkSandboxDefaults) -> Self {
        Self {
            repos: defaults.repos.repos,
            notes: defaults
                .repos
                .notes
                .into_iter()
                .map(|(url, note)| SandboxRepoNote { url, note })
                .collect(),
            profile: defaults.profile,
            branch_check_error: defaults.branch_check_error,
        }
    }
}

impl From<ForkRequest> for fork_core::ForkRequest {
    fn from(request: ForkRequest) -> Self {
        let wrapper = request
            .agent
            .and_then(|agent| core::CreationAgent::from(agent).wrapper());
        let mode = request.approval_mode.as_deref();
        Self {
            source_id: request.source_id,
            up_to_response_id: request.up_to_response_id,
            agent_id: request.agent_id,
            title: request.title,
            codex_bypass: omnigent_core::config::approval::is_codex_bypass(
                wrapper.as_deref(),
                mode,
            ),
            terminal_launch_args: mode.and_then(|mode| {
                use omnigent_core::config::approval::{
                    launch_approval_args, launch_approval_mode_menu,
                };
                if launch_approval_mode_menu(wrapper.as_deref())?
                    .selected
                    .as_deref()
                    == Some(mode)
                {
                    Some(Vec::new())
                } else {
                    launch_approval_args(wrapper.as_deref(), mode)
                }
            }),
            start: request.start.map(|mut start| {
                start.branch = start.branch.filter(|branch| !branch.trim().is_empty());
                start
            }),
            sandbox: request.sandbox.map(|sandbox| fork_core::ForkSandbox {
                provider: sandbox.provider,
                workspaces: sandbox.workspaces,
                profile: sandbox
                    .profile
                    .map(|profile| (profile.id, profile.revision)),
                host_id: None,
            }),
            model: request.model,
            reasoning_effort: request.reasoning_effort,
        }
    }
}

impl From<fork_core::RunnerLaunch> for RunnerLaunch {
    fn from(launch: fork_core::RunnerLaunch) -> Self {
        match launch {
            fork_core::RunnerLaunch::NotRequested => Self::NotRequested,
            fork_core::RunnerLaunch::Launched { runner_id } => Self::Launched { runner_id },
            fork_core::RunnerLaunch::Failed(error) => Self::Failed {
                error: error.into(),
            },
        }
    }
}

export_fns! {
    /// Returns why `agent_id` cannot be created on `host_id` in `catalog`.
    fn creation_unavailable_reason(
        catalog: CreationCatalog,
        agent_id: String,
        host_id: String,
    ) -> Option<String> => core::CreationCatalog::from(catalog).unavailable_reason(&agent_id, &host_id);
    /// Returns the host's advisory readiness warning for `agent_id` on `host_id`.
    fn creation_readiness_warning(
        catalog: CreationCatalog,
        agent_id: String,
        host_id: String,
    ) -> Option<String> => core::CreationCatalog::from(catalog).readiness_warning(&agent_id, &host_id);
    /// Returns the host's picker readiness notice for `harness`.
    fn harness_picker_notice(
        readiness: HarnessReadiness,
        harness: String,
    ) -> Option<HarnessPickerNotice> => readiness.picker_notice(&harness).map(|(label, blocks_selection)| {
        HarnessPickerNotice { label: label.to_owned(), blocks_selection }
    });
    /// Returns why `selection` cannot be created with `models`.
    fn creation_validation_error(
        catalog: CreationCatalog,
        selection: CreationSelection,
        models: Vec<ModelChoice>,
    ) -> Option<String> => {
        let models: Vec<omnigent_core::config::session::ModelChoice> = map_vec(models);
        core::CreationCatalog::from(catalog).validate(&selection, &models).err().map(|e| e.to_string())
    };
    /// Returns the launch approval modes available for `agent`.
    fn creation_approval_mode_menu(agent: CreationAgent) -> Option<ApprovalModeMenu>
        => launch_approval_mode_menu(core::CreationAgent::from(agent).wrapper());
    /// Returns whether `agent_id` can start in Plan mode via `plan_mode`.
    fn creation_starts_in_plan_mode(catalog: CreationCatalog, agent_id: String) -> bool
        => core::CreationCatalog::from(catalog).starts_in_plan_mode(&agent_id);
    /// Returns whether `agent_id` offers Smart Routing at creation time.
    fn creation_offers_smart_routing(catalog: CreationCatalog, agent_id: String) -> bool
        => core::CreationCatalog::from(catalog).offers_smart_routing(&agent_id);
    /// Returns the longest session title allowed, in characters.
    fn max_session_title_chars() -> u32 => u32::try_from(core::MAX_TITLE_CHARS).unwrap_or(u32::MAX);
    /// Returns the parent's equivalent permission mode for a nested child agent.
    fn nested_inherited_approval_mode(
        parent: SessionConfiguration,
        child: CreationAgent,
        same_host: bool,
    ) -> Option<String> => nested_core::inherited_approval_mode(&parent.into(), &child.into(), same_host);
    /// Returns the label key used to identify a nested creation token.
    fn client_create_token_label() -> String => nested_core::CLIENT_CREATE_TOKEN_LABEL.to_owned();
    /// Returns allowed host choices for adding a nested agent.
    fn nested_host_choices(
        catalog: CreationCatalog,
        source_host_id: Option<String>,
    ) -> NestedHostChoices => NestedHostChoices::new(&core::CreationCatalog::from(catalog), source_host_id.as_deref());
}

export_fns! {
    /// Returns why `agent_id` cannot start as a nested agent on `host_id`.
    fn nested_unavailable_reason(
        catalog: CreationCatalog,
        agent_id: String,
        host_id: String,
        source_host_id: Option<String>,
    ) -> Option<String> => core::CreationCatalog::from(catalog).nested_unavailable_reason(
        &agent_id,
        &host_id,
        source_host_id.as_deref(),
    );
    /// Returns why a nested creation `selection` is invalid.
    fn nested_creation_validation_error(
        catalog: CreationCatalog,
        selection: CreationSelection,
        models: Vec<ModelChoice>,
        source_host_id: Option<String>,
    ) -> Option<String> => {
        let models: Vec<omnigent_core::config::session::ModelChoice> = map_vec(models);
        core::CreationCatalog::from(catalog)
            .validate_nested(&selection, &models, source_host_id.as_deref())
            .err()
            .map(|e| e.to_string())
    };
    /// Returns managed sandbox rows offered in the host menu.
    fn sandbox_provider_options(catalog: CreationCatalog) -> Vec<SandboxProviderOption> => {
        let catalog = core::CreationCatalog::from(catalog);
        catalog
            .capabilities
            .sandbox_provider_options()
            .into_iter()
            .map(|provider| SandboxProviderOption {
                label: sandbox_core::sandbox_option_label(provider.as_deref()),
                max_repos: u32::try_from(catalog.capabilities.max_sandbox_repos(provider.as_deref()))
                    .unwrap_or(1),
                provider,
            })
            .collect()
    };
    /// Returns why `repos` cannot start a sandbox with limit `max`.
    fn sandbox_repos_problem(repos: Vec<SandboxRepo>, max: u32) -> Option<String>
        => sandbox_core::sandbox_repos_problem(&repos, usize::try_from(max).unwrap_or(usize::MAX));
    /// Returns the clone directory name for a repository URL.
    fn sandbox_repo_name(url: String) -> String => sandbox_core::derive_repo_name(&url).unwrap_or(url);
    /// Returns whether two repository URLs identify the same repository.
    fn is_same_sandbox_repo(first: String, second: String) -> bool
        => sandbox_core::repo_identity(&first) == sandbox_core::repo_identity(&second);
    /// Returns why a sandbox of `provider` cannot launch with `selected`.
    fn sandbox_profile_problem(
        page: SandboxProfilePage,
        provider: String,
        selected: Option<SandboxProfile>,
    ) -> Option<String> => sandbox_core::sandbox_profile_problem(&page, &provider, selected.as_ref());
    /// Returns a human-readable label for a sandbox launch stage.
    fn sandbox_launch_label(stage: SandboxLaunchStage) -> String => stage.label().to_owned();
    /// Returns why `source` cannot be forked.
    fn fork_unavailable_reason(source: SessionSummary) -> Option<String>
        => fork_core::fork_unavailable_reason(&CoreSummary::from(&source));
    /// Returns fork sheet choices for `source`.
    fn fork_plan(source: SessionSummary, catalog: Option<CreationCatalog>) -> ForkPlan => {
        let catalog = catalog.map(core::CreationCatalog::from);
        fork_core::fork_plan(&CoreSummary::from(&source), catalog.as_ref()).into()
    };
}

session_methods! {
    /// Reads available hosts, agents, and creation capabilities.
    fwd creation_catalog() -> CreationCatalog => into;
    /// Lists offered workspace directories on `host_id`.
    fwd creation_workspaces(host_id: String = r) -> Vec<CreationWorkspace>;
    /// Lists directories in `path` on `host_id`.
    fwd host_directory(host_id: String = r, path: Option<String> = d) -> HostDirectoryListing;
    /// Probes a directory on `host_id` and returns its home path when available.
    fwd probe_host_directory(host_id: String = r, path: Option<String> = d) -> Option<String>;
    /// Lists files and folders in `path` on `host_id`.
    fwd host_entries(host_id: String = r, path: String = r) -> Vec<HostEntry>;
    /// Lists git worktrees at `path` on `host_id`.
    fwd host_worktrees(host_id: String = r, path: String = r) -> Vec<HostWorktree>;
    /// Lists advertised models for `agent_id` on `host_id`.
    fwd creation_models(agent_id: String = r, host_id: String = r) -> Vec<ModelChoice> => vec;
    /// Lists models available to `agent_id` on a sandbox of `provider`.
    fwd sandbox_creation_models(agent_id: String = r, provider: String = r) -> Vec<ModelChoice> => vec;
    /// Creates a session for `selection` without a first message.
    fwd create_session(selection: CreationSelection = r, title: String = r) -> CreationReceipt => into;
    /// Creates a session whose first message will be sent next.
    fwd create_session_for_message(
        selection: CreationSelection = r,
        title: String = r,
        text: String = r,
    ) -> CreationReceipt => into;
    /// Sends the first message of a newly created session.
    fwd send_first_message(session_id: String = r, text: String = r) -> MessageSent => into;
    /// Reads the source session fresh for nested creation.
    fwd nested_source(session_id: String = r) -> SessionSummary => into;
    /// Creates a nested agent on `selection`'s host.
    fwd create_nested_session(
        selection: CreationSelection = r,
        request: NestedRequest = r,
        title: String = r,
        first_message: Option<String> = d,
    ) -> CreationReceipt => into;
    /// Creates a nested agent and sends `text` to it.
    fwd create_nested_session_and_send(
        selection: CreationSelection = r,
        request: NestedRequest = r,
        title: String = r,
        text: String = r,
    ) -> CreatedSession => into;
    /// Lists profiles for `provider`.
    fwd sandbox_profiles(
        provider: String = r,
        search: String = r,
        profile_id: Option<String> = d,
    ) -> SandboxProfilePage;
    /// Previews models offered by a new sandbox of `provider`.
    fwd sandbox_model_preview(
        provider: String = r,
        harness: String = r,
        agent_id: String = r,
    ) -> SandboxModelPreview => into;
    /// Lists the caller's GitHub repositories.
    fwd github_repos() -> GithubRepoList;
    /// Lists branches of a GitHub repository.
    fwd github_branches(full_name: String = r) -> Vec<String>;
    /// Reads starting repositories and profile for forking onto a sandbox.
    fwd fork_sandbox_defaults(source_id: String = r) -> ForkSandboxDefaults => into;
    /// Revalidates an owned sandbox host before runtime changes.
    fwd sandbox_runtime_host(
        session_id: String = r,
        account_id: String = r,
        expected_host_id: String = r,
        provider: String = r,
    ) -> Option<String>;
    /// Wakes or stops `session_id`'s sandbox.
    fwd sandbox_operation(session_id: String = r, operation: SandboxOperation) -> SandboxOperationOutcome;
    /// Lists models available for a fork at its destination.
    async fn fork_models(
        agent: CreationAgent,
        source: Option<SessionConfiguration>,
        host_id: Option<String>,
        provider: Option<String>,
    ) -> ForkModelCatalog => into |s| async move {
        let agent = agent.into();
        let source = source.map(Into::into).unwrap_or_default();
        s.fork_models(&agent, &source, host_id.as_deref(), provider.as_deref()).await
    };
}

#[uniffi::export]
impl ClientCore {
    /// Creates a session on a newly provisioned sandbox.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`] or [`CoreError::Entropy`].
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

    /// Creates a session and sends `text` as its first message.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`] if session creation fails.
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

    /// Creates a nested agent on a newly provisioned sandbox.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`] or [`CoreError::Entropy`].
    pub async fn create_nested_sandbox_session(
        &self,
        selection: CreationSelection,
        target: SandboxTarget,
        request: NestedRequest,
        title: String,
    ) -> Result<CreationReceipt, CoreError> {
        let target = target.into_core(self.random_host_id()?);
        self.sessions()
            .create_nested_sandbox_session(&selection, &target, &request, &title)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// Forks a session and optionally launches it on a host or sandbox.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`] or [`CoreError::Entropy`].
    pub async fn fork_session(&self, request: ForkRequest) -> Result<ForkedSession, CoreError> {
        self.fork_session_reporting(request, None).await
    }

    /// Forks a session, notifying `listener` as soon as the copy exists.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`] or [`CoreError::Entropy`].
    pub async fn fork_session_reporting(
        &self,
        request: ForkRequest,
        listener: Option<Arc<dyn ForkListener>>,
    ) -> Result<ForkedSession, CoreError> {
        let mut request = fork_core::ForkRequest::from(request);
        if let Some(sandbox) = request.sandbox.as_mut() {
            sandbox.host_id = Some(self.random_host_id()?);
        }
        self.sessions()
            .fork_session_reporting(&request, |session_id| async move {
                if let Some(listener) = listener {
                    listener.created(session_id).await;
                }
            })
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }
}
