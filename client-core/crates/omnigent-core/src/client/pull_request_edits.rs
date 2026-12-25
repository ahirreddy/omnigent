//! Changes to a session's pull requests, which the server forwards to the session's host.

use serde_json::{Value, json};

use super::custom_agents::Part;
use super::json::Obj;
use super::pull_request_detail::{
    PullRequestComment, PullRequestInfo, PullRequestLabel, PullRequestReviewer, ReviewerKind,
    decode_comment, decode_labels, decode_reviewers, github_resource, pr_query, reviewer_kind,
};
use super::requests::{acknowledgement, invalid_input, malformed, rejected, uncertain};
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;
use crate::macros::{enum_table, pub_structs};
use base64::Engine;
use base64::engine::general_purpose::STANDARD;

/// The largest image the provider takes as a description attachment.
pub const MAX_IMAGE_ATTACHMENT_BYTES: u64 = 10 * 1024 * 1024;
/// The largest video the provider takes as a description attachment.
pub const MAX_VIDEO_ATTACHMENT_BYTES: u64 = 70 * 1024 * 1024;

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PullRequestText => "Edited PR title and description." {
        pub title: String, pub body: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct PullRequestAttachment => "An uploaded description attachment." {
        pub url: String, pub name: String, pub content_type: String,
    }
}

impl PullRequestAttachment {
    /// The Markdown that embeds it: an image, or a bare video address on its own line, which the provider plays (the web's `attachmentMarkdown`).
    #[must_use]
    pub fn markdown(&self, file_name: &str) -> String {
        if self.content_type.starts_with("video/") {
            return self.url.clone();
        }
        let stem = file_name
            .rsplit_once('.')
            .map_or(file_name, |(stem, _)| stem)
            .replace(['[', ']'], "");
        let alt = if stem.is_empty() { "image" } else { &stem };
        format!("![{alt}]({})", self.url)
    }
}

/// Why `content_type` of `size` bytes cannot be attached, or `None` when it can.
#[must_use]
#[cfg_attr(
    feature = "uniffi",
    uniffi::export(name = "pull_request_attachment_problem")
)]
pub fn attachment_problem(file_name: &str, content_type: &str, size: u64) -> Option<String> {
    let name = if file_name.is_empty() {
        "the file"
    } else {
        file_name
    };
    let video = content_type.starts_with("video/");
    if !video && !content_type.starts_with("image/") {
        return Some("Only images and videos can be attached.".to_owned());
    }
    let (limit, what) = if video {
        (MAX_VIDEO_ATTACHMENT_BYTES, "a video")
    } else {
        (MAX_IMAGE_ATTACHMENT_BYTES, "an image")
    };
    (size > limit).then(|| {
        format!(
            "Couldn\u{2019}t attach {name}: {what} can be at most {} MB.",
            limit / (1024 * 1024)
        )
    })
}

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum MergeMethod => "How a PR is merged." {
        Merge, Squash, Rebase,
    }
}

enum_table! {
    impl MergeMethod;
    /// The wire name.
    #[must_use] pub const fn wire;
    fn parse;
    { Merge => "merge", Squash => "squash", Rebase => "rebase", }
}

/// What a merge as a chosen account says when the server or host has no `merge-as` route.
pub const MERGE_AS_UNSUPPORTED: &str = "This Omnigent server or host can\u{2019}t merge as a chosen account. Update them, or merge on GitHub.";

fn merge_as_unsupported(status: u16, message: &str) -> bool {
    (status == 404 && message == "Not Found") || message.starts_with("unknown fs write op")
}

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct MergeOptions => "Allowed merge methods for the PR." {
        pub methods: Vec<MergeMethod>, pub default_method: Option<MergeMethod>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReviewCandidate => "Candidate reviewer for a PR." {
        pub login: String, pub kind: ReviewerKind, pub name: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReviewerTarget => "Reviewer in a request or withdrawal." {
        pub login: String, pub kind: ReviewerKind,
    }
}

/// A list the host may have cut short.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Capped<Item> {
    pub items: Vec<Item>,
    pub has_more: bool,
}

