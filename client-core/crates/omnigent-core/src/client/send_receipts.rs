use omnigent_protocol::events::InputConsumed;
use omnigent_protocol::field::Field;
use omnigent_protocol::items::{ConversationItem, ItemData, MessageRole, TerminalCommandKind};
use omnigent_protocol::sessions::SessionSnapshot;

use super::events::{MessageSubmission, SendPayload};
use super::{State, lock};
use crate::attachments::{AttachmentSubmission, DraftKey};

#[derive(Debug)]
pub(super) struct SendReceipt {
    pub(super) stable_id: String,
    pending_id: String,
    native_draft: Option<(String, SendPayload)>,
    pub(super) batch: Option<AttachmentSubmission>,
    pub(super) confirmed: Option<MessageSubmission>,
    pub(super) check_history: bool,
}
impl_fns! {
    SendReceipt {
        pub(super) fn new(session_id: &str, stable_id: String, text: &str, payload: &SendPayload, batch: Option<AttachmentSubmission>) -> Self => {
            let uuid = uuid::Uuid::new_v5(&uuid::Uuid::NAMESPACE_URL, format!("omnigent:pending-input:{session_id}:{stable_id}").as_bytes());
            Self {
                stable_id, pending_id: format!("pending_{}", uuid.simple()),
                native_draft: matches!(payload, SendPayload::NativeMessage { .. }).then(|| (text.to_owned(), payload.clone())),
                batch, confirmed: None, check_history: false,
            }
        };
        pub(super) const fn is_native(&self) -> bool => self.native_draft.is_some();
        pub(super) fn matching_native_payload(&self, text: &str, payload: &SendPayload, batch: Option<&AttachmentSubmission>) -> Option<&SendPayload> => {
            let (sent_text, sent_payload) = self.native_draft.as_ref()?;
            (sent_text == text && payload.message_preamble() == sent_payload.message_preamble()
                && batch.map(AttachmentSubmission::attachments) == self.batch.as_ref().map(AttachmentSubmission::attachments))
                .then_some(sent_payload)
        };
        fn matches_item(&self, item: &ConversationItem, cleared_pending_id: Option<&str>) -> bool => {
            let stable_id = match &item.data {
                ItemData::Message(m) if m.role == MessageRole::User && !m.is_meta => m.input_stable_id.as_deref(),
                ItemData::SlashCommand(c) => c.input_stable_id.as_deref(),
                ItemData::TerminalCommand(c) if c.kind == TerminalCommandKind::Input => match &c.submission {
                    Some(s) if s.pending_id.as_deref() == Some(self.pending_id.as_str()) => return true,
                    Some(s) => s.stable_id.as_deref(),
                    None => None,
                },
                _ => return false,
            };
            item.id == self.stable_id || stable_id == Some(self.stable_id.as_str()) || cleared_pending_id == Some(self.pending_id.as_str())
        };
        pub(super) fn observe_consumed(&mut self, consumed: &InputConsumed) => {
            if let Ok(item) = consumed.item() && self.matches_item(&item, consumed.cleared_pending_id.as_deref()) {
                self.confirm(&item.id);
            }
        };
        fn confirm(&mut self, item_id: &str) => {
            self.confirmed = Some(MessageSubmission { queued: false, item_id: Some(item_id.to_owned()), pending_id: None });
        };
        fn observe_history(&mut self, snapshot: &SessionSnapshot, items: &[ConversationItem]) => {
            if !self.check_history { return; }
            if let Field::Present(error) = &snapshot.last_task_error
                && error.get("code").is_some_and(|c| c == "runner_rejected_event")
                && error.get("item_id").map_or_else(|| snapshot.status.as_str() == "failed", |id| id == &self.stable_id)
            { return; }
            if let Some(item) = items.iter().find(|i| self.matches_item(i, None)) { self.confirm(&item.id); }
            else if !self.is_native() && self.confirmed.is_none() && snapshot.pending_inputs.iter().any(|i| i.pending_id == self.pending_id) {
                self.confirmed = Some(MessageSubmission { queued: true, item_id: None, pending_id: Some(self.pending_id.clone()) });
            }
        };
    }
    State {
        pub(super) fn request_send_history(&mut self, key: &DraftKey) -> bool => {
            let same_scope = self.scope_id().as_ref() == Some(&key.scope);
            self.send_receipts.get_mut(key).is_some_and(|r| { r.check_history = true; same_scope && r.confirmed.is_none() })
        };
        pub(super) fn observe_send_history(&mut self, snapshot: &SessionSnapshot, items: &[ConversationItem]) => {
            if !self.send_receipts.is_empty() && let Some(scope) = self.scope_id()
                && let Some(r) = self.send_receipts.get_mut(&DraftKey::new(scope, &snapshot.id))
            { r.observe_history(snapshot, items); }
        };
    }
}
client_methods! {
    pub fn confirm_received_send(&self, session_id: &str) -> bool => {
        let mut state = lock(&self.state);
        let Some(scope) = state.scope_id() else { return false; };
        let key = DraftKey::new(scope, session_id);
        if state.send_receipts.get(&key).is_none_or(|r| r.confirmed.is_none()) || !state.ledger.acknowledge_uncertainty(&key.scope, session_id) {
            return false;
        }
        if let Some(r) = state.send_receipts.remove(&key) && let Some(batch) = r.batch {
            state.drafts.confirm_uncertain_submission(&batch);
        }
        state.awaiting_first_message.remove(session_id);
        true
    };
}
