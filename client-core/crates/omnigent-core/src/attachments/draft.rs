//! Per-session attachment drafts: staging, upload state, and send batches.
//!
//! The store is sans-IO. The host runs each upload:
//!
//! 1. [`AttachmentDraftStore::begin_upload`] admits it and returns an [`UploadAttempt`];
//! 2. the host builds the request with [`super::UploadTarget::request`], sends it, and reports
//!    progress through [`AttachmentDraftStore::update_progress`];
//! 3. the host maps the result with [`super::UploadTarget::response`] and passes it to
//!    [`AttachmentDraftStore::finish_upload`]. To cancel, the host cancels its request and reports
//!    [`crate::http::TransportError::Cancelled`], which leaves the item uncertain.
//!
//! Sending a message works the same way: [`AttachmentDraftStore::begin_submission`] captures the
//! uploaded references, and [`AttachmentDraftStore::finish_submission`] applies the outcome to
//! exactly the files captured. Uploaded files are reused across explicit retries; uncertain uploads
//! and uncertain sends are never retried automatically.
//!
//! A queued message takes its draft's uploaded files with it: [`AttachmentDraftStore::hold`]
//! moves them into a hold that [`AttachmentDraftStore::begin_held_submission`] sends later,
//! [`AttachmentDraftStore::restore`] puts back in the draft, or [`AttachmentDraftStore::discard`]
//! drops.

use std::collections::{BTreeMap, BTreeSet};

use super::policy::{MAX_DRAFT_BYTES, MAX_FILES_PER_DRAFT, MAX_STORED_BYTES, UploadFile};
use super::upload::{UploadError, UploadUncertainty, UploadedAttachment};
use crate::ledger::SubmissionOutcome;

/// The draft a file belongs to: one session in one delivery scope (server plus account).
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct DraftKey {
    /// Delivery scope (server plus account).
    pub scope: String,
    /// Session id.
    pub session_id: String,
}

impl DraftKey {
    /// A key for `session_id` in `scope`.
    pub fn new(scope: impl Into<String>, session_id: impl Into<String>) -> Self {
        Self {
            scope: scope.into(),
            session_id: session_id.into(),
        }
    }
}

/// Identifies one staged file. Unique within one store.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct DraftItemId(u64);

impl DraftItemId {
    /// The raw id, for FFI mirrors and UI identity.
    #[must_use]
    pub const fn get(self) -> u64 {
        self.0
    }
}

/// Identifies the files held for one queued message. Unique within one store.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct HoldId(u64);

impl HoldId {
    /// The raw id, for FFI mirrors.
    #[must_use]
    pub const fn get(self) -> u64 {
        self.0
    }

    /// The id with raw value `id`, as an FFI mirror passes it back.
    #[must_use]
    pub const fn new(id: u64) -> Self {
        Self(id)
    }
}

/// Where a staged file's upload stands.
#[derive(Debug, Clone, PartialEq)]
pub enum UploadState {
    /// Not uploaded yet.
    Staged,
    /// Upload in flight; progress in `0.0..=1.0`, never decreasing.
    Uploading {
        /// Fraction sent.
        progress: f64,
    },
    /// Stored on the server.
    Uploaded(UploadedAttachment),
    /// The server refused the file; an explicit retry may upload it again.
    Failed(UploadError),
    /// The file may already be stored. It is kept but cannot be retried or sent; the user must
    /// review the session's files and remove it.
    Uncertain(UploadUncertainty),
}

/// One staged file.
#[derive(Debug, Clone, PartialEq)]
pub struct DraftItem {
    id: DraftItemId,
    file: UploadFile,
    state: UploadState,
}

impl DraftItem {
    /// The item's id.
    #[must_use]
    pub const fn id(&self) -> DraftItemId {
        self.id
    }

    /// The staged file; its bytes are kept until the item is removed.
    #[must_use]
    pub const fn file(&self) -> &UploadFile {
        &self.file
    }

    /// Upload state.
    #[must_use]
    pub const fn state(&self) -> &UploadState {
        &self.state
    }
}

/// The files staged for one session.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct AttachmentDraft {
    items: Vec<DraftItem>,
    selection_error: Option<String>,
}

impl AttachmentDraft {
    /// Staged files, in the order they were added.
    #[must_use]
    pub fn items(&self) -> &[DraftItem] {
        &self.items
    }

