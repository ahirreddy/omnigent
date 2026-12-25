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
    harness_map, harness_statuses, launch_approval_menu,
};
use crate::engine::Msg;
use crate::errors::CoreError;
use crate::macros::{
    bidi_struct_from, enum_from, export_fns, ffi_enums, ffi_records, map_struct, map_vec,
    session_methods, struct_from, u32_of,
};
use crate::sessions::{SessionSummary, SiblingSessionDestinations};

ffi_records! {
    pub struct CreationHost {
        host_id: String, name: String, status: String, sandbox_provider: Option<String>,
        configured_harnesses: Option<Vec<HarnessStatus>>, ?is_available: bool,
    }
    pub struct CreationAgent {
        id: String, name: String, harness: Option<String>, description: Option<String>,
        ?harness_id: String, ?harness_label: String, ?supports_creation: bool,
        ?supports_model_preview: bool, ?builtin: Option<bool>, ?mine: bool, ?changed_at: Option<u64>,
        picker_section: AgentPickerSection, ?is_primary_harness: bool, ?picker_rank: u32,
    }
    pub struct CreationCatalog {
        hosts: Vec<CreationHost>, agents: Vec<CreationAgent>,
        ?agent_install: bool, ?managed_sandboxes: bool, ?sandbox_providers: Vec<String>,
        ?codex_plan_at_launch: bool, ?default_sandbox_provider: Option<String>,
        ?move_to_managed_sandbox: bool, ?session_move_providers: Vec<String>,
        ?multi_repo_providers: Vec<String>, ?model_preview_providers: Vec<String>,
        ?default_model_providers: Vec<String>, ?sandbox_profiles: bool, ?mints_sandbox_host_id: bool,
        ?github_connection: bool, ?fork_workspaces: bool, ?custom_agents_settings: bool,
        ?agent_detail: bool, ?smart_routing: bool, ?sibling_sessions: bool,
        ?sibling_session_destinations: Option<SiblingSessionDestinations>, ?mcp_registry: bool,
        ?automation_sandbox_notice: Option<String>, ?default_agent_name: Option<String>,
        ?restrict_to_agent_names: Vec<String>,
    }
    [Clone, Default, PartialEq, Eq, Hash]
    pub struct SandboxTarget {
        provider: Option<String>, profile: Option<SandboxProfile>, workspaces: Vec<String>,
    }
    [Clone, PartialEq, Eq]
    pub struct CreationReceipt { session_id: String, summary: Option<SessionSummary> }
    [Clone, PartialEq, Eq]
    pub struct CreatedSession { receipt: CreationReceipt, first_message: FirstMessage }
    [Clone, PartialEq, Eq]
    pub struct HarnessPickerNotice { label: String, blocks_selection: bool }
    pub struct SandboxModelPreview {
        models: Vec<ModelChoice>, configured: bool, status: SandboxModelStatus, error: Option<String>,
    }
    pub struct SandboxRepoNote { url: String, note: String }
    pub struct ForkSandboxDefaults {
        repos: Vec<SandboxRepo>, notes: Vec<SandboxRepoNote>,
        profile: Option<SandboxProfile>, branch_check_error: Option<String>,
    }
    pub struct SandboxProviderOption { provider: Option<String>, label: String, max_repos: u32 }
    pub struct ForkSandbox {
        provider: Option<String>, workspaces: Option<Vec<String>>, ?profile: Option<SandboxProfile>,
    }
    pub struct ForkRequest {
        source_id: String, up_to_response_id: Option<String>, agent_id: Option<String>,
        title: Option<String>, start: Option<ForkStart>, ?sandbox: Option<ForkSandbox>,
        ?model: Option<String>, ?reasoning_effort: Option<String>, ?approval_mode: Option<String>,
        ?agent: Option<CreationAgent>,
    }
    [Clone, PartialEq, Eq]
    pub struct ForkedSession { receipt: CreationReceipt, launch: RunnerLaunch }
    pub struct ForkPlan {
        agents: Vec<CreationAgent>, agent_id: String, directory: String,
        host_id: Option<String>, start_unavailable_reason: Option<String>,
        ?hosts: Vec<ForkHost>, ?offers_sandbox: bool, ?is_coding: bool,
        ?source_sandbox_provider: Option<String>,
    }
    [Clone, PartialEq, Eq]
    pub struct ForkModelCatalog {
        models: Vec<ModelChoice>, selected_model: Option<String>, selected_effort: Option<String>,
        default_efforts: Vec<String>, notice: Option<String>, blocked_reason: Option<String>,
    }
}

