//! The right panel's server reads: stored pull requests and the panel features.

use serde_json::Value;

use super::json::Obj;
use super::requests::{cursor_query, malformed, malformed_detail, session_path};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

const PAGE_LIMIT: u32 = 100;
const MAX_PAGES: usize = 20;

pub_structs! {
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PanelFeatures => "Right-panel features advertised by `GET /v1/info`." {
        pub content_search: bool, pub pull_requests: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub host_pull_requests: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub comment_anchors: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub session_journal: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub agent_browser_devtools: bool,
    }
}

impl PanelFeatures {
    /// Decodes the panel fields of a `/v1/info` body.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let obj = Obj::of(value, "/v1/info")?;
        let features = obj.obj("features")?;
        let feature = |name: &str| features.map_or(Ok(false), |map| map.bool(name));
        decode_obj! { obj => Self {
            content_search = feature("workspace_content_search")?,
            pull_requests: bool("session_pull_requests"),
            host_pull_requests = feature("pull_requests_v2")? && feature("workspace_sidebar_v2")? && feature("workspace_api_server_access")?,
            comment_anchors: bool("comment_anchor_metadata"),
            session_journal = feature("workflows")? && obj.bool("session_journal")?,
            agent_browser_devtools = feature("agent_browser_devtools")?,
        }}
    }
}

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PullRequestStatus => "Linked PR status." {
        Open, Draft, Merged, Closed, Unknown,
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
    #[derive(Debug, Clone, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SessionPullRequest => "A pull request linked to a session." {
        pub url: String, pub host: String, pub repository: String, pub number: u64,
        pub title: Option<String>, pub relationship: String, pub provider_name: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default = "#"))] pub number_prefix: String,
        #[cfg_attr(feature = "uniffi", uniffi(default = true))] pub hash_references: bool,
        pub status: PullRequestStatus, pub state_checked_at: Option<f64>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub provider: String,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub request_name: Option<String>,
    }
}

impl SessionPullRequest {
    /// Decodes one row of the list.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let obj = Obj::of(value, "pull request")?;
        let number = obj.req_u64("number")?;
        let state = obj.str("state")?;
        let is_draft = obj.bool("is_draft")?;
        let display = obj.obj("provider_display")?;
        let display_str = |key| display.map_or(Ok(None), |d| d.str(key));
        let provider_name = display_str("display_name")?;
        let number_prefix = display_str("number_prefix")?;
        let provider = obj.str("provider")?.unwrap_or_else(|| "github".to_owned());
        let hash_references = provider == "github"
            || (number_prefix.as_deref() == Some("#")
                && display.and_then(|d| d.get("id")).and_then(Value::as_str) == Some(&provider));
        decode_obj! { obj => Self {
            url: req_str, host: str_or, repository: req_str, = number, title: trimmed,
            relationship: str_or, = provider_name,
            number_prefix = number_prefix.filter(|p| !p.is_empty()).unwrap_or_else(|| "#".to_owned()),
            status = PullRequestStatus::of(state.as_deref(), is_draft), state_checked_at: opt_f64,
            = provider, = hash_references,
            request_name = display_str("request_name")?.filter(|n| !n.trim().is_empty()),
        }}
    }
}

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SessionPullRequests => "A session's linked pull requests." {
        pub pull_requests: Vec<SessionPullRequest>, pub synced: bool,
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// What the server's right panel can offer (`GET /v1/info`).
    pub async fn panel_features(&self) -> Result<PanelFeatures, SessionError> {
        let epoch = super::lock(&self.state).epoch;
        let value = dispatch!(
            self,
            self.server_info(super::requests::InfoReadMode::Share).await
        )?;
        let features = PanelFeatures::from_value(value.as_ref()).map_err(malformed_detail)?;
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
    pub async fn session_pull_requests(
        &self,
        session_id: &str,
    ) -> Result<SessionPullRequests, SessionError> {
        dispatched!(self, {
            let path = session_path(session_id, "/pull-requests")?;
            let bad = malformed(&path);
            let mut result = SessionPullRequests::default();
            let mut after: Option<String> = None;
            for _ in 0..MAX_PAGES {
                let value = self
                    .get_json(&path, &cursor_query(PAGE_LIMIT, after.as_deref()))
                    .await?;
                let obj = Obj::of(&value, "the list").map_err(&bad)?;
                result.pull_requests.extend(
                    obj.list("data", SessionPullRequest::from_value)
                        .map_err(&bad)?,
                );
                result.synced = obj.bool("synced").map_err(&bad)?;
                if !obj.bool("has_more").map_err(&bad)? {
                    return Ok(result);
                }
                let next = obj.non_empty("last_id").map_err(&bad)?;
                if next.is_none() || next == after {
                    return Err(SessionError::InvalidPagination);
                }
                after = next;
            }
            Err(SessionError::InvalidPagination)
        })
    }

    /// Unlinks `url` from `session_id` on the server, which answers while the host is offline and passes the unlink on to the host when it is reachable.
    pub async fn unlink_session_pull_request(
        &self,
        session_id: &str,
        url: &str,
    ) -> Result<(), SessionError> {
        let path = session_path(session_id, "/pull-requests")?;
        dispatch!(
            self,
            self.write(self.prepare("DELETE", &path, &[("url", url.to_owned())], None)?)
                .await
                .map(drop)
        )
    }
}