    /// The last file-picker error the host recorded.
    #[must_use]
    pub fn selection_error(&self) -> Option<&str> {
        self.selection_error.as_deref()
    }

    /// Whether any file is staged.
    #[must_use]
    pub const fn has_attachments(&self) -> bool {
        !self.items.is_empty()
    }

    fn bytes(&self) -> usize {
        bytes_of(&self.items)
    }

    fn item(&self, id: DraftItemId) -> Option<&DraftItem> {
        self.items.iter().find(|item| item.id == id)
    }

    fn item_mut(&mut self, id: DraftItemId) -> Option<&mut DraftItem> {
        self.items.iter_mut().find(|item| item.id == id)
    }
}

fn bytes_of(items: &[DraftItem]) -> usize {
    items.iter().fold(0, |total, item| {
        total.saturating_add(item.file.data().len())
    })
}

/// An upload the store admitted. Pass it back to report progress and the result.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UploadAttempt {
    id: u64,
    key: DraftKey,
    item: DraftItemId,
}

impl UploadAttempt {
    /// The draft the file belongs to.
    #[must_use]
    pub const fn key(&self) -> &DraftKey {
        &self.key
    }

    /// The file being uploaded.
    #[must_use]
    pub const fn item(&self) -> DraftItemId {
        self.item
    }
}

/// The attachments captured for one message send.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AttachmentSubmission {
    id: u64,
    key: DraftKey,
    attachments: Vec<UploadedAttachment>,
    item_ids: BTreeSet<DraftItemId>,
    /// The hold the files were sent from, rather than the draft.
    hold: Option<HoldId>,
}

impl AttachmentSubmission {
    /// The draft the batch was taken from.
    #[must_use]
    pub const fn key(&self) -> &DraftKey {
        &self.key
    }

    /// The uploaded references to send, in draft order.
    #[must_use]
    pub fn attachments(&self) -> &[UploadedAttachment] {
        &self.attachments
    }
}

/// Why the store refused a request. Nothing changes when one is returned.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum DraftError {
    /// Adding the file would exceed the per-draft count or byte cap, or the cap across drafts.
    #[error(
        "keep at most {MAX_FILES_PER_DRAFT} attachments and 50 MB per draft (100 MB across drafts)"
    )]
    DraftLimit,
    /// No such file in this draft.
    #[error("no such attachment in this draft")]
    UnknownItem,
    /// The file is part of a send in flight or an unreviewed uncertain send.
    #[error("this attachment is part of a message that is being sent or needs review")]
    Locked,
    /// The file's upload is in flight.
    #[error("this attachment is uploading")]
    UploadInFlight,
    /// The file is already uploaded; it is reused rather than uploaded again.
    #[error("this attachment is already uploaded")]
    AlreadyUploaded,
    /// The file's upload outcome is uncertain, so it must not be uploaded again.
    #[error("this attachment may already be stored; review the session files before retrying")]
    UploadUncertain,
    /// The attempt is not the upload in flight for its file.
    #[error("this upload attempt is no longer current")]
    StaleAttempt,
    /// Progress must be a finite number.
    #[error("upload progress must be a finite number")]
    InvalidProgress,
    /// A send is in flight, an earlier send is unreviewed, or a file is not uploaded.
    #[error("wait for attachments to finish uploading and review any errors")]
    NotReady,
    /// The batch is not the send in flight for its draft (a duplicate or late completion).
    #[error("this attachment batch is no longer current")]
    StaleSubmission,
    /// The store has issued every possible id.
    #[error("attachment draft ids are exhausted")]
    IdsExhausted,
}

/// All attachment drafts of one app session.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct AttachmentDraftStore {
    next_id: u64,
    drafts: BTreeMap<DraftKey, AttachmentDraft>,
    submissions: BTreeMap<DraftKey, AttachmentSubmission>,
    uncertain_submissions: BTreeSet<DraftKey>,
    in_flight: BTreeMap<DraftItemId, u64>,
    held: BTreeMap<HoldId, (DraftKey, Vec<DraftItem>)>,
}

const EMPTY_DRAFT: &AttachmentDraft = &AttachmentDraft {
    items: Vec::new(),
    selection_error: None,
};

