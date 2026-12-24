//! Files held for queued messages.

use url::Url;

use super::*;

fn key() -> DraftKey {
    DraftKey::new("server/account", "session_a")
}

fn file(name: &str) -> UploadFile {
    UploadFile::new(name, None, b"held bytes".to_vec()).unwrap()
}

fn uploaded(store: &mut AttachmentDraftStore, names: &[&str]) -> Vec<DraftItemId> {
    names
        .iter()
        .map(|name| {
            let id = store.add(file(name), &key()).unwrap();
            let attempt = store.begin_upload(&key(), id).unwrap();
            let reference = UploadedAttachment {
                server_url: Url::parse("http://127.0.0.1:6767").unwrap(),
                user_id: None,
                session_id: key().session_id,
                id: format!("file_{}", id.get()),
                filename: (*name).to_owned(),
                is_image: false,
            };
            store.finish_upload(&attempt, Ok(reference)).unwrap();
            id
        })
        .collect()
}

fn ids(items: &[DraftItem]) -> Vec<DraftItemId> {
    items.iter().map(DraftItem::id).collect()
}

#[test]
fn hold_requires_finished_uploads_isolates_draft_and_discards() {
    let mut unready = AttachmentDraftStore::new();
    assert_eq!(unready.hold(&key()), Ok(None));
    let pending = unready.add(file("pending.txt"), &key()).unwrap();
    assert_eq!(unready.hold(&key()), Err(DraftError::NotReady));
    unready.begin_upload(&key(), pending).unwrap();
    assert_eq!(unready.hold(&key()), Err(DraftError::NotReady));

    let mut store = AttachmentDraftStore::new();
    let ready = uploaded(&mut store, &["a.txt", "b.png"]);
    let hold = store.hold(&key()).unwrap().unwrap();
    assert!(!store.draft(&key()).has_attachments());
    assert_eq!(ids(store.held(&key(), hold).unwrap()), ready);
    assert_eq!(
        store.held(&DraftKey::new("other", key().session_id), hold),
        Err(DraftError::UnknownItem)
    );
    store.discard(&key(), hold).unwrap();
    assert_eq!(
        store.begin_held_submission(&key(), hold),
        Err(DraftError::UnknownItem)
    );
}

#[test]
fn held_submission_locks_retries_waits_for_active_send_and_restores() {
    let mut store = AttachmentDraftStore::new();
    uploaded(&mut store, &["a.txt"]);
    let hold = store.hold(&key()).unwrap().unwrap();
    let more = uploaded(&mut store, &["b.txt"]);

    let active = store.begin_submission(&key()).unwrap();
    assert_eq!(
        store.begin_held_submission(&key(), hold).map(|_| ()),
        Err(DraftError::NotReady)
    );
    assert_eq!(
        store.begin_upload(&key(), more[0]).map(|_| ()),
        Err(DraftError::Locked)
    );
    store
        .finish_submission(&active, SubmissionOutcome::Accepted)
        .unwrap();

    let staged = store.add(file("staged.txt"), &key()).unwrap();
    let batch = store.begin_held_submission(&key(), hold).unwrap();
    assert_eq!(store.discard(&key(), hold), Err(DraftError::Locked));
    assert_eq!(store.restore(&key(), hold), Err(DraftError::Locked));
    store
        .finish_submission(&batch, SubmissionOutcome::Rejected)
        .unwrap();
    let retry = store.begin_held_submission(&key(), hold).unwrap();
    store
        .finish_submission(&retry, SubmissionOutcome::Accepted)
        .unwrap();
    assert_eq!(store.held(&key(), hold), Err(DraftError::UnknownItem));
    assert_eq!(ids(store.draft(&key()).items()), [staged]);

    store.remove(&key(), staged).unwrap();
    let held_items = uploaded(&mut store, &["x.txt", "y.txt"]);
    let restore_hold = store.hold(&key()).unwrap().unwrap();
    let mut fill = Vec::new();
    for i in 0..MAX_FILES_PER_DRAFT - 1 {
        fill.push(store.add(file(&format!("{i}.txt")), &key()).unwrap());
    }
    assert_eq!(
        store.restore(&key(), restore_hold),
        Err(DraftError::DraftLimit)
    );
    for item in &fill[1..] {
        store.remove(&key(), *item).unwrap();
    }
    store.restore(&key(), restore_hold).unwrap();
    assert_eq!(
        ids(store.draft(&key()).items()),
        [fill[0], held_items[0], held_items[1]]
    );
}
