//! Moving a session's runner onto another host, or onto a host for a session bound to none.

use serde_json::json;

use super::fork::RunnerLaunch;
use super::json::Obj;
use super::requests::{
    malformed, missing_session, refused_write, session_path, validate_identifier, validate_ids,
};
use super::{SessionError, lock};
use crate::creation::{CreationError, CreationGit, CreationHost, is_branch_name};
use crate::sandbox::{compose_sandbox_workspace, sandbox_move_problem};

client_enums! { #[derive(Debug)] pub enum SandboxMove { Started, Unconfirmed(SessionError) } }
client_records! {
    [Clone, Default, PartialEq, Eq] pub struct SandboxMoveTarget {
        provider: Option<String>, repository: String, branch: String, host_id: Option<String>,
    }
    [Clone, Default, PartialEq, Eq, Hash] uniffi("SessionSignInLink") pub struct SignInLink {
        pending: bool, url: Option<String>, code: Option<String>,
    }
}
fns! {
    fn unavailable(reason: &str) -> SessionError => CreationError::Unavailable(reason.to_owned()).into();
    fn is_web_page(url: &str) -> bool => {
        let lower = url.trim().to_ascii_lowercase();
        lower.starts_with("https://") || lower.starts_with("http://")
    };
}
client_methods! {
    pub dispatched switch_session_host(&self, session_id: &str, host_id: &str, workspace: &str) -> RunnerLaunch => {
        self.launch_preflight(session_id, host_id, workspace, None).await?;
        self.release_runner(session_id).await?;
        Ok(match self.launch_session_runner(host_id, session_id, workspace, None).await {
            Ok(runner_id) => RunnerLaunch::Launched { runner_id },
            Err(error) => RunnerLaunch::Failed(error),
        })
    };
    async fn release_runner(&self, session_id: &str) -> String => {
        let path = format!("/v1/sessions/{session_id}");
        let released = self.write_json("PATCH", &path, &json!({"runner_id": "", "model_override": "default", "silent": true})).await;
        lock(&self.state).request_rehydration(session_id);
        released.map_err(refused_write(session_id))?;
        Ok(path)
    };
    pub dispatched move_session_to_sandbox(&self, session_id: &str, target: &SandboxMoveTarget) -> SandboxMove => {
        validate_identifier(session_id)?;
        if let Some(problem) = sandbox_move_problem(&target.repository, &target.branch) { return Err(unavailable(&problem.message)); }
        if self.cached_summary(session_id).is_some_and(|s| !s.can_archive()) { return Err(SessionError::ReadOnly); }
        let capabilities = self.creation_capabilities().await?;
        let options = capabilities.sandbox_move_options();
        let provider = target.provider.clone().or_else(|| capabilities.default_sandbox_provider.clone());
        if !provider.as_ref().is_some_and(|n| options.contains(n)) {
            return Err(unavailable("This server can't move a session into that sandbox."));
        }
        let body = json_map!(;
            "sandbox_provider" => target.provider.as_deref(),
            "workspace" => compose_sandbox_workspace(&target.repository, &target.branch),
            "host_id" => target.host_id.as_deref().filter(|_| capabilities.mints_sandbox_host_id),
        );
        let path = self.release_runner(session_id).await?;
        let started = self.write_json("POST", &format!("{path}/managed-host"), &body).await;
        lock(&self.state).request_rehydration(session_id);
        Ok(match started { Ok(_) => SandboxMove::Started, Err(e) => SandboxMove::Unconfirmed(e) })
    };
    pub async fn sandbox_move_options(&self) -> Vec<String> =>
        dispatch!(self, self.creation_capabilities().await.map(|c| c.sandbox_move_options()));
    pub dispatched resume_session_on_host(&self, session_id: &str, host_id: &str, workspace: &str, git: Option<&CreationGit>) -> String => {
        self.launch_preflight(session_id, host_id, workspace, git).await?;
        self.launch_session_runner(host_id, session_id, workspace, git).await.map_err(missing_session(session_id))
    };
    pub async fn session_sign_in_link(&self, session_id: &str) -> SignInLink => {
        let path = session_path(session_id, "/sign-in-link")?;
        let value = self.get_json(&path, &[]).await?;
        Obj::of(&value, "sign-in link").and_then(|obj| {
            let url = obj.trimmed("url")?.filter(|u| is_web_page(u));
            Ok(SignInLink { pending: obj.opt_bool("pending")? == Some(true) && url.is_some(), url, code: obj.trimmed("code")? })
        }).map_err(malformed(&path))
    };
    async fn launch_preflight(&self, session_id: &str, host_id: &str, workspace: &str, git: Option<&CreationGit>) -> () => {
        validate_ids(&[session_id, host_id])?;
        let path = workspace.trim();
        if !path.starts_with('/') || path.contains('\0') { return Err(unavailable("Enter an absolute directory beginning with /.")); }
        if git.is_some_and(|g| !is_branch_name(g.branch_name.trim())) { return Err(unavailable("Use a valid git branch name for the worktree.")); }
        if self.cached_summary(session_id).is_some_and(|s| !s.can_archive()) { return Err(SessionError::ReadOnly); }
        let hosts = self.decoded_hosts(CreationHost::from_value).await?;
        match hosts.iter().find(|h| h.host_id == host_id) {
            None => Err(unavailable("That host is no longer registered.")),
            Some(h) if h.sandbox_provider.is_some() => Err(unavailable("Moving a session onto a managed sandbox is not available here.")),
            Some(h) if h.status != "online" => Err(unavailable("That host is offline. Connect it with `omnigent host` and try again.")),
            Some(_) => Ok(()),
        }
    };
}

#[cfg(test)]
#[path = "host_switch_tests.rs"]
mod tests;
