//! Writes to a session: messages, interrupts and decision answers (`POST /v1/sessions/{id}/events`
//! and the elicitation resolve route), plus attachment uploads and changed-file reads.
//!
//! Every message send is gated, in order:
//!
//! 1. the [`SubmissionLedger`](crate::ledger::SubmissionLedger) admits it (no send in flight, no
//!    unreviewed uncertain send) and the session's staged attachments are captured;
//! 2. the attachments are checked against the session, server and account
//!    ([`UploadTarget::validate_message_attachments`]);
//! 3. the session's cached row, when there is one, must not show it read-only, archived or
//!    unable to execute, and the session's live stream must be open and hydrated. No request is
//!    made for this: a session with no cached row is the server's to refuse, as is an offline
//!    host the row does not say can be woken;
//! 4. the `POST`. Its outcome completes the ledger operation and the attachment batch. The
//!    server's `403` is [`SessionError::ReadOnly`] and its `404`
//!    [`SessionError::SessionNotFound`].
//!
//! Composer messages carry a stable id. An ambiguous write stays blocked until its matching
//! receipt arrives or the user reviews it ([`ClientCore::acknowledge_uncertain_send`]).
//! A connection never made is not unclear: nothing was sent, so the send (or upload) fails with
//! [`SessionError::Transport`], the draft is kept and the next send is not blocked.
//! Messages ask the server to refuse rather than record a turn while the session's host is
//! offline: that refusal is [`SessionError::HostOffline`], and the caller keeps the message.

use serde_json::{Value, json};

use super::json::{as_object, opt_bool, opt_str};
use super::requests::{
    HOST_OFFLINE_HOLD_HEADER, address_built_request, connected_base_url, refused_write,
    validate_identifier,
};
use super::send_receipts::SendReceipt;
use super::{ChangedFilesFetch, ClientCore, ClientEvent, SessionError, State, lock};
use crate::attachments::{
    AttachmentDraft, AttachmentSubmission, DraftError, DraftItem, DraftItemId, DraftKey, HoldId,
    UploadAttempt, UploadError, UploadFile, UploadTarget, UploadUncertainty, UploadedAttachment,
};
use crate::auth::endpoint::DATABRICKS_ORG_HEADER;
use crate::auth::hosted::HostedConnection;
use crate::config::session::HOST_OFFLINE_REASON;
use crate::decisions::{Decision, DecisionError, DecisionResponse, ResolveError, ResolveRoute};
use crate::http::{HttpHeader, HttpRequest, HttpResponse, HttpTransport, TransportError};
use crate::ledger::{SubmissionOperation, SubmissionOutcome};

/// An Inbox reply refused because the session's host is offline (the web's wording).
const HOST_OFFLINE_REPLY: &str = "The host for this session is offline, so the reply wasn\u{2019}t sent. Try again once it reconnects.";

/// The server's acknowledgement of a message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MessageSubmission {
    /// The message was persisted or queued.
    pub queued: bool,
    /// The persisted item; it arrives again in `session.input.consumed.data.item_id`.
    pub item_id: Option<String>,
    /// A native-terminal pending input; cleared by `session.input.consumed.data.cleared_pending_id`.
    pub pending_id: Option<String>,
}

/// A submission still owned by the native harness queue.
#[derive(Debug, Clone, PartialEq, Eq, serde::Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct HarnessQueueItem {
    /// Harness-scoped identity.
    pub id: String,
    /// Human-readable message preview.
    pub text: String,
    /// Valid only for the queue and preceding turn observed by the runner.
    pub action: Option<String>,
}

/// The live queue and the scope of its Submit now action.
#[derive(Debug, Clone, PartialEq, Eq, serde::Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct HarnessQueue {
    /// All waiting messages, the first after interrupting, or one idle item.
    pub scope: String,
    /// The harness's waiting submissions, in order.
    pub items: Vec<HarnessQueueItem>,
}

/// A sent message and the composer state after it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MessageSent {
    /// The acknowledgement.
    pub submission: MessageSubmission,
    /// The composer text to show now: cleared when the sent draft was not edited meanwhile.
    pub draft: String,
}

/// The changed-files section of a session.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum ChangedFilesUpdate {
    /// The environment's changes.
    Loaded(#[cfg_attr(feature = "uniffi", uniffi(name = "files"))] Vec<ChangedFile>),
    /// The read failed; shown in place of the list.
    Unavailable(#[cfg_attr(feature = "uniffi", uniffi(name = "message"))] String),
}

/// One changed file.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
#[cfg_attr(feature = "uniffi", uniffi(name = "ChangedFileSummary"))]
pub struct ChangedFile {
    /// Workspace-relative path.
    pub path: String,
    /// `modified`, `added`, `deleted`, ...
    pub status: String,
}

enum Acknowledgement {
    Accepted(MessageSubmission),
    Denied(Option<String>),
}

fn acknowledgement(value: &Value) -> Result<Acknowledgement, String> {
    let object = as_object(value, "acknowledgement")?;
    let queued = opt_bool(object, "queued")?.ok_or("`queued` is missing")?;
    if opt_bool(object, "denied")? == Some(true) {
        return Ok(Acknowledgement::Denied(opt_str(object, "reason")?));
    }
    Ok(Acknowledgement::Accepted(MessageSubmission {
        queued,
        item_id: opt_str(object, "item_id")?,
        pending_id: opt_str(object, "pending_id")?,
    }))
}

/// The `message` event body: attachment blocks first, then the text unless it is blank.
fn message_body(text: &str, attachments: &[UploadedAttachment]) -> Value {
    timed_message_body("message", text, attachments)
}

fn timed_message_body(kind: &str, text: &str, attachments: &[UploadedAttachment]) -> Value {
    let mut content: Vec<Value> = attachments
        .iter()
        .map(|attachment| {
            let kind = if attachment.is_image {
                "input_image"
            } else {
                "input_file"
            };
            json!({"type": kind, "file_id": attachment.id, "filename": attachment.filename})
        })
        .collect();
    if !text.trim().is_empty() {
        content.push(json!({"type": "input_text", "text": text}));
    }
    json!({"type": kind, "data": {"role": "user", "content": content}})
}

fn changed_files(value: &Value) -> Result<Vec<ChangedFile>, String> {
    let entries = match value {
        Value::Array(entries) => entries,
        // The server answers `{object: "list", data: [...]}`; NativeLab fixtures use `entries`.
        Value::Object(object) => match object.get("data").or_else(|| object.get("entries")) {
            Some(Value::Array(entries)) => entries,
            _ => return Err("`data` is not an array".to_owned()),
        },
        _ => return Err("changes is not an object".to_owned()),
    };
    entries
        .iter()
        .map(|entry| {
            let object = as_object(entry, "change")?;
            Ok(ChangedFile {
                path: super::json::req_str(object, "path")?,
                status: opt_str(object, "status")?.unwrap_or_default(),
            })
        })
        .collect()
}

/// What a send posts for the composer text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SendPayload {
    /// A user `message` with the text and the staged attachments.
    Message,
    /// A user `message` whose `preamble` (one marker line per `@`-tagged workspace path, see
    /// [`crate::mentions::mention_preamble`]) goes ahead of the text.
    Mentioning {
        /// The marker lines.
        preamble: String,
    },
    /// A native harness submission with its explicit timing and optional mention preamble.
    NativeMessage {
        /// True for the harness's next-turn queue, false for live steering.
        queue_after_turn: bool,
        /// Marker lines for workspace mentions.
        preamble: String,
    },
    /// A skill run on the server (`slash_command`); the text is its typed invocation.
    Skill {
        /// The skill name.
        name: String,
        /// Everything after the name.
        arguments: String,
    },
    /// The harness's compact control (`compact`); the text is the typed `/compact`.
    Compact,
}

