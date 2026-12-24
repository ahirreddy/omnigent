//! The GitHub location for a file in the session's workspace.

use serde::Deserialize;
use serde_json::{Value, json};
use url::Url;

use super::requests::validate_identifier;
use super::{ClientCore, SessionError};
use crate::http::{HttpHeader, HttpTransport};
use crate::workspace::WorkspacePath;

/// The action a GitHub-backed workspace can offer in its file viewer.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum WorkspaceFileLink {
    /// The pushed revision and repository-relative file.
    Available {
        /// HTTPS URL in the push repository.
        url: String,
    },
    /// The repository is known but does not have an unambiguous pushed branch.
    Unavailable {
        /// Why the file has no remote destination.
        reason: String,
    },
}

#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
struct Context {
    workspace_prefix: Option<String>,
    problem: Value,
    push_unresolved: Value,
    branch: String,
    head_sha: String,
    push: Option<Push>,
    remotes: Vec<Remote>,
}

#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
struct Push {
    host: String,
    owner: String,
    repo: String,
    branch: String,
    tracking_sha: String,
}

#[derive(Deserialize)]
struct Remote {
    host: String,
}

fn unspecified(value: &Value, name: &str) -> bool {
    value.is_null() || value.as_u64() == Some(0) || value.as_str() == Some(name)
}

fn valid_path(path: &str) -> bool {
    let drive = path.as_bytes().first().is_some_and(u8::is_ascii_alphabetic)
        && path.as_bytes().get(1..3) == Some(b":/");
    if path.starts_with('~') || path.contains('\\') || drive {
        return false;
    }
    WorkspacePath::parse_file(path).is_ok_and(|parsed| parsed.as_str() == path)
}

impl Context {
    fn hosts(&self) -> impl Iterator<Item = &str> {
        self.push
            .iter()
            .map(|push| push.host.as_str())
            .chain(self.remotes.iter().map(|remote| remote.host.as_str()))
    }

    fn link(&self, file: &str, enterprise_hosts: &[String]) -> Option<WorkspaceFileLink> {
        let prefix = self.workspace_prefix.as_deref()?;
        let path = format!("{prefix}{file}");
        if !unspecified(&self.problem, "REPOSITORY_CONTEXT_PROBLEM_UNSPECIFIED")
            || !valid_path(file)
            || (!prefix.is_empty() && !prefix.ends_with('/'))
            || !valid_path(&path)
        {
            return None;
        }
        let github = |host: &str| {
            host.eq_ignore_ascii_case("github.com")
                || enterprise_hosts
                    .iter()
                    .any(|known| known.eq_ignore_ascii_case(host))
        };
        let push_first = "Push this branch to open the file in GitHub.";
        if let Some(push) = &self.push {
            if !github(&push.host) {
                return None;
            }
            if push.tracking_sha.is_empty() {
                return Some(WorkspaceFileLink::Unavailable {
                    reason: push_first.into(),
                });
            }
            let revision = if push.tracking_sha == self.head_sha {
                &self.head_sha
            } else {
                &push.branch
            };
            if !valid_path(revision)
                || [&push.owner, &push.repo]
                    .iter()
                    .any(|part| part.contains('/') || !valid_path(part))
            {
                return None;
            }
            let mut url = Url::parse("https://github.com").ok()?;
            url.set_host(Some(&push.host)).ok()?;
            url.path_segments_mut()
                .ok()?
                .extend([push.owner.as_str(), push.repo.as_str(), "blob"])
                .extend(revision.split('/'))
                .extend(path.split('/'));
            return Some(WorkspaceFileLink::Available {
                url: url.to_string(),
            });
        }
        if !self.remotes.iter().any(|remote| github(&remote.host)) {
            return None;
        }
        let reason = if self.branch.is_empty() {
            "Check out a branch to open the file in GitHub."
        } else if !unspecified(&self.push_unresolved, "PUSH_UNRESOLVED_UNSPECIFIED") {
            "This branch doesn't push to one GitHub repository."
        } else {
            push_first
        };
        Some(WorkspaceFileLink::Unavailable {
            reason: reason.into(),
        })
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Reads the host's push target and resolves a file within the workspace.
    ///
    /// # Errors
    ///
    /// Returns the connection or response error if the server cannot read the repository.
    #[allow(
        clippy::future_not_send,
        reason = "the transport may be local to one thread"
    )]
    pub async fn workspace_file_link(
        &self,
        session_id: &str,
        file: &str,
    ) -> Result<Option<WorkspaceFileLink>, SessionError> {
        validate_identifier(session_id)?;
        if !valid_path(file) {
            return Ok(None);
        }
        let info = self
            .server_info(super::requests::InfoReadMode::Share)
            .await?;
        if info
            .pointer("/features/workspace_api_server_access")
            .and_then(Value::as_bool)
            != Some(true)
        {
            return Ok(None);
        }
        let route = format!(
            "/v1/sessions/{session_id}/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/ResolveRepositoryContext"
        );
        let mut prepared = self.prepare("POST", &route, &[], Some(&json!({})))?;
        prepared
            .request
            .headers
            .push(HttpHeader::new("Connect-Protocol-Version", "1"));
        let response = self.read(prepared).await?;
        let context: Context = serde_json::from_slice(&response.body).map_err(|error| {
            SessionError::MalformedResponse {
                detail: error.to_string(),
            }
        })?;
        let mut enterprise_hosts = Vec::new();
        if context.workspace_prefix.is_some()
            && context
                .hosts()
                .any(|host| !host.eq_ignore_ascii_case("github.com"))
            && info.get("session_pull_requests").and_then(Value::as_bool) == Some(true)
        {
            let prs = self.session_pull_requests(session_id).await?;
            for pr in prs
                .pull_requests
                .into_iter()
                .filter(|pr| pr.provider == "github")
            {
                if let Ok(url) = Url::parse(&pr.url)
                    && url.scheme() == "https"
                    && let Some(host) = url.host_str()
                {
                    enterprise_hosts.push(host.to_owned());
                }
            }
        }
        Ok(context.link(file, &enterprise_hosts))
    }
}

