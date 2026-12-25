//! Managed sandboxes: providers, profiles, cloned repositories, and GitHub picker listings.

use std::collections::BTreeSet;

use serde_json::Value;

use crate::client::json::{as_object, opt_array, opt_bool, opt_object, opt_str, req_str};
use crate::macros::{build, choose, fmt, lut, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    pub const MAX_SANDBOX_REPOS: usize = 10 => "The most repositories one sandbox clones.";
    pub const MAX_SANDBOX_WORKSPACE_CHARS: usize = 256 => "The longest `<url>[#<branch>]`, in characters.";
    pub const SANDBOX_PROFILE_LIMIT: usize = 20 => "The most profiles one listing asks for.";
    pub const SANDBOX_REPO_LABEL: &str = "omnigent.sandbox.repo" => "Session label holding space-joined `<url>[#<branch>]` repos.";
    pub const INVALID_BRANCH_MESSAGE: &str = "Enter a valid branch name, or leave blank for the default branch." => "Shown for a branch the server would refuse.";
    pub const WORKSPACE_LENGTH_MESSAGE: &str = "Repository URL and branch must be at most 256 characters together." => "Shown for a repository and branch too long for the server's label.";
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SandboxRepoField { Repository, Branch }
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SandboxModelStatus { #[default] Ready, Empty, Unavailable, Unconfigured, Unsupported }
}

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SandboxRepo { pub url: String, pub branch: String }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SandboxRepoProblem { pub field: SandboxRepoField, pub message: String }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct SandboxModelPreview { pub models: Vec<crate::config::session::ModelChoice>, pub configured: bool, pub status: SandboxModelStatus, pub error: Option<String>, pub configuration_revision: Option<String> }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SandboxProfile { pub id: String, pub name: String, pub description: String, pub provider: String, pub revision: String }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SandboxProfilePage { pub profiles: Vec<SandboxProfile>, pub managed_providers: Vec<String>, pub has_more: bool, #[cfg_attr(feature = "uniffi", uniffi(default))] pub default_profile_id: Option<String> }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct GithubRepo { pub full_name: String, pub clone_url: String, pub default_branch: Option<String>, #[cfg_attr(feature = "uniffi", uniffi(name = "is_private"))] pub private: bool }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct GithubRepoList { pub connected: bool, pub repos: Vec<GithubRepo>, pub truncated: bool }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct RepositoryBranch { pub url: String, pub branch: Option<String>, pub pushed: Option<bool> }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct ForkSandboxRepos { pub repos: Vec<SandboxRepo>, pub notes: Vec<(String, String)> }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct ForkSandboxDefaults { pub repos: ForkSandboxRepos, pub profile: Option<SandboxProfile>, pub branch_check_error: Option<String> }
}

impl SandboxModelStatus {
    methods! {
        #[must_use] pub fn from_wire(status: Option<&str>, has_models: bool) -> Self => "Reads `status`; missing/unknown is `Ready` with models, else `Empty`." {
            lut! { status;
                Some("empty") => Self::Empty; Some("unavailable") => Self::Unavailable;
                Some("unconfigured") => Self::Unconfigured; Some("unsupported") => Self::Unsupported;
                _ if has_models => Self::Ready; _ => Self::Empty;
            }
        }
    }
}

impl SandboxProfilePage {
    methods! {
        /// Decodes a listing, keeping only `provider`'s profiles.
        /// # Errors
        /// A description of the first field with the wrong shape.
        pub fn from_value(value: &Value, provider: &str) -> Result<Self, String> {
            let object = as_object(value, "sandbox profiles")?;
            let mut profiles = Vec::new();
            for row in opt_array(object, "profiles")?.into_iter().flatten() {
                let row = as_object(row, "sandbox profile")?;
                let profile = build! { SandboxProfile {
                    id: req_str(row, "id")?, name: req_str(row, "name")?,
                    description: opt_str(row, "description")?.unwrap_or_default(),
                    provider: req_str(row, "provider")?, revision: req_str(row, "revision")?,
                } };
                if profile.provider == provider { profiles.push(profile); }
            }
            Ok(build! { Self {
                profiles, managed_providers: strings(opt_array(object, "managed_providers")?, "managed_providers")?,
                has_more: opt_str(object, "next_cursor")?.is_some(),
                default_profile_id: opt_object(object, "default_profile_ids")?.map(|d| opt_str(d, provider)).transpose()?.flatten().filter(|id| !id.is_empty()),
            } })
        }
        #[must_use] pub fn requires_profile(&self, provider: &str) -> bool => "Whether a sandbox of `provider` must launch with a profile." {
            self.managed_providers.iter().any(|name| name == provider)
        }
    }
}

