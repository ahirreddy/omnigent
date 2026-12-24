//! `/rewind` for Claude sessions: the prompts the picker lists (`GET .../items?type=message`) and
//! the rewind itself (`POST /v1/sessions/{id}/rewind`), as the web's `fetchRewindPrompts` and
//! `rewindSession` do.

use std::collections::BTreeSet;

use base64::Engine as _;
use serde_json::{Value, json};

use super::json::{as_object, opt_array, opt_bool, opt_str, req_str};
use super::requests::{
    acknowledgement, missing_session, page_query, refused_write, validate_identifier,
};
use super::{ClientCore, SessionError, State, lock};
use crate::attachments::preview::{check_content_status, declared_size_exceeds};
use crate::attachments::{
    AttachmentError, DraftKey, FilesystemAttachments, UploadFile, UploadTarget, UploadedAttachment,
    byte_limit, resolve_media_type_under,
};
use crate::http::{HttpResponse, HttpTransport};

/// Message pages one read of the picker's prompts covers.
pub const REWIND_PROMPT_PAGES: usize = 5;
/// Items per page.
pub const REWIND_PROMPT_PAGE_SIZE: u32 = 200;

/// One of a session's prompts, as the `/rewind` picker lists it.
#[derive(Debug, Clone, PartialEq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct RewindPrompt {
    /// The prompt's item id.
    pub item_id: String,
    /// Its text parts, joined by newlines; empty for a prompt of attachments only.
    pub text: String,
    /// When the server recorded it, in epoch seconds.
    pub created_at: Option<f64>,
}

/// A batch of prompts, newest first.
#[derive(Debug, Clone, Default, PartialEq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct RewindPrompts {
    /// The prompts.
    pub prompts: Vec<RewindPrompt>,
    /// Pass back to read older prompts; `None` once none remain.
    pub older_cursor: Option<String>,
}

/// A file the chosen prompt attached, as the rewound session holds it.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct RewindAttachment {
    /// An `input_image` rather than an `input_file`.
    pub is_image: bool,
    /// The rewound session's copy of the file; `None` for one carried inline.
    pub file_id: Option<String>,
    /// An image carried inline, as a `data:image/...` URI.
    pub image_url: Option<String>,
    /// A document carried inline, as a base64 `data:` URI.
    pub file_data: Option<String>,
    /// The attachment's name.
    pub filename: String,
}

/// What a rewind returned.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct Rewound {
    /// The new session that continues from just before the prompt.
    pub session_id: String,
    /// The prompt's text, for the new session's composer.
    pub prompt: String,
    /// The prompt's attachments, in prompt order.
    pub attachments: Vec<RewindAttachment>,
    /// Some attachments could not be restored; the user attaches them again.
    pub attachments_incomplete: bool,
    /// The originating connection generation and account scope, for restoring this result.
    #[cfg_attr(feature = "uniffi", uniffi(default = ""))]
    pub connection_scope: String,
}

impl Rewound {
    /// Decodes a `POST .../rewind` answer. Servers that return no attachments leave the list
    /// empty.
    ///
    /// # Errors
    ///
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, "rewind")?;
        let attachments = opt_array(object, "attachments")?
            .map(|rows| rows.iter().map(attachment_from).collect())
            .transpose()?
            .unwrap_or_default();
        Ok(Self {
            session_id: req_str(object, "session_id")?,
            prompt: opt_str(object, "prompt")?.unwrap_or_default(),
            attachments,
            attachments_incomplete: opt_bool(object, "attachments_incomplete")?.unwrap_or(false),
            connection_scope: String::new(),
        })
    }
}