fn targets(reviewers: &[ReviewerTarget]) -> Value {
    Value::Array(
        reviewers
            .iter()
            .map(|reviewer| {
                json!({
                    "login": reviewer.login,
                    "kind": match reviewer.kind {
                        ReviewerKind::User => "user",
                        ReviewerKind::Team => "team",
                    },
                })
            })
            .collect(),
    )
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
                .and_then(|value| decode(&value).map_err(malformed(&path)))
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
                .and_then(|value| decode(&value).map_err(malformed(&path)))
        )
    }

    async fn update_linked(
        &self,
        session_id: &str,
        url: &str,
        action: &str,
    ) -> Result<PullRequestInfo, SessionError> {
        let path = github_resource(session_id, "prs")?;
        let body = json!({ "url": url, "action": action });
        self.write_decoded("POST", &path, &body, PullRequestInfo::from_value)
            .await
    }

    /// Links the PR at `url` to the session; the host checks that its provider account can read it.
    pub async fn link_pull_request(
        &self,
        session_id: &str,
        url: &str,
    ) -> Result<PullRequestInfo, SessionError> {
        if url.trim().is_empty() {
            return Err(invalid_input("Paste the pull request's address."));
        }
        self.update_linked(session_id, url.trim(), "attach").await
    }

    /// Unlinks the PR at `url` from the session.
    pub async fn unlink_pull_request(
        &self,
        session_id: &str,
        url: &str,
    ) -> Result<PullRequestInfo, SessionError> {
        self.update_linked(session_id, url, "remove").await
    }

    /// The labels `pr_url`'s repository offers, sorted by name.
    pub async fn pull_request_repository_labels(
        &self,
        session_id: &str,
        pr_url: &str,
    ) -> Result<Capped<PullRequestLabel>, SessionError> {
        self.pr_read(session_id, "labels", pr_url, |value| {
            let obj = Obj::of(value, "list")?;
            Ok(Capped {
                items: decode_labels(obj.0, "data")?,
                has_more: obj.bool("has_more")?,
            })
        })
        .await
    }

    /// Adds and removes labels on `pr_url`; answers its labels afterwards.
    pub async fn update_pull_request_labels(
        &self,
        session_id: &str,
        pr_url: &str,
        add: &[String],
        remove: &[String],
    ) -> Result<Vec<PullRequestLabel>, SessionError> {
        let body = json!({ "pr_url": pr_url, "add": add, "remove": remove });
        self.pr_write(session_id, "labels", &body, |value| {
            decode_labels(Obj::of(value, "labels")?.0, "labels")
        })
        .await
    }

    /// The users and teams a review of `pr_url` can be requested from: users, then teams.
    pub async fn pull_request_review_candidates(
        &self,
        session_id: &str,
        pr_url: &str,
    ) -> Result<Capped<ReviewCandidate>, SessionError> {
        self.pr_read(session_id, "reviewers", pr_url, decode_candidates)
            .await
    }

    /// Requests reviews from `add` and withdraws pending requests from `remove`; answers the PR's reviewers afterwards.
    pub async fn update_pull_request_reviewers(
        &self,
        session_id: &str,
        pr_url: &str,
        add: &[ReviewerTarget],
        remove: &[ReviewerTarget],
    ) -> Result<Vec<PullRequestReviewer>, SessionError> {
        let body = json!({ "pr_url": pr_url, "add": targets(add), "remove": targets(remove) });
        self.pr_write(session_id, "reviewers", &body, |value| {
            decode_reviewers(Obj::of(value, "reviewers")?.0, "reviewers")
        })
        .await
    }

    /// The merge methods `pr_url`'s repository allows.
    pub async fn pull_request_merge_options(
        &self,
        session_id: &str,
        pr_url: &str,
    ) -> Result<MergeOptions, SessionError> {
        self.pr_read(session_id, "merge-options", pr_url, |value| {
            let obj = Obj::of(value, "merge options")?;
            let methods = obj
                .opt_arr("methods")?
                .into_iter()
                .flatten()
                .filter_map(Value::as_str)
                .filter_map(MergeMethod::parse)
                .collect();
            let default_method = obj.str("default")?.as_deref().and_then(MergeMethod::parse);
            Ok(MergeOptions {
                methods,
                default_method,
            })
        })
        .await
    }

    /// Merges `pr_url` with `method`, only while its head is still `expected_head` (the commit the user saw).
    pub async fn merge_pull_request(
        &self,
        session_id: &str,
        pr_url: &str,
        method: MergeMethod,
        expected_head: &str,
    ) -> Result<(), SessionError> {
        self.merge_pull_request_as(session_id, pr_url, method, expected_head, None)
            .await
    }

    /// Merges `pr_url` as [`ClientCore::merge_pull_request`] does; with `account`, through the host's `merge-as` route, which runs the merge as that account.
    pub async fn merge_pull_request_as(
        &self,
        session_id: &str,
        pr_url: &str,
        method: MergeMethod,
        expected_head: &str,
        account: Option<&str>,
    ) -> Result<(), SessionError> {
        if expected_head.is_empty() {
            return Err(invalid_input("Refresh the pull request before merging it."));
        }
        let body = json_map!(
            "pr_url" => pr_url, "merge_method" => method.wire(), "expected_head" => expected_head;
            "account" => account,
        );
        let route = if account.is_some() {
            "merge-as"
        } else {
            "merge"
        };
        self.pr_write(session_id, route, &body, |_| Ok(()))
            .await
            .map_err(|error| match error {
                SessionError::Rejected { status, message }
                    if account.is_some() && merge_as_unsupported(status, &message) =>
                {
                    rejected(status, MERGE_AS_UNSUPPORTED)
                }
                other => other,
            })
    }

    /// Saves the provider account the host reads and writes the session's PRs as, for the repository of `pr_url` (the host's default PR when `None`); answers the info read as that account.
    pub async fn set_pull_request_account(
        &self,
        session_id: &str,
        pr_url: Option<&str>,
        account: &str,
    ) -> Result<PullRequestInfo, SessionError> {
        let body = json_map!("account" => account; "pr_url" => pr_url);
        self.pr_write(
            session_id,
            "preferences",
            &body,
            PullRequestInfo::from_value,
        )
        .await
    }

    /// Changes the workspace's base to a remote the host currently offers to this viewer.
    pub async fn set_pull_request_base_remote(
        &self,
        session_id: &str,
        remote: &str,
        repository: &str,
    ) -> Result<PullRequestInfo, SessionError> {
        let epoch = lock(&self.state).epoch;
        let info = self.pull_request_info(session_id, None).await?;
        if !self.is_current_epoch(epoch) {
            return Err(SessionError::NotConnected);
        }
        let selected = |choice: &super::pull_request_detail::PullRequestBaseRemote| {
            choice.name == remote && choice.repository == repository
        };
        let Some(choice) = info.base_remotes.iter().find(|choice| selected(choice)) else {
            return Err(invalid_input(
                "This base remote is no longer available. Refresh the pull requests.",
            ));
        };
        if choice.selected && info.base_remotes.iter().filter(|row| row.selected).count() == 1 {
            return Ok(info);
        }
        let path = github_resource(session_id, "preferences")?;
        let request = self.prepare("POST", &path, &[], Some(&json!({"remote": remote})))?;
        if request.epoch != epoch {
            return Err(SessionError::NotConnected);
        }
        let result = self.write(request).await;
        self.dispatch();
        let answer = acknowledgement(&path, &result?)?;
        let info = PullRequestInfo::from_value(&answer).map_err(uncertain)?;
        let mut confirmed = info.base_remotes.iter().filter(|row| row.selected);
        if !confirmed.next().is_some_and(selected) || confirmed.next().is_some() {
            return Err(uncertain(
                "The host did not confirm the new base remote. Refresh the pull requests to check.",
            ));
        }
        Ok(info)
    }

    /// Turns off `pr_url`'s auto-merge.
    pub async fn disable_pull_request_auto_merge(
        &self,
        session_id: &str,
        pr_url: &str,
    ) -> Result<(), SessionError> {
        self.pr_write(
            session_id,
            "disable-auto-merge",
            &json!({ "pr_url": pr_url }),
            |_| Ok(()),
        )
        .await
    }

    /// Posts a conversation comment on `pr_url`; answers the comment as the provider stored it.
    pub async fn post_pull_request_comment(
        &self,
        session_id: &str,
        pr_url: &str,
        body: &str,
    ) -> Result<PullRequestComment, SessionError> {
        if body.trim().is_empty() {
            return Err(invalid_input("Write a comment before posting it."));
        }
        self.pr_write(
            session_id,
            "comments",
            &json!({ "pr_url": pr_url, "body": body }),
            |value| {
                let comment = Obj::of(value, "comment")?
                    .obj("comment")?
                    .ok_or("`comment` is missing")?;
                decode_comment(comment.0)
            },
        )
        .await
    }

    /// Replaces `pr_url`'s title and/or description; `None` keeps one as it is.
    pub async fn update_pull_request_details(
        &self,
        session_id: &str,
        pr_url: &str,
        title: Option<&str>,
        body: Option<&str>,
    ) -> Result<PullRequestText, SessionError> {
        let title = title.map(str::trim);
        if title.is_some_and(str::is_empty) {
            return Err(invalid_input("A pull request needs a title."));
        }
        if title.is_none() && body.is_none() {
            return Err(invalid_input("Change the title or the description first."));
        }
        let fields = json_map!("pr_url" => pr_url; "title" => title, "body" => body);
        self.pr_write(session_id, "details", &fields, |value| {
            let obj = Obj::of(value, "details")?;
            Ok(PullRequestText {
                title: obj.req_str("title")?,
                body: obj.trimmed("body")?,
            })
        })
        .await
    }

    /// Uploads an image or video for `pr_url`'s description; the PR is unchanged until a description that embeds it is saved.
    pub async fn upload_pull_request_attachment(
        &self,
        session_id: &str,
        pr_url: &str,
        file_name: &str,
        content_type: &str,
        bytes: &[u8],
        boundary: &str,
    ) -> Result<PullRequestAttachment, SessionError> {
        dispatched!(self, {
            let size = u64::try_from(bytes.len()).unwrap_or(u64::MAX);
            if let Some(reason) = attachment_problem(file_name, content_type, size) {
                return Err(invalid_input(reason));
            }
            let path = github_resource(session_id, "attachments")?;
            let name = if file_name.is_empty() {
                "attachment"
            } else {
                file_name
            };
            let epoch = lock(&self.state).epoch;
            let value = if self
                .served_pr_method(session_id, "UploadAttachment")
                .await?
            {
                let route = github_resource(session_id, "publication/upload")?;
                self.write_pull_request_resource_at_epoch(
                    &route,
                    &json!({"pr_url":pr_url,"name":name,"content":STANDARD.encode(bytes)}),
                    epoch,
                )
                .await?
            } else {
                let parts = [
                    Part {
                        name: "pr_url",
                        filename: None,
                        content_type: "text/plain; charset=utf-8",
                        bytes: pr_url.as_bytes(),
                    },
                    Part {
                        name: "file",
                        filename: Some(name.replace(['"', '\r', '\n'], "_")),
                        content_type,
                        bytes,
                    },
                ];
                let prepared = self.prepare_multipart(&path, &parts, boundary)?;
                if prepared.epoch != epoch {
                    return Err(SessionError::NotConnected);
                }
                let response = self.write(prepared).await?;
                acknowledgement(&path, &response)?
            };
            let obj = Obj::of(&value, "attachment").map_err(malformed(&path))?;
            Ok(PullRequestAttachment {
                url: obj.req_str("url").map_err(malformed(&path))?,
                name: obj
                    .str("name")
                    .map_err(malformed(&path))?
                    .unwrap_or_else(|| name.to_owned()),
                content_type: obj
                    .str("content_type")
                    .map_err(malformed(&path))?
                    .unwrap_or_else(|| content_type.to_owned()),
            })
        })
    }
}

pub(super) fn decode_candidates(value: &Value) -> Result<Capped<ReviewCandidate>, String> {
    let obj = Obj::of(value, "list")?;
    let items = obj.map_objs("data", |c| {
        Ok(ReviewCandidate {
            login: c.req_str("login")?,
            kind: reviewer_kind(c.str("kind")?.as_deref()),
            name: c.str("name")?,
        })
    })?;
    Ok(Capped {
        items,
        has_more: obj.bool("has_more")?,
    })
}
