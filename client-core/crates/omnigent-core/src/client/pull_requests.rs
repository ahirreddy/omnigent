//! The right panel's server reads: stored pull requests and the panel features.

use serde_json::Value;

use super::json::{
    as_object, opt_array, opt_bool_or, opt_f64, opt_object, opt_str, opt_str_non_empty,
    opt_str_trimmed, req_str, req_u64,
};
use super::requests::{malformed, validate_identifier};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::{pub_enums, pub_structs};

const PAGE_LIMIT: u32 = 100;
const MAX_PAGES: usize = 20;

pub_structs! {
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[allow(clippy::struct_excessive_bools, reason = "independent server capability flags, mirrored one to one from /v1/info")] pub struct PanelFeatures => "What `GET /v1/info` says the right panel can offer." {
        pub content_search: bool => "`features.workspace_content_search`: the session workspace can be searched by content.",
        pub pull_requests: bool => "`session_pull_requests`: the server stores each session's linked pull requests.",
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub host_pull_requests: bool => "The tab sidebar, pull request page, and server workspace route are enabled.",
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub comment_anchors: bool => "`comment_anchor_metadata`: session comments can carry a pull request's diff coordinates, so the Changes tab can leave local review comments for the agent.",
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub session_journal: bool => "`features.workflows` and `session_journal`: the server keeps session journals, whose plans the Tasks tab shows.",
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub agent_browser_devtools: bool => "`features.agent_browser_devtools`: session agents may drive the owner's browser, so the Mac app may open its access-gated debugging endpoint for them.",
    }
}

impl PanelFeatures {
    /// Decodes the panel fields of a `/v1/info` body.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, "/v1/info")?;
        let features = opt_object(object, "features")?;
        let feature = |name: &str| -> Result<bool, String> {
            features.map_or(Ok(false), |map| opt_bool_or(map, name, false))
        };
        Ok(Self {
            content_search: feature("workspace_content_search")?,
            pull_requests: opt_bool_or(object, "session_pull_requests", false)?,
            host_pull_requests: feature("pull_requests_v2")?
                && feature("workspace_sidebar_v2")?
                && feature("workspace_api_server_access")?,
            comment_anchors: opt_bool_or(object, "comment_anchor_metadata", false)?,
            session_journal: feature("workflows")?
                && opt_bool_or(object, "session_journal", false)?,
            agent_browser_devtools: feature("agent_browser_devtools")?,
        })
    }
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PullRequestStatus => "Where a linked pull request stands, from the state its host last fetched." {
        Open => "Open and ready for review.",
        Draft => "Open as a draft.",
        Merged => "Merged.",
        Closed => "Closed without merging.",
        Unknown => "The host has not fetched the state yet, or reported one this client does not know.",
    }
}