fn attachment_from(value: &Value) -> Result<RewindAttachment, String> {
    let object = as_object(value, "attachment")?;
    let non_empty = |key: &str| -> Result<Option<String>, String> {
        Ok(opt_str(object, key)?.filter(|text| !text.is_empty()))
    };
    let kind = req_str(object, "type")?;
    if kind != "input_file" && kind != "input_image" {
        return Err(format!("attachment `type` {kind:?} is not a file or image"));
    }
    Ok(RewindAttachment {
        is_image: kind == "input_image",
        file_id: non_empty("file_id")?,
        image_url: non_empty("image_url")?,
        file_data: non_empty("file_data")?,
        filename: req_str(object, "filename")?,
    })
}

/// The prompt one listed item is, or `None` for an assistant message, hidden context
/// (`is_meta`) or another kind of item.
fn prompt_from(item: &Value) -> Result<Option<RewindPrompt>, String> {
    let object = as_object(item, "item")?;
    if opt_str(object, "type")?.as_deref() != Some("message")
        || opt_str(object, "role")?.as_deref() != Some("user")
        || opt_bool(object, "is_meta")? == Some(true)
    {
        return Ok(None);
    }
    let text = opt_array(object, "content")?
        .into_iter()
        .flatten()
        .filter(|part| part.get("type").and_then(Value::as_str) == Some("input_text"))
        .filter_map(|part| part.get("text").and_then(Value::as_str))
        .collect::<Vec<_>>()
        .join("\n");
    Ok(Some(RewindPrompt {
        item_id: req_str(object, "id")?,
        text,
        created_at: object.get("created_at").and_then(Value::as_f64),
    }))
}