impl SendPayload {
    pub(super) fn message_preamble(&self) -> Option<&str> {
        match self {
            Self::Message => Some(""),
            Self::Mentioning { preamble } | Self::NativeMessage { preamble, .. } => Some(preamble),
            Self::Skill { .. } | Self::Compact => None,
        }
    }

    /// A user message (with or without tagged paths), rather than a command.
    const fn is_message(&self) -> bool {
        matches!(
            self,
            Self::Message | Self::Mentioning { .. } | Self::NativeMessage { .. }
        )
    }

    /// Whether it carries content of its own beyond the text.
    fn has_preamble(&self) -> bool {
        matches!(self, Self::Mentioning { preamble } | Self::NativeMessage { preamble, .. } if !preamble.trim().is_empty())
    }

    fn body(&self, text: &str, attachments: &[UploadedAttachment]) -> Value {
        match self {
            Self::Message => message_body(text, attachments),
            Self::Mentioning { preamble } => {
                message_body(&format!("{preamble}{text}"), attachments)
            }
            Self::NativeMessage {
                queue_after_turn,
                preamble,
            } => {
                let kind = if *queue_after_turn {
                    "queue_message"
                } else {
                    "steer_message"
                };
                timed_message_body(kind, &format!("{preamble}{text}"), attachments)
            }
            Self::Skill { name, arguments } => json!({
                "type": "slash_command",
                "data": {"kind": "skill", "name": name, "arguments": arguments},
            }),
            Self::Compact => json!({"type": "compact", "data": {}}),
        }
    }
}

/// The files a message carries.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum AttachmentSource {
    /// None.
    Nothing,
    /// The composer's staged files.
    Staged,
    /// The files held for a queued message.
    Held(HoldId),
}

/// An upload's org, cookie and authorization headers, from the connection still current as it
/// leaves.
pub(super) fn add_connection_headers(
    connection: Option<&HostedConnection>,
    request: &mut HttpRequest,
) {
    if let Some(connection) = connection {
        if let Some(org) = connection.endpoint().databricks_org_id() {
            request
                .headers
                .push(HttpHeader::new(DATABRICKS_ORG_HEADER, org));
        }
        request
            .headers
            .extend(connection.endpoint().cookie_header());
        if let Some(authorization) = connection.authorization() {
            request
                .headers
                .push(HttpHeader::new("Authorization", authorization.expose()));
        }
    }
}

/// Adds credentials and the resolved routing key without replaying a multipart write.
pub(super) fn upload_request(
    state: &State,
    target: &UploadTarget,
    file: &UploadFile,
    boundary: &str,
) -> Result<HttpRequest, UploadError> {
    let mut request = target.request(file, boundary)?;
    add_connection_headers(state.connection.as_ref(), &mut request);
    let _addressing = address_built_request(state, &mut request);
    Ok(request)
}

/// An answer that can't be encoded never reaches the server.
pub(super) fn malformed_answer(error: &ResolveError) -> SessionError {
    SessionError::MalformedResponse {
        detail: error.to_string(),
    }
}

/// An upload answered after its connection ended: it may have arrived on the old one.
pub(super) fn upload_outlived_connection() -> UploadError {
    UploadError::Uncertain(UploadUncertainty::Transport(TransportError::Other {
        message: "the connection ended while the upload was in flight".into(),
    }))
}

/// An upload's failure as the session errors read: no permission, or a session gone; a
/// connection never made, as a read's.
pub(super) fn upload_failure(session_id: &str, error: UploadError) -> SessionError {
    match error {
        UploadError::Unreachable(error) => SessionError::Transport(error),
        UploadError::Forbidden => SessionError::ReadOnly,
        UploadError::Rejected { status: 404 } => SessionError::SessionNotFound {
            session_id: session_id.to_owned(),
        },
        other => other.into(),
    }
}

/// What a send captured before its request went out.
struct SendGate {
    operation: SubmissionOperation,
    epoch: u64,
    payload: SendPayload,
    stable_id: Option<String>,
    reviewed_retry: bool,
    confirmed: Option<MessageSubmission>,
    batch: Option<AttachmentSubmission>,
    key: DraftKey,
}

impl<T: HttpTransport> ClientCore<T> {
    fn draft_key(&self, session_id: &str) -> Result<DraftKey, SessionError> {
        let scope = lock(&self.state).scope()?;
        Ok(DraftKey::new(scope, session_id))
    }