impl AttachmentDraftStore {
    /// An empty store.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    fn allocate(&mut self) -> Result<u64, DraftError> {
        let id = self.next_id;
        self.next_id = id.checked_add(1).ok_or(DraftError::IdsExhausted)?;
        Ok(id)
    }

    /// The draft for `key` (empty if nothing was ever staged there).
    #[must_use]
    pub fn draft(&self, key: &DraftKey) -> &AttachmentDraft {
        self.drafts.get(key).unwrap_or(EMPTY_DRAFT)
    }

    /// Stages `file` in `key`'s draft.
    ///
    /// # Errors
    ///
    /// [`DraftError::DraftLimit`] past [`MAX_FILES_PER_DRAFT`] files or [`MAX_DRAFT_BYTES`] in
    /// the draft, or [`MAX_STORED_BYTES`] across all drafts.
    pub fn add(&mut self, file: UploadFile, key: &DraftKey) -> Result<DraftItemId, DraftError> {
        self.add_with_reference(file, key, None)
    }

    /// Stages a validated file, optionally with its existing session-scoped upload reference.
    pub(crate) fn add_with_reference(
        &mut self,
        file: UploadFile,
        key: &DraftKey,
        reference: Option<UploadedAttachment>,
    ) -> Result<DraftItemId, DraftError> {
        let draft = self.draft(key);
        let size = file.data().len();
        let stored = self
            .drafts
            .values()
            .map(|draft| draft.items.as_slice())
            .chain(self.held.values().map(|(_, items)| items.as_slice()))
            .fold(0, |total: usize, items| {
                total.saturating_add(bytes_of(items))
            });
        if draft.items.len() >= MAX_FILES_PER_DRAFT
            || draft.bytes().saturating_add(size) > MAX_DRAFT_BYTES
            || stored.saturating_add(size) > MAX_STORED_BYTES
        {
            return Err(DraftError::DraftLimit);
        }
        let id = DraftItemId(self.allocate()?);
        self.drafts
            .entry(key.clone())
            .or_default()
            .items
            .push(DraftItem {
                id,
                file,
                state: reference.map_or(UploadState::Staged, UploadState::Uploaded),
            });
        Ok(id)
    }

    /// Records (or clears) the file-picker error shown with `key`'s draft.
    pub fn record_selection_error(&mut self, key: &DraftKey, message: Option<String>) {
        self.drafts.entry(key.clone()).or_default().selection_error = message;
    }

    /// Whether `item` is part of a send in flight, or `key` has an unreviewed uncertain send.
    #[must_use]
    pub fn is_locked(&self, key: &DraftKey, item: DraftItemId) -> bool {
        self.submissions
            .get(key)
            .is_some_and(|batch| batch.item_ids.contains(&item))
            || self.uncertain_submissions.contains(key)
    }

    /// Admits an upload of `item`, which must be staged or failed.
    ///
    /// # Errors
    ///
    /// [`DraftError::UnknownItem`], [`DraftError::Locked`], [`DraftError::UploadInFlight`],
    /// [`DraftError::AlreadyUploaded`] or [`DraftError::UploadUncertain`].
    pub fn begin_upload(
        &mut self,
        key: &DraftKey,
        item: DraftItemId,
    ) -> Result<UploadAttempt, DraftError> {
        if self.is_locked(key, item) {
            return Err(DraftError::Locked);
        }
        if self.in_flight.contains_key(&item) {
            return Err(DraftError::UploadInFlight);
        }
        match self.draft(key).item(item).map(|item| &item.state) {
            None => return Err(DraftError::UnknownItem),
            Some(UploadState::Staged | UploadState::Failed(_)) => {}
            Some(UploadState::Uploading { .. }) => return Err(DraftError::UploadInFlight),
            Some(UploadState::Uploaded(_)) => return Err(DraftError::AlreadyUploaded),
            Some(UploadState::Uncertain(_)) => return Err(DraftError::UploadUncertain),
        }
        let id = self.allocate()?;
        self.set_state(key, item, UploadState::Uploading { progress: 0.0 })?;
        self.in_flight.insert(item, id);
        Ok(UploadAttempt {
            id,
            key: key.clone(),
            item,
        })
    }

    fn check_current(&self, attempt: &UploadAttempt) -> Result<(), DraftError> {
        if self.in_flight.get(&attempt.item) == Some(&attempt.id) {
            Ok(())
        } else {
            Err(DraftError::StaleAttempt)
        }
    }

    fn set_state(
        &mut self,
        key: &DraftKey,
        item: DraftItemId,
        state: UploadState,
    ) -> Result<(), DraftError> {
        let item = self
            .drafts
            .get_mut(key)
            .and_then(|draft| draft.item_mut(item))
            .ok_or(DraftError::UnknownItem)?;
        item.state = state;
        Ok(())
    }

    /// Reports upload progress. Values are clamped to `0.0..=1.0` and never move backwards.
    ///
    /// # Errors
    ///
    /// [`DraftError::StaleAttempt`] for an attempt that is no longer in flight;
    /// [`DraftError::InvalidProgress`] for a non-finite value.
    pub fn update_progress(
        &mut self,
        attempt: &UploadAttempt,
        progress: f64,
    ) -> Result<(), DraftError> {
        self.check_current(attempt)?;
        if !progress.is_finite() {
            return Err(DraftError::InvalidProgress);
        }
        let previous = match self
            .draft(&attempt.key)
            .item(attempt.item)
            .map(|item| &item.state)
        {
            Some(UploadState::Uploading { progress }) => *progress,
            Some(_) => return Err(DraftError::StaleAttempt),
            None => return Err(DraftError::UnknownItem),
        };
        let progress = previous.max(progress.clamp(0.0, 1.0));
        self.set_state(
            &attempt.key,
            attempt.item,
            UploadState::Uploading { progress },
        )
    }

    /// Applies the mapped upload result. An upload confirmed for another session is uncertain;
    /// [`UploadError::Uncertain`] keeps the item uncertain; any other error marks it failed.
    ///
    /// # Errors
    ///
    /// [`DraftError::StaleAttempt`] for an attempt that is no longer in flight.
    pub fn finish_upload(
        &mut self,
        attempt: &UploadAttempt,
        result: Result<UploadedAttachment, UploadError>,
    ) -> Result<(), DraftError> {
        self.check_current(attempt)?;
        self.in_flight.remove(&attempt.item);
        let state = match result {
            Ok(uploaded) if uploaded.session_id == attempt.key.session_id => {
                UploadState::Uploaded(uploaded)
            }
            Ok(uploaded) => UploadState::Uncertain(UploadUncertainty::SessionMismatch {
                returned: uploaded.session_id,
            }),
            Err(UploadError::Uncertain(reason)) => UploadState::Uncertain(reason),
            Err(error) => UploadState::Failed(error),
        };
        self.set_state(&attempt.key, attempt.item, state)
    }

    /// Removes a staged file and its bytes.
    ///
    /// # Errors
    ///
    /// [`DraftError::Locked`], [`DraftError::UploadInFlight`] or [`DraftError::UnknownItem`].
    pub fn remove(&mut self, key: &DraftKey, item: DraftItemId) -> Result<(), DraftError> {
        if self.is_locked(key, item) {
            return Err(DraftError::Locked);
        }
        if self.in_flight.contains_key(&item) {
            return Err(DraftError::UploadInFlight);
        }
        let draft = self.drafts.get_mut(key).ok_or(DraftError::UnknownItem)?;
        let before = draft.items.len();
        draft.items.retain(|candidate| candidate.id != item);
        if draft.items.len() == before {
            return Err(DraftError::UnknownItem);
        }
        Ok(())
    }

    /// Whether [`Self::begin_submission`] would succeed: no send in flight or unreviewed, and
    /// every staged file uploaded.
    #[must_use]
    pub fn can_submit(&self, key: &DraftKey) -> bool {
        !self.submissions.contains_key(key)
            && !self.uncertain_submissions.contains(key)
            && self
                .draft(key)
                .items
                .iter()
                .all(|item| matches!(item.state, UploadState::Uploaded(_)))
    }

    /// Captures the uploaded references of `key`'s draft for one send.
    ///
    /// # Errors
    ///
    /// [`DraftError::NotReady`] unless [`Self::can_submit`].
    pub fn begin_submission(&mut self, key: &DraftKey) -> Result<AttachmentSubmission, DraftError> {
        if !self.can_submit(key) {
            return Err(DraftError::NotReady);
        }
        let id = self.allocate()?;
        let items = &self.draft(key).items;
        let batch = AttachmentSubmission {
            id,
            key: key.clone(),
            attachments: uploaded_attachments(items),
            item_ids: items.iter().map(|item| item.id).collect(),
            hold: None,
        };
        self.submissions.insert(key.clone(), batch.clone());
        Ok(batch)
    }

    /// Applies a send's outcome: accepted removes exactly the captured files, rejected keeps them
    /// for an explicit retry, uncertain keeps them and blocks the draft until reviewed.
    ///
    /// # Errors
    ///
    /// [`DraftError::StaleSubmission`] when `batch` is not the send in flight for its draft.
    pub fn finish_submission(
        &mut self,
        batch: &AttachmentSubmission,
        outcome: SubmissionOutcome,
    ) -> Result<(), DraftError> {
        if self.submissions.get(&batch.key) != Some(batch) {
            return Err(DraftError::StaleSubmission);
        }
        self.submissions.remove(&batch.key);
        match outcome {
            SubmissionOutcome::Accepted if batch.hold.is_some() => {
                self.held.retain(|id, _| Some(*id) != batch.hold);
            }
            SubmissionOutcome::Accepted => {
                if let Some(draft) = self.drafts.get_mut(&batch.key) {
                    draft
                        .items
                        .retain(|item| !batch.item_ids.contains(&item.id));
                }
            }
            SubmissionOutcome::Rejected => {}
            SubmissionOutcome::Uncertain => {
                self.uncertain_submissions.insert(batch.key.clone());
            }
        }
        Ok(())
    }

    /// Removes only files proved to have arrived, including ones restored from the send to the draft.
    pub fn confirm_uncertain_submission(&mut self, batch: &AttachmentSubmission) {
        self.uncertain_submissions.remove(&batch.key);
        if let Some(hold) = batch.hold {
            self.held.remove(&hold);
        }
        if let Some(draft) = self.drafts.get_mut(&batch.key) {
            draft
                .items
                .retain(|item| !batch.item_ids.contains(&item.id));
        }
    }

    /// Moves every file of `key`'s draft into a new hold, for a message queued to send later.
    /// `None` when the draft has no files.
    ///
    /// # Errors
    ///
    /// [`DraftError::NotReady`] unless [`Self::can_submit`]: every file must be uploaded first.
    pub fn hold(&mut self, key: &DraftKey) -> Result<Option<HoldId>, DraftError> {
        if !self.draft(key).has_attachments() {
            return Ok(None);
        }
        if !self.can_submit(key) {
            return Err(DraftError::NotReady);
        }
        let id = HoldId(self.allocate()?);
        let items = self
            .drafts
            .get_mut(key)
            .map(|draft| std::mem::take(&mut draft.items))
            .unwrap_or_default();
        self.held.insert(id, (key.clone(), items));
        Ok(Some(id))
    }

    /// The files of `key`'s hold `id`, in the order they were added.
    ///
    /// # Errors
    ///
    /// [`DraftError::UnknownItem`] when `key` has no such hold.
    pub fn held(&self, key: &DraftKey, id: HoldId) -> Result<&[DraftItem], DraftError> {
        match self.held.get(&id) {
            Some((owner, items)) if owner == key => Ok(items),
            _ => Err(DraftError::UnknownItem),
        }
    }

    /// Puts hold `id`'s files back at the end of `key`'s draft (a queued message pulled back to
    /// edit).
    ///
    /// # Errors
    ///
    /// [`DraftError::UnknownItem`], [`DraftError::Locked`] while the hold is being sent, and
    /// [`DraftError::DraftLimit`] when the draft has no room for them; the hold then stays.
    pub fn restore(&mut self, key: &DraftKey, id: HoldId) -> Result<(), DraftError> {
        let items = self.held(key, id)?;
        if self.is_sending_hold(key, id) {
            return Err(DraftError::Locked);
        }
        let draft = self.draft(key);
        if draft.items.len() + items.len() > MAX_FILES_PER_DRAFT
            || draft.bytes().saturating_add(bytes_of(items)) > MAX_DRAFT_BYTES
        {
            return Err(DraftError::DraftLimit);
        }
        let (_, items) = self.held.remove(&id).ok_or(DraftError::UnknownItem)?;
        self.drafts
            .entry(key.clone())
            .or_default()
            .items
            .extend(items);
        Ok(())
    }

    /// Drops hold `id` (its queued message was removed). Files stay stored on the server.
    ///
    /// # Errors
    ///
    /// [`DraftError::UnknownItem`] and [`DraftError::Locked`] while the hold is being sent.
    pub fn discard(&mut self, key: &DraftKey, id: HoldId) -> Result<(), DraftError> {
        self.held(key, id)?;
        if self.is_sending_hold(key, id) {
            return Err(DraftError::Locked);
        }
        self.held.remove(&id);
        Ok(())
    }

    fn is_sending_hold(&self, key: &DraftKey, id: HoldId) -> bool {
        self.submissions
            .get(key)
            .is_some_and(|batch| batch.hold == Some(id))
    }

    /// Captures hold `id`'s files for one send. An accepted send drops the hold; a rejected or
    /// uncertain one keeps it, as [`Self::finish_submission`] says.
    ///
    /// # Errors
    ///
    /// [`DraftError::UnknownItem`]; [`DraftError::NotReady`] while a send to `key` is in flight
    /// or unreviewed.
    pub fn begin_held_submission(
        &mut self,
        key: &DraftKey,
        id: HoldId,
    ) -> Result<AttachmentSubmission, DraftError> {
        let items = self.held(key, id)?;
        if self.submissions.contains_key(key) || self.uncertain_submissions.contains(key) {
            return Err(DraftError::NotReady);
        }
        let attachments = uploaded_attachments(items);
        let item_ids = items.iter().map(|item| item.id).collect();
        let batch = AttachmentSubmission {
            id: self.allocate()?,
            key: key.clone(),
            attachments,
            item_ids,
            hold: Some(id),
        };
        self.submissions.insert(key.clone(), batch.clone());
        Ok(batch)
    }

    /// Records that the user reviewed `key`'s uncertain send. Returns whether it was uncertain.
    /// Uncertain uploads stay uncertain; only sends are acknowledged here.
    pub fn acknowledge_uncertainty(&mut self, key: &DraftKey) -> bool {
        self.uncertain_submissions.remove(key)
    }
}

