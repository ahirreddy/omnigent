//! Per-session attachment drafts: staging, upload state, and send batches.

use std::collections::{BTreeMap, BTreeSet};

use super::policy::{MAX_DRAFT_BYTES, MAX_FILES_PER_DRAFT, MAX_STORED_BYTES, UploadFile};
use super::upload::{UploadError, UploadUncertainty, UploadedAttachment};
use crate::ledger::SubmissionOutcome;
use crate::macros::{build, methods, pub_enums, pub_structs};

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)] pub struct DraftKey { pub scope: String, pub session_id: String }
    /// One staged file.
    #[derive(Debug, Clone, PartialEq)] pub struct DraftItem { id: DraftItemId, file: UploadFile, state: UploadState }
    /// The files staged for one session.
    #[derive(Debug, Clone, Default, PartialEq)] pub struct AttachmentDraft { items: Vec<DraftItem>, selection_error: Option<String> }
    /// An upload the store admitted. Pass it back to report progress and the result.
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct UploadAttempt { id: u64, key: DraftKey, item: DraftItemId }
    /// The attachments captured for one message send.
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct AttachmentSubmission { id: u64, key: DraftKey, attachments: Vec<UploadedAttachment>, item_ids: BTreeSet<DraftItemId>, hold: Option<HoldId> }
    /// All attachment drafts of one app session.
    #[derive(Debug, Clone, Default, PartialEq)] pub struct AttachmentDraftStore {
        next_id: u64, drafts: BTreeMap<DraftKey, AttachmentDraft>, submissions: BTreeMap<DraftKey, AttachmentSubmission>,
        uncertain_submissions: BTreeSet<DraftKey>, in_flight: BTreeMap<DraftItemId, u64>,
        held: BTreeMap<HoldId, (DraftKey, Vec<DraftItem>)>,
    }
}

/// Identifies one staged file. Unique within one store.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct DraftItemId(u64);

/// Identifies the files held for one queued message. Unique within one store.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct HoldId(u64);

pub_enums! {
    #[derive(Debug, Clone, PartialEq)] pub enum UploadState { Staged, Uploading { progress: f64 }, Uploaded(UploadedAttachment), Failed(UploadError), Uncertain(UploadUncertainty) }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum DraftError {
        #[error("keep at most {MAX_FILES_PER_DRAFT} attachments and 50 MB per draft (100 MB across drafts)")] DraftLimit,
        #[error("no such attachment in this draft")] UnknownItem,
        #[error("this attachment is part of a message that is being sent or needs review")] Locked,
        #[error("this attachment is uploading")] UploadInFlight,
        #[error("this attachment is already uploaded")] AlreadyUploaded,
        #[error("this attachment may already be stored; review the session files before retrying")] UploadUncertain,
        #[error("this upload attempt is no longer current")] StaleAttempt,
        #[error("upload progress must be a finite number")] InvalidProgress,
        #[error("wait for attachments to finish uploading and review any errors")] NotReady,
        #[error("this attachment batch is no longer current")] StaleSubmission,
        #[error("attachment draft ids are exhausted")] IdsExhausted,
    }
}

const EMPTY_DRAFT: &AttachmentDraft = &AttachmentDraft {
    items: Vec::new(),
    selection_error: None,
};

