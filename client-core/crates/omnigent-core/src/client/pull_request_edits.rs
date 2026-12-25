//! Changes to a session's pull requests, which the server forwards to the session's host.
use super::custom_agents::Part;
use super::json::Obj;
use super::pull_request_detail::{
    PullRequestComment, PullRequestInfo, PullRequestLabel, PullRequestReviewer, ReviewerKind,
    decode_comment, decode_labels, decode_reviewers, github_resource, pr_query, reviewer_kind,
};
use super::requests::{acknowledgement, invalid_input, malformed, rejected, uncertain};
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;
use crate::macros::enum_table;
use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use serde_json::{Value, json};
pub const MAX_IMAGE_ATTACHMENT_BYTES: u64 = 10 * 1024 * 1024;
pub const MAX_VIDEO_ATTACHMENT_BYTES: u64 = 70 * 1024 * 1024;
pub const MERGE_AS_UNSUPPORTED: &str = "This Omnigent server or host can\u{2019}t merge as a chosen account. Update them, or merge on GitHub.";
client_records! {
    uniffi pub struct PullRequestText { title: String, body: Option<String> }
    [Clone, PartialEq, Eq] pub struct PullRequestAttachment { url: String, name: String, content_type: String }
    [Clone, Default, PartialEq, Eq, Hash] uniffi pub struct MergeOptions { methods: Vec<MergeMethod>, default_method: Option<MergeMethod> }
    uniffi pub struct ReviewCandidate { login: String, kind: ReviewerKind, name: Option<String> }
    uniffi pub struct ReviewerTarget { login: String, kind: ReviewerKind }
}
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Capped<Item> {
    pub items: Vec<Item>,
    pub has_more: bool,
}
client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum MergeMethod {
        Merge, Squash, Rebase,
    }
}
enum_table! {
    impl MergeMethod;
    #[must_use] pub const fn wire;
    fn parse;
    { Merge => "merge", Squash => "squash", Rebase => "rebase", }
}
impl_fns! {
    PullRequestAttachment {
        #[must_use] pub fn markdown(&self, file_name: &str) -> String => {
            if self.content_type.starts_with("video/") { return self.url.clone(); }
            let stem = file_name.rsplit_once('.').map_or(file_name, |(s, _)| s).replace(['[', ']'], "");
            format!("![{}]({})", if stem.is_empty() { "image" } else { &stem }, self.url)
        };
    }
}
fns! {
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export(name = "pull_request_attachment_problem"))]
    pub fn attachment_problem(file_name: &str, content_type: &str, size: u64) -> Option<String> => {
        let name = if file_name.is_empty() { "the file" } else { file_name };
        let video = content_type.starts_with("video/");
        if !video && !content_type.starts_with("image/") { return Some("Only images and videos can be attached.".to_owned()); }
        let (limit, what) = if video { (MAX_VIDEO_ATTACHMENT_BYTES, "a video") } else { (MAX_IMAGE_ATTACHMENT_BYTES, "an image") };
        (size > limit).then(|| format!("Couldn\u{2019}t attach {name}: {what} can be at most {} MB.", limit / (1024 * 1024)))
    };
    fn merge_as_unsupported(status: u16, message: &str) -> bool =>
        (status == 404 && message == "Not Found") || message.starts_with("unknown fs write op");
    fn targets(reviewers: &[ReviewerTarget]) -> Value => Value::Array(reviewers.iter().map(|r| json!({
        "login": r.login, "kind": match r.kind { ReviewerKind::User => "user", ReviewerKind::Team => "team" },
    })).collect());
    pub(super) fn decode_candidates(value: &Value) -> Result<Capped<ReviewCandidate>, String> => {
        let obj = Obj::of(value, "list")?;
        let items = obj.map_objs("data", |c| Ok(ReviewCandidate { login: c.req_str("login")?, kind: reviewer_kind(c.str("kind")?.as_deref()), name: c.str("name")? }))?;
        Ok(Capped { items, has_more: obj.bool("has_more")? })
    };
}
impl<T: HttpTransport> ClientCore<T> {
    async fn pr_read<R>(
        &self,
        session_id: &str,
        resource: &str,
        pr_url: &str,
        decode: impl FnOnce(&Value) -> Result<R, String>,
    ) -> Result<R, SessionError> {
        let path = github_resource(session_id, resource)?;
        dispatch!(
            self,
            self.host_resource_read(&path, &pr_query(Some(pr_url)))
                .await
                .and_then(|v| decode(&v).map_err(malformed(&path)))
        )
    }
    async fn pr_write<R>(
        &self,
        session_id: &str,
        resource: &str,
        body: &Value,
        decode: impl FnOnce(&Value) -> Result<R, String>,
    ) -> Result<R, SessionError> {
        let path = github_resource(session_id, resource)?;
        dispatch!(
            self,
            self.write_pull_request_resource(&path, body)
                .await
                .and_then(|v| decode(&v).map_err(malformed(&path)))
        )
    }
}
client_methods! {
    async fn update_linked(&self, session_id: &str, url: &str, action: &str) -> PullRequestInfo =>
        self.write_decoded("POST", &github_resource(session_id, "prs")?, &json!({"url": url, "action": action}), PullRequestInfo::from_value).await;
    pub async fn link_pull_request(&self, session_id: &str, url: &str) -> PullRequestInfo => {
        if url.trim().is_empty() { return Err(invalid_input("Paste the pull request's address.")); }
        self.update_linked(session_id, url.trim(), "attach").await
    };
    pub async fn unlink_pull_request(&self, session_id: &str, url: &str) -> PullRequestInfo => self.update_linked(session_id, url, "remove").await;
    pub async fn pull_request_repository_labels(&self, session_id: &str, pr_url: &str) -> Capped<PullRequestLabel> =>
        self.pr_read(session_id, "labels", pr_url, |v| { let o = Obj::of(v, "list")?; Ok(Capped { items: decode_labels(o.0, "data")?, has_more: o.bool("has_more")? }) }).await;
    pub async fn update_pull_request_labels(&self, session_id: &str, pr_url: &str, add: &[String], remove: &[String]) -> Vec<PullRequestLabel> =>
        self.pr_write(session_id, "labels", &json!({"pr_url": pr_url, "add": add, "remove": remove}), |v| decode_labels(Obj::of(v, "labels")?.0, "labels")).await;
    pub async fn pull_request_review_candidates(&self, session_id: &str, pr_url: &str) -> Capped<ReviewCandidate> =>
        self.pr_read(session_id, "reviewers", pr_url, decode_candidates).await;
    pub async fn update_pull_request_reviewers(&self, session_id: &str, pr_url: &str, add: &[ReviewerTarget], remove: &[ReviewerTarget]) -> Vec<PullRequestReviewer> =>
        self.pr_write(session_id, "reviewers", &json!({"pr_url": pr_url, "add": targets(add), "remove": targets(remove)}), |v| decode_reviewers(Obj::of(v, "reviewers")?.0, "reviewers")).await;
    pub async fn pull_request_merge_options(&self, session_id: &str, pr_url: &str) -> MergeOptions =>
        self.pr_read(session_id, "merge-options", pr_url, |v| {
            let o = Obj::of(v, "merge options")?;
            let methods = o.opt_arr("methods")?.into_iter().flatten().filter_map(Value::as_str).filter_map(MergeMethod::parse).collect();
            Ok(MergeOptions { methods, default_method: o.str("default")?.as_deref().and_then(MergeMethod::parse) })
        }).await;
    pub async fn merge_pull_request(&self, session_id: &str, pr_url: &str, method: MergeMethod, expected_head: &str) -> () =>
        self.merge_pull_request_as(session_id, pr_url, method, expected_head, None).await;
    pub async fn merge_pull_request_as(&self, session_id: &str, pr_url: &str, method: MergeMethod, expected_head: &str, account: Option<&str>) -> () => {
        if expected_head.is_empty() { return Err(invalid_input("Refresh the pull request before merging it.")); }
        let body = json_map!("pr_url" => pr_url, "merge_method" => method.wire(), "expected_head" => expected_head; "account" => account);
        self.pr_write(session_id, if account.is_some() { "merge-as" } else { "merge" }, &body, |_| Ok(())).await.map_err(|e| match e {
            SessionError::Rejected { status, message } if account.is_some() && merge_as_unsupported(status, &message) => rejected(status, MERGE_AS_UNSUPPORTED),
            other => other,
        })
    };
    pub async fn set_pull_request_account(&self, session_id: &str, pr_url: Option<&str>, account: &str) -> PullRequestInfo =>
        self.pr_write(session_id, "preferences", &json_map!("account" => account; "pr_url" => pr_url), PullRequestInfo::from_value).await;
    pub async fn set_pull_request_base_remote(&self, session_id: &str, remote: &str, repository: &str) -> PullRequestInfo => {
        let epoch = lock(&self.state).epoch;
        let info = self.pull_request_info(session_id, None).await?;
        if !self.is_current_epoch(epoch) { return Err(SessionError::NotConnected); }
        let selected = |c: &super::pull_request_detail::PullRequestBaseRemote| c.name == remote && c.repository == repository;
        let Some(choice) = info.base_remotes.iter().find(|c| selected(c)) else {
            return Err(invalid_input("This base remote is no longer available. Refresh the pull requests."));
        };
        if choice.selected && info.base_remotes.iter().filter(|r| r.selected).count() == 1 { return Ok(info); }
        let path = github_resource(session_id, "preferences")?;
        let request = self.prepare("POST", &path, &[], Some(&json!({"remote": remote})))?;
        if request.epoch != epoch { return Err(SessionError::NotConnected); }
        let result = self.write(request).await;
        self.dispatch();
        let info = PullRequestInfo::from_value(&acknowledgement(&path, &result?)?).map_err(uncertain)?;
        let mut confirmed = info.base_remotes.iter().filter(|r| r.selected);
        if !confirmed.next().is_some_and(selected) || confirmed.next().is_some() {
            return Err(uncertain("The host did not confirm the new base remote. Refresh the pull requests to check."));
        }
        Ok(info)
    };
    pub async fn disable_pull_request_auto_merge(&self, session_id: &str, pr_url: &str) -> () =>
        self.pr_write(session_id, "disable-auto-merge", &json!({"pr_url": pr_url}), |_| Ok(())).await;
    pub async fn post_pull_request_comment(&self, session_id: &str, pr_url: &str, body: &str) -> PullRequestComment => {
        if body.trim().is_empty() { return Err(invalid_input("Write a comment before posting it.")); }
        self.pr_write(session_id, "comments", &json!({"pr_url": pr_url, "body": body}), |v| {
            decode_comment(Obj::of(v, "comment")?.obj("comment")?.ok_or("`comment` is missing")?.0)
        }).await
    };
    pub async fn update_pull_request_details(&self, session_id: &str, pr_url: &str, title: Option<&str>, body: Option<&str>) -> PullRequestText => {
        let title = title.map(str::trim);
        if title.is_some_and(str::is_empty) { return Err(invalid_input("A pull request needs a title.")); }
        if title.is_none() && body.is_none() { return Err(invalid_input("Change the title or the description first.")); }
        self.pr_write(session_id, "details", &json_map!("pr_url" => pr_url; "title" => title, "body" => body), |v| {
            let o = Obj::of(v, "details")?;
            Ok(PullRequestText { title: o.req_str("title")?, body: o.trimmed("body")? })
        }).await
    };
    pub dispatched upload_pull_request_attachment(&self, session_id: &str, pr_url: &str, file_name: &str, content_type: &str, bytes: &[u8], boundary: &str) -> PullRequestAttachment => {
        let size = u64::try_from(bytes.len()).unwrap_or(u64::MAX);
        if let Some(reason) = attachment_problem(file_name, content_type, size) { return Err(invalid_input(reason)); }
        let path = github_resource(session_id, "attachments")?;
        let name = if file_name.is_empty() { "attachment" } else { file_name };
        let epoch = lock(&self.state).epoch;
        let value = if self.served_pr_method(session_id, "UploadAttachment").await? {
            let route = github_resource(session_id, "publication/upload")?;
            self.write_pull_request_resource_at_epoch(&route, &json!({"pr_url": pr_url, "name": name, "content": STANDARD.encode(bytes)}), epoch).await?
        } else {
            let parts = [
                Part { name: "pr_url", filename: None, content_type: "text/plain; charset=utf-8", bytes: pr_url.as_bytes() },
                Part { name: "file", filename: Some(name.replace(['"', '\r', '\n'], "_")), content_type, bytes },
            ];
            let prepared = self.prepare_multipart(&path, &parts, boundary)?;
            if prepared.epoch != epoch { return Err(SessionError::NotConnected); }
            acknowledgement(&path, &self.write(prepared).await?)?
        };
        let bad = malformed(&path);
        let obj = Obj::of(&value, "attachment").map_err(&bad)?;
        Ok(PullRequestAttachment {
            url: obj.req_str("url").map_err(&bad)?,
            name: obj.str("name").map_err(&bad)?.unwrap_or_else(|| name.to_owned()),
            content_type: obj.str("content_type").map_err(&bad)?.unwrap_or_else(|| content_type.to_owned()),
        })
    };
}