#[cfg(test)]
mod tests {
    use futures::executor::block_on;

    use super::*;
    use crate::client::test_support::{RouteTransport, connected};

    #[test]
    fn connect_route_gating_and_context_links() {
        use WorkspaceFileLink as L;
        let avail = |u: &str| L::Available { url: u.into() };
        let core = connected(RouteTransport::local());
        core.transport().ok("/v1/info", "{}");
        assert_eq!(
            block_on(core.workspace_file_link("conv_a", "src/file")),
            Ok(None)
        );
        assert_eq!(core.transport().writes(), []);
        core.transport().ok(
            "/v1/info",
            r#"{"features":{"workspace_api_server_access":true}}"#,
        );
        let route = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/ResolveRepositoryContext";
        let body = r#"{"workspacePrefix":"","headSha":"abc","push":{"host":"github.com","owner":"t","repo":"r","trackingSha":"abc"}}"#;
        core.transport().ok(route, body);
        let got = block_on(core.workspace_file_link("conv_a", "src/file"));
        assert_eq!(
            got,
            Ok(Some(avail("https://github.com/t/r/blob/abc/src/file")))
        );
        let hdrs = &core.transport().writes()[0].headers;
        assert!(
            hdrs.iter()
                .any(|h| h.name == "Connect-Protocol-Version" && h.value == "1")
        );

        let raw = r#"{"workspacePrefix":"sub/","headSha":"abc","push":{"host":"code.example.com","owner":"t","repo":"p","branch":"b/1","trackingSha":"abc"}}"#;
        let mut ctx: Context = serde_json::from_str(raw).unwrap();
        let known = ["code.example.com".to_owned()];
        assert_eq!(ctx.link("file #1", &[]), None);
        let enc = avail("https://code.example.com/t/p/blob/abc/sub/file%20%231");
        assert_eq!(ctx.link("file #1", &known), Some(enc));
        ctx.head_sha = "def".into();
        let br = avail("https://code.example.com/t/p/blob/b/1/sub/f");
        assert_eq!(ctx.link("f", &known), Some(br));
        for bad in ["/f", "a/../f", "~u/f", "C:/f"] {
            assert_eq!(ctx.link(bad, &known), None);
        }
        let mut unp: Context =
            serde_json::from_str(r#"{"workspacePrefix":"","remotes":[{"host":"github.com"}]}"#)
                .unwrap();
        assert!(
            matches!(unp.link("f", &[]), Some(L::Unavailable { reason }) if reason.contains("Check out"))
        );
        unp.branch = "topic".into();
        assert!(
            matches!(unp.link("f", &[]), Some(L::Unavailable { reason }) if reason.contains("Push"))
        );
        unp.problem = json!("REPOSITORY_CONTEXT_PROBLEM_REPOSITORY_CHANGING");
        assert_eq!(unp.link("f", &[]), None);
    }
}
