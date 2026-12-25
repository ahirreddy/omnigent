//! Changes to a session's pull requests, which the server forwards to the session's host.

use serde_json::{Map, Value, json};

use super::custom_agents::Part;
use super::json::{
    as_object, opt_array, opt_bool_or, opt_object, opt_str, opt_str_trimmed, put_opt, req_str,
};
use super::pull_request_detail::{
    PullRequestComment, PullRequestInfo, PullRequestLabel, PullRequestReviewer, ReviewerKind,
    decode_comment, decode_labels, decode_reviewers, github_resource, pr_query,
};
use super::requests::{acknowledgement, invalid_input, malformed, uncertain};
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;
use base64::Engine;
use base64::engine::general_purpose::STANDARD;

/// The largest image the provider takes as a description attachment.
pub const MAX_IMAGE_ATTACHMENT_BYTES: u64 = 10 * 1024 * 1024;
/// The largest video the provider takes as a description attachment.
pub const MAX_VIDEO_ATTACHMENT_BYTES: u64 = 70 * 1024 * 1024;

/// The PR's title and description after an edit, as the provider stored them.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct PullRequestText {
    /// The title.
    pub title: String,
    /// The Markdown description; `None` when empty.
    pub body: Option<String>,
}

/// An uploaded description attachment.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PullRequestAttachment {
    /// The address to embed.
    pub url: String,
    /// The file name the provider stored.
    pub name: String,
    /// Its media type.
    pub content_type: String,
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

/// How a PR is merged.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum MergeMethod {
    /// A merge commit.
    Merge,
    /// One squashed commit.
    Squash,
    /// The commits rebased onto the base.
    Rebase,
}

impl MergeMethod {
    /// The wire name.
    #[must_use]
    pub const fn wire(self) -> &'static str {
        match self {
            Self::Merge => "merge",
            Self::Squash => "squash",
            Self::Rebase => "rebase",
        }
    }

    fn parse(value: &str) -> Option<Self> {
        match value {
            "merge" => Some(Self::Merge),
            "squash" => Some(Self::Squash),
            "rebase" => Some(Self::Rebase),
            _ => None,
        }
    }
}

/// What a merge as a chosen account says when the server or host has no `merge-as` route.
pub const MERGE_AS_UNSUPPORTED: &str = "This Omnigent server or host can\u{2019}t merge as a chosen \
     account. Update them, or merge on GitHub.";

fn merge_as_unsupported(status: u16, message: &str) -> bool {
    (status == 404 && message == "Not Found") || message.starts_with("unknown fs write op")
}

/// The merge methods the PR's repository allows.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct MergeOptions {
    /// Allowed methods, in the provider's order.
    pub methods: Vec<MergeMethod>,
    /// The one to preselect.
    pub default_method: Option<MergeMethod>,
}

/// Someone a review can be requested from.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct ReviewCandidate {
    /// Login or team slug.
    pub login: String,
    /// User or team.
    pub kind: ReviewerKind,
    /// The display name.
    pub name: Option<String>,
}

/// A reviewer named in a request or withdrawal.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct ReviewerTarget {
    /// Login or team slug.
    pub login: String,
    /// User or team.
    pub kind: ReviewerKind,
}