impl PullRequestStatus {
    /// The status of a PR the provider reports as `state` (`OPEN`, `MERGED`, `CLOSED`).
    #[must_use]
    pub fn of(state: Option<&str>, is_draft: bool) -> Self {
        match state.map(str::to_ascii_uppercase).as_deref() {
            Some("OPEN") if is_draft => Self::Draft,
            Some("OPEN") => Self::Open,
            Some("MERGED") => Self::Merged,
            Some("CLOSED") => Self::Closed,
            _ => Self::Unknown,
        }
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SessionPullRequest => "A pull request linked to a session, as the server stores it." {
        pub url: String => "The PR page; unique within the session.",
        pub host: String => "The forge host, for example `github.com`.",
        pub repository: String => "The base repository, `owner/name`.",
        pub number: u64 => "The PR number.",
        pub title: Option<String> => "The title the host last looked up.",
        pub relationship: String => "How the PR joined the session: `created`, `worked_on`, `attached` or `inferred`.",
        pub provider_name: Option<String> => "The git provider's display name (\"GitHub\"), when the server knows the provider.",
        #[cfg_attr(feature = "uniffi", uniffi(default = "#"))] pub number_prefix: String => "What precedes the number: `#`, or `!` for a GitLab merge request.",
        #[cfg_attr(feature = "uniffi", uniffi(default = true))] pub hash_references: bool => "Whether this provider uses a bare hash as a pull request reference in prose.",
        pub status: PullRequestStatus => "Where it stands.",
        pub state_checked_at: Option<f64> => "Epoch seconds of the fetch that read the state.",
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub provider: String => "The git provider's id; a server that predates providers serves GitHub.",
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub request_name: Option<String> => "What the provider calls a PR (\"merge request\"), when the server says.",
    }
}

impl SessionPullRequest {
    /// Decodes one row of the list.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, "pull request")?;
        let number = req_u64(object, "number")?;
        let state = opt_str(object, "state")?;
        let is_draft = opt_bool_or(object, "is_draft", false)?;
        let display = opt_object(object, "provider_display")?;
        let display_str = |key| {
            display
                .map(|d| opt_str(d, key))
                .transpose()
                .map(Option::flatten)
        };
        let provider_name = display_str("display_name")?;
        let number_prefix = display_str("number_prefix")?;
        let provider = opt_str(object, "provider")?.unwrap_or_else(|| "github".to_owned());
        let hash_references = provider == "github"
            || (number_prefix.as_deref() == Some("#")
                && display
                    .and_then(|metadata| metadata.get("id"))
                    .and_then(Value::as_str)
                    == Some(&provider));
        let request_name = display_str("request_name")?;
        Ok(Self {
            url: req_str(object, "url")?,
            host: opt_str(object, "host")?.unwrap_or_default(),
            repository: req_str(object, "repository")?,
            number,
            title: opt_str_trimmed(object, "title")?,
            relationship: opt_str(object, "relationship")?.unwrap_or_default(),
            provider_name,
            number_prefix: number_prefix
                .filter(|prefix| !prefix.is_empty())
                .unwrap_or_else(|| "#".to_owned()),
            status: PullRequestStatus::of(state.as_deref(), is_draft),
            state_checked_at: opt_f64(object, "state_checked_at")?,
            provider,
            hash_references,
            request_name: request_name.filter(|name| !name.trim().is_empty()),
        })
    }
}

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SessionPullRequests => "A session's linked pull requests, in the server's display order." {
        pub pull_requests: Vec<SessionPullRequest> => "The pull requests.",
        pub synced: bool => "Whether the server has imported the session's PRs from its host.",
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// What the server's right panel can offer (`GET /v1/info`).
    /// # Errors
    /// The read errors and [`SessionError::MalformedResponse`].
    pub async fn panel_features(&self) -> Result<PanelFeatures, SessionError> {
        let epoch = super::lock(&self.state).epoch;
        let value = self.server_info(super::requests::InfoReadMode::Share).await;
        self.dispatch();
        let features = PanelFeatures::from_value(value?.as_ref())
            .map_err(|detail| SessionError::MalformedResponse { detail })?;
        let mut state = super::lock(&self.state);
        if state.epoch != epoch {
            return Err(SessionError::NotConnected);
        }
        if !features.host_pull_requests {
            state.workspace_pull_requests = super::workspace_pull_requests::PageRoutes::default();
        }
        state.workspace_pull_requests.enabled = features.host_pull_requests;
        Ok(features)
    }

    /// Every pull request linked to `session_id`, from the server (never the host).
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; the read errors; [`SessionError::InvalidPagination`] for a cursor that does not advance; [`SessionError::MalformedResponse`].
    pub async fn session_pull_requests(
        &self,
        session_id: &str,
    ) -> Result<SessionPullRequests, SessionError> {
        dispatched!(self, {
            validate_identifier(session_id)?;
            let path = format!("/v1/sessions/{session_id}/pull-requests");
            let bad = malformed(&path);
            let mut result = SessionPullRequests::default();
            let mut after: Option<String> = None;
            for _ in 0..MAX_PAGES {
                let mut query = vec![("limit", PAGE_LIMIT.to_string())];
                if let Some(cursor) = &after {
                    query.push(("after", cursor.clone()));
                }
                let value = self.get_json(&path, &query).await?;
                let object = as_object(&value, "the list").map_err(&bad)?;
                for row in opt_array(object, "data")
                    .map_err(&bad)?
                    .into_iter()
                    .flatten()
                {
                    result
                        .pull_requests
                        .push(SessionPullRequest::from_value(row).map_err(&bad)?);
                }
                result.synced = opt_bool_or(object, "synced", false).map_err(&bad)?;
                if !opt_bool_or(object, "has_more", false).map_err(&bad)? {
                    return Ok(result);
                }
                let next = opt_str_non_empty(object, "last_id").map_err(&bad)?;
                if next.is_none() || next == after {
                    return Err(SessionError::InvalidPagination);
                }
                after = next;
            }
            Err(SessionError::InvalidPagination)
        })
    }

    /// Unlinks `url` from `session_id` on the server, which answers while the host is offline and passes the unlink on to the host when it is reachable.
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request, and the write errors.
    pub async fn unlink_session_pull_request(
        &self,
        session_id: &str,
        url: &str,
    ) -> Result<(), SessionError> {
        validate_identifier(session_id)?;
        let path = format!("/v1/sessions/{session_id}/pull-requests");
        let query = [("url", url.to_owned())];
        let result = self
            .write(self.prepare("DELETE", &path, &query, None)?)
            .await
            .map(drop);
        self.dispatch();
        result
    }
}
