//! Moving a session's runner onto another host, or onto a host for a session bound to none.

use serde_json::json;

use super::fork::RunnerLaunch;
use super::json::Obj;
use super::requests::{
    malformed, missing_session, refused_write, session_path, validate_identifier, validate_ids,
};
use super::{ClientCore, SessionError, lock};
use crate::creation::{CreationError, CreationGit, CreationHost, is_branch_name};
use crate::http::HttpTransport;
use crate::macros::pub_structs;
use crate::sandbox::{compose_sandbox_workspace, sandbox_move_problem};

client_enums! {
    #[derive(Debug)] pub enum SandboxMove => "Result of moving a session into a new sandbox." {
        Started, Unconfirmed(SessionError),
    }
}

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct SandboxMoveTarget => "Target sandbox and repository for moving a session." {
        pub provider: Option<String>, pub repository: String,
        pub branch: String, pub host_id: Option<String>,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "SessionSignInLink"))] pub struct SignInLink => "Sign-in prompt currently shown in the session terminal." {
        pub pending: bool, pub url: Option<String>, pub code: Option<String>,
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Moves `session_id` to `host_id`, starting its runner in `workspace` there: releases the current runner (clearing the model override, which belongs to the old host's catalog) and launches on the new host.
    pub async fn switch_session_host(
        &self,
        session_id: &str,
        host_id: &str,
        workspace: &str,
    ) -> Result<RunnerLaunch, SessionError> {
        dispatched!(self, {
            self.launch_preflight(session_id, host_id, workspace, None)
                .await?;
            self.release_runner(session_id).await?;
            Ok(
                match self
                    .launch_session_runner(host_id, session_id, workspace, None)
                    .await
                {
                    Ok(runner_id) => RunnerLaunch::Launched { runner_id },
                    Err(error) => RunnerLaunch::Failed(error),
                },
            )
        })
    }

    async fn release_runner(&self, session_id: &str) -> Result<String, SessionError> {
        let path = format!("/v1/sessions/{session_id}");
        let release = json!({"runner_id": "", "model_override": "default", "silent": true});
        let released = self.write_json("PATCH", &path, &release).await;
        lock(&self.state).request_rehydration(session_id);
        released.map_err(refused_write(session_id))?;
        Ok(path)
    }

    /// Moves `session_id` into a new managed sandbox: releases its runner, as a switch does, then asks the server to start the sandbox with the repository cloned as the working directory.
    pub async fn move_session_to_sandbox(
        &self,
        session_id: &str,
        target: &SandboxMoveTarget,
    ) -> Result<SandboxMove, SessionError> {
        dispatched!(self, {
            validate_identifier(session_id)?;
            if let Some(problem) = sandbox_move_problem(&target.repository, &target.branch) {
                return Err(unavailable(&problem.message));
            }
            if self
                .cached_summary(session_id)
                .is_some_and(|summary| !summary.can_archive())
            {
                return Err(SessionError::ReadOnly);
            }
            let capabilities = self.creation_capabilities().await?;
            let options = capabilities.sandbox_move_options();
            let provider = target
                .provider
                .clone()
                .or_else(|| capabilities.default_sandbox_provider.clone());
            if !provider.as_ref().is_some_and(|name| options.contains(name)) {
                return Err(unavailable(
                    "This server can't move a session into that sandbox.",
                ));
            }
            let body = json_map!(;
                "sandbox_provider" => target.provider.as_deref(),
                "workspace" => compose_sandbox_workspace(&target.repository, &target.branch),
                "host_id" => target.host_id.as_deref().filter(|_| capabilities.mints_sandbox_host_id),
            );
            let path = self.release_runner(session_id).await?;
            let started = self
                .write_json("POST", &format!("{path}/managed-host"), &body)
                .await;
            // The snapshot read again carries the sandbox's launch status.
            lock(&self.state).request_rehydration(session_id);
            Ok(match started {
                Ok(_) => SandboxMove::Started,
                Err(error) => SandboxMove::Unconfirmed(error),
            })
        })
    }

    /// The sandbox providers Switch Host offers a move into, as the web's: those that take a moved session, when the server moves sessions into sandboxes at all.
    pub async fn sandbox_move_options(&self) -> Result<Vec<String>, SessionError> {
        dispatch!(
            self,
            self.creation_capabilities()
                .await
                .map(|capabilities| capabilities.sandbox_move_options())
        )
    }

    /// Starts `session_id`, bound to no runner, on `host_id` in `workspace`, in a new worktree when `git` names a branch.
    pub async fn resume_session_on_host(
        &self,
        session_id: &str,
        host_id: &str,
        workspace: &str,
        git: Option<&CreationGit>,
    ) -> Result<String, SessionError> {
        dispatched!(self, {
            self.launch_preflight(session_id, host_id, workspace, git)
                .await?;
            self.launch_session_runner(host_id, session_id, workspace, git)
                .await
                .map_err(missing_session(session_id))
        })
    }

    /// Asks the session's host for the sign-in its terminal waits on now.
    pub async fn session_sign_in_link(&self, session_id: &str) -> Result<SignInLink, SessionError> {
        let path = session_path(session_id, "/sign-in-link")?;
        let value = self.get_json(&path, &[]).await?;
        Obj::of(&value, "sign-in link")
            .and_then(|obj| {
                let url = obj.trimmed("url")?.filter(|url| is_web_page(url));
                Ok(SignInLink {
                    pending: obj.opt_bool("pending")? == Some(true) && url.is_some(),
                    url,
                    code: obj.trimmed("code")?,
                })
            })
            .map_err(malformed(&path))
    }

    async fn launch_preflight(
        &self,
        session_id: &str,
        host_id: &str,
        workspace: &str,
        git: Option<&CreationGit>,
    ) -> Result<(), SessionError> {
        validate_ids(&[session_id, host_id])?;
        let path = workspace.trim();
        if !path.starts_with('/') || path.contains('\0') {
            return Err(unavailable("Enter an absolute directory beginning with /."));
        }
        if git.is_some_and(|git| !is_branch_name(git.branch_name.trim())) {
            return Err(unavailable("Use a valid git branch name for the worktree."));
        }
        if self
            .cached_summary(session_id)
            .is_some_and(|summary| !summary.can_archive())
        {
            return Err(SessionError::ReadOnly);
        }
        let hosts = self.decoded_hosts(CreationHost::from_value).await?;
        match hosts.iter().find(|host| host.host_id == host_id) {
            None => Err(unavailable("That host is no longer registered.")),
            Some(host) if host.sandbox_provider.is_some() => Err(unavailable(
                "Moving a session onto a managed sandbox is not available here.",
            )),
            Some(host) if host.status != "online" => Err(unavailable(
                "That host is offline. Connect it with `omnigent host` and try again.",
            )),
            Some(_) => Ok(()),
        }
    }
}

fn unavailable(reason: &str) -> SessionError {
    CreationError::Unavailable(reason.to_owned()).into()
}

fn is_web_page(url: &str) -> bool {
    let lower = url.trim().to_ascii_lowercase();
    lower.starts_with("https://") || lower.starts_with("http://")
}

#[cfg(test)]
#[path = "host_switch_tests.rs"]
mod tests;
