use omnigent_protocol::Field;
use serde_json::Value;

use super::SessionError;
use super::requests::{invalid_identifier, malformed, session_path};
use crate::sandbox::{
    ForkSandboxDefaults, GithubRepoList, SANDBOX_PROFILE_LIMIT, SANDBOX_REPO_LABEL, SandboxProfile,
    SandboxProfilePage, fork_sandbox_repos, github_branches, repository_branches,
    split_sandbox_workspace,
};

fns! {
    fn github_full_name(full_name: &str) -> Result<(&str, &str), SessionError> => {
        let part = |t: &str| !t.is_empty() && t != "." && t != ".." && t.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'));
        full_name.split_once('/').filter(|(o, n)| part(o) && part(n)).ok_or_else(|| invalid_identifier(full_name))
    };
    fn decode_profile(value: &Value) -> Option<SandboxProfile> => {
        let text = |key: &str| value.get(key).and_then(Value::as_str).map(str::to_owned);
        Some(SandboxProfile {
            id: text("id")?, name: text("name").unwrap_or_default(),
            description: text("description").unwrap_or_default(),
            provider: text("provider")?, revision: text("revision")?,
        })
    };
}

client_methods! {
    pub async fn sandbox_profiles(&self, provider: &str, search: &str, profile_id: Option<&str>) -> SandboxProfilePage => {
        let mut query = vec![("limit", SANDBOX_PROFILE_LIMIT.to_string()), ("provider", provider.to_owned())];
        let search = search.trim();
        if !search.is_empty() { query.push(("search", search.chars().take(200).collect())); }
        if let Some(id) = profile_id { query.push(("profile_id", id.to_owned())); }
        self.get_decoded("/v1/sandbox-profiles", &query, |v| SandboxProfilePage::from_value(v, provider)).await
    };
    pub get github_repos(&self) -> GithubRepoList => ("/v1/connections/github/repos", &[], GithubRepoList::from_value);
    pub async fn github_branches(&self, full_name: &str) -> Vec<String> => {
        let (owner, name) = github_full_name(full_name)?;
        self.get_decoded(&format!("/v1/connections/github/repos/{owner}/{name}/branches"), &[], github_branches).await
    };
    pub dispatched fork_sandbox_defaults(&self, source_id: &str) -> ForkSandboxDefaults => {
        let path = session_path(source_id, "/resources/repository-branches")?;
        let (decoded, epoch) = self.fetch_snapshot(source_id).await?;
        {
            let mut state = super::lock(&self.state);
            if state.epoch == epoch && state.is_connected() {
                decoded.projection.record_routing(&mut state.routing);
            }
        }
        let snapshot = &decoded.snapshot;
        let original: Vec<_> = match &snapshot.labels {
            Field::Present(labels) => labels.get(SANDBOX_REPO_LABEL)
                .map(|j| j.split_whitespace().map(split_sandbox_workspace).collect()).unwrap_or_default(),
            _ => Vec::new(),
        };
        let profile = match &snapshot.sandbox_profile { Field::Present(v) => decode_profile(v), _ => None };
        let mut defaults = ForkSandboxDefaults {
            repos: original.clone(), notes: Vec::new(), profile, branch_check_error: None,
        };
        if !original.is_empty() {
            let allow_branch_check = if original.len() == 1 {
                Ok(true)
            } else if let Some(cached) = super::lock(&self.state).creation_catalog.as_ref().map(|c| c.fork_workspaces) {
                Ok(cached)
            } else {
                self.creation_capabilities().await.map(|c| c.fork_workspaces)
            };
            match allow_branch_check {
                Ok(true) => match self.get_json(&path, &[]).await.and_then(|v| repository_branches(&v).map_err(malformed(&path))) {
                    Ok(live) => {
                        let forked = fork_sandbox_repos(&original, &live);
                        (defaults.repos, defaults.notes) = (forked.repos, forked.notes);
                    }
                    Err(error) => defaults.branch_check_error = Some(error.to_string()),
                },
                Ok(false) => {}
                Err(error) => defaults.branch_check_error = Some(error.to_string()),
            }
        }
        Ok(defaults)
    };
}
