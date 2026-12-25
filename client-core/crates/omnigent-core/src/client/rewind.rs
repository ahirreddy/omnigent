//! `/rewind` for Claude sessions.

use std::collections::BTreeSet;

use base64::Engine as _;
use serde_json::{Value, json};

use super::json::Obj;
use super::requests::{
    acknowledgement, malformed, missing_session, page_query, refused_write, session_path,
    uncertain, validate_identifier,
};
use super::{SessionError, State, lock};
use crate::attachments::preview::{check_content_status, declared_size_exceeds};
use crate::attachments::{
    AttachmentError, DraftKey, FilesystemAttachments, UploadFile, UploadTarget, UploadedAttachment,
    byte_limit, resolve_media_type_under,
};
use crate::http::HttpResponse;

pub const REWIND_PROMPT_PAGES: usize = 5;
pub const REWIND_PROMPT_PAGE_SIZE: u32 = 200;

client_records! {
    [Clone, PartialEq] uniffi pub struct RewindPrompt { item_id: String, text: String, created_at: Option<f64> }
    [Clone, Default, PartialEq] uniffi pub struct RewindPrompts { prompts: Vec<RewindPrompt>, older_cursor: Option<String> }
    [Clone, PartialEq, Eq] uniffi pub struct RewindAttachment {
        is_image: bool, file_id: Option<String>, image_url: Option<String>, file_data: Option<String>, filename: String,
    }
    [Clone, PartialEq, Eq] uniffi pub struct Rewound {
        session_id: String, prompt: String, attachments: Vec<RewindAttachment>,
        attachments_incomplete: bool, ?("") connection_scope: String,
    }
    [Clone, Default, PartialEq, Eq] uniffi pub struct RestoredPrompt { text_restored: bool, unrestored: Vec<UnrestoredAttachment> }
    [Clone, PartialEq, Eq] uniffi pub struct UnrestoredAttachment { filename: String, reason: String }
}
impl_fns! {
    Rewound {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, "rewind")?;
            decode_obj! { obj => Self {
                session_id: req_str, prompt: str_or, attachments: list("attachments", attachment_from),
                attachments_incomplete: bool, connection_scope = String::new(),
            }}
        };
    }
}
fns! {
    fn attachment_from(value: &Value) -> Result<RewindAttachment, String> => {
        let obj = Obj::of(value, "attachment")?;
        let kind = obj.req_str("type")?;
        if kind != "input_file" && kind != "input_image" {
            return Err(format!("attachment `type` {kind:?} is not a file or image"));
        }
        decode_obj! { obj => RewindAttachment {
            is_image = kind == "input_image", file_id: non_empty, image_url: non_empty, file_data: non_empty, filename: req_str,
        }}
    };
    fn prompt_from(item: &Value) -> Result<Option<RewindPrompt>, String> => {
        let obj = Obj::of(item, "item")?;
        if obj.str("type")?.as_deref() != Some("message") || obj.str("role")?.as_deref() != Some("user") || obj.opt_bool("is_meta")? == Some(true) {
            return Ok(None);
        }
        let text = obj.opt_arr("content")?.into_iter().flatten()
            .filter(|p| p.get("type").and_then(Value::as_str) == Some("input_text"))
            .filter_map(|p| p.get("text").and_then(Value::as_str)).collect::<Vec<_>>().join("\n");
        Ok(Some(RewindPrompt { item_id: obj.req_str("id")?, text, created_at: obj.get("created_at").and_then(Value::as_f64) }))
    };
    fn rewind_scope(state: &State, session: &str) -> Result<String, SessionError> => Ok(format!("{}:{}:{session}", state.epoch, state.scope()?));
    fn copied_file(response: HttpResponse, filename: &str, policy: &FilesystemAttachments) -> Result<UploadFile, String> => {
        check_content_status(response.status).map_err(|e| e.to_string())?;
        let resolved = resolve_media_type_under(filename, response.header("Content-Type"), policy).map_err(|e| e.to_string())?;
        let limit = byte_limit(&resolved);
        if declared_size_exceeds(&response, limit).map_err(|e| e.to_string())? { return Err(AttachmentError::TooLarge { limit }.to_string()); }
        UploadFile::under(filename, Some(&resolved), response.body, policy).map_err(|e| e.to_string())
    };
    fn inline_file(uri: &str, filename: &str, policy: &FilesystemAttachments) -> Result<UploadFile, String> => {
        let bad = "its inline data is not a base64 data URI";
        let (header, payload) = uri.strip_prefix("data:").and_then(|r| r.split_once(',')).ok_or(bad)?;
        let mut parts = header.split(';');
        let media_type = parts.next().filter(|v| v.contains('/')).ok_or(bad)?;
        if !parts.any(|p| p.eq_ignore_ascii_case("base64")) { return Err(bad.to_owned()); }
        let resolved = resolve_media_type_under(filename, Some(media_type), policy).map_err(|e| e.to_string())?;
        let limit = byte_limit(&resolved);
        let payload = payload.trim();
        if payload.len() > limit.div_ceil(3) * 4 { return Err(AttachmentError::TooLarge { limit }.to_string()); }
        let data = base64::engine::general_purpose::STANDARD.decode(payload).map_err(|_| bad)?;
        UploadFile::under(filename, Some(media_type), data, policy).map_err(|e| e.to_string())
    };
}
client_methods! {
    pub dispatched rewind_prompts(&self, session_id: &str, after: Option<&str>) -> RewindPrompts => {
        let path = session_path(session_id, "/items")?;
        let bad = malformed(&path);
        let (mut prompts, mut cursor, mut seen) = (Vec::new(), after.map(str::to_owned), BTreeSet::new());
        for _ in 0..REWIND_PROMPT_PAGES {
            let mut query = page_query(cursor.as_deref(), REWIND_PROMPT_PAGE_SIZE)?;
            query.push(("type", "message".to_owned()));
            let page = self.get_json(&path, &query).await.map_err(missing_session(session_id))?;
            let obj = Obj::of(&page, "items page").map_err(&bad)?;
            prompts.extend(obj.req_list("data", prompt_from).map_err(&bad)?.into_iter().flatten());
            let Some(next) = obj.next_last_id().map_err(&bad)? else { return Ok(RewindPrompts { prompts, older_cursor: None }); };
            if !seen.insert(next.clone()) || cursor.as_deref() == Some(next.as_str()) { return Err(SessionError::InvalidPagination); }
            cursor = Some(next);
        }
        Ok(RewindPrompts { prompts, older_cursor: cursor })
    };
    pub dispatched rewind_session(&self, session_id: &str, item_id: &str) -> Rewound => {
        self.cached_editable(session_id)?;
        validate_identifier(item_id)?;
        let path = format!("/v1/sessions/{session_id}/rewind");
        let prepared = self.prepare("POST", &path, &[], Some(&json!({"item_id": item_id})))?;
        let epoch = prepared.epoch;
        let response = self.write(prepared).await.map_err(refused_write(session_id))?;
        let answer = acknowledgement(&path, &response)?;
        let mut state = lock(&self.state);
        if epoch != state.epoch { return Err(SessionError::NotConnected); }
        state.request_rehydration(session_id);
        let mut rewound = Rewound::from_value(&answer).map_err(|d| uncertain(format!("{path}: {d}")))?;
        rewound.connection_scope = rewind_scope(&state, &rewound.session_id)?;
        Ok(rewound)
    };
    pub dispatched restore_rewound_prompt(&self, rewound: &Rewound) -> RestoredPrompt => {
        let session_id = rewound.session_id.as_str();
        validate_identifier(session_id)?;
        let (key, target, policy, epoch) = {
            let mut state = lock(&self.state);
            if rewind_scope(&state, session_id)? != rewound.connection_scope { return Err(SessionError::NotConnected); }
            let key = DraftKey::new(state.scope()?, session_id);
            let composer_key = (key.scope.clone(), key.session_id.clone());
            if state.composer.get(&composer_key).is_some_and(|t| !t.trim().is_empty()) || state.drafts.draft(&key).has_attachments() {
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
            if state.epoch != epoch || !state.is_connected() { return Err(SessionError::NotConnected); }
            let staged = file.and_then(|(file, reference)| state.drafts.add_with_reference(file, &key, reference).map_err(|e| e.to_string()));
            if let Err(reason) = staged { unrestored.push(UnrestoredAttachment { filename: attachment.filename.clone(), reason }); }
        }
        Ok(RestoredPrompt { text_restored: true, unrestored })
    };
    async fn rewound_file(&self, target: &UploadTarget, attachment: &RewindAttachment, policy: &FilesystemAttachments, epoch: u64) -> raw Result<(UploadFile, Option<UploadedAttachment>), String> => {
        let filename = &attachment.filename;
        if let Some(uri) = attachment.image_url.as_deref().or(attachment.file_data.as_deref()) {
            return Ok((inline_file(uri, filename, policy)?, None));
        }
        let id = attachment.file_id.as_deref().ok_or("the server returned neither a file nor its data")?;
        validate_identifier(id).map_err(|e| e.to_string())?;
        let path = format!("/v1/sessions/{}/resources/files/{id}/content", target.session_id);
        let response = self.attachment_content(&path, Some(epoch)).await.map_err(|e| e.to_string())?;
        Ok((copied_file(response, filename, policy)?, Some(target.file_reference(id, filename, attachment.is_image))))
    };
}

#[cfg(test)]
#[path = "rewind_tests.rs"]
mod tests;