impl<T: HttpTransport> ClientCore<T> {
    /// The session's prompts for the `/rewind` picker, newest first: up to
    /// [`REWIND_PROMPT_PAGES`] pages of its messages, from `after` (an earlier batch's
    /// `older_cursor`) or the newest.
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`] and [`SessionError::InvalidPagination`] before any
    /// request; [`SessionError::SessionNotFound`] for a `404`; the read errors;
    /// [`SessionError::MalformedResponse`]; [`SessionError::InvalidPagination`] for a cursor that
    /// repeats.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn rewind_prompts(
        &self,
        session_id: &str,
        after: Option<&str>,
    ) -> Result<RewindPrompts, SessionError> {
        let result = self.read_rewind_prompts(session_id, after).await;
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn read_rewind_prompts(
        &self,
        session_id: &str,
        after: Option<&str>,
    ) -> Result<RewindPrompts, SessionError> {
        validate_identifier(session_id)?;
        let path = format!("/v1/sessions/{session_id}/items");
        let malformed = |detail: String| SessionError::MalformedResponse {
            detail: format!("{path}: {detail}"),
        };
        let mut prompts = Vec::new();
        let mut cursor = after.map(str::to_owned);
        let mut seen = BTreeSet::new();
        for _ in 0..REWIND_PROMPT_PAGES {
            let mut query = page_query(cursor.as_deref(), REWIND_PROMPT_PAGE_SIZE)?;
            query.push(("type", "message".to_owned()));
            let page = self
                .get_json(&path, &query)
                .await
                .map_err(missing_session(session_id))?;
            let object = as_object(&page, "items page").map_err(malformed)?;
            let items = opt_array(object, "data")
                .map_err(malformed)?
                .ok_or_else(|| malformed("`data` is missing".to_owned()))?;
            for item in items {
                if let Some(prompt) = prompt_from(item).map_err(malformed)? {
                    prompts.push(prompt);
                }
            }
            let has_more = opt_bool(object, "has_more").map_err(malformed)? == Some(true);
            let last_id = opt_str(object, "last_id")
                .map_err(malformed)?
                .filter(|id| !id.is_empty());
            let Some(next) = last_id.filter(|_| has_more) else {
                return Ok(RewindPrompts {
                    prompts,
                    older_cursor: None,
                });
            };
            if !seen.insert(next.clone()) || cursor.as_deref() == Some(next.as_str()) {
                return Err(SessionError::InvalidPagination);
            }
            cursor = Some(next);
        }
        Ok(RewindPrompts {
            prompts,
            older_cursor: cursor,
        })
    }

    /// Continues a Claude session from just before its prompt `item_id`: the server forks the
    /// earlier history onto the same host and runner and links the source to the fork. The
    /// caller opens the fork with the prompt in its composer.
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`] before any request; [`SessionError::ReadOnly`] when
    /// the cached row is read-only or the server answers `403` (rewinding needs the owner);
    /// [`SessionError::SessionNotFound`] for its `404`; the write errors (a `400` for a running
    /// turn or another harness, a `409` while the session is already moving);
    /// [`SessionError::DeliveryUncertain`] when the answer is unreadable, since the fork may
    /// exist.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn rewind_session(
        &self,
        session_id: &str,
        item_id: &str,
    ) -> Result<Rewound, SessionError> {
        let result = self.post_rewind(session_id, item_id).await;
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn post_rewind(&self, session_id: &str, item_id: &str) -> Result<Rewound, SessionError> {
        self.cached_editable(session_id)?;
        validate_identifier(item_id)?;
        let path = format!("/v1/sessions/{session_id}/rewind");
        let prepared = self.prepare("POST", &path, &[], Some(&json!({"item_id": item_id})))?;
        let epoch = prepared.epoch;
        let response = self
            .write(prepared)
            .await
            .map_err(refused_write(session_id))?;
        let answer = acknowledgement(&path, &response)?;
        let mut state = lock(&self.state);
        if epoch != state.epoch {
            return Err(SessionError::NotConnected);
        }
        // The source gains a notice that links to the fork.
        state.request_rehydration(session_id);
        let mut rewound =
            Rewound::from_value(&answer).map_err(|detail| SessionError::DeliveryUncertain {
                detail: format!("{path}: {detail}"),
            })?;
        rewound.connection_scope = rewind_scope(&state, &rewound.session_id)?;
        Ok(rewound)
    }

    /// Puts a rewound prompt back in its new session's composer: the text, then each attachment
    /// it can read from the session or its inline `data:` URI. Session copies keep their file ID.
    /// A composer that already holds a draft keeps it.
    ///
    /// # Errors
    ///
    /// [`SessionError::NotConnected`]. A file that cannot be restored is named in
    /// [`RestoredPrompt::unrestored`] instead.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn restore_rewound_prompt(
        &self,
        rewound: &Rewound,
    ) -> Result<RestoredPrompt, SessionError> {
        let result = self.restore_rewound(rewound).await;
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn restore_rewound(&self, rewound: &Rewound) -> Result<RestoredPrompt, SessionError> {
        let session_id = rewound.session_id.as_str();
        validate_identifier(session_id)?;
        let (key, target, policy, epoch) = {
            let mut state = lock(&self.state);
            if rewind_scope(&state, session_id)? != rewound.connection_scope {
                return Err(SessionError::NotConnected);
            }
            let key = DraftKey::new(state.scope()?, session_id);
            let composer_key = (key.scope.clone(), key.session_id.clone());
            if state
                .composer
                .get(&composer_key)
                .is_some_and(|text| !text.trim().is_empty())
                || state.drafts.draft(&key).has_attachments()
            {
                return Ok(RestoredPrompt::default());
            }
            let (target, _) = Self::upload_target(&state, session_id)?;
            state.composer.insert(composer_key, rewound.prompt.clone());
            (key, target, state.attachment_policy.clone(), state.epoch)
        };
        let mut unrestored = Vec::new();
        for attachment in &rewound.attachments {
            let file = self.rewound_file(&target, attachment, &policy, epoch).await;
            let mut state = lock(&self.state);
            if state.epoch != epoch || !state.is_connected() {
                return Err(SessionError::NotConnected);
            }
            let staged = file.and_then(|(file, reference)| {
                state
                    .drafts
                    .add_with_reference(file, &key, reference)
                    .map_err(|error| error.to_string())
            });
            if let Err(reason) = staged {
                unrestored.push(UnrestoredAttachment {
                    filename: attachment.filename.clone(),
                    reason,
                });
            }
        }
        Ok(RestoredPrompt {
            text_restored: true,
            unrestored,
        })
    }

    /// One rewound attachment as a file to stage, or why it cannot be.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn rewound_file(
        &self,
        target: &UploadTarget,
        attachment: &RewindAttachment,
        policy: &FilesystemAttachments,
        epoch: u64,
    ) -> Result<(UploadFile, Option<UploadedAttachment>), String> {
        let filename = &attachment.filename;
        if let Some(uri) = attachment
            .image_url
            .as_deref()
            .or(attachment.file_data.as_deref())
        {
            return Ok((inline_file(uri, filename, policy)?, None));
        }
        let id = attachment
            .file_id
            .as_deref()
            .ok_or("the server returned neither a file nor its data")?;
        validate_identifier(id).map_err(|error| error.to_string())?;
        let path = format!(
            "/v1/sessions/{}/resources/files/{id}/content",
            target.session_id
        );
        let response = self
            .attachment_content(&path, Some(epoch))
            .await
            .map_err(|error| error.to_string())?;
        let file = copied_file(response, filename, policy)?;
        let copied = target.file_reference(id, filename, attachment.is_image);
        Ok((file, Some(copied)))
    }
}