    /// Resolves a cold session's inherited host before staging a single, non-replayed upload.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub(super) async fn upload_state(
        &self,
        session_id: &str,
    ) -> Result<std::sync::MutexGuard<'_, State>, SessionError> {
        let epoch = lock(&self.state).epoch;
        self.resolve_session_host(session_id).await;
        let state = lock(&self.state);
        if state.epoch != epoch || !state.is_connected() {
            return Err(SessionError::NotConnected);
        }
        Ok(state)
    }

    pub(super) fn upload_target(
        state: &State,
        session_id: &str,
    ) -> Result<(UploadTarget, bool), SessionError> {
        let server = state.connected.as_ref().ok_or(SessionError::NotConnected)?;
        // The confirmed connection decides, not the host: an accounts server on 127.0.0.1 has
        // real users, and its uploads carry the signed-in account like any other server's.
        let local = state
            .connection
            .as_ref()
            .is_some_and(HostedConnection::is_single_user);
        let server_url = connected_base_url(&server.base_url)?;
        Ok((
            UploadTarget {
                server_url,
                session_id: session_id.to_owned(),
                user_id: (!local).then(|| server.user_id.clone()),
            },
            local,
        ))
    }

    /// The composer text the core tracks for `session_id` (empty when none was set).
    ///
    /// # Errors
    ///
    /// [`SessionError::NotConnected`].
    pub fn composer_text(&self, session_id: &str) -> Result<String, SessionError> {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state)
            .composer
            .get(&(key.scope, key.session_id))
            .cloned()
            .unwrap_or_default())
    }

    /// Records the composer text for `session_id`, so a send that completes after the user kept
    /// typing does not clear the newer text.
    ///
    /// # Errors
    ///
    /// [`SessionError::NotConnected`].
    pub fn update_composer(&self, session_id: &str, text: &str) -> Result<(), SessionError> {
        let key = self.draft_key(session_id)?;
        lock(&self.state)
            .composer
            .insert((key.scope, key.session_id), text.to_owned());
        Ok(())
    }

    /// Stages `file` in `session_id`'s attachment draft.
    ///
    /// # Errors
    ///
    /// [`SessionError::NotConnected`] and [`SessionError::Draft`].
    pub fn add_attachment(
        &self,
        session_id: &str,
        file: UploadFile,
    ) -> Result<DraftItemId, SessionError> {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state).drafts.add(file, &key)?)
    }

    /// Removes a staged file.
    ///
    /// # Errors
    ///
    /// [`SessionError::NotConnected`] and [`SessionError::Draft`].
    pub fn remove_attachment(
        &self,
        session_id: &str,
        item: DraftItemId,
    ) -> Result<(), SessionError> {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state).drafts.remove(&key, item)?)
    }

    /// `session_id`'s attachment draft.
    ///
    /// # Errors
    ///
    /// [`SessionError::NotConnected`].
    pub fn attachment_draft(&self, session_id: &str) -> Result<AttachmentDraft, SessionError> {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state).drafts.draft(&key).clone())
    }

    /// Moves `session_id`'s uploaded files out of its composer to go with a queued message;
    /// `None` when there are none. Returns the hold and its files.
    ///
    /// # Errors
    ///
    /// [`SessionError::NotConnected`]; [`SessionError::Draft`] while a file is not uploaded.
    pub fn hold_attachments(
        &self,
        session_id: &str,
    ) -> Result<Option<(HoldId, Vec<DraftItem>)>, SessionError> {
        let key = self.draft_key(session_id)?;
        let mut state = lock(&self.state);
        let Some(hold) = state.drafts.hold(&key)? else {
            return Ok(None);
        };
        Ok(Some((hold, state.drafts.held(&key, hold)?.to_vec())))
    }

    /// Puts a queued message's files back in `session_id`'s composer.
    ///
    /// # Errors
    ///
    /// [`SessionError::NotConnected`] and [`SessionError::Draft`] (no such hold, being sent, or
    /// no room in the draft).
    pub fn restore_held_attachments(
        &self,
        session_id: &str,
        hold: HoldId,
    ) -> Result<(), SessionError> {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state).drafts.restore(&key, hold)?)
    }

    /// Forgets a removed queued message's files.
    ///
    /// # Errors
    ///
    /// [`SessionError::NotConnected`] and [`SessionError::Draft`] (no such hold, or being sent).
    pub fn discard_held_attachments(
        &self,
        session_id: &str,
        hold: HoldId,
    ) -> Result<(), SessionError> {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state).drafts.discard(&key, hold)?)
    }

    /// Uploads one staged file to `session_id` with the multipart `boundary` (random in
    /// production). Checks the session's cached row first, with no request; the file is never
    /// uploaded twice.
    ///
    /// # Errors
    ///
    /// [`SessionError::Draft`] when the item cannot be uploaded now, the cached-row errors,
    /// [`SessionError::ReadOnly`] for the server's `403`, [`SessionError::SessionNotFound`] for
    /// its `404`, [`SessionError::Transport`] when no connection was made (the item is failed,
    /// not uncertain), and [`SessionError::Upload`] (a `401` also ends the connection).
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn upload_attachment(
        &self,
        session_id: &str,
        item: DraftItemId,
        boundary: &str,
    ) -> Result<UploadedAttachment, SessionError> {
        self.upload_attachment_using(session_id, item, boundary, true, |request, _| {
            self.transport.send(request)
        })
        .await
    }

    /// Uploads one staged file to a session this client just created, before its live stream
    /// opens (for the first message). Otherwise as [`Self::upload_attachment`].
    ///
    /// # Errors
    ///
    /// As [`Self::upload_attachment`] without `StreamNotReady`.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn upload_first_attachment(
        &self,
        session_id: &str,
        item: DraftItemId,
        boundary: &str,
    ) -> Result<UploadedAttachment, SessionError> {
        self.upload_attachment_using(session_id, item, boundary, false, |request, _| {
            self.transport.send(request)
        })
        .await
    }

    /// Uploads through the supplied transport, with an attempt-scoped progress reporter.
    ///
    /// # Errors
    ///
    /// As [`Self::upload_attachment`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn upload_attachment_using<
        F: Future<Output = Result<HttpResponse, TransportError>>,
    >(
        &self,
        session_id: &str,
        item: DraftItemId,
        boundary: &str,
        require_live_stream: bool,
        send: impl FnOnce(HttpRequest, UploadAttempt) -> F,
    ) -> Result<UploadedAttachment, SessionError> {
        validate_identifier(session_id)?;
        let key = self.draft_key(session_id)?;
        self.require_sendable(session_id, require_live_stream)?;
        let (attempt, file, target, request, epoch) = {
            let mut state = self.upload_state(session_id).await?;
            let (target, _) = Self::upload_target(&state, session_id)?;
            let file = state
                .drafts
                .draft(&key)
                .items()
                .iter()
                .find(|candidate| candidate.id() == item)
                .map(|candidate| candidate.file().clone())
                .ok_or(DraftError::UnknownItem)?;
            let attempt = state.drafts.begin_upload(&key, item)?;
            let request = match upload_request(&state, &target, &file, boundary) {
                Ok(request) => request,
                Err(error) => {
                    state.drafts.finish_upload(&attempt, Err(error.clone()))?;
                    return Err(error.into());
                }
            };
            (attempt, file, target, request, state.epoch)
        };
        let result = send(request, attempt.clone()).await;
        let mut state = lock(&self.state);
        let mapped = if state.epoch == epoch {
            target.response(&file, result)
        } else {
            Err(upload_outlived_connection())
        };
        state.drafts.finish_upload(&attempt, mapped.clone())?;
        if mapped == Err(UploadError::Unauthorized) {
            state.authentication_failed();
        }
        drop(state);
        self.dispatch();
        mapped.map_err(|error| upload_failure(session_id, error))
    }

    /// Applies a progress callback only while its original request owns the item.
    #[must_use]
    pub fn report_attachment_progress(&self, attempt: &UploadAttempt, fraction: f64) -> bool {
        lock(&self.state)
            .drafts
            .update_progress(attempt, fraction)
            .is_ok()
    }

    /// The check every message and upload runs, with no request: the session's cached row, when
    /// there is one, is editable, not archived and able to execute, and the session's live
    /// stream is open and hydrated.
    pub(super) fn require_sendable(
        &self,
        session_id: &str,
        require_live_stream: bool,
    ) -> Result<(), SessionError> {
        if let Some(summary) = self.cached_editable(session_id)? {
            if summary.is_archived {
                return Err(SessionError::Archived);
            }
            // Only a full read says whether an offline host can be woken: a row that never
            // had one leaves an offline host to the server.
            let unavailable = summary.configuration.as_ref().and_then(|configuration| {
                let reason = configuration.execution_unavailable_reason()?;
                (reason != HOST_OFFLINE_REASON || configuration.host_resumable.is_some())
                    .then_some(reason)
            });
            // A session created here sends its first message before its machine is known to be
            // up: a new sandbox has no host until it starts, and the server holds the message.
            let unavailable = unavailable.filter(|_| {
                !lock(&self.state)
                    .awaiting_first_message
                    .contains(session_id)
            });
            if let Some(reason) = unavailable {
                return Err(SessionError::ExecutionUnavailable {
                    reason: reason.to_owned(),
                });
            }
        }
        if require_live_stream && !lock(&self.state).live_sessions.contains(session_id) {
            return Err(SessionError::StreamNotReady);
        }
        Ok(())
    }

    /// Sends `text` and every uploaded attachment staged for `session_id`, through the full
    /// send gate (see the [module docs](self)).
    ///
    /// # Errors
    ///
    /// [`SessionError::EmptyMessage`] when there is neither text nor an attachment;
    /// [`SessionError::Ledger`] and [`SessionError::Draft`] when a send is in flight, unreviewed
    /// or attachments are not uploaded; [`SessionError::Upload`] for attachments of another
    /// session; the cached-row errors; [`SessionError::ReadOnly`] for the server's `403` and
    /// [`SessionError::SessionNotFound`] for its `404`; [`SessionError::MessageDenied`] for a
    /// policy denial; and the write errors, of which only [`SessionError::DeliveryUncertain`]
    /// may have delivered.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn send_message(
        &self,
        session_id: &str,
        text: &str,
    ) -> Result<MessageSent, SessionError> {
        let result = self.send(session_id, text, true).await;
        self.dispatch();
        result
    }

    /// Sends `text` with the `@`-tagged workspace `paths` as marker lines ahead of it, through
    /// the same gate as [`Self::send_message`]. The composer keeps only `text`.
    ///
    /// # Errors
    ///
    /// As [`Self::send_message`]; text-less paths are a message of their own.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn send_message_mentioning(
        &self,
        session_id: &str,
        text: &str,
        harness: Option<&str>,
        paths: &[String],
    ) -> Result<MessageSent, SessionError> {
        let payload = SendPayload::Mentioning {
            preamble: crate::mentions::mention_preamble(harness, paths),
        };
        let result = self
            .send_payload(session_id, text, &payload, true, AttachmentSource::Staged)
            .await;
        self.dispatch();
        result
    }

    /// Sends a queued message: `text` with the files of `hold` (none when `None`) and the
    /// `@`-tagged `paths` ahead of it, through the same gate as [`Self::send_message`]. The
    /// composer's own staged files stay in its draft.
    ///
    /// # Errors
    ///
    /// As [`Self::send_message`]; [`SessionError::Draft`] for a hold this session does not have.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn send_queued_message(
        &self,
        session_id: &str,
        text: &str,
        hold: Option<HoldId>,
        harness: Option<&str>,
        paths: &[String],
    ) -> Result<MessageSent, SessionError> {
        let payload = if paths.is_empty() {
            SendPayload::Message
        } else {
            SendPayload::Mentioning {
                preamble: crate::mentions::mention_preamble(harness, paths),
            }
        };
        let attachments = hold.map_or(AttachmentSource::Nothing, AttachmentSource::Held);
        let result = self
            .send_payload(session_id, text, &payload, true, attachments)
            .await;
        self.dispatch();
        result
    }

    /// Reads waiting submissions from the live native harness.
    ///
    /// # Errors
    ///
    /// Returns transport, session and decoding errors.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn harness_queue(
        &self,
        session_id: &str,
    ) -> Result<Option<HarnessQueue>, SessionError> {
        validate_identifier(session_id)?;
        let path = format!("/v1/sessions/{session_id}/native_queue");
        let request = self.prepare("GET", &path, &[], None)?;
        let value = match self.read_json(request, &path).await {
            Err(SessionError::HttpStatus { status: 404 | 405 }) => {
                let snapshot = format!("/v1/sessions/{session_id}");
                let request = self.prepare(
                    "GET",
                    &snapshot,
                    &[("include_items", "false".to_owned())],
                    None,
                )?;
                let value = self.read_json(request, &snapshot).await?;
                let pending = value.get("pending_inputs").and_then(Value::as_array);
                let mut items = Vec::new();
                for input in pending.into_iter().flatten() {
                    let input: omnigent_protocol::sessions::PendingInput =
                        serde_json::from_value(input.clone()).map_err(|err| {
                            SessionError::MalformedResponse {
                                detail: err.to_string(),
                            }
                        })?;
                    let text = omnigent_protocol::content::visible_text(&input.content);
                    items.push(HarnessQueueItem {
                        id: input.pending_id,
                        text: if text.is_empty() {
                            "Attachment".to_owned()
                        } else {
                            text
                        },
                        action: None,
                    });
                }
                return Ok(Some(HarnessQueue {
                    scope: "pending".to_owned(),
                    items,
                }));
            }
            read => read?,
        };
        if value.get("acknowledged_by").and_then(Value::as_str) != Some("harness") {
            return Ok(None);
        }
        serde_json::from_value(value)
            .map(Some)
            .map_err(|err| SessionError::MalformedResponse {
                detail: err.to_string(),
            })
    }

    /// Advances an already admitted submission without posting its contents again.
    ///
    /// # Errors
    ///
    /// Fails if the referenced queue changed or the host cannot confirm the action.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn start_harness_queue(
        &self,
        session_id: &str,
        action: &str,
    ) -> Result<(), SessionError> {
        validate_identifier(session_id)?;
        validate_identifier(action)?;
        let path = format!("/v1/sessions/{session_id}/native_queue/{action}");
        let reply = self.write_json("POST", &path, &json!({})).await?;
        if reply.get("acknowledged_by").and_then(Value::as_str) != Some("harness") {
            return Err(SessionError::MalformedResponse {
                detail: "The host did not confirm the queue action.".to_owned(),
            });
        }
        Ok(())
    }

    /// Reads the live harness's explicit queue and steer capabilities.
    ///
    /// # Errors
    ///
    /// The normal read errors. Older servers without this route advertise neither mode.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn native_submission_modes(
        &self,
        session_id: &str,
    ) -> Result<(bool, bool), SessionError> {
        validate_identifier(session_id)?;
        let path = format!("/v1/sessions/{session_id}/native_submission_modes");
        let request = self.prepare("GET", &path, &[], None)?;
        // A session may support native input before the server-wide event list is refreshed.
        let value = match self.read_json(request, &path).await {
            Err(SessionError::HttpStatus { status: 404 | 405 }) => return Ok((false, false)),
            read => read?,
        };
        if value.get("acknowledged_by").and_then(Value::as_str) != Some("harness") {
            return Ok((false, false));
        }
        let modes = value
            .get("modes")
            .and_then(Value::as_array)
            .ok_or_else(|| SessionError::MalformedResponse {
                detail: format!("{path}: expected an array of submission modes"),
            })?;
        Ok((
            modes.iter().any(|v| v == "queue"),
            modes.iter().any(|v| v == "steer"),
        ))
    }

    /// Submits a queued composer's contents directly with a harness-native timing choice.
    ///
    /// # Errors
    ///
    /// As for [`Self::send_queued_message`].
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn submit_native_message(
        &self,
        session_id: &str,
        text: &str,
        hold: Option<HoldId>,
        harness: Option<&str>,
        paths: &[String],
        queue_after_turn: bool,
    ) -> Result<MessageSent, SessionError> {
        let payload = SendPayload::NativeMessage {
            queue_after_turn,
            preamble: crate::mentions::mention_preamble(harness, paths),
        };
        let attachments = hold.map_or(AttachmentSource::Nothing, AttachmentSource::Held);
        let result = self
            .send_payload(session_id, text, &payload, true, attachments)
            .await;
        self.dispatch();
        result
    }

    /// Sends the composer `text` as `payload` through the same gate as
    /// [`Self::send_message`]. A skill or compact control never carries attachments.
    ///
    /// # Errors
    ///
    /// As [`Self::send_message`], plus [`SessionError::Draft`] when attachments are staged for
    /// a skill or compact control.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn send_command(
        &self,
        session_id: &str,
        text: &str,
        payload: SendPayload,
    ) -> Result<MessageSent, SessionError> {
        let result = self
            .send_payload(session_id, text, &payload, true, AttachmentSource::Staged)
            .await;
        self.dispatch();
        result
    }

    /// Sends `text` to a workflow run's session from a page other than its chat, such as Stop or
    /// Continue on a run's row. `workflow_run_id` names the run, so the server refuses it once
    /// the session has started another run. Never retried.
    ///
    /// # Errors
    ///
    /// `InvalidIdentifier` before any request; the write errors;
    /// [`SessionError::MessageDenied`] for a policy denial.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn send_workflow_run_message(
        &self,
        session_id: &str,
        workflow_run_id: &str,
        text: &str,
    ) -> Result<MessageSubmission, SessionError> {
        let result = async {
            validate_identifier(session_id)?;
            validate_identifier(workflow_run_id)?;
            let path = format!("/v1/sessions/{session_id}/events");
            let mut body = message_body(text, &[]);
            if let Some(event) = body.as_object_mut() {
                event.insert("workflow_run_id".to_owned(), json!(workflow_run_id));
            }
            let value = self
                .write_json("POST", &path, &body)
                .await
                .map_err(refused_write(session_id))?;
            match acknowledgement(&value).map_err(|detail| SessionError::DeliveryUncertain {
                detail: format!("unreadable {path} acknowledgement: {detail}"),
            })? {
                Acknowledgement::Accepted(submission) => Ok(submission),
                Acknowledgement::Denied(reason) => Err(SessionError::MessageDenied { reason }),
            }
        }
        .await;
        self.dispatch();
        result
    }

    /// Sends `text` alone to a session that is not open here (the Inbox's reply): the same
    /// ledger and cached-row check as [`Self::send_message`], without the live-stream
    /// requirement and without the composer's staged attachments.
    ///
    /// # Errors
    ///
    /// As [`Self::send_message`], less [`SessionError::StreamNotReady`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn send_reply(
        &self,
        session_id: &str,
        text: &str,
    ) -> Result<MessageSent, SessionError> {
        let result = self
            .send_payload(
                session_id,
                text,
                &SendPayload::Message,
                false,
                AttachmentSource::Nothing,
            )
            .await
            .map_err(|error| match error {
                // The Inbox keeps the reply in its field rather than holding it for the host.
                SessionError::HostOffline { .. } => SessionError::HostOffline {
                    message: HOST_OFFLINE_REPLY.to_owned(),
                },
                other => other,
            });
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub(crate) async fn send(
        &self,
        session_id: &str,
        text: &str,
        require_live_stream: bool,
    ) -> Result<MessageSent, SessionError> {
        self.send_payload(
            session_id,
            text,
            &SendPayload::Message,
            require_live_stream,
            AttachmentSource::Staged,
        )
        .await
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn send_payload(
        &self,
        session_id: &str,
        text: &str,
        payload: &SendPayload,
        require_live_stream: bool,
        attachments: AttachmentSource,
    ) -> Result<MessageSent, SessionError> {
        let gate = self.begin_send(session_id, text, payload, attachments)?;
        let expectation = gate
            .confirmed
            .is_none()
            .then(|| self.expect_turn(session_id, &gate.payload))
            .flatten();
        let mut result = match &gate.confirmed {
            Some(confirmed) => Ok(confirmed.clone()),
            None => {
                self.deliver(session_id, text, &gate, require_live_stream)
                    .await
            }
        };
        let uncertain = result
            .as_ref()
            .is_err_and(|error| error.submission_outcome() == SubmissionOutcome::Uncertain);
        if uncertain
            && gate.stable_id.is_some()
            && lock(&self.state).request_send_history(&gate.key)
        {
            // A failed receipt read leaves the original POST error and its review flow intact.
            let _verification = self
                .conversation(session_id, super::sessions::DEFAULT_PAGE_LIMIT)
                .await;
        }
        let mut state = lock(&self.state);
        if (uncertain || gate.reviewed_retry)
            && let Some(confirmed) = state
                .send_receipts
                .get(&gate.key)
                .and_then(|receipt| receipt.confirmed.clone())
        {
            state.awaiting_first_message.remove(session_id);
            result = Ok(confirmed);
        }
        let outcome = match &result {
            Ok(_) => SubmissionOutcome::Accepted,
            Err(error) => error.submission_outcome(),
        };
        // A retry blocked locally cannot resolve the original unknown delivery.
        let keep_reviewed = gate.reviewed_retry
            && result.as_ref().is_err_and(|error| {
                !matches!(
                    error,
                    SessionError::Rejected { .. } | SessionError::MessageDenied { .. }
                )
            });
        if outcome != SubmissionOutcome::Uncertain && !keep_reviewed {
            state.send_receipts.remove(&gate.key);
        }
        if let Some(expectation) = expectation.filter(|_| outcome != SubmissionOutcome::Accepted) {
            state.end_turn_expectation(session_id, expectation);
        }
        let current = state
            .composer
            .get(&(gate.key.scope.clone(), gate.key.session_id.clone()))
            .cloned()
            .unwrap_or_else(|| text.to_owned());
        let resolution = state.ledger.complete(&gate.operation, outcome, &current)?;
        if let Some(batch) = &gate.batch {
            state.drafts.finish_submission(batch, outcome)?;
        }
        if outcome != SubmissionOutcome::Rejected {
            state.request_rehydration(session_id);
        }
        let submission = result?;
        state.composer.insert(
            (gate.key.scope.clone(), gate.key.session_id.clone()),
            resolution.draft.clone(),
        );
        Ok(MessageSent {
            submission,
            draft: resolution.draft,
        })
    }

    fn begin_send(
        &self,
        session_id: &str,
        text: &str,
        payload: &SendPayload,
        attachments: AttachmentSource,
    ) -> Result<SendGate, SessionError> {
        validate_identifier(session_id)?;
        let mut state = lock(&self.state);
        let key = DraftKey::new(state.scope()?, session_id);
        let has_attachments = match attachments {
            AttachmentSource::Nothing => false,
            AttachmentSource::Staged => state.drafts.draft(&key).has_attachments(),
            AttachmentSource::Held(hold) => !state.drafts.held(&key, hold)?.is_empty(),
        };
        if text.trim().is_empty() && !has_attachments && !payload.has_preamble() {
            return Err(SessionError::EmptyMessage);
        }
        if has_attachments && !payload.is_message() {
            return Err(DraftError::NotReady.into());
        }
        if attachments == AttachmentSource::Staged
            && has_attachments
            && !state.drafts.can_submit(&key)
        {
            return Err(DraftError::NotReady.into());
        }
        let operation = state.ledger.begin(&key.scope, session_id, text)?;
        let captured = match attachments {
            _ if !has_attachments => Ok(None),
            AttachmentSource::Held(hold) => {
                state.drafts.begin_held_submission(&key, hold).map(Some)
            }
            _ => state.drafts.begin_submission(&key).map(Some),
        };
        let batch = match captured {
            Ok(batch) => batch,
            Err(error) => {
                state
                    .ledger
                    .complete(&operation, SubmissionOutcome::Rejected, text)?;
                return Err(error.into());
            }
        };
        let mut reviewed_retry = false;
        let mut confirmed = None;
        let mut effective_payload = payload.clone();
        let stable_id = if let Some(receipt) = state.send_receipts.get_mut(&key)
            && let Some(original) = receipt.matching_native_payload(text, payload, batch.as_ref())
        {
            reviewed_retry = true;
            effective_payload.clone_from(original);
            confirmed.clone_from(&receipt.confirmed);
            receipt.batch.clone_from(&batch);
            Some(receipt.stable_id.clone())
        } else {
            state.send_receipts.remove(&key);
            self.submission_seed
                .filter(|_| payload.is_message())
                .map(|seed| {
                    let id = format!("{seed:016x}{:016x}", operation.id().get());
                    state.send_receipts.insert(
                        key.clone(),
                        SendReceipt::new(session_id, id.clone(), text, payload, batch.clone()),
                    );
                    id
                })
        };
        Ok(SendGate {
            operation,
            epoch: state.epoch,
            payload: effective_payload,
            stable_id,
            reviewed_retry,
            confirmed,
            batch,
            key,
        })
    }

    /// Tells the host a message to `session_id` is leaving, before it does, so the open
    /// conversation shows working (see [`ClientEvent::TurnExpected`]). Returns the expectation;
    /// `None` for a compact, which shows its own progress and may start no turn.
    fn expect_turn(&self, session_id: &str, payload: &SendPayload) -> Option<u64> {
        if matches!(
            payload,
            SendPayload::Compact
                | SendPayload::NativeMessage {
                    queue_after_turn: true,
                    ..
                }
        ) {
            return None;
        }
        let expectation = {
            let mut state = lock(&self.state);
            state.turn_expectations += 1;
            let expectation = state.turn_expectations;
            state.events.push(ClientEvent::TurnExpected {
                session_id: session_id.to_owned(),
                expectation,
            });
            expectation
        };
        self.dispatch();
        Some(expectation)
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn deliver(
        &self,
        session_id: &str,
        text: &str,
        gate: &SendGate,
        require_live_stream: bool,
    ) -> Result<MessageSubmission, SessionError> {
        let attachments = gate
            .batch
            .as_ref()
            .map(|batch| batch.attachments().to_vec())
            .unwrap_or_default();
        let (target, local) = Self::upload_target(&lock(&self.state), session_id)?;
        target.validate_message_attachments(&attachments, local)?;
        self.post_message(
            session_id,
            text,
            &gate.payload,
            &attachments,
            require_live_stream,
            gate.stable_id.as_deref().map(|id| (id, gate.epoch)),
        )
        .await
    }

    /// Checks the session can take a message and posts `payload` to its events route, outside
    /// the submission ledger: for a send its caller has gated, or one that is not the
    /// composer's.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub(super) async fn post_message(
        &self,
        session_id: &str,
        text: &str,
        payload: &SendPayload,
        attachments: &[UploadedAttachment],
        require_live_stream: bool,
        identity: Option<(&str, u64)>,
    ) -> Result<MessageSubmission, SessionError> {
        self.require_sendable(session_id, require_live_stream)?;
        let path = format!("/v1/sessions/{session_id}/events");
        let mut body = payload.body(text, attachments);
        if let Some((stable_id, _)) = identity
            && let Some(data) = body.get_mut("data").and_then(Value::as_object_mut)
        {
            data.insert("stable_id".to_owned(), Value::from(stable_id));
        }
        let mut prepared = self.prepare("POST", &path, &[], Some(&body))?;
        if identity.is_some_and(|(_, epoch)| epoch != prepared.epoch) {
            return Err(SessionError::NotConnected);
        }
        if payload.is_message() {
            // The caller keeps a message refused for an offline host, so none is recorded.
            prepared
                .request
                .headers
                .push(HttpHeader::new(HOST_OFFLINE_HOLD_HEADER, "on"));
        }
        let response = self
            .write(prepared)
            .await
            .map_err(refused_write(session_id))?;
        let value: Value = serde_json::from_slice(&response.body).map_err(|error| {
            SessionError::DeliveryUncertain {
                detail: format!("unreadable acknowledgement from {path}: {error}"),
            }
        })?;
        match acknowledgement(&value).map_err(|detail| SessionError::DeliveryUncertain {
            detail: format!("unreadable {path} acknowledgement: {detail}"),
        })? {
            Acknowledgement::Accepted(submission) => {
                if matches!(payload, SendPayload::NativeMessage { .. })
                    && (!submission.queued
                        || value.get("acknowledged_by").and_then(Value::as_str) != Some("harness"))
                {
                    return Err(SessionError::DeliveryUncertain {
                        detail: "The harness has not confirmed this submission.".to_owned(),
                    });
                }
                if payload.is_message() {
                    lock(&self.state).awaiting_first_message.remove(session_id);
                }
                Ok(submission)
            }
            Acknowledgement::Denied(reason) => Err(SessionError::MessageDenied { reason }),
        }
    }

    /// Records that the user reviewed the uncertain send to `session_id`, unblocking the next
    /// one. Returns whether it was uncertain.
    ///
    /// # Errors
    ///
    /// [`SessionError::NotConnected`].
    pub fn acknowledge_uncertain_send(&self, session_id: &str) -> Result<bool, SessionError> {
        let key = self.draft_key(session_id)?;
        let mut state = lock(&self.state);
        let attachments = state.drafts.acknowledge_uncertainty(&key);
        let message = state.ledger.acknowledge_uncertainty(&key.scope, session_id);
        // The ledger unlocks manual retries. A native retry keeps its original mode and id.
        if message
            && state
                .send_receipts
                .get(&key)
                .is_none_or(|receipt| !receipt.is_native())
        {
            state.send_receipts.remove(&key);
        }
        Ok(attachments || message)
    }

    /// Whether a send to `session_id` is in flight or unreviewed.
    ///
    /// # Errors
    ///
    /// [`SessionError::NotConnected`].
    pub fn is_send_blocked(&self, session_id: &str) -> Result<bool, SessionError> {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state).ledger.is_blocked(&key.scope, session_id))
    }

    /// Cancels the session's active turn (`type: "interrupt"`, never the owner-only
    /// `stop_session`) with one request.
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`]; [`SessionError::ReadOnly`] from the cached row or
    /// the server's `403`; [`SessionError::SessionNotFound`] for its `404`; the write errors.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn interrupt(&self, session_id: &str) -> Result<(), SessionError> {
        let result = self.interrupt_session(session_id).await;
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn interrupt_session(&self, session_id: &str) -> Result<(), SessionError> {
        self.cached_editable(session_id)?;
        let path = format!("/v1/sessions/{session_id}/events");
        let body = json!({"type": "interrupt", "data": {}});
        self.write(self.prepare("POST", &path, &[], Some(&body))?)
            .await
            .map_err(refused_write(session_id))?;
        lock(&self.state).request_rehydration(session_id);
        Ok(())
    }

    /// Answers the pending decision `decision_id` shown in `session_id`, after reading the
    /// session once so a stale card is never answered. A card mirrored from a child session posts
    /// to the child, whose cached row must not show it read-only.
    ///
    /// # Errors
    ///
    /// [`SessionError::Decision`] when the card is gone or the answer is not one it offered (no
    /// write is made), the read errors, [`SessionError::ReadOnly`] (from the read, the child's
    /// cached row or the server's `403`), [`SessionError::SessionNotFound`] and the write errors.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn resolve_decision(
        &self,
        session_id: &str,
        decision_id: &str,
        response: &DecisionResponse,
    ) -> Result<(), SessionError> {
        let result = self.resolve(session_id, decision_id, response).await;
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn resolve(
        &self,
        session_id: &str,
        decision_id: &str,
        response: &DecisionResponse,
    ) -> Result<(), SessionError> {
        validate_identifier(decision_id)?;
        // The core keeps no decisions, so this one read supplies the card the answer is checked
        // against, and with it the caller's permission.
        let (decoded, epoch) = self.fetch_snapshot(session_id).await?;
        let summary = lock(&self.state).accept_projection(&decoded.projection, epoch)?;
        if summary.is_read_only {
            return Err(SessionError::ReadOnly);
        }
        let decision = decoded
            .snapshot
            .pending_elicitations
            .iter()
            .find(|request| request.elicitation_id == decision_id)
            .map(|request| Decision::from_request(request, session_id))
            .ok_or_else(|| DecisionError::NotFound {
                decision_id: decision_id.to_owned(),
            })?;
        let request = decision.resolve_request(response)?;
        if request.session_id != session_id {
            self.cached_editable(&request.session_id)?;
            // The child runs on this session's runner. An answer sent to another replica is
            // accepted and dropped there, so it must be keyed like this session's requests.
            lock(&self.state)
                .routing
                .record_ancestor(&request.session_id, session_id);
        }
        let body = request
            .body(ResolveRoute::Dedicated)
            .map_err(|error| malformed_answer(&error))?;
        let path = format!(
            "/v1/sessions/{}/elicitations/{}/resolve",
            request.session_id, request.elicitation_id
        );
        self.write(self.prepare("POST", &path, &[], Some(&body))?)
            .await
            .map_err(refused_write(&request.session_id))?;
        let mut state = lock(&self.state);
        state.request_rehydration(session_id);
        if request.session_id != session_id {
            state.request_rehydration(&request.session_id);
        }
        Ok(())
    }

    /// The decisions `session_id` is waiting on now, read fresh from the server (mirrored child
    /// cards included), whether or not the session is open. Hosts use it to check that a request
    /// shown outside the app, such as in a notification, is still current before acting on it.
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`] before any request, and the read errors.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn pending_decisions(&self, session_id: &str) -> Result<Vec<Decision>, SessionError> {
        let result = self.fetch_snapshot(session_id).await.map(|(decoded, _)| {
            decoded
                .snapshot
                .pending_elicitations
                .iter()
                .map(|request| Decision::from_request(request, session_id))
                .collect()
        });
        self.dispatch();
        result
    }

    /// Handles `session.changed_files.invalidated` for `session_id`: one session-scoped read of
    /// the environment's changes, published as [`ClientEvent::ChangedFiles`]. Nothing is read
    /// for a session that is not live. An invalidation that arrives while a read is in flight
    /// makes that read repeat once it finishes, instead of starting a second one.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn invalidate_changed_files(&self, session_id: &str, environment_id: &str) {
        self.load_changed_files(session_id, environment_id).await;
        self.dispatch();
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub(super) async fn load_changed_files(
        &self,
        session_id: &str,
        environment_id: &str,
    ) -> Option<ChangedFilesUpdate> {
        let key = (session_id.to_owned(), environment_id.to_owned());
        let connection_epoch = {
            let mut state = lock(&self.state);
            if !state.live_sessions.contains(session_id) {
                return None;
            }
            let fetch = state.changed_files.entry(key.clone()).or_default();
            fetch.epoch = fetch.epoch.wrapping_add(1);
            if fetch.in_flight {
                return None;
            }
            fetch.in_flight = true;
            state.epoch
        };
        loop {
            let started = lock(&self.state)
                .changed_files
                .get(&key)
                .map_or(0, |fetch| fetch.epoch);
            let update = match self.fetch_changed_files(session_id, environment_id).await {
                Ok(files) => ChangedFilesUpdate::Loaded(files),
                Err(error) => {
                    ChangedFilesUpdate::Unavailable(format!("Changed files unavailable: {error}"))
                }
            };
            let mut state = lock(&self.state);
            if state.epoch != connection_epoch || !state.live_sessions.contains(session_id) {
                state.changed_files.remove(&key);
                return None;
            }
            let fetch = state.changed_files.entry(key.clone()).or_default();
            if fetch.epoch != started {
                continue;
            }
            *fetch = ChangedFilesFetch {
                epoch: fetch.epoch,
                in_flight: false,
            };
            state.events.push(ClientEvent::ChangedFiles {
                session_id: session_id.to_owned(),
                environment_id: environment_id.to_owned(),
                update: update.clone(),
            });
            return Some(update);
        }
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn fetch_changed_files(
        &self,
        session_id: &str,
        environment_id: &str,
    ) -> Result<Vec<ChangedFile>, SessionError> {
        validate_identifier(session_id)?;
        validate_identifier(environment_id)?;
        let path =
            format!("/v1/sessions/{session_id}/resources/environments/{environment_id}/changes");
        let value = self.get_json(&path, &[]).await?;
        changed_files(&value).map_err(|detail| SessionError::MalformedResponse {
            detail: format!("{path}: {detail}"),
        })
    }
}