ffi_enums! {
    pub enum FirstMessage { Sent { sent: MessageSent }, Failed { error: CoreError } }
    pub enum RunnerLaunch { NotRequested, Launched { runner_id: String }, Failed { error: CoreError } }
}

#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait ForkListener: Send + Sync {
    async fn created(&self, session_id: String);
}

impl SandboxTarget {
    pub(crate) fn into_core(self, host_id: String) -> core::SandboxTarget {
        core::SandboxTarget {
            provider: self.provider,
            profile: self.profile.map(|p| (p.id, p.revision)),
            workspaces: self.workspaces,
            host_id: Some(host_id),
        }
    }
}

bidi_struct_from! {
    core::CreationHost, CreationHost {
        same: [host_id, name, status, sandbox_provider],
        pre_b(h): { is_available: h.is_available() },
        to_b(h): { configured_harnesses: h.configured_harnesses.map(harness_statuses) },
        to_a(h): { configured_harnesses: h.configured_harnesses.map(harness_map) },
    };
    core::CreationAgent, CreationAgent {
        same: [id, name, harness, description, builtin, mine, changed_at],
        pre_b(a): {
            harness_id: a.harness_id(), harness_label: a.harness_label(),
            supports_creation: a.supports_creation(), supports_model_preview: a.supports_model_preview(),
            picker_section: a.picker_section(), is_primary_harness: a.is_primary_harness(),
            picker_rank: u32_of(a.picker_rank()),
        },
    };
}

macro_rules! cap_fields {
    ($src:ident => $($dst:ident)::+ { vars: [$($v:ident),* $(,)?], $($extra:tt)* }) => {
        map_struct!($src => $($dst)::+ {
            same: [
                agent_install, managed_sandboxes, codex_plan_at_launch, sandbox_providers,
                default_sandbox_provider, multi_repo_providers, model_preview_providers,
                default_model_providers, sandbox_profiles, mints_sandbox_host_id,
                github_connection, fork_workspaces, agent_detail, smart_routing,
                sibling_sessions, mcp_registry, default_agent_name, restrict_to_agent_names,
            ],
            vars: [$($v),*], set: { $($extra)* },
        })
    };
    ($src:ident => $($dst:ident)::+ { $($extra:tt)* }) => { cap_fields!($src => $($dst)::+ { vars: [], $($extra)* }) };
}

impl From<core::CreationCatalog> for CreationCatalog {
    fn from(c: core::CreationCatalog) -> Self {
        let caps = c.capabilities;
        let custom_agents_settings = caps.custom_agents_settings_enabled();
        cap_fields!(caps => Self {
            vars: [custom_agents_settings],
            hosts: map_vec(c.hosts), agents: map_vec(c.agents),
            move_to_managed_sandbox: caps.sandbox_moves.enabled,
            session_move_providers: caps.sandbox_moves.providers,
            sibling_session_destinations: Some(caps.sibling_destinations),
            automation_sandbox_notice: caps.automation_notice,
        })
    }
}

impl From<CreationCatalog> for core::CreationCatalog {
    fn from(c: CreationCatalog) -> Self {
        Self {
            hosts: map_vec(c.hosts),
            agents: map_vec(c.agents),
            capabilities: cap_fields!(c => core::CreationCapabilities {
                sandbox_moves: core::SandboxMoves {
                    enabled: c.move_to_managed_sandbox,
                    providers: c.session_move_providers,
                },
                sibling_destinations: c.sibling_session_destinations.unwrap_or_default(),
                automation_notice: c.automation_sandbox_notice,
            }),
        }
    }
}