/// The upload references among `items`; an item without one has nothing to send.
fn uploaded_attachments(items: &[DraftItem]) -> Vec<UploadedAttachment> {
    items
        .iter()
        .filter_map(|item| match &item.state {
            UploadState::Uploaded(uploaded) => Some(uploaded.clone()),
            _ => None,
        })
        .collect()
}

#[cfg(test)]
#[path = "draft_hold_tests.rs"]
mod hold_tests;

#[cfg(test)]
mod tests {
    use url::Url;

    use super::*;
    use crate::attachments::policy::MAX_PDF_BYTES;
    use crate::http::TransportError;

    const SCOPE: &str = "server/account";

    fn key(session: &str) -> DraftKey {
        DraftKey::new(SCOPE, session)
    }

    fn file(name: &str) -> UploadFile {
        UploadFile::new(name, None, b"bytes".to_vec()).unwrap()
    }

    fn uploaded(session: &str, id: &str, name: &str) -> UploadedAttachment {
        UploadedAttachment {
            server_url: Url::parse("http://127.0.0.1:6767").unwrap(),
            user_id: None,
            session_id: session.into(),
            id: id.into(),
            filename: name.into(),
            is_image: false,
        }
    }

    fn upload_ok(
        store: &mut AttachmentDraftStore,
        k: &DraftKey,
        id: DraftItemId,
    ) -> Result<(), DraftError> {
        let attempt = store.begin_upload(k, id)?;
        let name = store
            .draft(k)
            .item(id)
            .unwrap()
            .file()
            .filename()
            .to_owned();
        store.finish_upload(&attempt, Ok(uploaded(&k.session_id, "f1", &name)))
    }