impl DraftKey {
    methods! { pub fn new(scope: impl Into<String>, session_id: impl Into<String>) -> Self => "A key for `session_id` in `scope`." { Self { scope: scope.into(), session_id: session_id.into() } } }
}
impl DraftItemId {
    methods! { #[must_use] pub const fn get(self) -> u64 => "The raw id, for FFI mirrors and UI identity." { self.0 } }
}
impl HoldId {
    methods! {
        #[must_use] pub const fn get(self) -> u64 => "The raw id, for FFI mirrors." { self.0 }
        #[must_use] pub const fn new(id: u64) -> Self => "The id with raw value `id`, as an FFI mirror passes it back." { Self(id) }
    }
}
impl DraftItem {
    methods! {
        #[must_use] pub const fn id(&self) -> DraftItemId => "The item's id." { self.id }
        #[must_use] pub const fn file(&self) -> &UploadFile => "The staged file; its bytes are kept until the item is removed." { &self.file }
        #[must_use] pub const fn state(&self) -> &UploadState => "Upload state." { &self.state }
    }
}
impl AttachmentDraft {
    methods! {
        #[must_use] pub fn items(&self) -> &[DraftItem] => "Staged files, in the order they were added." { &self.items }
        #[must_use] pub fn selection_error(&self) -> Option<&str> => "The last file-picker error the host recorded." { self.selection_error.as_deref() }
        #[must_use] pub const fn has_attachments(&self) -> bool => "Whether any file is staged." { !self.items.is_empty() }
        fn bytes(&self) -> usize { bytes_of(&self.items) }
        fn item(&self, id: DraftItemId) -> Option<&DraftItem> { self.items.iter().find(|i| i.id == id) }
        fn item_mut(&mut self, id: DraftItemId) -> Option<&mut DraftItem> { self.items.iter_mut().find(|i| i.id == id) }
    }
}
impl UploadAttempt {
    methods! {
        #[must_use] pub const fn key(&self) -> &DraftKey => "The draft the file belongs to." { &self.key }
        #[must_use] pub const fn item(&self) -> DraftItemId => "The file being uploaded." { self.item }
    }
}
impl AttachmentSubmission {
    methods! {
        #[must_use] pub const fn key(&self) -> &DraftKey => "The draft the batch was taken from." { &self.key }
        #[must_use] pub fn attachments(&self) -> &[UploadedAttachment] => "The uploaded references to send, in draft order." { &self.attachments }
    }
}

impl AttachmentDraftStore {
    methods! {
        #[must_use] pub fn new() -> Self => "An empty store." { Self::default() }
        fn allocate(&mut self) -> Result<u64, DraftError> {
            let id = self.next_id;
            self.next_id = id.checked_add(1).ok_or(DraftError::IdsExhausted)?;
            Ok(id)
        }
        #[must_use] pub fn draft(&self, key: &DraftKey) -> &AttachmentDraft => "The draft for `key` (empty if nothing was ever staged there)." { self.drafts.get(key).unwrap_or(EMPTY_DRAFT) }
        pub fn add(&mut self, file: UploadFile, key: &DraftKey) -> Result<DraftItemId, DraftError> => "Stages `file` in `key`'s draft.\n# Errors\n[`DraftError::DraftLimit`] past [`MAX_FILES_PER_DRAFT`] files or [`MAX_DRAFT_BYTES`] in the draft, or [`MAX_STORED_BYTES`] across all drafts." {
            self.add_with_reference(file, key, None)
        }
        pub(crate) fn add_with_reference(&mut self, file: UploadFile, key: &DraftKey, reference: Option<UploadedAttachment>) -> Result<DraftItemId, DraftError> {
            let (draft, size) = (self.draft(key), file.data().len());
            let stored = self.drafts.values().map(|d| d.items.as_slice())
                .chain(self.held.values().map(|(_, items)| items.as_slice()))
                .fold(0, |total: usize, items| total.saturating_add(bytes_of(items)));
            if draft.items.len() >= MAX_FILES_PER_DRAFT || draft.bytes().saturating_add(size) > MAX_DRAFT_BYTES || stored.saturating_add(size) > MAX_STORED_BYTES {
                return Err(DraftError::DraftLimit);
            }
            let id = DraftItemId(self.allocate()?);
            self.drafts.entry(key.clone()).or_default().items.push(DraftItem { id, file, state: reference.map_or(UploadState::Staged, UploadState::Uploaded) });
            Ok(id)
        }
        pub fn record_selection_error(&mut self, key: &DraftKey, message: Option<String>) => "Records (or clears) the file-picker error shown with `key`'s draft." {
            self.drafts.entry(key.clone()).or_default().selection_error = message;
        }
        #[must_use] pub fn is_locked(&self, key: &DraftKey, item: DraftItemId) -> bool => "Whether `item` is part of a send in flight, or `key` has an unreviewed uncertain send." {
            self.submissions.get(key).is_some_and(|b| b.item_ids.contains(&item)) || self.uncertain_submissions.contains(key)
        }
        pub fn begin_upload(&mut self, key: &DraftKey, item: DraftItemId) -> Result<UploadAttempt, DraftError> => "Admits an upload of `item`, which must be staged or failed.\n# Errors\n[`DraftError::UnknownItem`], [`DraftError::Locked`], [`DraftError::UploadInFlight`], [`DraftError::AlreadyUploaded`] or [`DraftError::UploadUncertain`]." {
            if self.is_locked(key, item) { return Err(DraftError::Locked); }
            if self.in_flight.contains_key(&item) { return Err(DraftError::UploadInFlight); }
            match self.draft(key).item(item).map(|i| &i.state) {
                None => return Err(DraftError::UnknownItem),
                Some(UploadState::Staged | UploadState::Failed(_)) => {}
                Some(UploadState::Uploading { .. }) => return Err(DraftError::UploadInFlight),
                Some(UploadState::Uploaded(_)) => return Err(DraftError::AlreadyUploaded),
                Some(UploadState::Uncertain(_)) => return Err(DraftError::UploadUncertain),
            }
            let id = self.allocate()?;
            self.set_state(key, item, UploadState::Uploading { progress: 0.0 })?;
            self.in_flight.insert(item, id);
            Ok(UploadAttempt { id, key: key.clone(), item })
        }
        fn check_current(&self, attempt: &UploadAttempt) -> Result<(), DraftError> {
            if self.in_flight.get(&attempt.item) == Some(&attempt.id) { Ok(()) } else { Err(DraftError::StaleAttempt) }
        }
        fn set_state(&mut self, key: &DraftKey, item: DraftItemId, state: UploadState) -> Result<(), DraftError> {
            self.drafts.get_mut(key).and_then(|d| d.item_mut(item)).ok_or(DraftError::UnknownItem)?.state = state;
            Ok(())
        }
        pub fn update_progress(&mut self, attempt: &UploadAttempt, progress: f64) -> Result<(), DraftError> => "Reports upload progress.\n# Errors\n[`DraftError::StaleAttempt`] for an attempt that is no longer in flight; [`DraftError::InvalidProgress`] for a non-finite value." {
            self.check_current(attempt)?;
            if !progress.is_finite() { return Err(DraftError::InvalidProgress); }
            let previous = match self.draft(&attempt.key).item(attempt.item).map(|i| &i.state) {
                Some(UploadState::Uploading { progress }) => *progress,
                Some(_) => return Err(DraftError::StaleAttempt),
                None => return Err(DraftError::UnknownItem),
            };
            self.set_state(&attempt.key, attempt.item, UploadState::Uploading { progress: previous.max(progress.clamp(0.0, 1.0)) })
        }
        pub fn finish_upload(&mut self, attempt: &UploadAttempt, result: Result<UploadedAttachment, UploadError>) -> Result<(), DraftError> => "Applies the mapped upload result.\n# Errors\n[`DraftError::StaleAttempt`] for an attempt that is no longer in flight." {
            self.check_current(attempt)?;
            self.in_flight.remove(&attempt.item);
            let state = match result {
                Ok(u) if u.session_id == attempt.key.session_id => UploadState::Uploaded(u),
                Ok(u) => UploadState::Uncertain(UploadUncertainty::SessionMismatch { returned: u.session_id }),
                Err(UploadError::Uncertain(reason)) => UploadState::Uncertain(reason),
                Err(error) => UploadState::Failed(error),
            };
            self.set_state(&attempt.key, attempt.item, state)
        }
        pub fn remove(&mut self, key: &DraftKey, item: DraftItemId) -> Result<(), DraftError> => "Removes a staged file and its bytes.\n# Errors\n[`DraftError::Locked`], [`DraftError::UploadInFlight`] or [`DraftError::UnknownItem`]." {
            if self.is_locked(key, item) { return Err(DraftError::Locked); }
            if self.in_flight.contains_key(&item) { return Err(DraftError::UploadInFlight); }
            let draft = self.drafts.get_mut(key).ok_or(DraftError::UnknownItem)?;
            let before = draft.items.len();
            draft.items.retain(|c| c.id != item);
            if draft.items.len() == before { return Err(DraftError::UnknownItem); }
            Ok(())
        }
        #[must_use] pub fn can_submit(&self, key: &DraftKey) -> bool => "Whether [`Self::begin_submission`] would succeed." {
            !self.submissions.contains_key(key) && !self.uncertain_submissions.contains(key)
                && self.draft(key).items.iter().all(|i| matches!(i.state, UploadState::Uploaded(_)))
        }
        pub fn begin_submission(&mut self, key: &DraftKey) -> Result<AttachmentSubmission, DraftError> => "Captures the uploaded references of `key`'s draft for one send.\n# Errors\n[`DraftError::NotReady`] unless [`Self::can_submit`]." {
            if !self.can_submit(key) { return Err(DraftError::NotReady); }
            let id = self.allocate()?;
            let items = &self.draft(key).items;
            let batch = build! { AttachmentSubmission { id, key: key.clone(), attachments: uploaded_attachments(items), item_ids: items.iter().map(|i| i.id).collect(), hold: None } };
            self.submissions.insert(key.clone(), batch.clone());
            Ok(batch)
        }
        pub fn finish_submission(&mut self, batch: &AttachmentSubmission, outcome: SubmissionOutcome) -> Result<(), DraftError> => "Applies a send's outcome.\n# Errors\n[`DraftError::StaleSubmission`] when `batch` is not the send in flight for its draft." {
            if self.submissions.get(&batch.key) != Some(batch) { return Err(DraftError::StaleSubmission); }
            self.submissions.remove(&batch.key);
            match outcome {
                SubmissionOutcome::Accepted if batch.hold.is_some() => self.held.retain(|id, _| Some(*id) != batch.hold),
                SubmissionOutcome::Accepted => if let Some(d) = self.drafts.get_mut(&batch.key) { d.items.retain(|i| !batch.item_ids.contains(&i.id)); },
                SubmissionOutcome::Rejected => {}
                SubmissionOutcome::Uncertain => { self.uncertain_submissions.insert(batch.key.clone()); }
            }
            Ok(())
        }
        pub fn confirm_uncertain_submission(&mut self, batch: &AttachmentSubmission) => "Removes only files proved to have arrived, including ones restored from the send to the draft." {
            self.uncertain_submissions.remove(&batch.key);
            if let Some(hold) = batch.hold { self.held.remove(&hold); }
            if let Some(d) = self.drafts.get_mut(&batch.key) { d.items.retain(|i| !batch.item_ids.contains(&i.id)); }
        }
        pub fn hold(&mut self, key: &DraftKey) -> Result<Option<HoldId>, DraftError> => "Moves every file of `key`'s draft into a new hold, for a message queued to send later.\n# Errors\n[`DraftError::NotReady`] unless [`Self::can_submit`]." {
            if !self.draft(key).has_attachments() { return Ok(None); }
            if !self.can_submit(key) { return Err(DraftError::NotReady); }
            let id = HoldId(self.allocate()?);
            let items = self.drafts.get_mut(key).map(|d| std::mem::take(&mut d.items)).unwrap_or_default();
            self.held.insert(id, (key.clone(), items));
            Ok(Some(id))
        }
        pub fn held(&self, key: &DraftKey, id: HoldId) -> Result<&[DraftItem], DraftError> => "The files of `key`'s hold `id`, in the order they were added.\n# Errors\n[`DraftError::UnknownItem`] when `key` has no such hold." {
            match self.held.get(&id) { Some((owner, items)) if owner == key => Ok(items), _ => Err(DraftError::UnknownItem) }
        }
        pub fn restore(&mut self, key: &DraftKey, id: HoldId) -> Result<(), DraftError> => "Puts hold `id`'s files back at the end of `key`'s draft.\n# Errors\n[`DraftError::UnknownItem`], [`DraftError::Locked`] while the hold is being sent, and [`DraftError::DraftLimit`] when the draft has no room." {
            let items = self.held(key, id)?;
            if self.is_sending_hold(key, id) { return Err(DraftError::Locked); }
            let draft = self.draft(key);
            if draft.items.len() + items.len() > MAX_FILES_PER_DRAFT || draft.bytes().saturating_add(bytes_of(items)) > MAX_DRAFT_BYTES {
                return Err(DraftError::DraftLimit);
            }
            let (_, items) = self.held.remove(&id).ok_or(DraftError::UnknownItem)?;
            self.drafts.entry(key.clone()).or_default().items.extend(items);
            Ok(())
        }
        pub fn discard(&mut self, key: &DraftKey, id: HoldId) -> Result<(), DraftError> => "Drops hold `id`.\n# Errors\n[`DraftError::UnknownItem`] and [`DraftError::Locked`] while the hold is being sent." {
            self.held(key, id)?;
            if self.is_sending_hold(key, id) { return Err(DraftError::Locked); }
            self.held.remove(&id);
            Ok(())
        }
        fn is_sending_hold(&self, key: &DraftKey, id: HoldId) -> bool { self.submissions.get(key).is_some_and(|b| b.hold == Some(id)) }
        pub fn begin_held_submission(&mut self, key: &DraftKey, id: HoldId) -> Result<AttachmentSubmission, DraftError> => "Captures hold `id`'s files for one send.\n# Errors\n[`DraftError::UnknownItem`]; [`DraftError::NotReady`] while a send to `key` is in flight or unreviewed." {
            let items = self.held(key, id)?;
            if self.submissions.contains_key(key) || self.uncertain_submissions.contains(key) { return Err(DraftError::NotReady); }
            let (attachments, item_ids) = (uploaded_attachments(items), items.iter().map(|i| i.id).collect());
            let batch = build! { AttachmentSubmission { id: self.allocate()?, key: key.clone(), attachments, item_ids, hold: Some(id) } };
            self.submissions.insert(key.clone(), batch.clone());
            Ok(batch)
        }
        pub fn acknowledge_uncertainty(&mut self, key: &DraftKey) -> bool => "Records that the user reviewed `key`'s uncertain send." { self.uncertain_submissions.remove(key) }
    }
}