struct_from! {
    core::CreationReceipt => CreationReceipt { same: [session_id], opt_into: [summary] };
    core_create::CreatedSession => CreatedSession { into: [receipt, first_message] };
    sandbox_core::SandboxModelPreview => SandboxModelPreview { same: [configured, status, error], vec_into: [models] };
    fork_core::ForkedSession => ForkedSession { into: [receipt, launch] };
    fork_core::ForkPlan => ForkPlan {
        same: [agent_id, directory, host_id, start_unavailable_reason, hosts, offers_sandbox, is_coding, source_sandbox_provider],
        vec_into: [agents],
    };
    fork_core::ForkModelCatalog => ForkModelCatalog {
        same: [selected_model, selected_effort, default_efforts, notice, blocked_reason], vec_into: [models],
    };
    omnigent_core::events::MessageSent => MessageSent {
        same: [draft],
        set(s): { queued: s.submission.queued, item_id: s.submission.item_id, pending_id: s.submission.pending_id },
    };
    sandbox_core::ForkSandboxDefaults => ForkSandboxDefaults {
        same: [profile, branch_check_error],
        set(d): {
            repos: d.repos.repos,
            notes: d.repos.notes.into_iter().map(|(url, note)| SandboxRepoNote { url, note }).collect(),
        },
    };
}

enum_from! {
    core_create::FirstMessage => FirstMessage {
        S::Sent(sent) => Self::Sent { sent: sent.into() },
        S::Failed(error) => Self::Failed { error: error.into() },
    };
    fork_core::RunnerLaunch => RunnerLaunch {
        unit: [NotRequested],
        S::Launched { runner_id } => Self::Launched { runner_id },
        S::Failed(error) => Self::Failed { error: error.into() },
    };
}

impl From<ForkRequest> for fork_core::ForkRequest {
    fn from(r: ForkRequest) -> Self {
        use omnigent_core::config::approval as app;
        let wrapper = r.agent.and_then(|a| core::CreationAgent::from(a).wrapper());
        let mode = r.approval_mode.as_deref();
        Self {
            source_id: r.source_id,
            up_to_response_id: r.up_to_response_id,
            agent_id: r.agent_id,
            title: r.title,
            codex_bypass: app::is_codex_bypass(wrapper.as_deref(), mode),
            terminal_launch_args: mode.and_then(|m| {
                if app::launch_approval_mode_menu(wrapper.as_deref())?
                    .selected
                    .as_deref()
                    == Some(m)
                {
                    Some(Vec::new())
                } else {
                    app::launch_approval_args(wrapper.as_deref(), m)
                }
            }),
            start: r.start.map(|mut s| {
                s.branch = s.branch.filter(|b| !b.trim().is_empty());
                s
            }),
            sandbox: r.sandbox.map(|s| fork_core::ForkSandbox {
                provider: s.provider,
                workspaces: s.workspaces,
                profile: s.profile.map(|p| (p.id, p.revision)),
                host_id: None,
            }),
            model: r.model,
            reasoning_effort: r.reasoning_effort,
        }
    }
}