/// What [`ClientCore::restore_rewound_prompt`] put back.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct RestoredPrompt {
    /// The prompt's text went into the composer; `false` when a draft was already there.
    pub text_restored: bool,
    /// Attachments that could not be restored; the user attaches them again.
    pub unrestored: Vec<UnrestoredAttachment>,
}

/// An attachment of a rewound prompt that is not in the new composer.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct UnrestoredAttachment {
    /// Its name.
    pub filename: String,
    /// Why it could not be restored.
    pub reason: String,
}

fn rewind_scope(state: &State, session: &str) -> Result<String, SessionError> {
    Ok(format!("{}:{}:{session}", state.epoch, state.scope()?))
}

fn copied_file(
    response: HttpResponse,
    filename: &str,
    policy: &FilesystemAttachments,
) -> Result<UploadFile, String> {
    check_content_status(response.status).map_err(|error| error.to_string())?;
    let media_type = response.header("Content-Type");
    let resolved = resolve_media_type_under(filename, media_type, policy)
        .map_err(|error| error.to_string())?;
    let limit = byte_limit(&resolved);
    if declared_size_exceeds(&response, limit).map_err(|error| error.to_string())? {
        return Err(AttachmentError::TooLarge { limit }.to_string());
    }
    UploadFile::under(filename, Some(&resolved), response.body, policy)
        .map_err(|error| error.to_string())
}

fn inline_file(
    uri: &str,
    filename: &str,
    policy: &FilesystemAttachments,
) -> Result<UploadFile, String> {
    let malformed = "its inline data is not a base64 data URI";
    let (header, payload) = uri
        .strip_prefix("data:")
        .and_then(|rest| rest.split_once(','))
        .ok_or(malformed)?;
    let mut parts = header.split(';');
    let media_type = parts
        .next()
        .filter(|value| value.contains('/'))
        .ok_or(malformed)?;
    if !parts.any(|part| part.eq_ignore_ascii_case("base64")) {
        return Err(malformed.to_owned());
    }
    let resolved = resolve_media_type_under(filename, Some(media_type), policy)
        .map_err(|error| error.to_string())?;
    let limit = byte_limit(&resolved);
    let payload = payload.trim();
    if payload.len() > limit.div_ceil(3) * 4 {
        return Err(AttachmentError::TooLarge { limit }.to_string());
    }
    let data = base64::engine::general_purpose::STANDARD
        .decode(payload)
        .map_err(|_| malformed)?;
    UploadFile::under(filename, Some(media_type), data, policy).map_err(|error| error.to_string())
}

#[cfg(test)]
#[path = "rewind_tests.rs"]
mod tests;