#[cfg(test)]
mod changed_files_tests {
    use super::{ChangedFile, UploadedAttachment, changed_files, message_body};
    use serde_json::{Value, json};

    #[test]
    fn server_list_envelope_decodes() {
        let recorded: Value = serde_json::from_str(include_str!(
            "../../../../fixtures/workspace/recorded-changes.json"
        ))
        .unwrap();
        let files = changed_files(&recorded["response"]).unwrap();
        assert_eq!(
            files.first(),
            Some(&ChangedFile {
                path: "src/new_file.rs".into(),
                status: "created".into(),
            })
        );
    }

    #[test]
    fn a_bare_array_decodes_and_a_scalar_is_an_error() {
        let files = changed_files(&json!([{"path": "a.rs", "status": "added"}])).unwrap();
        assert_eq!(
            files,
            [ChangedFile {
                path: "a.rs".into(),
                status: "added".into(),
            }]
        );
        assert_eq!(
            changed_files(&json!(7)),
            Err("changes is not an object".to_owned())
        );
    }

    #[test]
    fn an_image_is_sent_as_an_input_image() {
        let image = UploadedAttachment {
            server_url: url::Url::parse("http://127.0.0.1:6767").unwrap(),
            user_id: None,
            session_id: "conv_a".into(),
            id: "file_1".into(),
            filename: "a.png".into(),
            is_image: true,
        };
        assert_eq!(
            message_body("", &[image])["data"]["content"],
            json!([{"type": "input_image", "file_id": "file_1", "filename": "a.png"}])
        );
    }

    #[test]
    fn missing_list_is_an_error() {
        let error = changed_files(&serde_json::json!({"object": "list"})).unwrap_err();
        assert!(error.contains("`data`"), "{error}");
    }
}