methods! {
    fn bytes_of(items: &[DraftItem]) -> usize { items.iter().fold(0, |t, i| t.saturating_add(i.file.data().len())) }
    fn uploaded_attachments(items: &[DraftItem]) -> Vec<UploadedAttachment> {
        items.iter().filter_map(|i| match &i.state { UploadState::Uploaded(u) => Some(u.clone()), _ => None }).collect()
    }
}

#[cfg(test)]
#[path = "draft_hold_tests.rs"]
mod hold_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::attachments::policy::MAX_PDF_BYTES;
    use crate::http::TransportError;
    use crate::testing::{asserts, chk, eqs};
    use url::Url;
    const SCOPE: &str = "server/account";
    methods! {
        fn key(session: &str) -> DraftKey { DraftKey::new(SCOPE, session) }
        fn file(name: &str) -> UploadFile { UploadFile::new(name, None, b"bytes".to_vec()).unwrap() }
        fn uploaded(session: &str, id: &str, name: &str) -> UploadedAttachment {
            build! { UploadedAttachment { server_url: Url::parse("http://127.0.0.1:6767").unwrap(), user_id: None, session_id: session.into(), id: id.into(), filename: name.into(), is_image: false } }
        }
        fn upload_ok(s: &mut AttachmentDraftStore, k: &DraftKey, id: DraftItemId) -> Result<(), DraftError> {
            let attempt = s.begin_upload(k, id)?;
            let name = s.draft(k).item(id).unwrap().file().filename().to_owned();
            s.finish_upload(&attempt, Ok(uploaded(&k.session_id, "f1", &name)))
        }

        #[test] fn limits_and_empty_submission() {
            use {DraftError as E, SubmissionOutcome as O};
            let (mut s, k) = (AttachmentDraftStore::new(), key("session_a"));
            let b = s.begin_submission(&k).unwrap();
            eqs! { b.attachments() => []; s.finish_submission(&b, O::Accepted) => Ok(()); s.finish_submission(&b, O::Accepted) => Err(E::StaleSubmission); }
            for _ in 0..MAX_FILES_PER_DRAFT { s.add(file("n.txt"), &k).unwrap(); }
            let big = UploadFile::new("b.pdf", None, vec![0; MAX_PDF_BYTES]).unwrap();
            let other = key("other");
            for dk in [&other, &other, &key("b0"), &key("b1")] { s.add(big.clone(), dk).unwrap(); }
            eqs! { uploaded_attachments(s.draft(&k).items()) => []; s.add(file("n.txt"), &k) => Err(E::DraftLimit); s.add(big.clone(), &other) => Err(E::DraftLimit); s.add(big, &key("over")) => Err(E::DraftLimit); }
        }

        #[test] fn upload_attempts_progress_cancellation_and_retry() {
            use DraftError as E;
            let (mut s, k) = (AttachmentDraftStore::default(), key("session_a"));
            let id = s.add(file("a.txt"), &k).unwrap();
            let att = s.begin_upload(&k, id).unwrap();
            s.update_progress(&att, 0.4).unwrap(); s.update_progress(&att, 0.1).unwrap();
            eqs! {
                s.draft(&k).items()[0].state() => &UploadState::Uploading { progress: 0.4 };
                s.update_progress(&att, f64::NAN) => Err(E::InvalidProgress);
                s.begin_upload(&k, id) => Err(E::UploadInFlight); s.remove(&k, id) => Err(E::UploadInFlight);
            }
            let canc = UploadUncertainty::Transport(TransportError::Cancelled);
            s.finish_upload(&att, Err(UploadError::Uncertain(canc.clone()))).unwrap();
            eqs! {
                s.draft(&k).items()[0].state() => &UploadState::Uncertain(canc);
                s.update_progress(&att, 0.9) => Err(E::StaleAttempt);
                upload_ok(&mut s, &k, id) => Err(E::UploadUncertain); s.begin_submission(&k) => Err(E::NotReady);
            }
            s.remove(&k, id).unwrap();
            let (ready, failed) = (s.add(file("r.txt"), &k).unwrap(), s.add(file("f.txt"), &k).unwrap());
            upload_ok(&mut s, &k, ready).unwrap();
            let fa = s.begin_upload(&k, failed).unwrap();
            s.finish_upload(&fa, Err(UploadError::Rejected { status: 413 })).unwrap();
            assert_eq!(upload_ok(&mut s, &k, ready), Err(E::AlreadyUploaded));
            upload_ok(&mut s, &k, failed).unwrap();
            assert!(s.can_submit(&k));
            let mis = s.add(file("m.txt"), &k).unwrap();
            let ma = s.begin_upload(&k, mis).unwrap();
            s.finish_upload(&ma, Ok(uploaded("b", "f", "m.txt"))).unwrap();
            chk! { s.draft(&k).items()[2].state() => UploadState::Uncertain(UploadUncertainty::SessionMismatch { .. }); }
            assert_eq!(s.remove(&k, DraftItemId(999)), Err(E::UnknownItem));
        }

        #[test] fn submission_reuse_snapshot_scoping_and_uncertainty() {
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
            asserts! { !s.can_submit(&k); !s.acknowledge_uncertainty(&DraftKey::new("wrong", "session_a")); s.acknowledge_uncertainty(&k); }
            let retry = s.begin_submission(&k).unwrap();
            let later = s.add(file("l.txt"), &k).unwrap();
            let other = DraftKey::new("other/account", "session_a");
            let oid = s.add(file("o.txt"), &other).unwrap();
            s.finish_submission(&retry, O::Accepted).unwrap();
            let ids = |dk: &DraftKey| s.draft(dk).items().iter().map(DraftItem::id).collect::<Vec<_>>();
            eqs! { ids(&k) => [later]; ids(&other) => [oid]; }
        }
    }
}
