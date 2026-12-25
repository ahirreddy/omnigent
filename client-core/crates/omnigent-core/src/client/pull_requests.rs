//! The right panel's server reads: stored pull requests and the panel features.

use serde_json::Value;

use super::SessionError;
use super::json::Obj;
use super::requests::{cursor_query, malformed, malformed_detail, session_path};

const PAGE_LIMIT: u32 = 100;
const MAX_PAGES: usize = 20;

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PullRequestStatus {
        Open, Draft, Merged, Closed, Unknown,
    }
}
client_records! {
    [Clone, Copy, Default, PartialEq, Eq, Hash] uniffi pub struct PanelFeatures {
        content_search: bool, pull_requests: bool, ?(false) host_pull_requests: bool,
        ?comment_anchors: bool, ?(false) session_journal: bool, ?(false) agent_browser_devtools: bool,
    }
    [Clone, PartialEq] uniffi pub struct SessionPullRequest {
        url: String, host: String, repository: String, number: u64, title: Option<String>,
        relationship: String, provider_name: Option<String>, ?("#") number_prefix: String,
        ?(true) hash_references: bool, status: PullRequestStatus, state_checked_at: Option<f64>,
        ?provider: String, ?request_name: Option<String>,
    }
    [Clone, Default, PartialEq] uniffi pub struct SessionPullRequests { pull_requests: Vec<SessionPullRequest>, synced: bool }
}
impl_fns! {
    PanelFeatures {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, "/v1/info")?;
            let features = obj.obj("features")?;
            let feature = |name: &str| features.map_or(Ok(false), |m| m.bool(name));
            decode_obj! { obj => Self {
                content_search = feature("workspace_content_search")?, pull_requests: bool("session_pull_requests"),
                host_pull_requests = feature("pull_requests_v2")? && feature("workspace_sidebar_v2")? && feature("workspace_api_server_access")?,
                comment_anchors: bool("comment_anchor_metadata"),
                session_journal = feature("workflows")? && obj.bool("session_journal")?,
                agent_browser_devtools = feature("agent_browser_devtools")?,
            }}
        };
    }
    PullRequestStatus {
        #[must_use] pub fn of(state: Option<&str>, is_draft: bool) -> Self => match state.map(str::to_ascii_uppercase).as_deref() {
            Some("OPEN") if is_draft => Self::Draft, Some("OPEN") => Self::Open,
            Some("MERGED") => Self::Merged, Some("CLOSED") => Self::Closed, _ => Self::Unknown,
        };
    }
    SessionPullRequest {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, "pull request")?;
            let (number, state, is_draft) = (obj.req_u64("number")?, obj.str("state")?, obj.bool("is_draft")?);
            let display = obj.obj("provider_display")?;
            let display_str = |key| display.map_or(Ok(None), |d| d.str(key));
            let (provider_name, number_prefix) = (display_str("display_name")?, display_str("number_prefix")?);
            let provider = obj.str("provider")?.unwrap_or_else(|| "github".to_owned());
            let hash_references = provider == "github"
                || (number_prefix.as_deref() == Some("#") && display.and_then(|d| d.get("id")).and_then(Value::as_str) == Some(&provider));
            decode_obj! { obj => Self {
                url: req_str, host: str_or, repository: req_str, = number, title: trimmed,
                relationship: str_or, = provider_name,
                number_prefix = number_prefix.filter(|p| !p.is_empty()).unwrap_or_else(|| "#".to_owned()),
                status = PullRequestStatus::of(state.as_deref(), is_draft), state_checked_at: opt_f64,
                = provider, = hash_references, request_name = display_str("request_name")?.filter(|n| !n.trim().is_empty()),
            }}
        };
    }
}
client_methods! {
    pub async fn panel_features(&self) -> PanelFeatures => {
        let epoch = super::lock(&self.state).epoch;
        let value = dispatch!(self, self.server_info(super::requests::InfoReadMode::Share).await)?;
        let features = PanelFeatures::from_value(value.as_ref()).map_err(malformed_detail)?;
        let mut state = super::lock(&self.state);
        if state.epoch != epoch { return Err(SessionError::NotConnected); }
        if !features.host_pull_requests { state.workspace_pull_requests = super::workspace_pull_requests::PageRoutes::default(); }
        state.workspace_pull_requests.enabled = features.host_pull_requests;
        Ok(features)
    };
    pub dispatched session_pull_requests(&self, session_id: &str) -> SessionPullRequests => {
        let path = session_path(session_id, "/pull-requests")?;
        let bad = malformed(&path);
        let (mut result, mut after) = (SessionPullRequests::default(), None::<String>);
        for _ in 0..MAX_PAGES {
            let value = self.get_json(&path, &cursor_query(PAGE_LIMIT, after.as_deref())).await?;
            let obj = Obj::of(&value, "the list").map_err(&bad)?;
            result.pull_requests.extend(obj.list("data", SessionPullRequest::from_value).map_err(&bad)?);
            result.synced = obj.bool("synced").map_err(&bad)?;
            if !obj.bool("has_more").map_err(&bad)? { return Ok(result); }
            let next = obj.non_empty("last_id").map_err(&bad)?;
            if next.is_none() || next == after { return Err(SessionError::InvalidPagination); }
            after = next;
        }
        Err(SessionError::InvalidPagination)
    };
    pub async fn unlink_session_pull_request(&self, session_id: &str, url: &str) -> () => {
        let path = session_path(session_id, "/pull-requests")?;
        dispatch!(self, self.write(self.prepare("DELETE", &path, &[("url", url.to_owned())], None)?).await.map(drop))
    };
}