/// A list the host may have cut short.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Capped<Item> {
    /// The items.
    pub items: Vec<Item>,
    /// The repository has more than the host lists.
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
        let result = self
            .host_resource_read(&path, &pr_query(Some(pr_url)))
            .await
            .and_then(|value| decode(&value).map_err(malformed(&path)));
        self.dispatch();
        result
    }

    async fn pr_write<R>(
        &self,
        session_id: &str,
        resource: &str,
        body: &Value,
        decode: impl FnOnce(&Value) -> Result<R, String>,
    ) -> Result<R, SessionError> {
        let path = github_resource(session_id, resource)?;
        let result = self
            .write_pull_request_resource(&path, body)
            .await
            .and_then(|value| decode(&value).map_err(malformed(&path)));
        self.dispatch();
        result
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
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`]; the write errors, with the host's reason in [`SessionError::Rejected`]; [`SessionError::DeliveryUncertain`] for an unreadable answer.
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
    ///
    /// # Errors
    /// As [`ClientCore::link_pull_request`].
    pub async fn unlink_pull_request(
        &self,
        session_id: &str,
        url: &str,
    ) -> Result<PullRequestInfo, SessionError> {
        self.update_linked(session_id, url, "remove").await
    }

    /// The labels `pr_url`'s repository offers, sorted by name.
    ///
    /// # Errors
    /// The host read errors (see [`ClientCore::pull_request_info`]).
    pub async fn pull_request_repository_labels(
        &self,
        session_id: &str,
        pr_url: &str,
    ) -> Result<Capped<PullRequestLabel>, SessionError> {
        self.pr_read(session_id, "labels", pr_url, |value| {
            let object = as_object(value, "list")?;
            Ok(Capped {
                items: decode_labels(object, "data")?,
                has_more: opt_bool_or(object, "has_more", false)?,
            })
        })
        .await
    }

    /// Adds and removes labels on `pr_url`; answers its labels afterwards.
    ///
    /// # Errors
    /// As [`ClientCore::link_pull_request`].
    pub async fn update_pull_request_labels(
        &self,
        session_id: &str,
        pr_url: &str,
        add: &[String],
        remove: &[String],
    ) -> Result<Vec<PullRequestLabel>, SessionError> {
        let body = json!({ "pr_url": pr_url, "add": add, "remove": remove });
        self.pr_write(session_id, "labels", &body, |value| {
            decode_labels(as_object(value, "labels")?, "labels")
        })
        .await
    }

    /// The users and teams a review of `pr_url` can be requested from: users, then teams.
    ///
    /// # Errors
    /// The host read errors.
    pub async fn pull_request_review_candidates(
        &self,
        session_id: &str,
        pr_url: &str,
    ) -> Result<Capped<ReviewCandidate>, SessionError> {
        self.pr_read(session_id, "reviewers", pr_url, decode_candidates)
            .await
    }

    /// Requests reviews from `add` and withdraws pending requests from `remove`; answers the PR's reviewers afterwards.
    ///
    /// # Errors
    /// As [`ClientCore::link_pull_request`].
    pub async fn update_pull_request_reviewers(
        &self,
        session_id: &str,
        pr_url: &str,
        add: &[ReviewerTarget],
        remove: &[ReviewerTarget],
    ) -> Result<Vec<PullRequestReviewer>, SessionError> {
        let body = json!({ "pr_url": pr_url, "add": targets(add), "remove": targets(remove) });
        self.pr_write(session_id, "reviewers", &body, |value| {
            decode_reviewers(as_object(value, "reviewers")?, "reviewers")
        })
        .await
    }

    /// The merge methods `pr_url`'s repository allows.
    ///
    /// # Errors
    /// The host read errors.
    pub async fn pull_request_merge_options(
        &self,
        session_id: &str,
        pr_url: &str,
    ) -> Result<MergeOptions, SessionError> {
        self.pr_read(session_id, "merge-options", pr_url, |value| {
            let object = as_object(value, "merge options")?;
            let methods = opt_array(object, "methods")?
                .into_iter()
                .flatten()
                .filter_map(Value::as_str)
                .filter_map(MergeMethod::parse)
                .collect();
            let default_method = opt_str(object, "default")?
                .as_deref()
                .and_then(MergeMethod::parse);
            Ok(MergeOptions {
                methods,
                default_method,
            })
        })
        .await
    }

    /// Merges `pr_url` with `method`, only while its head is still `expected_head` (the commit the user saw).
    ///
    /// # Errors
    /// [`SessionError::InvalidInput`] without a head; as [`ClientCore::link_pull_request`].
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
    ///
    /// # Errors
    /// As [`ClientCore::merge_pull_request`]; a server or host without `merge-as` is [`SessionError::Rejected`] with [`MERGE_AS_UNSUPPORTED`].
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
        let mut body = Map::new();
        body.insert("pr_url".to_owned(), json!(pr_url));
        body.insert("merge_method".to_owned(), json!(method.wire()));
        body.insert("expected_head".to_owned(), json!(expected_head));
        put_opt(&mut body, "account", account.map(|a| json!(a)));
        let route = if account.is_some() {
            "merge-as"
        } else {
            "merge"
        };
        self.pr_write(session_id, route, &Value::Object(body), |_| Ok(()))
            .await
            .map_err(|error| match error {
                SessionError::Rejected { status, message }
                    if account.is_some() && merge_as_unsupported(status, &message) =>
                {
                    SessionError::Rejected {
                        status,
                        message: MERGE_AS_UNSUPPORTED.to_owned(),
                    }
                }
                other => other,
            })
    }

    /// Saves the provider account the host reads and writes the session's PRs as, for the repository of `pr_url` (the host's default PR when `None`); answers the info read as that account.
    ///
    /// # Errors
    /// As [`ClientCore::link_pull_request`].
    pub async fn set_pull_request_account(
        &self,
        session_id: &str,
        pr_url: Option<&str>,
        account: &str,
    ) -> Result<PullRequestInfo, SessionError> {
        let mut body = Map::new();
        body.insert("account".to_owned(), json!(account));
        put_opt(&mut body, "pr_url", pr_url.map(|url| json!(url)));
        self.pr_write(
            session_id,
            "preferences",
            &Value::Object(body),
            PullRequestInfo::from_value,
        )
        .await
    }

    /// Changes the workspace's base to a remote the host currently offers to this viewer.
    ///
    /// # Errors
    /// Refuses stale choices before writing.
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
    ///
    /// # Errors
    /// As [`ClientCore::link_pull_request`].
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
    ///
    /// # Errors
    /// [`SessionError::InvalidInput`] for a blank comment; as [`ClientCore::link_pull_request`].
    pub async fn post_pull_request_comment(
        &self,
        session_id: &str,
        pr_url: &str,
        body: &str,
    ) -> Result<PullRequestComment, SessionError> {
        if body.trim().is_empty() {
            return Err(invalid_input("Write a comment before posting it."));
        }
        let request = json!({ "pr_url": pr_url, "body": body });
        self.pr_write(session_id, "comments", &request, |value| {
            let object = as_object(value, "comment")?;
            let comment = opt_object(object, "comment")?.ok_or("`comment` is missing")?;
            decode_comment(comment)
        })
        .await
    }

    /// Replaces `pr_url`'s title and/or description; `None` keeps one as it is.
    ///
    /// # Errors
    /// [`SessionError::InvalidInput`] for a blank title or nothing to change; as [`ClientCore::link_pull_request`].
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
        let mut fields = Map::new();
        fields.insert("pr_url".to_owned(), Value::String(pr_url.to_owned()));
        put_opt(
            &mut fields,
            "title",
            title.map(|t| Value::String(t.to_owned())),
        );
        put_opt(
            &mut fields,
            "body",
            body.map(|b| Value::String(b.to_owned())),
        );
        self.pr_write(session_id, "details", &Value::Object(fields), |value| {
            let object = as_object(value, "details")?;
            Ok(PullRequestText {
                title: req_str(object, "title")?,
                body: opt_str_trimmed(object, "body")?,
            })
        })
        .await
    }

    /// Uploads an image or video for `pr_url`'s description; the PR is unchanged until a description that embeds it is saved.
    ///
    /// # Errors
    /// [`SessionError::InvalidInput`] for a file of the wrong type or size; as [`ClientCore::link_pull_request`].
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
            let object = as_object(&value, "attachment").map_err(malformed(&path))?;
            Ok(PullRequestAttachment {
                url: req_str(object, "url").map_err(malformed(&path))?,
                name: opt_str(object, "name")
                    .map_err(malformed(&path))?
                    .unwrap_or_else(|| name.to_owned()),
                content_type: opt_str(object, "content_type")
                    .map_err(malformed(&path))?
                    .unwrap_or_else(|| content_type.to_owned()),
            })
        })
    }
}

pub(super) fn decode_candidates(value: &Value) -> Result<Capped<ReviewCandidate>, String> {
    let object = as_object(value, "list")?;
    let mut items = Vec::new();
    for candidate in super::json::opt_objects(object, "data")? {
        items.push(ReviewCandidate {
            login: req_str(candidate, "login")?,
            kind: if opt_str(candidate, "kind")?.as_deref() == Some("team") {
                ReviewerKind::Team
            } else {
                ReviewerKind::User
            },
            name: opt_str(candidate, "name")?,
        });
    }
    Ok(Capped {
        items,
        has_more: opt_bool_or(object, "has_more", false)?,
    })
}
