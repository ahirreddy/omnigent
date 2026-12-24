//! Files held for queued messages.

use url::Url;

use super::DraftError::{DraftLimit, Locked, NotReady, UnknownItem};
use super::SubmissionOutcome::{Accepted, Rejected};
use super::*;

fn file(name: &str) -> UploadFile {
    UploadFile::new(name, None, b"held bytes".to_vec()).unwrap()
}

fn uploaded(store: &mut AttachmentDraftStore, key: &DraftKey, names: &[&str]) -> Vec<DraftItemId> {
    let url = Url::parse("http://127.0.0.1:6767").unwrap();
    let mut out = Vec::new();
    for name in names {
        let id = store.add(file(name), key).unwrap();
        let attempt = store.begin_upload(key, id).unwrap();
        let reference = UploadedAttachment {
            server_url: url.clone(),
            user_id: None,
            session_id: key.session_id.clone(),
            id: format!("file_{}", id.get()),
            filename: (*name).to_owned(),
            is_image: false,
        };
        store.finish_upload(&attempt, Ok(reference)).unwrap();
        out.push(id);
    }
    out
}

fn ids(items: &[DraftItem]) -> Vec<DraftItemId> {
    items.iter().map(DraftItem::id).collect()
}

#[test]
fn hold_isolation_locking_retries_and_restore_limits() {
    let key = DraftKey::new("server/account", "session_a");
    let mut unready = AttachmentDraftStore::new();
    assert_eq!(unready.hold(&key), Ok(None));
    let pending = unready.add(file("pending.txt"), &key).unwrap();
    assert_eq!(unready.hold(&key), Err(NotReady));
    unready.begin_upload(&key, pending).unwrap();
    assert_eq!(unready.hold(&key), Err(NotReady));

    let mut store = AttachmentDraftStore::new();
    let ready = uploaded(&mut store, &key, &["a.txt", "b.png"]);
    let hold = store.hold(&key).unwrap().unwrap();
    assert!(!store.draft(&key).has_attachments() && ids(store.held(&key, hold).unwrap()) == ready);
    let other = DraftKey::new("other", key.session_id.clone());
    assert_eq!(store.held(&other, hold), Err(UnknownItem));
    store.discard(&key, hold).unwrap();
    assert_eq!(store.begin_held_submission(&key, hold), Err(UnknownItem));

    uploaded(&mut store, &key, &["a.txt"]);
    let hold = store.hold(&key).unwrap().unwrap();
    let more = uploaded(&mut store, &key, &["b.txt"]);
    let active = store.begin_submission(&key).unwrap();
    assert!(matches!(
        store.begin_held_submission(&key, hold),
        Err(NotReady)
    ));
    assert!(matches!(store.begin_upload(&key, more[0]), Err(Locked)));
    store.finish_submission(&active, Accepted).unwrap();
    let staged = store.add(file("staged.txt"), &key).unwrap();
    let batch = store.begin_held_submission(&key, hold).unwrap();
    assert!(store.discard(&key, hold) == Err(Locked) && store.restore(&key, hold) == Err(Locked));
    store.finish_submission(&batch, Rejected).unwrap();
    let retry = store.begin_held_submission(&key, hold).unwrap();
    store.finish_submission(&retry, Accepted).unwrap();
    assert_eq!(store.held(&key, hold), Err(UnknownItem));
    assert_eq!(ids(store.draft(&key).items()), [staged]);

    store.remove(&key, staged).unwrap();
    let restorable = uploaded(&mut store, &key, &["x.txt", "y.txt"]);
    let restore = store.hold(&key).unwrap().unwrap();
    let mut fill = Vec::new();
    for idx in 0..MAX_FILES_PER_DRAFT - 1 {
        fill.push(store.add(file(&format!("{idx}.txt")), &key).unwrap());
    }
    assert_eq!(store.restore(&key, restore), Err(DraftLimit));
    for item in fill.iter().skip(1) {
        store.remove(&key, *item).unwrap();
    }
    store.restore(&key, restore).unwrap();
    assert_eq!(
        ids(store.draft(&key).items()),
        [fill[0], restorable[0], restorable[1]]
    );
}