    #[test]
    fn limits_and_empty_submission() {
        use DraftError as E;
        use SubmissionOutcome as O;
        let (mut s, k) = (AttachmentDraftStore::new(), key("session_a"));
        let b = s.begin_submission(&k).unwrap();
        assert_eq!(b.attachments(), []);
        assert_eq!(s.finish_submission(&b, O::Accepted), Ok(()));
        assert_eq!(
            s.finish_submission(&b, O::Accepted),
            Err(E::StaleSubmission)
        );
        for _ in 0..MAX_FILES_PER_DRAFT {
            s.add(file("n.txt"), &k).unwrap();
        }
        assert_eq!(uploaded_attachments(s.draft(&k).items()), []);
        assert_eq!(s.add(file("n.txt"), &k), Err(E::DraftLimit));
        let big = UploadFile::new("b.pdf", None, vec![0; MAX_PDF_BYTES]).unwrap();
        let other = key("other");
        s.add(big.clone(), &other).unwrap();
        s.add(big.clone(), &other).unwrap();
        assert_eq!(s.add(big.clone(), &other), Err(E::DraftLimit));
        for sid in ["b0", "b1"] {
            s.add(big.clone(), &key(sid)).unwrap();
        }
        assert_eq!(s.add(big, &key("over")), Err(E::DraftLimit));
    }

