//! Exact receipts for a message whose HTTP acknowledgement was lost.

use omnigent_protocol::events::InputConsumed;
use omnigent_protocol::field::Field;
use omnigent_protocol::items::{ConversationItem, ItemData, MessageRole, TerminalCommandKind};
use omnigent_protocol::sessions::SessionSnapshot;

use super::events::MessageSubmission;
use super::{ClientCore, State, lock};
use crate::attachments::{AttachmentSubmission, DraftKey};
use crate::http::HttpTransport;

#[derive(Debug)]
pub(super) struct SendReceipt {
    pub(super) stable_id: String,
    pending_id: String,
    pub(super) batch: Option<AttachmentSubmission>,
    pub(super) confirmed: Option<MessageSubmission>,
    pub(super) check_history: bool,
}

impl SendReceipt {
    pub(super) fn new(
        session_id: &str,
        stable_id: String,
        batch: Option<AttachmentSubmission>,
    ) -> Self {
        let name = format!("omnigent:pending-input:{session_id}:{stable_id}");
        let uuid = uuid::Uuid::new_v5(&uuid::Uuid::NAMESPACE_URL, name.as_bytes());
        Self {
            stable_id,
            pending_id: format!("pending_{}", uuid.simple()),
            batch,
            confirmed: None,
            check_history: false,
        }
    }

    fn matches_item(&self, item: &ConversationItem, cleared_pending_id: Option<&str>) -> bool {
        let stable_id = match &item.data {
            ItemData::Message(message) if message.role == MessageRole::User && !message.is_meta => {
                message.input_stable_id.as_deref()
            }
            ItemData::SlashCommand(command) => command.input_stable_id.as_deref(),
            ItemData::TerminalCommand(command) if command.kind == TerminalCommandKind::Input => {
                if let Some(submission) = &command.submission {
                    if submission.pending_id.as_deref() == Some(self.pending_id.as_str()) {
                        return true;
                    }
                    submission.stable_id.as_deref()
                } else {
                    None
                }
            }
            _ => return false,
        };
        item.id == self.stable_id
            || stable_id == Some(self.stable_id.as_str())
            || cleared_pending_id == Some(self.pending_id.as_str())
    }

    pub(super) fn observe_consumed(&mut self, consumed: &InputConsumed) {
        if let Ok(item) = consumed.item()
            && self.matches_item(&item, consumed.cleared_pending_id.as_deref())
        {
            self.confirm(&item.id);
        }
    }

    fn confirm(&mut self, item_id: &str) {
        self.confirmed = Some(MessageSubmission {
            queued: false,
            item_id: Some(item_id.to_owned()),
            pending_id: None,
        });
    }

    fn observe_history(&mut self, snapshot: &SessionSnapshot, items: &[ConversationItem]) {
        if !self.check_history {
            return;
        }
        // A runner may refuse a message after the server persisted its user row.
        if let Field::Present(error) = &snapshot.last_task_error
            && error
                .get("code")
                .is_some_and(|code| code == "runner_rejected_event")
            && error.get("item_id").map_or_else(
                || snapshot.status.as_str() == "failed",
                |item_id| item_id == &self.stable_id,
            )
        {
            return;
        }
        if let Some(item) = items.iter().find(|item| self.matches_item(item, None)) {
            self.confirm(&item.id);
        } else if self.confirmed.is_none()
            && snapshot
                .pending_inputs
                .iter()
                .any(|input| input.pending_id == self.pending_id)
        {
            self.confirmed = Some(MessageSubmission {
                queued: true,
                item_id: None,
                pending_id: Some(self.pending_id.clone()),
            });
        }
    }
}

impl State {
    pub(super) fn observe_send_history(
        &mut self,
        snapshot: &SessionSnapshot,
        items: &[ConversationItem],
    ) {
        if self.send_receipts.is_empty() {
            return;
        }
        if let Some(scope) = self.scope_id()
            && let Some(receipt) = self
                .send_receipts
                .get_mut(&DraftKey::new(scope, &snapshot.id))
        {
            receipt.observe_history(snapshot, items);
        }
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Settles the session's ambiguous send once a matching server receipt arrives.
    pub fn confirm_received_send(&self, session_id: &str) -> bool {
        let mut state = lock(&self.state);
        let Some(scope) = state.scope_id() else {
            return false;
        };
        let key = DraftKey::new(scope, session_id);
        if state
            .send_receipts
            .get(&key)
            .is_none_or(|receipt| receipt.confirmed.is_none())
            || !state.ledger.acknowledge_uncertainty(&key.scope, session_id)
        {
            return false;
        }
        if let Some(receipt) = state.send_receipts.remove(&key)
            && let Some(batch) = receipt.batch
        {
            state.drafts.confirm_uncertain_submission(&batch);
        }
        state.awaiting_first_message.remove(session_id);
        true
    }
}