export_fns! {
    fn creation_unavailable_reason(catalog: CreationCatalog, agent_id: String, host_id: String) -> Option<String>
        => core::CreationCatalog::from(catalog).unavailable_reason(&agent_id, &host_id);
    fn creation_readiness_warning(catalog: CreationCatalog, agent_id: String, host_id: String) -> Option<String>
        => core::CreationCatalog::from(catalog).readiness_warning(&agent_id, &host_id);
    fn harness_picker_notice(readiness: HarnessReadiness, harness: String) -> Option<HarnessPickerNotice>
        => readiness.picker_notice(&harness).map(|(label, blocks_selection)| HarnessPickerNotice { label: label.to_owned(), blocks_selection });
    fn creation_validation_error(catalog: CreationCatalog, selection: CreationSelection, models: Vec<ModelChoice>) -> Option<String> => {
        let models: Vec<_> = map_vec(models);
        core::CreationCatalog::from(catalog).validate(&selection, &models).err().map(|e| e.to_string())
    };
    fn creation_approval_mode_menu(agent: CreationAgent) -> Option<ApprovalModeMenu>
        => launch_approval_menu(core::CreationAgent::from(agent).wrapper().as_deref());
    fn creation_starts_in_plan_mode(catalog: CreationCatalog, agent_id: String) -> bool
        => core::CreationCatalog::from(catalog).starts_in_plan_mode(&agent_id);
    fn creation_offers_smart_routing(catalog: CreationCatalog, agent_id: String) -> bool
        => core::CreationCatalog::from(catalog).offers_smart_routing(&agent_id);
    fn nested_inherited_approval_mode(parent: SessionConfiguration, child: CreationAgent, same_host: bool) -> Option<String>
        => nested_core::inherited_approval_mode(&parent.into(), &child.into(), same_host);
    fn nested_host_choices(catalog: CreationCatalog, source_host_id: Option<String>) -> NestedHostChoices
        => NestedHostChoices::new(&core::CreationCatalog::from(catalog), source_host_id.as_deref());
    fn nested_unavailable_reason(
        catalog: CreationCatalog, agent_id: String, host_id: String, source_host_id: Option<String>,
    ) -> Option<String>
        => core::CreationCatalog::from(catalog).nested_unavailable_reason(&agent_id, &host_id, source_host_id.as_deref());
    fn nested_creation_validation_error(
        catalog: CreationCatalog, selection: CreationSelection, models: Vec<ModelChoice>, source_host_id: Option<String>,
    ) -> Option<String> => {
        let models: Vec<_> = map_vec(models);
        core::CreationCatalog::from(catalog).validate_nested(&selection, &models, source_host_id.as_deref()).err().map(|e| e.to_string())
    };
    fn sandbox_provider_options(catalog: CreationCatalog) -> Vec<SandboxProviderOption> => {
        let c = core::CreationCatalog::from(catalog);
        c.capabilities.sandbox_provider_options().into_iter().map(|provider| SandboxProviderOption {
            label: sandbox_core::sandbox_option_label(provider.as_deref()),
            max_repos: u32::try_from(c.capabilities.max_sandbox_repos(provider.as_deref())).unwrap_or(1),
            provider,
        }).collect()
    };
    fn sandbox_repos_problem(repos: Vec<SandboxRepo>, max: u32) -> Option<String>
        => sandbox_core::sandbox_repos_problem(&repos, usize::try_from(max).unwrap_or(usize::MAX));
    fn sandbox_repo_name(url: String) -> String => sandbox_core::derive_repo_name(&url).unwrap_or(url);
    fn is_same_sandbox_repo(first: String, second: String) -> bool
        => sandbox_core::repo_identity(&first) == sandbox_core::repo_identity(&second);
    fn sandbox_profile_problem(page: SandboxProfilePage, provider: String, selected: Option<SandboxProfile>) -> Option<String>
        => sandbox_core::sandbox_profile_problem(&page, &provider, selected.as_ref());
    fn sandbox_launch_label(stage: SandboxLaunchStage) -> String => stage.label().to_owned();
    fn fork_unavailable_reason(source: SessionSummary) -> Option<String>
        => fork_core::fork_unavailable_reason(&CoreSummary::from(&source));
    fn fork_plan(source: SessionSummary, catalog: Option<CreationCatalog>) -> ForkPlan => {
        let c = catalog.map(core::CreationCatalog::from);
        fork_core::fork_plan(&CoreSummary::from(&source), c.as_ref()).into()
    };
}