    #[test]
    fn upload_attempts_progress_cancellation_and_retry() {
        use DraftError as E;
        let (mut s, k) = (AttachmentDraftStore::default(), key("session_a"));
        let id = s.add(file("a.txt"), &k).unwrap();
        let att = s.begin_upload(&k, id).unwrap();
        s.update_progress(&att, 0.4).unwrap();
        s.update_progress(&att, 0.1).unwrap();
        assert_eq!(
            s.draft(&k).items()[0].state(),
            &UploadState::Uploading { progress: 0.4 }
        );
        assert_eq!(s.update_progress(&att, f64::NAN), Err(E::InvalidProgress));
        assert_eq!(s.begin_upload(&k, id), Err(E::UploadInFlight));
        assert_eq!(s.remove(&k, id), Err(E::UploadInFlight));
        let canc = UploadUncertainty::Transport(TransportError::Cancelled);
        s.finish_upload(&att, Err(UploadError::Uncertain(canc.clone())))
            .unwrap();
        assert_eq!(
            s.draft(&k).items()[0].state(),
            &UploadState::Uncertain(canc)
        );
        assert_eq!(s.update_progress(&att, 0.9), Err(E::StaleAttempt));
        assert_eq!(upload_ok(&mut s, &k, id), Err(E::UploadUncertain));
        assert_eq!(s.begin_submission(&k), Err(E::NotReady));
        s.remove(&k, id).unwrap();

        let (ready, failed) = (
            s.add(file("r.txt"), &k).unwrap(),
            s.add(file("f.txt"), &k).unwrap(),
        );
        upload_ok(&mut s, &k, ready).unwrap();
        let fa = s.begin_upload(&k, failed).unwrap();
        s.finish_upload(&fa, Err(UploadError::Rejected { status: 413 }))
            .unwrap();
        assert_eq!(upload_ok(&mut s, &k, ready), Err(E::AlreadyUploaded));
        upload_ok(&mut s, &k, failed).unwrap();
        assert!(s.can_submit(&k));
        let mis = s.add(file("m.txt"), &k).unwrap();
        let ma = s.begin_upload(&k, mis).unwrap();
        s.finish_upload(&ma, Ok(uploaded("b", "f", "m.txt")))
            .unwrap();
        assert!(matches!(
            s.draft(&k).items()[2].state(),
            UploadState::Uncertain(UploadUncertainty::SessionMismatch { .. })
        ));
        assert_eq!(s.remove(&k, DraftItemId(999)), Err(E::UnknownItem));
    }

