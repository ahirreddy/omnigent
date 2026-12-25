//! Moving a session's runner onto another host, or onto a host for a session bound to none.

use serde_json::json;

use super::fork::RunnerLaunch;
use super::json::{as_object, opt_bool, opt_str_trimmed, put_opt};
use super::requests::{
    malformed, malformed_detail, missing_session, refused_write, session_path, validate_identifier,
};
use super::{ClientCore, SessionError, lock};
use crate::creation::{CreationError, CreationGit, CreationHost, is_branch_name};
use crate::http::HttpTransport;
use crate::macros::{pub_enums, pub_structs};
use crate::sandbox::{compose_sandbox_workspace, sandbox_move_problem};

pub_enums! {
    #[derive(Debug)] pub enum SandboxMove => "A move into a new sandbox after the old host let go of the session." {
        Started => "The server is starting the sandbox; the session reports its progress.",
        Unconfirmed(SessionError) => "The sandbox request failed or its answer was lost, so the session may run nowhere.",
    }
}

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct SandboxMoveTarget => "Where a session moves: a sandbox provider and the repository it clones." {
        pub provider: Option<String> => "The provider; `None` for the server's default.",
        pub repository: String => "The repository URL; blank starts an empty sandbox.",
        pub branch: String => "Its branch; blank for the default branch.",
        pub host_id: Option<String> => "The new sandbox's host id, kept only where the server takes one (`request_managed_sandbox_host_id`).",
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "SessionSignInLink"))] pub struct SignInLink => "The sign-in prompt the session's terminal shows now." {
        pub pending: bool => "A sign-in is waiting in the terminal.",
        pub url: Option<String> => "The page to open, while one is pending.",
        pub code: Option<String> => "The one-time code the page asks for, when there is one.",
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Moves `session_id` to `host_id`, starting its runner in `workspace` there: releases the current runner (clearing the model override, which belongs to the old host's catalog) and launches on the new host.
    /// # Errors
    /// Before any write: [`SessionError::InvalidIdentifier`], [`SessionError::ReadOnly`] (the cached row is not the owner's), and [`CreationError::Unavailable`] for a path that is not absolute or a host that is unknown, a sandbox or offline.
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
    /// # Errors
    /// Before any write: [`SessionError::InvalidIdentifier`], [`SessionError::ReadOnly`], the `/v1/info` read errors, and [`CreationError::Unavailable`] for a repository or branch the server would refuse or a provider that doesn't take moved sessions.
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
            let mut body = serde_json::Map::new();
            put_opt(
                &mut body,
                "sandbox_provider",
                target.provider.as_ref().map(|v| json!(v)),
            );
            put_opt(
                &mut body,
                "workspace",
                compose_sandbox_workspace(&target.repository, &target.branch).map(|v| json!(v)),
            );
            put_opt(
                &mut body,
                "host_id",
                target
                    .host_id
                    .as_ref()
                    .filter(|_| capabilities.mints_sandbox_host_id)
                    .map(|v| json!(v)),
            );
            let path = self.release_runner(session_id).await?;
            let started = self
                .write_json("POST", &format!("{path}/managed-host"), &body.into())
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
    /// # Errors
    /// The `/v1/info` read errors and [`SessionError::MalformedResponse`].
    pub async fn sandbox_move_options(&self) -> Result<Vec<String>, SessionError> {
        let result = self
            .creation_capabilities()
            .await
            .map(|capabilities| capabilities.sandbox_move_options());
        self.dispatch();
        result
    }

    /// Starts `session_id`, bound to no runner, on `host_id` in `workspace`, in a new worktree when `git` names a branch.
    /// # Errors
    /// As [`Self::switch_session_host`] before any write, also [`CreationError::Unavailable`] for an invalid branch; then the launch's write errors, its `404` (the session is gone, or is not the caller's) as [`SessionError::SessionNotFound`].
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
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; the read errors (the runner being offline included) and [`SessionError::MalformedResponse`].
    pub async fn session_sign_in_link(&self, session_id: &str) -> Result<SignInLink, SessionError> {
        let path = session_path(session_id, "/sign-in-link")?;
        let value = self.get_json(&path, &[]).await?;
        let bad = malformed(&path);
        let object = as_object(&value, "sign-in link").map_err(&bad)?;
        let url = opt_str_trimmed(object, "url")
            .map_err(&bad)?
            .filter(|url| is_web_page(url));
        Ok(SignInLink {
            pending: opt_bool(object, "pending").map_err(&bad)? == Some(true) && url.is_some(),
            url,
            code: opt_str_trimmed(object, "code").map_err(&bad)?,
        })
    }

    async fn launch_preflight(
        &self,
        session_id: &str,
        host_id: &str,
        workspace: &str,
        git: Option<&CreationGit>,
    ) -> Result<(), SessionError> {
        validate_identifier(session_id)?;
        validate_identifier(host_id)?;
        let path = workspace.trim();
        if !path.starts_with('/') || path.contains('\0') {
            return Err(unavailable("Enter an absolute directory beginning with /."));
        }
        if git.is_some_and(|git| !is_branch_name(git.branch_name.trim())) {
            return Err(unavailable("Use a valid git branch name for the worktree."));
        }
        let cached = self.cached_summary(session_id);
        if cached.is_some_and(|summary| !summary.can_archive()) {
            return Err(SessionError::ReadOnly);
        }
        let hosts = self
            .host_rows()
            .await?
            .iter()
            .map(CreationHost::from_value)
            .collect::<Result<Vec<_>, String>>()
            .map_err(malformed_detail)?;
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
