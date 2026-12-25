//! Writes to a session: messages, interrupts, decision answers, attachment uploads, and changed-file reads.
use super::json::Obj;
use super::requests::{
    HOST_OFFLINE_HOLD_HEADER, address_built_request, connected_base_url, malformed,
    malformed_detail, refused_write, session_path, uncertain, uncertain_ack, validate_identifier,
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
use serde_json::{Value, json};
const HOST_OFFLINE_REPLY: &str = "The host for this session is offline, so the reply wasn\u{2019}t sent. Try again once it reconnects.";
client_records! {
    [Clone, PartialEq, Eq] pub struct MessageSubmission { queued: bool, item_id: Option<String>, pending_id: Option<String> }
    [Clone, PartialEq, Eq, serde::Deserialize] uniffi pub struct HarnessQueueItem { id: String, text: String, action: Option<String> }
    [Clone, PartialEq, Eq, serde::Deserialize] uniffi pub struct HarnessQueue { scope: String, items: Vec<HarnessQueueItem> }
    [Clone, PartialEq, Eq] pub struct MessageSent { submission: MessageSubmission, draft: String }
    uniffi("ChangedFileSummary") pub struct ChangedFile { path: String, status: String }
}
client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ChangedFilesUpdate {
        Loaded(#[cfg_attr(feature = "uniffi", uniffi(name = "files"))] Vec<ChangedFile>),
        Unavailable(#[cfg_attr(feature = "uniffi", uniffi(name = "message"))] String),
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum SendPayload {
        Message, Mentioning { preamble: String }, NativeMessage { queue_after_turn: bool, preamble: String },
        Skill { name: String, arguments: String }, Compact,
    }
}
enum Acknowledgement {
    Accepted(MessageSubmission),
    Denied(Option<String>),
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum AttachmentSource {
    Nothing,
    Staged,
    Held(HoldId),
}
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
impl_fns! {
    SendPayload {
        pub(super) fn message_preamble(&self) -> Option<&str> => match self {
            Self::Message => Some(""), Self::Mentioning { preamble } | Self::NativeMessage { preamble, .. } => Some(preamble),
            Self::Skill { .. } | Self::Compact => None,
        };
        const fn is_message(&self) -> bool => matches!(self, Self::Message | Self::Mentioning { .. } | Self::NativeMessage { .. });
        fn has_preamble(&self) -> bool => matches!(self, Self::Mentioning { preamble } | Self::NativeMessage { preamble, .. } if !preamble.trim().is_empty());
        fn body(&self, text: &str, attachments: &[UploadedAttachment]) -> Value => match self {
            Self::Message => message_body(text, attachments),
            Self::Mentioning { preamble } => message_body(&format!("{preamble}{text}"), attachments),
            Self::NativeMessage { queue_after_turn, preamble } => timed_message_body(if *queue_after_turn { "queue_message" } else { "steer_message" }, &format!("{preamble}{text}"), attachments),
            Self::Skill { name, arguments } => json!({"type": "slash_command", "data": {"kind": "skill", "name": name, "arguments": arguments}}),
            Self::Compact => json!({"type": "compact", "data": {}}),
        };
    }
}
fns! {
    fn acknowledgement(value: &Value) -> Result<Acknowledgement, String> => {
        let obj = Obj::of(value, "acknowledgement")?;
        let queued = obj.opt_bool("queued")?.ok_or("`queued` is missing")?;
        if obj.opt_bool("denied")? == Some(true) { return Ok(Acknowledgement::Denied(obj.str("reason")?)); }
        Ok(Acknowledgement::Accepted(MessageSubmission { queued, item_id: obj.str("item_id")?, pending_id: obj.str("pending_id")? }))
    };
    fn message_body(text: &str, attachments: &[UploadedAttachment]) -> Value => timed_message_body("message", text, attachments);
    fn timed_message_body(kind: &str, text: &str, attachments: &[UploadedAttachment]) -> Value => {
        let mut content: Vec<Value> = attachments.iter().map(|a| {
            json!({"type": if a.is_image { "input_image" } else { "input_file" }, "file_id": a.id, "filename": a.filename})
        }).collect();
        if !text.trim().is_empty() { content.push(json!({"type": "input_text", "text": text})); }
        json!({"type": kind, "data": {"role": "user", "content": content}})
    };
    fn is_harness_ack(value: &Value) -> bool => value.get("acknowledged_by").and_then(Value::as_str) == Some("harness");
    fn decode_ack(path: &str, value: &Value) -> Result<MessageSubmission, SessionError> => match acknowledgement(value).map_err(uncertain_ack(path))? {
        Acknowledgement::Accepted(submission) => Ok(submission),
        Acknowledgement::Denied(reason) => Err(SessionError::MessageDenied { reason }),
    };
    fn changed_files(value: &Value) -> Result<Vec<ChangedFile>, String> => {
        let entries = match value {
            Value::Array(e) => e,
            Value::Object(o) => match o.get("data").or_else(|| o.get("entries")) { Some(Value::Array(e)) => e, _ => return Err("`data` is not an array".to_owned()) },
            _ => return Err("changes is not an object".to_owned()),
        };
        entries.iter().map(|e| { let o = Obj::of(e, "change")?; Ok(ChangedFile { path: o.req_str("path")?, status: o.str_or("status")? }) }).collect()
    };
    pub(super) fn add_connection_headers(connection: Option<&HostedConnection>, request: &mut HttpRequest) => {
        if let Some(c) = connection {
            if let Some(org) = c.endpoint().databricks_org_id() { request.headers.push(HttpHeader::new(DATABRICKS_ORG_HEADER, org)); }
            request.headers.extend(c.endpoint().cookie_header());
            if let Some(auth) = c.authorization() { request.headers.push(HttpHeader::new("Authorization", auth.expose())); }
        }
    };
    pub(super) fn upload_request(state: &State, target: &UploadTarget, file: &UploadFile, boundary: &str) -> Result<HttpRequest, UploadError> => {
        let mut request = target.request(file, boundary)?;
        add_connection_headers(state.connection.as_ref(), &mut request);
        let _addressing = address_built_request(state, &mut request);
        Ok(request)
    };
    pub(super) fn malformed_answer(error: &ResolveError) -> SessionError => malformed_detail(error.to_string());
    pub(super) fn upload_outlived_connection() -> UploadError =>
        UploadError::Uncertain(UploadUncertainty::Transport(TransportError::Other { message: "the connection ended while the upload was in flight".into() }));
    pub(super) fn upload_failure(session_id: &str, error: UploadError) -> SessionError => match error {
        UploadError::Unreachable(e) => SessionError::Transport(e),
        UploadError::Forbidden => SessionError::ReadOnly,
        UploadError::Rejected { status: 404 } => SessionError::SessionNotFound { session_id: session_id.to_owned() },
        other => other.into(),
    };
}
client_methods! {
    fn draft_key(&self, session_id: &str) -> Result<DraftKey, SessionError> => Ok(DraftKey::new(lock(&self.state).scope()?, session_id));
    pub(super) async fn upload_state(&self, session_id: &str) -> std::sync::MutexGuard<'_, State> => {
        let epoch = lock(&self.state).epoch;
        self.resolve_session_host(session_id).await;
        let state = lock(&self.state);
        if state.epoch != epoch || !state.is_connected() { return Err(SessionError::NotConnected); }
        Ok(state)
    };
    pub(super) fn upload_target(state: &State, session_id: &str) -> Result<(UploadTarget, bool), SessionError> => {
        let server = state.connected.as_ref().ok_or(SessionError::NotConnected)?;
        let local = state.connection.as_ref().is_some_and(HostedConnection::is_single_user);
        Ok((UploadTarget { server_url: connected_base_url(&server.base_url)?, session_id: session_id.to_owned(), user_id: (!local).then(|| server.user_id.clone()) }, local))
    };
    pub fn composer_text(&self, session_id: &str) -> Result<String, SessionError> => {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state).composer.get(&(key.scope, key.session_id)).cloned().unwrap_or_default())
    };
    pub fn update_composer(&self, session_id: &str, text: &str) -> Result<(), SessionError> => {
        let key = self.draft_key(session_id)?;
        lock(&self.state).composer.insert((key.scope, key.session_id), text.to_owned());
        Ok(())
    };
    pub fn add_attachment(&self, session_id: &str, file: UploadFile) -> Result<DraftItemId, SessionError> => {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state).drafts.add(file, &key)?)
    };
    pub fn remove_attachment(&self, session_id: &str, item: DraftItemId) -> Result<(), SessionError> => {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state).drafts.remove(&key, item)?)
    };
    pub fn attachment_draft(&self, session_id: &str) -> Result<AttachmentDraft, SessionError> => {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state).drafts.draft(&key).clone())
    };
    pub fn hold_attachments(&self, session_id: &str) -> Result<Option<(HoldId, Vec<DraftItem>)>, SessionError> => {
        let key = self.draft_key(session_id)?;
        let mut state = lock(&self.state);
        let Some(hold) = state.drafts.hold(&key)? else { return Ok(None); };
        Ok(Some((hold, state.drafts.held(&key, hold)?.to_vec())))
    };
    pub fn restore_held_attachments(&self, session_id: &str, hold: HoldId) -> Result<(), SessionError> => {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state).drafts.restore(&key, hold)?)
    };
    pub fn discard_held_attachments(&self, session_id: &str, hold: HoldId) -> Result<(), SessionError> => {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state).drafts.discard(&key, hold)?)
    };
    pub async fn upload_attachment(&self, session_id: &str, item: DraftItemId, boundary: &str) -> UploadedAttachment => self.upload_default(session_id, item, boundary, true).await;
    pub async fn upload_first_attachment(&self, session_id: &str, item: DraftItemId, boundary: &str) -> UploadedAttachment => self.upload_default(session_id, item, boundary, false).await;
    async fn upload_default(&self, session_id: &str, item: DraftItemId, boundary: &str, require_live_stream: bool) -> UploadedAttachment =>
        self.upload_attachment_using(session_id, item, boundary, require_live_stream, |r, _| self.transport.send(r)).await;
    #[must_use] pub fn report_attachment_progress(&self, attempt: &UploadAttempt, fraction: f64) -> bool =>
        lock(&self.state).drafts.update_progress(attempt, fraction).is_ok();
    pub(super) fn require_sendable(&self, session_id: &str, require_live_stream: bool) -> Result<(), SessionError> => {
        if let Some(summary) = self.cached_editable(session_id)? {
            if summary.is_archived { return Err(SessionError::Archived); }
            let unavailable = summary.configuration.as_ref().and_then(|c| {
                let reason = c.execution_unavailable_reason()?;
                (reason != HOST_OFFLINE_REASON || c.host_resumable.is_some()).then_some(reason)
            }).filter(|_| !lock(&self.state).awaiting_first_message.contains(session_id));
            if let Some(reason) = unavailable { return Err(SessionError::ExecutionUnavailable { reason: reason.to_owned() }); }
        }
        if require_live_stream && !lock(&self.state).live_sessions.contains(session_id) { return Err(SessionError::StreamNotReady); }
        Ok(())
    };
    pub async fn send_message(&self, session_id: &str, text: &str) -> MessageSent =>
        self.send_dispatched(session_id, text, &SendPayload::Message, true, AttachmentSource::Staged).await;
    pub async fn send_message_mentioning(&self, session_id: &str, text: &str, harness: Option<&str>, paths: &[String]) -> MessageSent =>
        self.send_dispatched(session_id, text, &SendPayload::Mentioning { preamble: crate::mentions::mention_preamble(harness, paths) }, true, AttachmentSource::Staged).await;
    pub async fn send_queued_message(&self, session_id: &str, text: &str, hold: Option<HoldId>, harness: Option<&str>, paths: &[String]) -> MessageSent => {
        let payload = if paths.is_empty() { SendPayload::Message } else { SendPayload::Mentioning { preamble: crate::mentions::mention_preamble(harness, paths) } };
        self.send_dispatched(session_id, text, &payload, true, hold.map_or(AttachmentSource::Nothing, AttachmentSource::Held)).await
    };
    pub async fn harness_queue(&self, session_id: &str) -> Option<HarnessQueue> => {
        let path = session_path(session_id, "/native_queue")?;
        let value = match self.get_json(&path, &[]).await {
            Err(SessionError::HttpStatus { status: 404 | 405 }) => {
                let value = self.get_json(&session_path(session_id, "")?, &[("include_items", "false".to_owned())]).await?;
                let items = value.get("pending_inputs").and_then(Value::as_array).into_iter().flatten().map(|input| {
                    let input: omnigent_protocol::sessions::PendingInput = serde_json::from_value(input.clone()).map_err(|e| malformed_detail(e.to_string()))?;
                    let text = omnigent_protocol::content::visible_text(&input.content);
                    Ok(HarnessQueueItem { id: input.pending_id, text: if text.is_empty() { "Attachment".to_owned() } else { text }, action: None })
                }).collect::<Result<_, SessionError>>()?;
                return Ok(Some(HarnessQueue { scope: "pending".to_owned(), items }));
            }
            read => read?,
        };
        if !is_harness_ack(&value) { return Ok(None); }
        serde_json::from_value(value).map(Some).map_err(|e| malformed_detail(e.to_string()))
    };
    pub async fn start_harness_queue(&self, session_id: &str, action: &str) -> () => {
        validate_identifier(action)?;
        let reply = self.write_json("POST", &session_path(session_id, &format!("/native_queue/{action}"))?, &json!({})).await?;
        if !is_harness_ack(&reply) { return Err(malformed_detail("The host did not confirm the queue action.")); }
        Ok(())
    };
    pub async fn native_submission_modes(&self, session_id: &str) -> (bool, bool) => {
        let path = session_path(session_id, "/native_submission_modes")?;
        let value = match self.get_json(&path, &[]).await { Err(SessionError::HttpStatus { status: 404 | 405 }) => return Ok((false, false)), read => read? };
        if !is_harness_ack(&value) { return Ok((false, false)); }
        let modes = value.get("modes").and_then(Value::as_array).ok_or_else(|| malformed(&path)("expected an array of submission modes".into()))?;
        Ok((modes.iter().any(|v| v == "queue"), modes.iter().any(|v| v == "steer")))
    };
    pub async fn submit_native_message(&self, session_id: &str, text: &str, hold: Option<HoldId>, harness: Option<&str>, paths: &[String], queue_after_turn: bool) -> MessageSent => {
        let payload = SendPayload::NativeMessage { queue_after_turn, preamble: crate::mentions::mention_preamble(harness, paths) };
        self.send_dispatched(session_id, text, &payload, true, hold.map_or(AttachmentSource::Nothing, AttachmentSource::Held)).await
    };
    pub async fn send_command(&self, session_id: &str, text: &str, payload: SendPayload) -> MessageSent =>
        self.send_dispatched(session_id, text, &payload, true, AttachmentSource::Staged).await;
    pub dispatched send_workflow_run_message(&self, session_id: &str, workflow_run_id: &str, text: &str) -> MessageSubmission => {
        let path = session_path(session_id, "/events")?;
        validate_identifier(workflow_run_id)?;
        let mut body = message_body(text, &[]);
        if let Some(event) = body.as_object_mut() { event.insert("workflow_run_id".to_owned(), json!(workflow_run_id)); }
        decode_ack(&path, &self.write_json("POST", &path, &body).await.map_err(refused_write(session_id))?)
    };
    pub async fn send_reply(&self, session_id: &str, text: &str) -> MessageSent =>
        self.send_dispatched(session_id, text, &SendPayload::Message, false, AttachmentSource::Nothing).await.map_err(|e| match e {
            SessionError::HostOffline { .. } => SessionError::HostOffline { message: HOST_OFFLINE_REPLY.to_owned() },
            other => other,
        });
    async fn send_dispatched(&self, session_id: &str, text: &str, payload: &SendPayload, require_live_stream: bool, attachments: AttachmentSource) -> MessageSent =>
        dispatch!(self, self.send_payload(session_id, text, payload, require_live_stream, attachments).await);
    pub(crate) async fn send(&self, session_id: &str, text: &str, require_live_stream: bool) -> MessageSent =>
        self.send_payload(session_id, text, &SendPayload::Message, require_live_stream, AttachmentSource::Staged).await;
    async fn send_payload(&self, session_id: &str, text: &str, payload: &SendPayload, require_live_stream: bool, attachments: AttachmentSource) -> MessageSent => {
        let gate = self.begin_send(session_id, text, payload, attachments)?;
        let expectation = gate.confirmed.is_none().then(|| self.expect_turn(session_id, &gate.payload)).flatten();
        let mut result = match &gate.confirmed {
            Some(c) => Ok(c.clone()),
            None => self.deliver(session_id, text, &gate, require_live_stream).await,
        };
        let uncertain = result.as_ref().is_err_and(|e| e.submission_outcome() == SubmissionOutcome::Uncertain);
        if uncertain && gate.stable_id.is_some() && lock(&self.state).request_send_history(&gate.key) {
            let _verification = self.conversation(session_id, super::sessions::DEFAULT_PAGE_LIMIT).await;
        }
        let mut state = lock(&self.state);
        if (uncertain || gate.reviewed_retry) && let Some(confirmed) = state.send_receipts.get(&gate.key).and_then(|r| r.confirmed.clone()) {
            state.awaiting_first_message.remove(session_id);
            result = Ok(confirmed);
        }
        let outcome = match &result { Ok(_) => SubmissionOutcome::Accepted, Err(e) => e.submission_outcome() };
        let keep_reviewed = gate.reviewed_retry && result.as_ref().is_err_and(|e| !matches!(e, SessionError::Rejected { .. } | SessionError::MessageDenied { .. }));
        if outcome != SubmissionOutcome::Uncertain && !keep_reviewed { state.send_receipts.remove(&gate.key); }
        if let Some(exp) = expectation.filter(|_| outcome != SubmissionOutcome::Accepted) { state.end_turn_expectation(session_id, exp); }
        let current = state.composer.get(&(gate.key.scope.clone(), gate.key.session_id.clone())).cloned().unwrap_or_else(|| text.to_owned());
        let resolution = state.ledger.complete(&gate.operation, outcome, &current)?;
        if let Some(batch) = &gate.batch { state.drafts.finish_submission(batch, outcome)?; }
        if outcome != SubmissionOutcome::Rejected { state.request_rehydration(session_id); }
        let submission = result?;
        state.composer.insert((gate.key.scope.clone(), gate.key.session_id.clone()), resolution.draft.clone());
        Ok(MessageSent { submission, draft: resolution.draft })
    };
    fn begin_send(&self, session_id: &str, text: &str, payload: &SendPayload, attachments: AttachmentSource) -> Result<SendGate, SessionError> => {
        validate_identifier(session_id)?;
        let mut state = lock(&self.state);
        let key = DraftKey::new(state.scope()?, session_id);
        let has_attachments = match attachments {
            AttachmentSource::Nothing => false,
            AttachmentSource::Staged => state.drafts.draft(&key).has_attachments(),
            AttachmentSource::Held(hold) => !state.drafts.held(&key, hold)?.is_empty(),
        };
        if text.trim().is_empty() && !has_attachments && !payload.has_preamble() { return Err(SessionError::EmptyMessage); }
        if has_attachments && (!payload.is_message() || (attachments == AttachmentSource::Staged && !state.drafts.can_submit(&key))) {
            return Err(DraftError::NotReady.into());
        }
        let operation = state.ledger.begin(&key.scope, session_id, text)?;
        let captured = match attachments {
            _ if !has_attachments => Ok(None),
            AttachmentSource::Held(hold) => state.drafts.begin_held_submission(&key, hold).map(Some),
            _ => state.drafts.begin_submission(&key).map(Some),
        };
        let batch = match captured {
            Ok(b) => b,
            Err(e) => { state.ledger.complete(&operation, SubmissionOutcome::Rejected, text)?; return Err(e.into()); }
        };
        let (mut reviewed_retry, mut confirmed, mut effective_payload) = (false, None, payload.clone());
        let stable_id = if let Some(r) = state.send_receipts.get_mut(&key) && let Some(orig) = r.matching_native_payload(text, payload, batch.as_ref()) {
            reviewed_retry = true;
            effective_payload.clone_from(orig);
            confirmed.clone_from(&r.confirmed);
            r.batch.clone_from(&batch);
            Some(r.stable_id.clone())
        } else {
            state.send_receipts.remove(&key);
            self.submission_seed.filter(|_| payload.is_message()).map(|seed| {
                let id = format!("{seed:016x}{:016x}", operation.id().get());
                state.send_receipts.insert(key.clone(), SendReceipt::new(session_id, id.clone(), text, payload, batch.clone()));
                id
            })
        };
        Ok(SendGate { operation, epoch: state.epoch, payload: effective_payload, stable_id, reviewed_retry, confirmed, batch, key })
    };
    fn expect_turn(&self, session_id: &str, payload: &SendPayload) -> Option<u64> => {
        if matches!(payload, SendPayload::Compact | SendPayload::NativeMessage { queue_after_turn: true, .. }) { return None; }
        let expectation = {
            let mut state = lock(&self.state);
            state.turn_expectations += 1;
            let exp = state.turn_expectations;
            state.events.push(ClientEvent::TurnExpected { session_id: session_id.to_owned(), expectation: exp });
            exp
        };
        self.dispatch();
        Some(expectation)
    };
    async fn deliver(&self, session_id: &str, text: &str, gate: &SendGate, require_live_stream: bool) -> MessageSubmission => {
        let attachments = gate.batch.as_ref().map(|b| b.attachments().to_vec()).unwrap_or_default();
        let (target, local) = Self::upload_target(&lock(&self.state), session_id)?;
        target.validate_message_attachments(&attachments, local)?;
        self.post_message(session_id, text, &gate.payload, &attachments, require_live_stream, gate.stable_id.as_deref().map(|id| (id, gate.epoch))).await
    };
    pub(super) async fn post_message(&self, session_id: &str, text: &str, payload: &SendPayload, attachments: &[UploadedAttachment], require_live_stream: bool, identity: Option<(&str, u64)>) -> MessageSubmission => {
        self.require_sendable(session_id, require_live_stream)?;
        let path = format!("/v1/sessions/{session_id}/events");
        let mut body = payload.body(text, attachments);
        if let Some((stable_id, _)) = identity && let Some(data) = body.get_mut("data").and_then(Value::as_object_mut) {
            data.insert("stable_id".to_owned(), Value::from(stable_id));
        }
        let mut prepared = self.prepare("POST", &path, &[], Some(&body))?;
        if identity.is_some_and(|(_, epoch)| epoch != prepared.epoch) { return Err(SessionError::NotConnected); }
        if payload.is_message() { prepared.request.headers.push(HttpHeader::new(HOST_OFFLINE_HOLD_HEADER, "on")); }
        let response = self.write(prepared).await.map_err(refused_write(session_id))?;
        let value = super::requests::acknowledgement(&path, &response)?;
        let submission = decode_ack(&path, &value)?;
        if matches!(payload, SendPayload::NativeMessage { .. }) && (!submission.queued || !is_harness_ack(&value)) {
            return Err(uncertain("The harness has not confirmed this submission."));
        }
        if payload.is_message() { lock(&self.state).awaiting_first_message.remove(session_id); }
        Ok(submission)
    };
    pub fn acknowledge_uncertain_send(&self, session_id: &str) -> Result<bool, SessionError> => {
        let key = self.draft_key(session_id)?;
        let mut state = lock(&self.state);
        let (att, msg) = (state.drafts.acknowledge_uncertainty(&key), state.ledger.acknowledge_uncertainty(&key.scope, session_id));
        if msg && state.send_receipts.get(&key).is_none_or(|r| !r.is_native()) { state.send_receipts.remove(&key); }
        Ok(att || msg)
    };
    pub fn is_send_blocked(&self, session_id: &str) -> Result<bool, SessionError> => {
        let key = self.draft_key(session_id)?;
        Ok(lock(&self.state).ledger.is_blocked(&key.scope, session_id))
    };
    pub(super) async fn post_session_event(&self, session_id: &str, kind: &str) -> HttpResponse => {
        self.cached_editable(session_id)?;
        let path = format!("/v1/sessions/{session_id}/events");
        let response = self.write(self.prepare("POST", &path, &[], Some(&json!({"type": kind, "data": {}})))?).await.map_err(refused_write(session_id))?;
        lock(&self.state).request_rehydration(session_id);
        Ok(response)
    };
    pub async fn interrupt(&self, session_id: &str) -> () => dispatch!(self, self.post_session_event(session_id, "interrupt").await).map(drop);
    pub dispatched resolve_decision(&self, session_id: &str, decision_id: &str, response: &DecisionResponse) -> () => {
        validate_identifier(decision_id)?;
        let (decoded, epoch) = self.fetch_snapshot(session_id).await?;
        if lock(&self.state).accept_projection(&decoded.projection, epoch)?.is_read_only { return Err(SessionError::ReadOnly); }
        let decision = decoded.snapshot.pending_elicitations.iter().find(|r| r.elicitation_id == decision_id)
            .map(|r| Decision::from_request(r, session_id))
            .ok_or_else(|| DecisionError::NotFound { decision_id: decision_id.to_owned() })?;
        let request = decision.resolve_request(response)?;
        if request.session_id != session_id {
            self.cached_editable(&request.session_id)?;
            lock(&self.state).routing.record_ancestor(&request.session_id, session_id);
        }
        let body = request.body(ResolveRoute::Dedicated).map_err(|e| malformed_answer(&e))?;
        let path = format!("/v1/sessions/{}/elicitations/{}/resolve", request.session_id, request.elicitation_id);
        self.write(self.prepare("POST", &path, &[], Some(&body))?).await.map_err(refused_write(&request.session_id))?;
        let mut state = lock(&self.state);
        state.request_rehydration(session_id);
        if request.session_id != session_id { state.request_rehydration(&request.session_id); }
        Ok(())
    };
    pub async fn pending_decisions(&self, session_id: &str) -> Vec<Decision> => dispatch!(self, self.fetch_snapshot(session_id).await.map(|(d, _)| {
        d.snapshot.pending_elicitations.iter().map(|r| Decision::from_request(r, session_id)).collect()
    }));
    pub async fn invalidate_changed_files(&self, session_id: &str, environment_id: &str) -> raw () => dispatch!(self, { self.load_changed_files(session_id, environment_id).await; });
    pub(super) async fn load_changed_files(&self, session_id: &str, environment_id: &str) -> raw Option<ChangedFilesUpdate> => {
        let key = (session_id.to_owned(), environment_id.to_owned());
        let connection_epoch = {
            let mut state = lock(&self.state);
            if !state.live_sessions.contains(session_id) { return None; }
            let fetch = state.changed_files.entry(key.clone()).or_default();
            fetch.epoch = fetch.epoch.wrapping_add(1);
            if fetch.in_flight { return None; }
            fetch.in_flight = true;
            state.epoch
        };
        loop {
            let started = lock(&self.state).changed_files.get(&key).map_or(0, |f| f.epoch);
            let update = match self.fetch_changed_files(session_id, environment_id).await {
                Ok(files) => ChangedFilesUpdate::Loaded(files),
                Err(error) => ChangedFilesUpdate::Unavailable(format!("Changed files unavailable: {error}")),
            };
            let mut state = lock(&self.state);
            if state.epoch != connection_epoch || !state.live_sessions.contains(session_id) { state.changed_files.remove(&key); return None; }
            let fetch = state.changed_files.entry(key.clone()).or_default();
            if fetch.epoch != started { continue; }
            *fetch = ChangedFilesFetch { epoch: fetch.epoch, in_flight: false };
            state.events.push(ClientEvent::ChangedFiles { session_id: session_id.to_owned(), environment_id: environment_id.to_owned(), update: update.clone() });
            return Some(update);
        }
    };
    async fn fetch_changed_files(&self, session_id: &str, environment_id: &str) -> Vec<ChangedFile> => {
        validate_identifier(environment_id)?;
        let path = session_path(session_id, &format!("/resources/environments/{environment_id}/changes"))?;
        changed_files(&self.get_json(&path, &[]).await?).map_err(malformed(&path))
    };
}
impl<T: HttpTransport> ClientCore<T> {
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
                .find(|c| c.id() == item)
                .map(|c| c.file().clone())
                .ok_or(DraftError::UnknownItem)?;
            let attempt = state.drafts.begin_upload(&key, item)?;
            let request = match upload_request(&state, &target, &file, boundary) {
                Ok(r) => r,
                Err(e) => {
                    state.drafts.finish_upload(&attempt, Err(e.clone()))?;
                    return Err(e.into());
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
        mapped.map_err(|e| upload_failure(session_id, e))
    }
}
#[cfg(test)]
mod changed_files_tests {
    use super::super::test_support::prelude::*;
    use super::{ChangedFile, UploadedAttachment, changed_files, message_body};
    #[test]
    fn changed_files_and_image_attachment_body() {
        let rec: Value = json_str(include_str!(
            "../../../../fixtures/workspace/recorded-changes.json"
        ));
        let image = UploadedAttachment {
            server_url: url::Url::parse(LOCAL).unwrap(),
            user_id: None,
            session_id: "conv_a".into(),
            id: "file_1".into(),
            filename: "a.png".into(),
            is_image: true,
        };
        assert!(
            changed_files(&json!({"object": "list"}))
                .unwrap_err()
                .contains("`data`")
        );
        eqs! {
            changed_files(&rec["response"]).unwrap().first() => Some(&ChangedFile { path: "src/new_file.rs".into(), status: "created".into() });
            changed_files(&json!([{"path": "a.rs", "status": "added"}])).unwrap() => [ChangedFile { path: "a.rs".into(), status: "added".into() }];
            changed_files(&json!(7)) => Err("changes is not an object".into());
            message_body("", &[image])["data"]["content"] => json!([{"type": "input_image", "file_id": "file_1", "filename": "a.png"}]);
        }
    }
}