    #[test]
    fn submission_reuse_snapshot_scoping_and_uncertainty() {
        use SubmissionOutcome as O;
        let (mut s, k) = (AttachmentDraftStore::new(), key("session_a"));
        let id = s.add(file("n.txt"), &k).unwrap();
        upload_ok(&mut s, &k, id).unwrap();
        let first = s.begin_submission(&k).unwrap();
        assert_eq!(s.remove(&k, id), Err(DraftError::Locked));
        s.finish_submission(&first, O::Rejected).unwrap();
        let unc = s.begin_submission(&k).unwrap();
        assert_eq!(unc.attachments(), first.attachments());
        s.finish_submission(&unc, O::Uncertain).unwrap();
        assert!(!s.can_submit(&k));
        assert!(!s.acknowledge_uncertainty(&DraftKey::new("wrong", "session_a")));
        assert!(s.acknowledge_uncertainty(&k));
        let retry = s.begin_submission(&k).unwrap();
        let later = s.add(file("l.txt"), &k).unwrap();
        let other = DraftKey::new("other/account", "session_a");
        let oid = s.add(file("o.txt"), &other).unwrap();
        s.finish_submission(&retry, O::Accepted).unwrap();
        let ids = |dk: &DraftKey| {
            s.draft(dk)
                .items()
                .iter()
                .map(DraftItem::id)
                .collect::<Vec<_>>()
        };
        assert_eq!(ids(&k), [later]);
        assert_eq!(ids(&other), [oid]);
    }
}
