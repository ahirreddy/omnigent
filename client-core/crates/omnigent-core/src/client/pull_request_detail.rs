//! One pull request's live detail, read from the session's host through the server.

use serde_json::{Map, Value};

use super::SessionError;
use super::json::Obj;
use super::pull_requests::{PullRequestStatus, SessionPullRequest};
use super::requests::{malformed, malformed_detail, rejected, rejection_message, session_path};
use crate::macros::str_table;

#[path = "pull_request_changes.rs"]
pub mod changes;
#[path = "pull_request_polling.rs"]
pub mod polling;
#[path = "pull_request_reviews.rs"]
pub mod reviews;

use polling::PullRequestPolling;

pub const HOST_OFFLINE: &str =
    "The session's host is offline. Send a message to reconnect it, then refresh.";

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PullRequestCondition {
        Conflict, ChecksFailing, Ready, ChecksRunning, Open, Draft, Unknown, Merged, Closed,
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum CheckBucket {
        Passing, Failing, Pending, Cancelled, Skipped,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum TimelineEventKind {
        Commit, ForcePush { previous_sha: Option<String> },
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ReviewerKind { User, Team }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ReviewState {
        Pending, Approved, Commented, ChangesRequested, Dismissed,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PullRequestAvailability {
        Ready, NoPullRequest, NotAGitRepository, HostOutdated,
        UnsupportedRemote { remote_host: Option<String> }, NoCli { cli: String },
        RepositoryUnresolved { hint: Option<String> }, Unavailable,
    }
}
client_records! {
    uniffi pub struct CheckRun { name: String, bucket: CheckBucket, url: Option<String> }
    [Clone, Default, PartialEq, Eq, Hash] uniffi pub struct PullRequestChecks {
        passing: u64, failing: u64, pending: u64, cancelled: u64, skipped: u64, total: u64,
        partial: bool, runs: Vec<CheckRun>,
    }
    uniffi pub struct PullRequestComment {
        ?publication: Option<super::pull_request_publication::CommentPublication>,
        author: Option<String>, body: String, created_at: Option<String>, url: Option<String>,
    }
    uniffi pub struct PullRequestTimelineEvent {
        id: String, kind: TimelineEventKind, author: Option<String>, created_at: Option<String>,
        url: Option<String>, sha: Option<String>, message: Option<String>,
    }
    uniffi pub struct PullRequestReviewer { login: String, kind: ReviewerKind, state: ReviewState }
    uniffi pub struct PullRequestLabel { name: String, color: Option<String>, description: Option<String> }
    [Clone, PartialEq, Eq] pub struct AutoMerge { merge_method: Option<String>, enabled_by: Option<String> }
    [Clone, PartialEq, Eq] pub struct PullRequestDetail {
        number: u64, title: String, url: String, status: PullRequestStatus, condition: PullRequestCondition,
        author: Option<String>, base_ref: Option<String>, head_ref: Option<String>,
        head_sha: Option<String>, base_sha: Option<String>, head_repository_url: Option<String>,
        body: Option<String>, checks: PullRequestChecks, checks_supported: bool,
        comments: Vec<PullRequestComment>, comments_partial: bool,
        timeline_events: Vec<PullRequestTimelineEvent>, timeline_partial: bool,
        reviewers: Option<Vec<PullRequestReviewer>>, labels: Option<Vec<PullRequestLabel>>,
        merge_state_status: Option<String>, reports_merge_state: bool, auto_merge: Option<AutoMerge>,
    }
    [Clone, Copy, Default, PartialEq, Eq, Hash] uniffi pub struct PullRequestCapabilities {
        label_editing: bool, merging: bool, comment_posting: bool, reviewer_editing: bool,
        details_editing: bool, attachment_uploads: bool, review_threads: bool,
        review_thread_replies: bool, review_thread_creation: bool, commit_history: bool,
        line_counts: bool, linked_pr_diff: bool, account_switching: bool,
        base_remote_selection: bool, merge_as_account: bool,
    }
    uniffi pub struct PullRequestBaseRemote { name: String, repository: String, selected: bool }
    uniffi pub struct PullRequestAccount { login: String, active: bool, ?state: Option<String> }
    [Clone, PartialEq] pub struct PullRequestInfo {
        availability: PullRequestAvailability, provider: Option<String>, provider_name: Option<String>,
        number_prefix: String, branch: Option<String>, repository: Option<String>, base_ref: Option<String>,
        selected_url: Option<String>, tracking_available: bool, linked: Vec<SessionPullRequest>,
        warnings: Vec<String>, capabilities: PullRequestCapabilities, pull_request: Option<PullRequestDetail>,
        polling: PullRequestPolling, accounts: Vec<PullRequestAccount>, selected_account: Option<String>,
        base_remotes: Vec<PullRequestBaseRemote>, request_name: Option<String>, workspace_host: Option<String>,
    }
    [Clone, Default, PartialEq, Eq, Hash] uniffi pub struct PullRequestPatch {
        patch: String, unavailable: Option<String>, ?head_sha: Option<String>, ?base_sha: Option<String>,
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
    PullRequestCapabilities {
        fn decode(obj: Option<Obj<'_>>) -> Result<Self, String> => {
            let Some(caps) = obj else {
                return Ok(Self { line_counts: true, linked_pr_diff: true, account_switching: true, base_remote_selection: true, ..Self::default() });
            };
            decode_obj! { caps => Self {
                label_editing: bool, merging: bool, comment_posting: bool, reviewer_editing: bool,
                details_editing: bool, attachment_uploads: bool, review_threads: bool,
                review_thread_replies: bool, review_thread_creation: bool, commit_history: bool,
                line_counts: bool, linked_pr_diff: bool, account_switching: bool,
                base_remote_selection: bool, merge_as_account: bool,
            }}
        };
    }
    PullRequestDetail {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, "pr")?;
            let auto_merge = obj.obj("auto_merge")?.map(|a| -> Result<AutoMerge, String> {
                Ok(AutoMerge { merge_method: a.str("merge_method")?, enabled_by: a.str("enabled_by")? })
            }).transpose()?;
            let mut detail = decode_obj! { obj => Self {
                number: req_u64, title: str_or, url: req_str,
                status = PullRequestStatus::of(obj.str("state")?.as_deref(), obj.bool("is_draft")?),
                condition = PullRequestCondition::Unknown, author: str, base_ref: str, head_ref: str,
                head_sha: str, base_sha: str, head_repository_url: str, body: trimmed,
                checks = decode_checks(obj.obj("checks")?)?,
                checks_supported: bool_or("checks_supported", true),
                comments: map_objs("comments", |c| decode_comment(c.0)), comments_partial: bool,
                timeline_events = decode_timeline(obj)?, timeline_partial: bool,
                reviewers = obj.has("reviewers").then(|| decode_reviewers(obj.0, "reviewers")).transpose()?,
                labels = obj.has("labels").then(|| decode_labels(obj.0, "labels")).transpose()?,
                merge_state_status: str, reports_merge_state = obj.has("merge_state_status"), = auto_merge,
            }}?;
            detail.condition = condition(&detail);
            Ok(detail)
        };
    }
    PullRequestInfo {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, "session.github.info")?;
            let pull_request = obj.obj("pr")?.and_then(|_| obj.get("pr")).map(PullRequestDetail::from_value).transpose()?;
            let warnings = obj.strs("warnings")?;
            let offered = obj.obj("capabilities")?;
            let capabilities = PullRequestCapabilities::decode(offered)?;
            let base_remotes = if offered.is_some() && capabilities.base_remote_selection && obj.opt_bool("owner_only_changes")? != Some(true) {
                obj.map_objs("workspace_base_remotes", |r| decode_obj! { r => PullRequestBaseRemote { name: req_str, repository: req_str, selected: bool } })?
            } else { Vec::new() };
            let mut all_warnings = warnings.clone();
            all_warnings.extend(obj.strs("discovery_warnings")?);
            let linked = obj.list("prs", SessionPullRequest::from_value)?;
            let provider = if obj.has("provider") { obj.str("provider")? } else { Some("github".to_owned()) };
            decode_obj! { obj => Self {
                availability = availability(obj, pull_request.as_ref(), !warnings.is_empty())?,
                = provider, provider_name: nested("provider_display", "display_name"),
                number_prefix = obj.nested("provider_display", "number_prefix")?.unwrap_or_else(|| "#".to_owned()),
                branch: str, workspace_host: nested("workspace_repo", "host"),
                repository: nested("repo", "name_with_owner"), base_ref: str,
                selected_url = obj.str("selected_pr_url")?.or_else(|| pull_request.as_ref().map(|pr| pr.url.clone())),
                tracking_available: bool, polling = PullRequestPolling::of(obj.0, pull_request.as_ref(), &linked)?,
                = linked, warnings = all_warnings, = capabilities, = pull_request,
                accounts = decode_accounts(obj)?, = base_remotes, selected_account = selected_account(obj)?,
                request_name = obj.nested("provider_display", "request_name")?.filter(|n| !n.trim().is_empty()),
            }}
        };
        #[must_use] pub fn not_found(message: &str) -> Self => {
            let lowered = message.to_ascii_lowercase();
            let outdated = lowered.contains("resource") && lowered.contains("github") && lowered.contains("not found");
            Self {
                availability: if outdated { PullRequestAvailability::HostOutdated } else { PullRequestAvailability::Unavailable },
                provider: None, provider_name: None, number_prefix: "#".to_owned(), branch: None,
                repository: None, workspace_host: None, base_ref: None, selected_url: None,
                tracking_available: false, linked: Vec::new(), warnings: Vec::new(),
                capabilities: PullRequestCapabilities::default(), pull_request: None,
                polling: PullRequestPolling::WITHOUT_INFO, accounts: Vec::new(), base_remotes: Vec::new(),
                selected_account: None, request_name: None,
            }
        };
    }
}
fns! {
    pub(super) fn reviewer_kind(value: Option<&str>) -> ReviewerKind => if value == Some("team") { ReviewerKind::Team } else { ReviewerKind::User };
    fn review_state(value: Option<&str>) -> ReviewState => str_table! { value.unwrap_or_default();
        "APPROVED" => ReviewState::Approved, "COMMENTED" => ReviewState::Commented,
        "CHANGES_REQUESTED" => ReviewState::ChangesRequested, "DISMISSED" => ReviewState::Dismissed,
    }.unwrap_or(ReviewState::Pending);
    fn check_bucket(value: &str) -> Option<CheckBucket> => str_table! { value;
        "passing" => CheckBucket::Passing, "failing" => CheckBucket::Failing,
        "pending" => CheckBucket::Pending, "cancelled" => CheckBucket::Cancelled, "skipped" => CheckBucket::Skipped,
    };
    fn decode_checks(obj: Option<Obj<'_>>) -> Result<PullRequestChecks, String> => {
        let Some(obj) = obj else { return Ok(PullRequestChecks::default()); };
        let mut runs = Vec::new();
        for run in obj.map_objs("runs", Ok)? {
            if let Some(bucket) = run.str("bucket")?.as_deref().and_then(check_bucket) {
                runs.push(CheckRun { name: run.str_or("name")?, bucket, url: run.str("url")? });
            }
        }
        decode_obj! { obj => PullRequestChecks {
            passing: u64, failing: u64, pending: u64, cancelled: u64, skipped: u64, total: u64, partial: bool, = runs,
        }}
    };
    pub fn decode_labels(object: &Map<String, Value>, key: &str) -> Result<Vec<PullRequestLabel>, String> =>
        Obj(object).map_objs(key, |l| decode_obj! { l => PullRequestLabel { name: req_str, color: str, description: str } });
    pub fn decode_reviewers(object: &Map<String, Value>, key: &str) -> Result<Vec<PullRequestReviewer>, String> =>
        Obj(object).map_objs(key, |r| decode_obj! { r => PullRequestReviewer {
            login: req_str, kind = reviewer_kind(r.str("kind")?.as_deref()), state = review_state(r.str("state")?.as_deref()),
        }});
    pub fn decode_comment(comment: &Map<String, Value>) -> Result<PullRequestComment, String> => {
        let obj = Obj(comment);
        decode_obj! { obj => PullRequestComment {
            publication = super::pull_request_publication::CommentPublication::read(comment),
            author: str, body: str_or, created_at: str, url: str,
        }}
    };
    fn decode_timeline(obj: Obj<'_>) -> Result<Vec<PullRequestTimelineEvent>, String> => {
        let mut events = Vec::new();
        for event in obj.map_objs("timeline_events", Ok)? {
            let kind = match event.str("kind")?.as_deref() {
                Some("commit") => TimelineEventKind::Commit,
                Some("force_push") => TimelineEventKind::ForcePush { previous_sha: event.str("previous_sha")? },
                _ => continue,
            };
            events.push(decode_obj! { event => PullRequestTimelineEvent {
                id: req_str, = kind, author: str, created_at: str, url: str, sha: str, message: str,
            }}?);
        }
        Ok(events)
    };
    fn condition(detail: &PullRequestDetail) -> PullRequestCondition => {
        match detail.status {
            PullRequestStatus::Merged => return PullRequestCondition::Merged,
            PullRequestStatus::Closed => return PullRequestCondition::Closed,
            PullRequestStatus::Unknown => return PullRequestCondition::Unknown,
            PullRequestStatus::Open | PullRequestStatus::Draft => {}
        }
        let merge_state = detail.merge_state_status.as_deref().map(str::to_ascii_uppercase);
        if merge_state.as_deref() == Some("DIRTY") { PullRequestCondition::Conflict }
        else if detail.checks.failing > 0 { PullRequestCondition::ChecksFailing }
        else if detail.status == PullRequestStatus::Draft { PullRequestCondition::Draft }
        else if detail.checks.pending > 0 { PullRequestCondition::ChecksRunning }
        else if merge_state.as_deref() == Some("CLEAN") && !detail.checks.partial && detail.checks_supported { PullRequestCondition::Ready }
        else { PullRequestCondition::Open }
    };
    pub(super) fn is_authenticated(obj: Obj<'_>, auth: Option<Obj<'_>>) -> Result<bool, String> => match auth {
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
    fn decode_accounts(obj: Obj<'_>) -> Result<Vec<PullRequestAccount>, String> =>
        obj.obj("auth")?.filter(|a| a.has("accounts")).unwrap_or(obj)
            .map_objs("accounts", |a| decode_obj! { a => PullRequestAccount { login: req_str, active: bool, state: str } });
    fn selected_account(obj: Obj<'_>) -> Result<Option<String>, String> =>
        Ok(match obj.nested("auth", "selected_account")? {
            Some(login) => Some(login), None => obj.str("selected_account")?,
        }.filter(|l| !l.is_empty()));
    pub(super) fn github_resource(session_id: &str, resource: &str) -> Result<String, SessionError> =>
        session_path(session_id, &format!("/resources/github/{resource}"));
    pub(super) fn pr_query(pr_url: Option<&str>) -> Vec<(&'static str, String)> =>
        pr_url.map(|url| vec![("pr_url", url.to_owned())]).unwrap_or_default();
    fn decode_patch(value: &Value) -> Result<PullRequestPatch, String> => {
        let obj = Obj::of(value, "session.github.pr_diff")?;
        let unavailable = obj.str("unavailable_reason")?.map(|reason| -> Result<String, String> {
            Ok(obj.str("message")?.unwrap_or_else(|| if reason == "pr_outside_workspace" {
                "The diff is unavailable for a pull request outside this workspace's repository."
            } else {
                "The diff is unavailable. Refresh, or open the pull request on its provider."
            }.to_owned()))
        }).transpose()?;
        decode_obj! { obj => PullRequestPatch { patch: str_or, = unavailable, head_sha: str, base_sha: str } }
    };
}
client_methods! {
    pub(super) async fn host_resource_read(&self, path: &str, query: &[(&str, String)]) -> Value =>
        self.host_resource_read_at(path, &[], query).await;
    pub(super) async fn host_resource_read_at(&self, path: &str, segments: &[&str], query: &[(&str, String)]) -> Value => {
        if let Some(value) = self.read_host_pull_request_resource(path, segments, query).await? { return Ok(value); }
        let mut prepared = self.prepare("GET", path, query, None)?;
        if !segments.is_empty() { prepared.request.url = changes::append_segments(&prepared.request.url, segments)?; }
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

#[cfg(test)]
#[path = "pull_request_changes_tests.rs"]
mod changes_tests;
#[cfg(test)]
#[path = "pull_request_polling_tests.rs"]
mod polling_tests;
#[cfg(test)]
#[path = "pull_request_reviews_tests.rs"]
mod reviews_tests;
#[cfg(test)]
#[path = "pull_request_text_tests.rs"]
mod text_tests;
