//! Managed sandboxes: providers, profiles and repositories.
//!
//! Also the caller's GitHub repositories and a sandbox fork's starting repositories. The rules
//! are `omnigent_core::sandbox`'s; the REST reads are the core client's.

use omnigent_core::sandbox as core;
pub use omnigent_core::sandbox::{
    GithubRepo, GithubRepoList, SandboxModelStatus, SandboxProfile, SandboxProfilePage,
    SandboxRepo, SandboxRepoField, SandboxRepoProblem,
};

use crate::client::ClientCore;
use crate::configuration::ModelChoice;
use crate::creation::CreationCatalog;
use crate::errors::CoreError;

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
        Self {
            models: preview.models.into_iter().map(Into::into).collect(),
            configured: preview.configured,
            status: preview.status,
            error: preview.error,
        }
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

#[uniffi::export]
impl ClientCore {
    /// `provider`'s profiles matching `search` (all when blank), or only `profile_id`.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors and `MalformedResponse`.
    pub async fn sandbox_profiles(
        &self,
        provider: String,
        search: String,
        profile_id: Option<String>,
    ) -> Result<SandboxProfilePage, CoreError> {
        self.sessions()
            .sandbox_profiles(&provider, &search, profile_id.as_deref())
            .await
            .map_err(CoreError::from)
    }

    /// What a new sandbox of `provider` offers `harness` for `agent_id`, before one is
    /// provisioned.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the read errors and `MalformedResponse`.
    pub async fn sandbox_model_preview(
        &self,
        provider: String,
        harness: String,
        agent_id: String,
    ) -> Result<SandboxModelPreview, CoreError> {
        self.sessions()
            .sandbox_model_preview(&provider, &harness, &agent_id)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// The caller's GitHub repositories, newest push first.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors and `MalformedResponse`.
    pub async fn github_repos(&self) -> Result<GithubRepoList, CoreError> {
        self.sessions()
            .github_repos()
            .await
            .map_err(CoreError::from)
    }

    /// The branches of the GitHub repository `full_name` (`owner/name`).
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the read errors and `MalformedResponse`.
    pub async fn github_branches(&self, full_name: String) -> Result<Vec<String>, CoreError> {
        self.sessions()
            .github_branches(&full_name)
            .await
            .map_err(CoreError::from)
    }

    /// The repositories and profile a fork of `source_id` onto a new sandbox starts from.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the source's read errors and `MalformedResponse`.
    pub async fn fork_sandbox_defaults(
        &self,
        source_id: String,
    ) -> Result<ForkSandboxDefaults, CoreError> {
        let defaults = self
            .sessions()
            .fork_sandbox_defaults(&source_id)
            .await
            .map_err(CoreError::from)?;
        Ok(ForkSandboxDefaults {
            repos: defaults.repos.repos,
            notes: defaults
                .repos
                .notes
                .into_iter()
                .map(|(url, note)| SandboxRepoNote { url, note })
                .collect(),
            profile: defaults.profile,
            branch_check_error: defaults.branch_check_error,
        })
    }
}
