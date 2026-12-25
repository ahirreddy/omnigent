//! A new project from a repository or a folder, as the web's `NewProjectButton` makes one.

use serde_json::{Value, json};

use super::json::Obj;
use super::projects::{ProjectSummary, project_from};
use super::requests::{host_path, invalid_input, uncertain_ack};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;
use crate::sandbox::{
    derive_repo_name, fits_sandbox_workspace, is_valid_sandbox_branch, is_valid_sandbox_repo_url,
};

const SANDBOX_HOST: &str = "__sandbox__";

client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] #[cfg_attr(feature = "uniffi", uniffi(name = "ProjectRunTarget"))] pub enum ProjectTarget => "Where a new project's sessions run." {
        Host { host_id: String },
        Sandbox { provider: Option<String> },
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "RepositoryProjectRequest"))] pub struct RepositoryProject => "New project from a repository." {
        pub name: String, pub icon: Option<String>, pub target: ProjectTarget,
        pub url: String, pub branch: String, pub destination: String,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "FolderProjectRequest"))] pub struct FolderProject => "New project from a host folder." {
        pub name: String, pub icon: Option<String>,
        pub host_id: Option<String>, pub workspace: Option<String>,
    }
}

/// Whether `name` can name a folder: one path component (`isSinglePathComponent`).
#[must_use]
pub fn is_single_path_component(name: &str) -> bool {
    name != "." && name != ".." && !name.contains(['/', '\\', '\0'])
}

fn match_reason(
    reason: &str,
    rules: &[(&[&str], &'static str)],
    fallback: &'static str,
) -> &'static str {
    let lower = reason.to_lowercase();
    rules
        .iter()
        .find_map(|(words, msg)| words.iter().any(|w| lower.contains(w)).then_some(*msg))
        .unwrap_or(fallback)
}

/// What a failed folder create tells the user, from the host's reason (`friendlyDirectoryError`).
#[must_use]
pub fn directory_failure_message(reason: &str) -> &'static str {
    match_reason(
        reason,
        &[
            (
                &["already exists"],
                "That folder already exists. Choose a different folder.",
            ),
            (
                &["permission denied", "not your host"],
                "You can\u{2019}t create folders there. Reconnect your host or choose another location.",
            ),
            (
                &[
                    "host not found",
                    "host is offline",
                    "host unavailable",
                    "disconnected",
                ],
                "The host is offline. Reconnect it and try again.",
            ),
            (
                &["timeout", "timed out"],
                "The host didn\u{2019}t respond. Check its connection and try again.",
            ),
            (
                &["not a directory", "parent is a file", "path must"],
                "That folder can\u{2019}t be created. Uncheck the box to choose another location.",
            ),
        ],
        "The folder couldn\u{2019}t be created. Check the host and try again.",
    )
}

/// Why a repository and branch can't be used, as the web words it (`sandboxRepoProblem`), or `None` when they can.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn project_repository_problem(url: &str, branch: &str) -> Option<String> {
    if url.trim().is_empty() {
        return (!branch.trim().is_empty())
            .then(|| "Add the repository this branch belongs to.".to_owned());
    }
    if !is_valid_sandbox_repo_url(url) {
        return Some("Enter a repository URL like https://github.com/org/repo.".to_owned());
    }
    if !fits_sandbox_workspace(url, branch) {
        return Some("Repository URL and branch must be at most 256 characters together.".into());
    }
    (!is_valid_sandbox_branch(branch))
        .then(|| "Enter a valid branch name or leave it blank for the default branch.".to_owned())
}

/// Where a host clones `url` unless the user says otherwise: `~/<repository name>`.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn default_clone_destination(url: &str) -> Option<String> {
    derive_repo_name(url).map(|name| format!("~/{name}"))
}

/// What a failed clone tells the user, from the server's reason (`friendlyCloneError`).
#[must_use]
pub fn clone_failure_message(reason: &str) -> &'static str {
    match_reason(
        reason,
        &[
            (
                &["update this host"],
                "This host is too old to clone repositories. Update omnigent on it and try again.",
            ),
            (
                &["already exists"],
                "That destination already exists. It may be a checkout from an earlier attempt: create a folder project from it, or choose a different folder name.",
            ),
            (
                &["lost contact"],
                "The host stopped responding during the clone. The clone may have finished, so check the destination before retrying.",
            ),
            (
                &["did not finish"],
                "The host didn\u{2019}t finish the clone in time. It may still finish, so check the destination before retrying.",
            ),
            (
                &["took too long"],
                "The clone took too long and was stopped. Delete the partial folder, then try again.",
            ),
            (
                &["doesn't exist or isn't writable"],
                "The parent folder doesn\u{2019}t exist or can\u{2019}t be written to. Choose another location.",
            ),
            (
                &["could not clone"],
                "Git couldn\u{2019}t clone the repository. Check the URL, the branch, and the host\u{2019}s Git access.",
            ),
            (
                &["host not found", "host is offline", "disconnected"],
                "The host is offline. Reconnect it and try again.",
            ),
        ],
        "The repository couldn\u{2019}t be cloned. Check the details and try again.",
    )
}

const fn project_failure_message(error: &SessionError) -> &'static str {
    match error {
        SessionError::Rejected { status: 409, .. } => {
            "A project with this name already exists. Use a different name."
        }
        SessionError::Rejected { status: 422, .. } | SessionError::InvalidTitle => {
            "The project name is too long. Use a shorter name."
        }
        SessionError::Unauthorized { .. } => "Your session expired. Sign in and try again.",
        SessionError::Transport(_) => {
            "The project couldn\u{2019}t be created. Check your connection and try again."
        }
        _ => "The project couldn\u{2019}t be created. Try again.",
    }
}

