//! One pull request's live detail, read from the session's host through the server.

use serde_json::Value;

use super::SessionError;
use super::json::Obj;
use super::pull_requests::{PullRequestStatus, SessionPullRequest};
use super::requests::{malformed, malformed_detail, rejected, rejection_message, session_path};

pub const HOST_OFFLINE: &str =
    "The session's host is offline. Send a message to reconnect it, then refresh.";
pub const PULL_REQUEST_LIST_POLL_MS: u64 = 30_000;
pub const HOST_OFFLINE_RETRIES: u32 = 12;
const HOST_OFFLINE_MAX_DELAY_MS: u64 = 15_000;

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PullRequestCondition {
        Conflict, ChecksFailing, Ready, ChecksRunning, Open, Draft, Unknown, Merged, Closed,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PullRequestAvailability {
        Ready, NoPullRequest, NotAGitRepository, HostOutdated,
        UnsupportedRemote { remote_host: Option<String> }, NoCli { cli: String },
        RepositoryUnresolved { hint: Option<String> }, Unavailable,
    }
}
client_records! {
    uniffi pub struct PullRequestDetail {
        number: u64, title: String, url: String, status: PullRequestStatus, condition: PullRequestCondition,
    }
    [Clone, PartialEq] uniffi pub struct PullRequestInfo {
        availability: PullRequestAvailability, linked: Vec<SessionPullRequest>,
        pull_request: Option<PullRequestDetail>, ?workspace_host: Option<String>,
    }
}
impl_fns! {
    PullRequestCondition {
        #[must_use] pub const fn priority(self) -> u8 => match self {
            Self::Conflict => 0, Self::ChecksFailing => 1, Self::Ready => 2, Self::ChecksRunning => 3,
            Self::Open => 4, Self::Draft => 5, Self::Unknown => 6, Self::Merged => 7, Self::Closed => 8,
        };
        #[must_use] pub const fn of_stored(status: PullRequestStatus) -> Self => match status {
            PullRequestStatus::Open => Self::Open, PullRequestStatus::Draft => Self::Draft,
            PullRequestStatus::Merged => Self::Merged, PullRequestStatus::Closed => Self::Closed,
            PullRequestStatus::Unknown => Self::Unknown,
        };
    }
    PullRequestDetail {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, "pr")?;
            let status = PullRequestStatus::of(obj.str("state")?.as_deref(), obj.bool("is_draft")?);
            let checks = obj.obj("checks")?;
            let (failing, pending, partial) = match checks {
                Some(c) => (c.u64("failing")?, c.u64("pending")?, c.bool("partial")?),
                None => (0, 0, false),
            };
            let checks_supported = obj.bool_or("checks_supported", true)?;
            let merge_state = obj.str("merge_state_status")?;
            let condition = condition(status, merge_state.as_deref(), failing, pending, partial, checks_supported);
            decode_obj! { obj => Self {
                number: req_u64, title: str_or, url: req_str, = status, = condition,
            }}
        };
    }
    PullRequestInfo {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, "session.github.info")?;
            let pull_request = obj.obj("pr")?.and_then(|_| obj.get("pr")).map(PullRequestDetail::from_value).transpose()?;
            let warnings = obj.strs("warnings")?;
            let linked = obj.list("prs", SessionPullRequest::from_value)?;
            decode_obj! { obj => Self {
                availability = availability(obj, pull_request.as_ref(), !warnings.is_empty())?,
                = linked, = pull_request, workspace_host: nested("workspace_repo", "host"),
            }}
        };
        #[must_use] pub fn not_found(message: &str) -> Self => {
            let lowered = message.to_ascii_lowercase();
            let outdated = lowered.contains("resource") && lowered.contains("github") && lowered.contains("not found");
            Self {
                availability: if outdated { PullRequestAvailability::HostOutdated } else { PullRequestAvailability::Unavailable },
                linked: Vec::new(), pull_request: None, workspace_host: None,
            }
        };
    }
}
fns! {
    #[must_use]
    #[cfg_attr(feature = "uniffi", uniffi::export(name = "pull_request_linked_poll_ms"))]
    pub fn linked_poll_ms(statuses: &[PullRequestStatus]) -> Option<u64> =>
        statuses.iter().any(|s| !matches!(s, PullRequestStatus::Merged | PullRequestStatus::Closed)).then_some(PULL_REQUEST_LIST_POLL_MS);
    #[must_use]
    #[cfg_attr(feature = "uniffi", uniffi::export(name = "pull_request_host_offline_retry_ms"))]
    pub fn host_offline_retry_delay_ms(attempt: u32) -> Option<u64> =>
        (attempt <= HOST_OFFLINE_RETRIES).then(|| 1_000_u64.checked_shl(attempt).unwrap_or(u64::MAX).min(HOST_OFFLINE_MAX_DELAY_MS));
    fn condition(
        status: PullRequestStatus, merge_state_status: Option<&str>, failing: u64, pending: u64,
        partial: bool, checks_supported: bool,
    ) -> PullRequestCondition => {
        match status {
            PullRequestStatus::Merged => return PullRequestCondition::Merged,
            PullRequestStatus::Closed => return PullRequestCondition::Closed,
            PullRequestStatus::Unknown => return PullRequestCondition::Unknown,
            PullRequestStatus::Open | PullRequestStatus::Draft => {}
        }
        let merge_state = merge_state_status.map(str::to_ascii_uppercase);
        if merge_state.as_deref() == Some("DIRTY") { PullRequestCondition::Conflict }
        else if failing > 0 { PullRequestCondition::ChecksFailing }
        else if status == PullRequestStatus::Draft { PullRequestCondition::Draft }
        else if pending > 0 { PullRequestCondition::ChecksRunning }
        else if merge_state.as_deref() == Some("CLEAN") && !partial && checks_supported { PullRequestCondition::Ready }
        else { PullRequestCondition::Open }
    };
    fn is_authenticated(obj: Obj<'_>, auth: Option<Obj<'_>>) -> Result<bool, String> => match auth {
        Some(auth) => auth.bool("authenticated"),
        None => Ok(obj.opt_bool("authenticated")? != Some(false) && obj.opt_bool("gh_available")? != Some(false)),
    };
    fn availability(obj: Obj<'_>, pull_request: Option<&PullRequestDetail>, warnings: bool) -> Result<PullRequestAvailability, String> => {
        if !obj.bool("available")? {
            return Ok(match obj.str("reason")?.as_deref() {
                Some("not_a_git_repo") => PullRequestAvailability::NotAGitRepository,
                Some("host_outdated") => PullRequestAvailability::HostOutdated,
                Some("unsupported_remote") => PullRequestAvailability::UnsupportedRemote { remote_host: obj.str("remote_host")? },
                _ => PullRequestAvailability::Unavailable,
            });
        }
        let auth = obj.obj("auth")?;
        let authenticated = is_authenticated(obj, auth)?;
        let cli = match auth.map(|a| a.obj("cli")).transpose()?.flatten() {
            Some(cli) => Some((cli.str_or("name")?, cli.bool_or("available", true)?)),
            None => obj.opt_bool("gh_available")?.map(|ok| ("gh".to_owned(), ok)),
        };
        if let Some((name, false)) = cli && !authenticated { return Ok(PullRequestAvailability::NoCli { cli: name }); }
        if !authenticated || obj.nested("repo", "name_with_owner")?.is_none() {
            return Ok(PullRequestAvailability::RepositoryUnresolved { hint: auth.map(|a| a.str("hint")).transpose()?.flatten() });
        }
        Ok(match pull_request {
            Some(_) => PullRequestAvailability::Ready,
            None if warnings => PullRequestAvailability::Unavailable,
            None => PullRequestAvailability::NoPullRequest,
        })
    };
    fn pr_query(pr_url: Option<&str>) -> Vec<(&'static str, String)> =>
        pr_url.map(|url| vec![("pr_url", url.to_owned())]).unwrap_or_default();
}
client_methods! {
    async fn host_resource_read(&self, path: &str, query: &[(&str, String)]) -> Value => {
        if let Some(value) = self.read_host_pull_request_resource(path, query).await? { return Ok(value); }
        let prepared = self.prepare("GET", path, query, None)?;
        let response = self.send_checked(prepared, None).await?;
        let body: Option<Value> = serde_json::from_slice(&response.body).ok();
        match response.status {
            200 | 202 => body.ok_or_else(|| malformed_detail(format!("{path}: the body is not JSON"))),
            status @ 300..=399 => Err(SessionError::RedirectNotAllowed { status }),
            403 => Err(SessionError::Forbidden),
            503 if body.as_ref().and_then(|b| b.pointer("/error/code")).and_then(Value::as_str) == Some("runner_unavailable") =>
                Err(SessionError::HostOffline { message: HOST_OFFLINE.to_owned() }),
            status if (400..=499).contains(&status) || body.is_some() => Err(rejected(status, rejection_message(&response.body, status))),
            status => Err(SessionError::HttpStatus { status }),
        }
    };
    pub async fn pull_request_info(&self, session_id: &str, pr_url: Option<&str>) -> PullRequestInfo => {
        let path = session_path(session_id, "/resources/github")?;
        dispatch!(self, match self.host_resource_read(&path, &pr_query(pr_url)).await {
            Ok(value) => PullRequestInfo::from_value(&value).map_err(malformed(&path)),
            Err(SessionError::Rejected { status: 404, message }) => Ok(PullRequestInfo::not_found(&message)),
            Err(error) => Err(error),
        })
    };
}
