//! Managed sandboxes: providers, profiles and repositories.
//!
//! Also the caller's GitHub repositories and a sandbox fork's starting repositories. The rules
//! are `omnigent_core::sandbox`'s; the REST reads are the core client's.

use omnigent_core::sandbox as core;
pub use omnigent_core::sandbox::{
    GithubRepo, GithubRepoList, SandboxModelStatus, SandboxProfile, SandboxProfilePage,
    SandboxRepo, SandboxRepoField, SandboxRepoProblem,
};
pub use omnigent_core::sandbox_state::{
    LaunchStage as SandboxLaunchStage, SandboxLaunch, SandboxOperation, SandboxOperationOutcome,
    SandboxOperationState, SandboxPhase, SandboxProfileName, SandboxSignals, SandboxState,
};

use crate::client::ClientCore;
use crate::configuration::ModelChoice;
use crate::creation::CreationCatalog;
use crate::macros::{map_struct, session_methods};

/// A new sandbox's models for a harness, previewed before one is provisioned.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SandboxModelPreview {
    /// The usable rows; empty unless `status` is `Ready`.
    pub models: Vec<ModelChoice>,
    /// The sandbox configures inference for the harness, so it takes a model.
    pub configured: bool,
    /// How the catalog stands.
    pub status: SandboxModelStatus,
    /// The server's explanation for an unavailable or unsupported catalog.
    pub error: Option<String>,
}

impl From<core::SandboxModelPreview> for SandboxModelPreview {
    fn from(preview: core::SandboxModelPreview) -> Self {
        map_struct!(preview => Self {
            same: [configured, status, error],
            vec_into: [models],
        })
    }
}

/// A note on one repository's branch, by URL.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SandboxRepoNote {
    /// The repository.
    pub url: String,
    /// What happened to its branch.
    pub note: String,
}

/// What a fork onto a new sandbox starts from.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ForkSandboxDefaults {
    /// The source's repositories on their pushed current branches.
    pub repos: Vec<SandboxRepo>,
    /// Branches that could not be used.
    pub notes: Vec<SandboxRepoNote>,
    /// The source's profile.
    pub profile: Option<SandboxProfile>,
    /// Why the current branches could not be read; the originals are kept.
    pub branch_check_error: Option<String>,
}

/// A sandbox row of the host menu.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SandboxProviderOption {
    /// The provider; `None` for the server's default.
    pub provider: Option<String>,
    /// `Modal Sandbox`, or `New Sandbox`.
    pub label: String,
    /// How many repositories it clones.
    pub max_repos: u32,
}

/// The sandbox rows the host menu offers, the default first; empty without managed sandboxes.
#[must_use]
#[uniffi::export]
pub fn sandbox_provider_options(catalog: CreationCatalog) -> Vec<SandboxProviderOption> {
    let catalog = omnigent_core::creation::CreationCatalog::from(catalog);
    catalog
        .capabilities
        .sandbox_provider_options()
        .into_iter()
        .map(|provider| SandboxProviderOption {
            label: core::sandbox_option_label(provider.as_deref()),
            max_repos: u32::try_from(catalog.capabilities.max_sandbox_repos(provider.as_deref()))
                .unwrap_or(1),
            provider,
        })
        .collect()
}

/// Why `repos` cannot start a sandbox that clones at most `max`.
#[must_use]
#[uniffi::export]
pub fn sandbox_repos_problem(repos: Vec<SandboxRepo>, max: u32) -> Option<String> {
    core::sandbox_repos_problem(&repos, usize::try_from(max).unwrap_or(usize::MAX))
}

/// A repository's display name (its clone directory).
#[must_use]
#[uniffi::export]
pub fn sandbox_repo_name(url: String) -> String {
    core::derive_repo_name(&url).unwrap_or(url)
}

/// Whether two repository URLs name the same repository.
#[must_use]
#[uniffi::export]
pub fn is_same_sandbox_repo(first: String, second: String) -> bool {
    core::repo_identity(&first) == core::repo_identity(&second)
}

/// Why a sandbox of `provider` cannot launch with `selected`, given its profile `page`.
#[must_use]
#[uniffi::export]
pub fn sandbox_profile_problem(
    page: SandboxProfilePage,
    provider: String,
    selected: Option<SandboxProfile>,
) -> Option<String> {
    core::sandbox_profile_problem(&page, &provider, selected.as_ref())
}

impl From<core::ForkSandboxDefaults> for ForkSandboxDefaults {
    fn from(defaults: core::ForkSandboxDefaults) -> Self {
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

/// A launch stage in words.
#[must_use]
#[uniffi::export]
pub fn sandbox_launch_label(stage: SandboxLaunchStage) -> String {
    stage.label().to_owned()
}

session_methods! {
    /// `provider`'s profiles matching `search` (all when blank), or only `profile_id`.
    async fn sandbox_profiles(
        provider: String,
        search: String,
        profile_id: Option<String>,
    ) -> SandboxProfilePage
        => |s| s.sandbox_profiles(&provider, &search, profile_id.as_deref());
    /// What a new sandbox of `provider` offers `harness` for `agent_id`.
    async fn sandbox_model_preview(
        provider: String,
        harness: String,
        agent_id: String,
    ) -> SandboxModelPreview
        => into |s| s.sandbox_model_preview(&provider, &harness, &agent_id);
    /// The caller's GitHub repositories, newest push first.
    async fn github_repos() -> GithubRepoList
        => |s| s.github_repos();
    /// The branches of the GitHub repository `full_name` (`owner/name`).
    async fn github_branches(full_name: String) -> Vec<String>
        => |s| s.github_branches(&full_name);
    /// The repositories and profile a fork of `source_id` onto a new sandbox starts from.
    async fn fork_sandbox_defaults(source_id: String) -> ForkSandboxDefaults
        => into |s| s.fork_sandbox_defaults(&source_id);
    /// Revalidate this owned Sandbox, including while stopped, before changing its runtime.
    async fn sandbox_runtime_host(
        session_id: String,
        account_id: String,
        expected_host_id: String,
        provider: String,
    ) -> Option<String>
        => |s| s.sandbox_runtime_host(&session_id, &account_id, &expected_host_id, &provider);
    /// Asks the server to wake `session_id`'s sandbox and start its agent, or to stop it.
    async fn sandbox_operation(
        session_id: String,
        operation: SandboxOperation,
    ) -> SandboxOperationOutcome
        => |s| s.sandbox_operation(&session_id, operation);
}
