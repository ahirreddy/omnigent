//! What a queued message carries: the composer's files held for it, and the reply draft's
//! quote blocks.

use omnigent_core::attachments::{HoldId, UploadFile};
pub use omnigent_core::events::{HarnessQueue, HarnessQueueItem};
pub use omnigent_core::reply_draft::{ReplyDraft, ReplyQuote};

use crate::client::{ClientCore, DraftAttachment, MessageSent};
use crate::errors::CoreError;
use crate::macros::session_methods;

/// The composer's files, taken out of its draft to go with a queued message.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct HeldAttachments {
    /// Identifies the hold.
    pub id: u64,
    /// The files, in the order they were added.
    pub items: Vec<DraftAttachment>,
}

/// Explicit timing choices confirmed by the session's running native harness.
#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct NativeSubmissionModes {
    /// The harness holds the next turn.
    pub can_queue: bool,
    /// The harness accepts immediate steering.
    pub can_steer: bool,
}

/// A file a message from outside the composer carries (a design tool's screenshot).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ExternalAttachment {
    /// The file name.
    pub filename: String,
    /// The declared media type, if any.
    pub media_type: Option<String>,
    /// The bytes.
    pub data: Vec<u8>,
}

/// The message `draft` sends: its quotes as Markdown block quotes, a blank line apart.
#[uniffi::export]
pub fn reply_draft_message(draft: ReplyDraft) -> String {
    draft.message()
}

/// `draft` with `selection` quoted after its text; the reply starts empty.
#[uniffi::export]
pub fn reply_draft_quoting(draft: ReplyDraft, selection: String) -> ReplyDraft {
    draft.quoting(&selection)
}

/// `draft` without quote `index`; its leading text joins the text after it.
#[uniffi::export]
pub fn reply_draft_removing(draft: ReplyDraft, index: u32) -> ReplyDraft {
    let index = usize::try_from(index).unwrap_or(usize::MAX);
    draft.removing(index)
}

session_methods! {
    /// Puts a queued message's files back in `session_id`'s composer.
    fn restore_held_attachments(session_id: String, hold: u64) -> Result<()>
        => |s| s.restore_held_attachments(&session_id, HoldId::new(hold));
    /// Forgets a removed queued message's files.
    fn discard_held_attachments(session_id: String, hold: u64) -> Result<()>
        => |s| s.discard_held_attachments(&session_id, HoldId::new(hold));
    /// Releases an uncertain send when its exact receipt arrived over the stream or in history.
    #[must_use]
    fn confirm_received_send(session_id: String) -> bool
        => |s| s.confirm_received_send(&session_id);
    /// Reads messages still held by the running harness.
    async fn harness_queue(session_id: String) -> Option<HarnessQueue>
        => |s| s.harness_queue(&session_id);
    /// Promotes the original queued input.
    async fn start_harness_queue(session_id: String, action: String) -> ()
        => |s| s.start_harness_queue(&session_id, &action);
    /// Sends held composer contents to the harness's own queue or live turn.
    async fn submit_native_message(
        session_id: String,
        text: String,
        hold: Option<u64>,
        harness: Option<String>,
        paths: Vec<String>,
        queue_after_turn: bool,
    ) -> MessageSent
        => publish into |_this, s| s.submit_native_message(
            &session_id,
            &text,
            hold.map(HoldId::new),
            harness.as_deref(),
            &paths,
            queue_after_turn,
        );
}

#[uniffi::export]
impl ClientCore {
    /// Sends `text` with `files` to `session_id` from outside its composer (the Browser design
    /// tools' requests): the files upload to the session, then the message posts. The
    /// composer's draft, files and send state are left alone; nothing is retried.
    ///
    /// # Errors
    ///
    /// [`CoreError::Attachment`] for a file the server will not take; [`CoreError::Session`]:
    /// the upload and send errors (`HostOffline` and `MessageDenied` were refused; check
    /// `delivery_uncertain`).
    pub async fn send_external_message(
        &self,
        session_id: String,
        text: String,
        files: Vec<ExternalAttachment>,
    ) -> Result<(), CoreError> {
        let policy = self.sessions().attachment_policy();
        let files = files
            .into_iter()
            .map(|file| {
                UploadFile::under(
                    &file.filename,
                    file.media_type.as_deref(),
                    file.data,
                    &policy,
                )
            })
            .collect::<Result<Vec<_>, _>>()
            .map_err(CoreError::from)?;
        let boundary = self.inner.upload_boundary(0)?;
        self.sessions()
            .send_external_message(&session_id, &text, &files, &boundary)
            .await
            .map(|_| ())
            .map_err(CoreError::from)
    }

    /// Takes `session_id`'s uploaded files out of its composer to go with a queued message;
    /// `None` when it has none.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: not connected, or a file is not uploaded yet.
    pub fn hold_attachments(
        &self,
        session_id: String,
    ) -> Result<Option<HeldAttachments>, CoreError> {
        let held = self
            .sessions()
            .hold_attachments(&session_id)
            .map_err(CoreError::from)?;
        Ok(held.map(|(id, items)| HeldAttachments {
            id: id.get(),
            items: items.iter().map(Into::into).collect(),
        }))
    }

    /// Reads the live terminal's supported submission modes.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`] on a failed or malformed read.
    pub async fn native_submission_modes(
        &self,
        session_id: String,
    ) -> Result<NativeSubmissionModes, CoreError> {
        let (can_queue, can_steer) = self.sessions().native_submission_modes(&session_id).await?;
        Ok(NativeSubmissionModes {
            can_queue,
            can_steer,
        })
    }

    /// Sends a queued message: `text` with the files of `hold` and the `@`-tagged `paths` ahead
    /// of it (worded for `harness`). The composer's own files stay in its draft.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]; check `delivery_uncertain`.
    pub async fn send_queued_message(
        &self,
        session_id: String,
        text: String,
        hold: Option<u64>,
        harness: Option<String>,
        paths: Vec<String>,
    ) -> Result<MessageSent, CoreError> {
        let sent = self
            .sessions()
            .send_queued_message(
                &session_id,
                &text,
                hold.map(HoldId::new),
                harness.as_deref(),
                &paths,
            )
            .await;
        self.finish_send(sent).await
    }
}