impl GithubRepoList {
    methods! {
        /// Decodes a listing.
        /// # Errors
        /// A description of the first field with the wrong shape.
        pub fn from_value(value: &Value) -> Result<Self, String> {
            let object = as_object(value, "github repos")?;
            let mut repos = Vec::new();
            for row in opt_array(object, "repos")?.into_iter().flatten() {
                let row = as_object(row, "github repo")?;
                let full_name = req_str(row, "full_name")?;
                repos.push(build! { GithubRepo {
                    clone_url: opt_str(row, "clone_url")?.unwrap_or_else(|| fmt! { "https://github.com/{full_name}.git" }),
                    full_name, default_branch: opt_str(row, "default_branch")?, private: opt_bool(row, "private")?.unwrap_or(false),
                } });
            }
            let connected = opt_bool(object, "connected")?.unwrap_or(false);
            Ok(build! { Self { repos: choose! { connected => repos; Vec::new() }, connected, truncated: opt_bool(object, "truncated")?.unwrap_or(false) } })
        }
    }
}

methods! {
    #[must_use] pub fn is_valid_sandbox_repo_url(url: &str) -> bool => "Whether `url` is a repository URL the server clones." {
        let url = url.trim();
        let forbidden = |c: char| c.is_whitespace() || c == '#' || c == '@';
        let valid_pair = |rest: &str, sep: char, extra_host_forbid: Option<char>, trim_path: bool| {
            let Some((host, mut path)) = rest.split_once(sep) else { return false; };
            if trim_path { path = path.trim_start_matches('/'); }
            !host.is_empty() && !host.chars().any(|c| forbidden(c) || extra_host_forbid == Some(c))
                && !path.is_empty() && !path.chars().any(forbidden)
        };
        let https = url.strip_prefix("https://").is_some_and(|r| valid_pair(r, '/', None, true));
        let ssh = url.strip_prefix("git@").is_some_and(|r| valid_pair(r, ':', Some(':'), false));
        (https || ssh) && derive_repo_name(url).is_some_and(|n| n != "." && n != ".." && n.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-')))
    }
    #[must_use] pub fn is_valid_sandbox_branch(branch: &str) -> bool => "Whether `branch` is one the server accepts; blank selects default." {
        let v = branch.trim();
        if v.is_empty() { return true; }
        let is_sha = v.len() == 40 && v.chars().all(|c| matches!(c, '0'..='9' | 'a'..='f'));
        !is_sha && !v.chars().any(|c| u32::from(c) < 0x20 || c.is_whitespace() || "~^:?*[\\#".contains(c))
            && !v.starts_with(['-', '/']) && !v.ends_with(['/', '.']) && !v.contains("..") && !v.contains("@{")
    }
    #[must_use] pub fn compose_sandbox_workspace(url: &str, branch: &str) -> Option<String> => "`<url>[#<branch>]`, or `None` for a blank URL." {
        let (url, branch) = (url.trim(), branch.trim());
        (!url.is_empty()).then(|| choose! { branch.is_empty() => url.to_owned(); fmt! { "{url}#{branch}" } })
    }
    #[must_use] pub fn split_sandbox_workspace(workspace: &str) -> SandboxRepo => "Splits `<url>[#<branch>]` on its first `#`." {
        let (u, b) = workspace.split_once('#').unwrap_or((workspace, ""));
        build! { SandboxRepo { url: u.to_owned(), branch: b.to_owned() } }
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)] pub fn compose_sandbox_workspaces(repos: &[SandboxRepo]) -> Vec<String> => "Each repository as `<url>[#<branch>]`, blanks dropped." {
        repos.iter().filter_map(|r| compose_sandbox_workspace(&r.url, &r.branch)).collect()
    }
    #[must_use] pub fn fits_sandbox_workspace(url: &str, branch: &str) -> bool => "Whether `url` and `branch` fit the server's limit together." {
        compose_sandbox_workspace(url, branch).unwrap_or_default().chars().count() <= MAX_SANDBOX_WORKSPACE_CHARS
    }
    #[must_use] pub fn derive_repo_name(url: &str) -> Option<String> => "The clone directory's name: last path segment without `.git`." {
        let last = url.trim().trim_end_matches('/').rsplit(['/', ':']).next().unwrap_or_default();
        let name = last.strip_suffix(".git").unwrap_or(last);
        (!name.is_empty()).then(|| name.to_owned())
    }
    #[must_use] pub fn repo_identity(url: &str) -> String => "Repository identity for duplicate checks." {
        let mut n = url.trim().to_owned();
        if let Some(rest) = n.strip_prefix("git@") && let Some((h, p)) = rest.split_once(':') { n = fmt! { "https://{h}/{p}" }; }
        let mut n = n.trim_end_matches('/').to_owned();
        if n.to_ascii_lowercase().starts_with("https://github.com/") { n = n.to_ascii_lowercase(); }
        let stripped = n.strip_suffix(".git").map(str::to_owned);
        stripped.unwrap_or(n)
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)] pub fn sandbox_url_problem(url: &str, selected: &[SandboxRepo]) -> Option<String> => "Why `url` cannot be added to `selected`." {
        if url.trim().is_empty() { return None; }
        let id = repo_identity(url);
        if selected.iter().any(|r| repo_identity(&r.url) == id) { return Some("This repository is already selected. Clear this URL to continue.".into()); }
        if !fits_sandbox_workspace(url, "") { return Some(WORKSPACE_LENGTH_MESSAGE.into()); }
        (!is_valid_sandbox_repo_url(url)).then(|| "Enter an HTTPS or SSH URL ending in a repository name.".into())
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)] pub fn sandbox_move_problem(repository: &str, branch: &str) -> Option<SandboxRepoProblem> => "Why Switch Host's sandbox repository and branch can't be sent." {
        let p = |field, m: &str| Some(build! { SandboxRepoProblem { field, message: m.to_owned() } });
        if repository.trim().is_empty() {
            return choose! { branch.trim().is_empty() => None; p(SandboxRepoField::Repository, "Add the repository this branch belongs to.") };
        }
        if !is_valid_sandbox_repo_url(repository) { return p(SandboxRepoField::Repository, "Enter a repository URL like https://github.com/org/repo."); }
        if !fits_sandbox_workspace(repository, branch) { return p(SandboxRepoField::Repository, WORKSPACE_LENGTH_MESSAGE); }
        if !is_valid_sandbox_branch(branch) { return p(SandboxRepoField::Branch, "Enter a valid branch name or leave it blank for the default branch."); }
        None
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)] pub fn sandbox_branch_problem(url: &str, branch: &str) -> Option<String> => "Why `branch` of `url` cannot be used." {
        if !is_valid_sandbox_branch(branch) { Some(INVALID_BRANCH_MESSAGE.into()) }
        else if !fits_sandbox_workspace(url, branch) { Some(WORKSPACE_LENGTH_MESSAGE.into()) }
        else { None }
    }
    #[must_use] pub fn sandbox_repos_problem(repos: &[SandboxRepo], max: usize) -> Option<String> => "Why `repos` cannot start a sandbox that clones at most `max`." {
        if repos.len() > max {
            let noun = choose! { max == 1 => "repository"; "repositories" };
            return Some(fmt! { "This sandbox provider clones at most {max} {noun}. Remove the extra repositories to continue." });
        }
        repos.iter().find_map(|r| choose! { is_valid_sandbox_repo_url(&r.url) => sandbox_branch_problem(&r.url, &r.branch); Some(fmt! { "{} is not a repository URL.", r.url.trim() }) })
    }
    #[must_use] pub fn sandbox_profile_problem(page: &SandboxProfilePage, provider: &str, selected: Option<&SandboxProfile>) -> Option<String> => "Why a sandbox of `provider` cannot launch with `selected`." {
        if !page.requires_profile(provider) { return None; }
        lut! { selected;
            Some(p) if p.provider == provider => None;
            _ if page.profiles.is_empty() => Some("No sandbox profiles available for this provider.".into());
            _ => Some("Choose a sandbox profile to continue.".into());
        }
    }
    /// Decodes GitHub repository branches; empty when GitHub is not connected.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn github_branches(value: &Value) -> Result<Vec<String>, String> {
        let object = as_object(value, "github branches")?;
        if opt_bool(object, "connected")? != Some(true) { return Ok(Vec::new()); }
        strings(opt_array(object, "branches")?, "branches")
    }
    /// Decodes `GET /v1/sessions/{id}/resources/repository-branches`.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn repository_branches(value: &Value) -> Result<Vec<RepositoryBranch>, String> {
        let object = as_object(value, "repository branches")?;
        opt_array(object, "repositories")?.into_iter().flatten().map(|row| {
            let r = as_object(row, "repository branch")?;
            Ok(build! { RepositoryBranch { url: req_str(r, "url")?, branch: opt_str(r, "branch")?.filter(|b| !b.is_empty()), pushed: opt_bool(r, "pushed")? } })
        }).collect()
    }
    #[must_use] pub fn fork_sandbox_repos(original: &[SandboxRepo], live: &[RepositoryBranch]) -> ForkSandboxRepos => "Source repos moved to pushed current branches." {
        let repeated = |urls: Vec<&str>| {
            let mut seen = BTreeSet::new();
            urls.into_iter().filter(|u| !seen.insert(*u)).map(str::to_owned).collect::<BTreeSet<_>>()
        };
        let mut ambiguous = repeated(original.iter().map(|r| r.url.as_str()).collect());
        ambiguous.extend(repeated(live.iter().map(|r| r.url.as_str()).collect()));
        let mut result = ForkSandboxRepos::default();
        for repo in original {
            let mut chosen = repo.clone();
            if !ambiguous.contains(&repo.url) && let Some(live) = live.iter().find(|r| r.url == repo.url) && let Some(branch) = &live.branch {
                lut! { live.pushed;
                    Some(true) if sandbox_branch_problem(&repo.url, branch).is_none() => chosen.branch.clone_from(branch);
                    Some(false) => {
                        let fallback = choose! { repo.branch.is_empty() => "the default branch"; repo.branch.as_str() };
                        result.notes.push((repo.url.clone(), fmt! { "\u{201c}{branch}\u{201d} isn\u{2019}t pushed. Using {fallback}." }));
                    };
                    _ => {};
                }
            }
            result.repos.push(chosen);
        }
        result
    }
    fn strings(values: Option<&Vec<Value>>, key: &str) -> Result<Vec<String>, String> {
        values.into_iter().flatten().map(|v| v.as_str().map(str::to_owned).ok_or_else(|| fmt! { "`{key}` holds a non-string" })).collect()
    }
}

/// The new-session label for a sandbox of `provider`.
#[must_use]
pub fn sandbox_option_label(provider: Option<&str>) -> String {
    let Some(provider) = provider.filter(|p| !p.is_empty()) else {
        return "New Sandbox".to_owned();
    };
    let name = match provider {
        "modal" => "Modal".to_owned(),
        "lakebox" => "Databricks".to_owned(),
        "daytona" => "Daytona".to_owned(),
        "e2b" => "E2B".to_owned(),
        other => {
            let mut chars = other.chars();
            chars.next().map_or_else(String::new, |first| {
                first.to_uppercase().chain(chars).collect()
            })
        }
    };
    format!("{name} Sandbox")
}

#[cfg(test)]
#[path = "sandbox_tests.rs"]
mod tests;