session_methods! {
    fwd creation_catalog() -> CreationCatalog => into;
    fwd creation_workspaces(host_id: String = r) -> Vec<CreationWorkspace>;
    fwd host_directory(host_id: String = r, path: Option<String> = d) -> HostDirectoryListing;
    fwd probe_host_directory(host_id: String = r, path: Option<String> = d) -> Option<String>;
    fwd host_entries(host_id: String = r, path: String = r) -> Vec<HostEntry>;
    fwd host_worktrees(host_id: String = r, path: String = r) -> Vec<HostWorktree>;
    fwd creation_models(agent_id: String = r, host_id: String = r) -> Vec<ModelChoice> => vec;
    fwd sandbox_creation_models(agent_id: String = r, provider: String = r) -> Vec<ModelChoice> => vec;
    fwd create_session(selection: CreationSelection = r, title: String = r) -> CreationReceipt => into;
    fwd create_session_for_message(selection: CreationSelection = r, title: String = r, text: String = r) -> CreationReceipt => into;
    fwd send_first_message(session_id: String = r, text: String = r) -> MessageSent => into;
    fwd nested_source(session_id: String = r) -> SessionSummary => into;
    fwd create_nested_session(selection: CreationSelection = r, request: NestedRequest = r, title: String = r, first_message: Option<String> = d) -> CreationReceipt => into;
    fwd create_nested_session_and_send(selection: CreationSelection = r, request: NestedRequest = r, title: String = r, text: String = r) -> CreatedSession => into;
    fwd sandbox_profiles(provider: String = r, search: String = r, profile_id: Option<String> = d) -> SandboxProfilePage;
    fwd sandbox_model_preview(provider: String = r, harness: String = r, agent_id: String = r) -> SandboxModelPreview => into;
    fwd github_repos() -> GithubRepoList;
    fwd github_branches(full_name: String = r) -> Vec<String>;
    fwd fork_sandbox_defaults(source_id: String = r) -> ForkSandboxDefaults => into;
    fwd sandbox_runtime_host(session_id: String = r, account_id: String = r, expected_host_id: String = r, provider: String = r) -> Option<String>;
    fwd sandbox_operation(session_id: String = r, operation: SandboxOperation) -> SandboxOperationOutcome;
    async fn fork_models(agent: CreationAgent, source: Option<SessionConfiguration>, host_id: Option<String>, provider: Option<String>) -> ForkModelCatalog => into |s| async move {
        let (agent, source) = (agent.into(), source.map(Into::into).unwrap_or_default());
        s.fork_models(&agent, &source, host_id.as_deref(), provider.as_deref()).await
    };
    async fn create_sandbox_session(selection: CreationSelection, target: SandboxTarget, title: String) -> CreationReceipt => raw |this| {
        let target = target.into_core(this.random_host_id()?);
        Ok(this.sessions().create_sandbox_session(&selection, &target, &title).await?.into())
    };
    async fn create_session_and_send(selection: CreationSelection, title: String, text: String) -> CreatedSession => raw |this| {
        let created = this.sessions().create_session_and_send(&selection, &title, &text).await?;
        if this.is_demo() && matches!(created.first_message, core_create::FirstMessage::Sent(_)) {
            this.post(Msg::DemoKick);
        }
        Ok(created.into())
    };
    async fn create_nested_sandbox_session(
        selection: CreationSelection, target: SandboxTarget, request: NestedRequest, title: String,
    ) -> CreationReceipt => raw |this| {
        let target = target.into_core(this.random_host_id()?);
        Ok(this.sessions().create_nested_sandbox_session(&selection, &target, &request, &title).await?.into())
    };
    async fn fork_session_reporting(request: ForkRequest, listener: Option<Arc<dyn ForkListener>>) -> ForkedSession => raw |this| {
        let mut req = fork_core::ForkRequest::from(request);
        if let Some(sb) = req.sandbox.as_mut() {
            sb.host_id = Some(this.random_host_id()?);
        }
        Ok(this.sessions()
            .fork_session_reporting(&req, |id| async move {
                if let Some(listener) = listener {
                    listener.created(id).await;
                }
            })
            .await?
            .into())
    };
}
