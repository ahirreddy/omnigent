//! Session creation, nested agents, managed sandboxes, and session forking.

use std::sync::Arc;

use omnigent_core::create as core_create;
use omnigent_core::creation as core;
pub use omnigent_core::creation::{
    AgentPickerSection, CreationAgent, CreationCatalog, CreationGit, CreationHost,
    CreationSelection, CreationWorkspace, HarnessPickerNotice, HostDirectoryListing, HostEntry,
    HostWorktree,
};
use omnigent_core::fork as fork_core;
pub use omnigent_core::fork::{ForkHost, ForkModelCatalog, ForkPlan, ForkStart};
use omnigent_core::nested_creation as nested_core;
pub use omnigent_core::nested_creation::{NestedHostChoices, NestedRequest};
use omnigent_core::sandbox as sandbox_core;
pub use omnigent_core::sandbox::{
    ForkSandboxDefaults, GithubRepo, GithubRepoList, SandboxProfile, SandboxProfilePage,
    SandboxRepo, SandboxRepoField, SandboxRepoNote, SandboxRepoProblem,
};
pub use omnigent_core::sandbox_state::{
    LaunchStage as SandboxLaunchStage, SandboxLaunch, SandboxOperation, SandboxOperationOutcome,
    SandboxOperationState, SandboxPhase, SandboxProfileName, SandboxSignals, SandboxState,
};
use omnigent_core::sessions::SessionSummary as CoreSummary;

use crate::client::{ClientCore, MessageSent};
use crate::configuration::{
    ApprovalModeMenu, ModelChoice, SessionConfiguration, launch_approval_menu,
};
use crate::engine::Msg;
use crate::errors::CoreError;
use crate::macros::{enum_from, export_fns, ffi_enums, ffi_records, session_methods, struct_from};
use crate::sessions::SessionSummary;

ffi_records! {
    [Clone, Default, PartialEq, Eq, Hash]
    pub struct SandboxTarget {
        provider: Option<String>, profile: Option<SandboxProfile>, workspaces: Vec<String>,
    }
    [Clone, PartialEq, Eq]
    pub struct CreationReceipt { session_id: String, summary: Option<SessionSummary> }
    [Clone, PartialEq, Eq]
    pub struct CreatedSession { receipt: CreationReceipt, first_message: FirstMessage }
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

struct_from! {
    core::CreationReceipt => CreationReceipt { same: [session_id], opt_into: [summary] };
    core_create::CreatedSession => CreatedSession { into: [receipt, first_message] };
    fork_core::ForkedSession => ForkedSession { into: [receipt, launch] };
}

enum_from! {
    core_create::FirstMessage => FirstMessage {
        S::Sent(sent) => Self::Sent { sent },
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
        let wrapper = r.agent.and_then(|a| a.wrapper());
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
        => catalog.unavailable_reason(&agent_id, &host_id);
    fn creation_readiness_warning(catalog: CreationCatalog, agent_id: String, host_id: String) -> Option<String>
        => catalog.readiness_warning(&agent_id, &host_id);
    fn creation_validation_error(catalog: CreationCatalog, selection: CreationSelection, models: Vec<ModelChoice>) -> Option<String>
        => catalog.validate(&selection, &models).err().map(|e| e.to_string());
    fn creation_approval_mode_menu(agent: CreationAgent) -> Option<ApprovalModeMenu>
        => launch_approval_menu(agent.wrapper().as_deref());
    fn creation_starts_in_plan_mode(catalog: CreationCatalog, agent_id: String) -> bool
        => catalog.starts_in_plan_mode(&agent_id);
    fn creation_offers_smart_routing(catalog: CreationCatalog, agent_id: String) -> bool
        => catalog.offers_smart_routing(&agent_id);
    fn nested_inherited_approval_mode(parent: SessionConfiguration, child: CreationAgent, same_host: bool) -> Option<String>
        => nested_core::inherited_approval_mode(&parent, &child, same_host);
    fn nested_host_choices(catalog: CreationCatalog, source_host_id: Option<String>) -> NestedHostChoices
        => NestedHostChoices::new(&catalog, source_host_id.as_deref());
    fn nested_unavailable_reason(
        catalog: CreationCatalog, agent_id: String, host_id: String, source_host_id: Option<String>,
    ) -> Option<String>
        => catalog.nested_unavailable_reason(&agent_id, &host_id, source_host_id.as_deref());
    fn nested_creation_validation_error(
        catalog: CreationCatalog, selection: CreationSelection, models: Vec<ModelChoice>, source_host_id: Option<String>,
    ) -> Option<String>
        => catalog.validate_nested(&selection, &models, source_host_id.as_deref()).err().map(|e| e.to_string());
    fn sandbox_provider_options(catalog: CreationCatalog) -> Vec<SandboxProviderOption> => {
        catalog.sandbox_provider_options().into_iter().map(|provider| SandboxProviderOption {
            label: sandbox_core::sandbox_option_label(provider.as_deref()),
            max_repos: u32::try_from(catalog.max_sandbox_repos(provider.as_deref())).unwrap_or(1),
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
    fn fork_plan(source: SessionSummary, catalog: Option<CreationCatalog>) -> ForkPlan =>
        fork_core::fork_plan(&CoreSummary::from(&source), catalog.as_ref());
}

session_methods! {
    fwd creation_catalog() -> CreationCatalog;
    fwd creation_workspaces(host_id: String = r) -> Vec<CreationWorkspace>;
    fwd host_directory(host_id: String = r, path: Option<String> = d) -> HostDirectoryListing;
    fwd probe_host_directory(host_id: String = r, path: Option<String> = d) -> Option<String>;
    fwd host_entries(host_id: String = r, path: String = r) -> Vec<HostEntry>;
    fwd host_worktrees(host_id: String = r, path: String = r) -> Vec<HostWorktree>;
    fwd creation_models(agent_id: String = r, host_id: String = r) -> Vec<ModelChoice>;
    fwd sandbox_creation_models(agent_id: String = r, provider: String = r) -> Vec<ModelChoice>;
    fwd create_session(selection: CreationSelection = r, title: String = r) -> CreationReceipt => into;
    fwd create_session_for_message(selection: CreationSelection = r, title: String = r, text: String = r) -> CreationReceipt => into;
    fwd send_first_message(session_id: String = r, text: String = r) -> MessageSent;
    fwd nested_source(session_id: String = r) -> SessionSummary => into;
    fwd create_nested_session(selection: CreationSelection = r, request: NestedRequest = r, title: String = r, first_message: Option<String> = d) -> CreationReceipt => into;
    fwd create_nested_session_and_send(selection: CreationSelection = r, request: NestedRequest = r, title: String = r, text: String = r) -> CreatedSession => into;
    fwd sandbox_profiles(provider: String = r, search: String = r, profile_id: Option<String> = d) -> SandboxProfilePage;
    fwd github_repos() -> GithubRepoList;
    fwd github_branches(full_name: String = r) -> Vec<String>;
    fwd fork_sandbox_defaults(source_id: String = r) -> ForkSandboxDefaults;
    fwd sandbox_runtime_host(session_id: String = r, account_id: String = r, expected_host_id: String = r, provider: String = r) -> Option<String>;
    fwd sandbox_operation(session_id: String = r, operation: SandboxOperation) -> SandboxOperationOutcome;
    async fn fork_models(agent: CreationAgent, source: Option<SessionConfiguration>, host_id: Option<String>, provider: Option<String>) -> ForkModelCatalog => |s| async move {
        let source = source.unwrap_or_default();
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
