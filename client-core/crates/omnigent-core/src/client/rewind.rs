//! `/rewind` for Claude sessions: the prompts the picker lists (`GET .../items?type=message`) and the rewind itself (`POST /v1/sessions/{id}/rewind`), as the web's `fetchRewindPrompts` and `rewindSession` do.

use std::collections::BTreeSet;

use base64::Engine as _;
use serde_json::{Value, json};

use super::json::Obj;
use super::requests::{
    acknowledgement, malformed, missing_session, page_query, refused_write, session_path,
    uncertain, validate_identifier,
};
use super::{ClientCore, SessionError, State, lock};
use crate::attachments::preview::{check_content_status, declared_size_exceeds};
use crate::attachments::{
    AttachmentError, DraftKey, FilesystemAttachments, UploadFile, UploadTarget, UploadedAttachment,
    byte_limit, resolve_media_type_under,
};
use crate::http::{HttpResponse, HttpTransport};
use crate::macros::pub_structs;

/// Message pages one read of the picker's prompts covers.
pub const REWIND_PROMPT_PAGES: usize = 5;
/// Items per page.
pub const REWIND_PROMPT_PAGE_SIZE: u32 = 200;

pub_structs! {
    #[derive(Debug, Clone, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct RewindPrompt => "Prompt listed in the `/rewind` picker." {
        pub item_id: String, pub text: String, pub created_at: Option<f64>,
    }
    #[derive(Debug, Clone, Default, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct RewindPrompts => "Batch of prompts, newest first." {
        pub prompts: Vec<RewindPrompt>, pub older_cursor: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct RewindAttachment => "Attachment carried from a rewound prompt." {
        pub is_image: bool, pub file_id: Option<String>, pub image_url: Option<String>,
        pub file_data: Option<String>, pub filename: String,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct Rewound => "Result of rewinding a session." {
        pub session_id: String, pub prompt: String, pub attachments: Vec<RewindAttachment>,
        pub attachments_incomplete: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default = ""))] pub connection_scope: String,
    }
}

impl Rewound {
    /// Decodes a `POST .../rewind` answer.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let obj = Obj::of(value, "rewind")?;
        decode_obj! { obj => Self {
            session_id: req_str, prompt: str_or, attachments: list("attachments", attachment_from),
            attachments_incomplete: bool, connection_scope = String::new(),
        }}
    }
}

fn attachment_from(value: &Value) -> Result<RewindAttachment, String> {
    let obj = Obj::of(value, "attachment")?;
    let kind = obj.req_str("type")?;
    if kind != "input_file" && kind != "input_image" {
        return Err(format!("attachment `type` {kind:?} is not a file or image"));
    }
    decode_obj! { obj => RewindAttachment {
        is_image = kind == "input_image", file_id: non_empty, image_url: non_empty,
        file_data: non_empty, filename: req_str,
    }}
}

fn prompt_from(item: &Value) -> Result<Option<RewindPrompt>, String> {
    let obj = Obj::of(item, "item")?;
    if obj.str("type")?.as_deref() != Some("message")
        || obj.str("role")?.as_deref() != Some("user")
        || obj.opt_bool("is_meta")? == Some(true)
    {
        return Ok(None);
    }
    let text = obj
        .opt_arr("content")?
        .into_iter()
        .flatten()
        .filter(|part| part.get("type").and_then(Value::as_str) == Some("input_text"))
        .filter_map(|part| part.get("text").and_then(Value::as_str))
        .collect::<Vec<_>>()
        .join("\n");
    Ok(Some(RewindPrompt {
        item_id: obj.req_str("id")?,
        text,
        created_at: obj.get("created_at").and_then(Value::as_f64),
    }))
}

impl<T: HttpTransport> ClientCore<T> {
    /// The session's prompts for the `/rewind` picker, newest first: up to [`REWIND_PROMPT_PAGES`] pages of its messages, from `after` (an earlier batch's `older_cursor`) or the newest.
    pub async fn rewind_prompts(
        &self,
        session_id: &str,
        after: Option<&str>,
    ) -> Result<RewindPrompts, SessionError> {
        dispatched!(self, {
            let path = session_path(session_id, "/items")?;
            let bad = malformed(&path);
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
                let obj = Obj::of(&page, "items page").map_err(&bad)?;
                prompts.extend(
                    obj.req_list("data", prompt_from)
                        .map_err(&bad)?
                        .into_iter()
                        .flatten(),
                );
                let Some(next) = obj.next_last_id().map_err(&bad)? else {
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
        })
    }

    /// Continues a Claude session from just before its prompt `item_id`: the server forks the earlier history onto the same host and runner and links the source to the fork.
    pub async fn rewind_session(
        &self,
        session_id: &str,
        item_id: &str,
    ) -> Result<Rewound, SessionError> {
        dispatched!(self, {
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
            let mut rewound = Rewound::from_value(&answer)
                .map_err(|detail| uncertain(format!("{path}: {detail}")))?;
            rewound.connection_scope = rewind_scope(&state, &rewound.session_id)?;
            Ok(rewound)
        })
    }

    /// Puts a rewound prompt back in its new session's composer: the text, then each attachment it can read from the session or its inline `data:` URI.
    pub async fn restore_rewound_prompt(
        &self,
        rewound: &Rewound,
    ) -> Result<RestoredPrompt, SessionError> {
        dispatched!(self, {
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
        })
    }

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

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct RestoredPrompt => "Outcome of restoring a rewound prompt." {
        pub text_restored: bool, pub unrestored: Vec<UnrestoredAttachment>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct UnrestoredAttachment => "Rewound attachment that could not be restored." {
        pub filename: String, pub reason: String,
    }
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