fn reason_of(error: &SessionError) -> String {
    match error {
        SessionError::Rejected { message, .. } => message.clone(),
        other => other.to_string(),
    }
}

fn non_empty(value: Option<&str>) -> Option<&str> {
    value.filter(|text| !text.is_empty())
}

fn trimmed_non_empty(value: &str) -> Option<&str> {
    non_empty(Some(value.trim()))
}

fn decode_path(answer: &Value, route: &str) -> Result<String, SessionError> {
    Obj::of(answer, route)
        .and_then(|obj| obj.req_str("path"))
        .map_err(uncertain_ack(route))
}

impl<T: HttpTransport> ClientCore<T> {
    /// Clones `url` (at `branch`, else its default) onto `host_id` at `path`; returns the checkout's absolute path.
    pub async fn clone_host_repository(
        &self,
        host_id: &str,
        url: &str,
        branch: Option<&str>,
        path: &str,
    ) -> Result<String, SessionError> {
        dispatch!(
            self,
            self.clone_repository(host_id, url, branch, path).await
        )
    }

    async fn clone_repository(
        &self,
        host_id: &str,
        url: &str,
        branch: Option<&str>,
        path: &str,
    ) -> Result<String, SessionError> {
        let route = host_path(host_id, "/repositories/clone")?;
        let body = json!({"url": url.trim(), "branch": branch.and_then(trimmed_non_empty), "path": path.trim()});
        decode_path(&self.write_json("POST", &route, &body).await?, &route)
    }

    /// Creates the folder `~/<name>` on `host_id` for a new project's working directory and returns its absolute path.
    pub async fn create_project_folder(
        &self,
        host_id: &str,
        name: &str,
    ) -> Result<String, SessionError> {
        let name = name.trim();
        if !is_single_path_component(name) {
            return Err(invalid_input(
                "Use a project name without slashes or dot segments to create a folder.",
            ));
        }
        let route = host_path(host_id, "/directories")?;
        let answer = dispatch!(
            self,
            self.write_json("POST", &route, &json!({"path": format!("~/{name}")}))
                .await
        )
        .map_err(|error| invalid_input(directory_failure_message(&reason_of(&error))))?;
        decode_path(&answer, &route)
    }

    /// Makes a project whose sessions start on a host, in a working directory when one is given, as the web's Folder source does.
    pub async fn create_folder_project(
        &self,
        project: &FolderProject,
    ) -> Result<ProjectSummary, SessionError> {
        let name = trimmed_non_empty(&project.name)
            .ok_or_else(|| invalid_input("Enter a project name."))?;
        let host_id = non_empty(project.host_id.as_deref());
        let workspace =
            host_id.and_then(|_| project.workspace.as_deref().and_then(trimmed_non_empty));
        let config = json_fields!(;
            "icon" => non_empty(project.icon.as_deref()),
            "host_id" => host_id,
            "workspace" => workspace,
        );
        let body = json_map!("name" => name; "config" => (!config.is_empty()).then_some(Value::Object(config)));
        let created = dispatch!(self, self.write_json("POST", "/v1/projects", &body).await)
            .map_err(|error| invalid_input(project_failure_message(&error)))?;
        project_from(&created).map_err(uncertain_ack("/v1/projects"))
    }

    /// Makes a project from a repository as the web does: checks the inputs, clones onto the host (a sandbox prepares it per session instead), then creates the project with the host, the checkout and the repository in its config.
    pub async fn create_repository_project(
        &self,
        project: &RepositoryProject,
    ) -> Result<ProjectSummary, SessionError> {
        dispatched!(self, {
            let name = trimmed_non_empty(&project.name)
                .ok_or_else(|| invalid_input("Enter a project name."))?;
            let url = trimmed_non_empty(&project.url)
                .ok_or_else(|| invalid_input("Add the repository this project starts from."))?;
            if let Some(problem) = project_repository_problem(&project.url, &project.branch) {
                return Err(invalid_input(problem));
            }
            let branch = trimmed_non_empty(&project.branch);
            let repository = json_map!("url" => url; "branch" => branch);
            let mut config = json_fields!(
                "repository" => repository;
                "icon" => non_empty(project.icon.as_deref()),
            );
            let mut checkout = None;
            match &project.target {
                ProjectTarget::Sandbox { provider } => {
                    config.insert("host_id".into(), json!(SANDBOX_HOST));
                    if let Some(provider) = provider {
                        config.insert("sandbox_provider".into(), json!(provider));
                    }
                }
                ProjectTarget::Host { host_id } => {
                    let destination = trimmed_non_empty(&project.destination)
                        .ok_or_else(|| invalid_input("Choose where to clone the repository."))?;
                    let path = self
                        .clone_repository(
                            host_id,
                            &project.url,
                            Some(project.branch.trim()),
                            destination,
                        )
                        .await
                        .map_err(|error| {
                            invalid_input(clone_failure_message(&reason_of(&error)))
                        })?;
                    config.insert("host_id".into(), json!(host_id));
                    config.insert("workspace".into(), json!(path));
                    checkout = Some(path);
                }
            }
            let created = self
                .write_json(
                    "POST",
                    "/v1/projects",
                    &json!({"name": name, "config": config}),
                )
                .await
                .map_err(|error| {
                    let failure = project_failure_message(&error);
                    invalid_input(checkout.map_or_else(
                        || failure.to_owned(),
                        |path| {
                            format!("{failure} The repository is already checked out at {path}.")
                        },
                    ))
                })?;
            project_from(&created).map_err(uncertain_ack("/v1/projects"))
        })
    }
}

#[cfg(test)]
#[path = "project_repository_tests.rs"]
mod tests;
