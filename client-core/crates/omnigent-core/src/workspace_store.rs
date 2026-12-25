//! The offline sample workspace: saved form, interrupted-run recovery, and host storage.

use std::collections::{BTreeMap, BTreeSet};
use std::future::Future;

use omnigent_protocol::sessions::{SessionSnapshot, SessionStatus};
use omnigent_protocol::{ContentPart, ItemData, ItemStatus, TextPartKind};
use serde_json::{Map, Value};

use crate::client::json::{as_object, opt_array, opt_object, opt_u64};
use crate::macros::{build, choose, fmt, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    pub const WORKSPACE_VERSION: u64 = 1 => "The only workspace format this build reads and writes.";
    pub const INTERRUPTED_REPLY_NOTE: &str = "Sample reply interrupted when the app closed." => "Note appended to a reply interrupted by the app closing.";
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq)] pub struct WorkspaceSession { pub revision: u64, pub snapshot: SessionSnapshot }
    #[derive(Debug, Clone, PartialEq)] pub struct Workspace { pub version: u64, pub sessions: Vec<WorkspaceSession>, pub drafts: BTreeMap<String, String> }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum WorkspaceError {
        #[error("the saved workspace is corrupt: {message}")] Corrupt { message: String },
        #[error("the saved workspace has version {version}, which this build cannot read")] UnsupportedVersion { version: u64 },
        #[error("the saved workspace lists session {id} twice")] DuplicateSession { id: String },
        #[error("could not encode the workspace: {message}")] Encode { message: String },
        #[error("workspace storage failed: {message}")] Storage { message: String },
    }
}

impl Workspace {
    methods! {
        #[must_use] pub const fn new(sessions: Vec<WorkspaceSession>, drafts: BTreeMap<String, String>) -> Self => "A current-version workspace." {
            build! { Self { version: WORKSPACE_VERSION, sessions, drafts } }
        }
        #[must_use] pub fn recovering_interrupted_replies(mut self) -> Self => "Finishes every reply still streaming and bumps its session revision." {
            for s in &mut self.sessions {
                if !s.snapshot.items.iter().any(is_streaming) && !s.snapshot.status.is_busy() { continue; }
                for item in &mut s.snapshot.items {
                    if is_streaming(item) { append_text(item, INTERRUPTED_REPLY_NOTE); item.status = Some(ItemStatus::Completed); }
                }
                s.snapshot.status = SessionStatus::Idle;
                s.revision = s.revision.saturating_add(1);
            }
            self
        }
    }
}

methods! {
    pub(crate) fn is_streaming(item: &omnigent_protocol::ConversationItem) -> bool {
        item.status == Some(ItemStatus::InProgress) && matches!(item.data, ItemData::Message(_))
    }
    pub(crate) fn append_text(item: &mut omnigent_protocol::ConversationItem, note: &str) {
        let ItemData::Message(message) = &mut item.data else { return; };
        let partial = message.visible_text();
        let text = choose! { partial.is_empty() => note.to_owned(); fmt! { "{partial}\n\n{note}" } };
        message.content = vec![ContentPart::Text { kind: TextPartKind::OutputText, text }];
    }
    fn encode_error(error: &serde_json::Error) -> WorkspaceError { WorkspaceError::Encode { message: error.to_string() } }
    /// Encodes `workspace` as JSON.
    /// # Errors
    /// [`WorkspaceError::Encode`].
    pub fn encode(workspace: &Workspace) -> Result<Vec<u8>, WorkspaceError> {
        let sessions = workspace.sessions.iter().map(|s| {
            Ok(Value::Object(Map::from_iter([
                ("revision".into(), Value::from(s.revision)),
                ("session".into(), serde_json::to_value(&s.snapshot).map_err(|e| encode_error(&e))?),
            ])))
        }).collect::<Result<Vec<_>, WorkspaceError>>()?;
        let drafts = Value::Object(workspace.drafts.iter().map(|(id, t)| (id.clone(), Value::String(t.clone()))).collect());
        let obj = Map::from_iter([("version".into(), Value::from(workspace.version)), ("sessions".into(), Value::Array(sessions)), ("drafts".into(), drafts)]);
        serde_json::to_vec(&Value::Object(obj)).map_err(|e| encode_error(&e))
    }
    /// Decodes [`encode`]'s output, without recovery.
    /// # Errors
    /// [`WorkspaceError::Corrupt`], [`WorkspaceError::UnsupportedVersion`], or [`WorkspaceError::DuplicateSession`].
    pub fn decode(bytes: &[u8]) -> Result<Workspace, WorkspaceError> {
        let corrupt = |message: String| WorkspaceError::Corrupt { message };
        let value: Value = serde_json::from_slice(bytes).map_err(|e| corrupt(e.to_string()))?;
        let obj = as_object(&value, "workspace").map_err(corrupt)?;
        let version = opt_u64(obj, "version").map_err(corrupt)?.ok_or_else(|| corrupt("`version` is missing".into()))?;
        if version != WORKSPACE_VERSION { return Err(WorkspaceError::UnsupportedVersion { version }); }
        let mut ids = BTreeSet::new();
        let sessions = opt_array(obj, "sessions").map_err(corrupt)?.ok_or_else(|| corrupt("`sessions` is missing".into()))?.iter().map(|entry| {
            let entry = as_object(entry, "session entry").map_err(corrupt)?;
            let revision = opt_u64(entry, "revision").map_err(corrupt)?.ok_or_else(|| corrupt("`revision` is missing".into()))?;
            let snapshot: SessionSnapshot = omnigent_protocol::FromWire::from_value(entry.get("session").cloned().ok_or_else(|| corrupt("`session` is missing".into()))?).map_err(|e| corrupt(e.to_string()))?;
            if !ids.insert(snapshot.id.clone()) { return Err(WorkspaceError::DuplicateSession { id: snapshot.id }); }
            Ok(build! { WorkspaceSession { revision, snapshot } })
        }).collect::<Result<Vec<_>, WorkspaceError>>()?;
        let drafts = opt_object(obj, "drafts").map_err(corrupt)?.map(|d| {
            d.iter().map(|(id, t)| t.as_str().map(|s| (id.clone(), s.to_owned())).ok_or_else(|| corrupt(fmt! { "draft {id:?} is not a string" }))).collect::<Result<BTreeMap<_, _>, _>>()
        }).transpose()?.unwrap_or_default();
        Ok(build! { Workspace { version, sessions, drafts } })
    }
}

/// The host's storage for the workspace file.
pub trait WorkspaceStorage {
    /// The stored bytes.
    fn read(&self) -> impl Future<Output = Result<Option<Vec<u8>>, WorkspaceError>>;
    /// Replaces the stored bytes atomically.
    fn write(&self, bytes: Vec<u8>) -> impl Future<Output = Result<(), WorkspaceError>>;
}

/// Loads and saves the workspace through the host's [`WorkspaceStorage`].
#[derive(Debug)]
pub struct WorkspaceStore<S> {
    storage: S,
}

impl<S: WorkspaceStorage> WorkspaceStore<S> {
    methods! {
        pub const fn new(storage: S) -> Self => "A store over `storage`." { Self { storage } }
        pub const fn storage(&self) -> &S => "The storage." { &self.storage }
        /// The saved workspace, recovered, or `None` when nothing was saved.
        /// # Errors
        /// Storage error or [`decode`] error.
        #[allow(clippy::future_not_send, reason = "Send-ness follows the host storage; WASM hosts are !Send by design")]
        pub async fn load(&self) -> Result<Option<Workspace>, WorkspaceError> {
            self.storage.read().await?.map(|b| decode(&b).map(Workspace::recovering_interrupted_replies)).transpose()
        }
        /// Saves `workspace`.
        /// # Errors
        /// [`WorkspaceError::Encode`] or the storage error.
        #[allow(clippy::future_not_send, reason = "Send-ness follows the host storage; WASM hosts are !Send by design")]
        pub async fn save(&self, workspace: &Workspace) -> Result<(), WorkspaceError> { self.storage.write(encode(workspace)?).await }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{chk, eqs};
    use futures::executor::block_on;
    use serde_json::json;
    use std::cell::RefCell;
    use std::future::ready;
    #[derive(Debug, Default)]
    struct MemoryFile {
        bytes: RefCell<Option<Vec<u8>>>,
        writes: RefCell<usize>,
    }
    impl WorkspaceStorage for MemoryFile {
        fn read(&self) -> impl Future<Output = Result<Option<Vec<u8>>, WorkspaceError>> {
            ready(Ok(self.bytes.borrow().clone()))
        }
        fn write(&self, bytes: Vec<u8>) -> impl Future<Output = Result<(), WorkspaceError>> {
            *self.bytes.borrow_mut() = Some(bytes);
            *self.writes.borrow_mut() += 1;
            ready(Ok(()))
        }
    }
    fn running_session() -> WorkspaceSession {
        let snapshot = omnigent_protocol::FromWire::from_value(json!({
            "id": "running", "status": "running", "created_at": 1, "title": "Demo",
            "items": [{"id": "reply", "type": "message", "role": "assistant", "status": "in_progress", "content": [{"type": "output_text", "text": "Partial"}]}]
        })).unwrap();
        build! { WorkspaceSession { revision: 8, snapshot } }
    }
    fn text_of(session: &WorkspaceSession) -> String {
        let ItemData::Message(msg) = &session.snapshot.items[0].data else {
            panic!("not message")
        };
        msg.visible_text()
    }

    #[test]
    fn recovery_store_corrupt_future_duplicate_and_encode() {
        let mut item: omnigent_protocol::ConversationItem =
            serde_json::from_value(json!({"id": "i1", "type": "reasoning", "summary": []}))
                .unwrap();
        let before = item.clone();
        append_text(&mut item, "stopped");
        let rec = Workspace::new(
            vec![running_session()],
            BTreeMap::from([("running".into(), "Next question".into())]),
        )
        .recovering_interrupted_replies();
        let mut empty = running_session();
        if let ItemData::Message(m) = &mut empty.snapshot.items[0].data {
            m.content.clear();
        }
        let rec_empty =
            Workspace::new(vec![empty], BTreeMap::new()).recovering_interrupted_replies();
        let store = WorkspaceStore::new(MemoryFile::default());
        assert_eq!(block_on(store.load()), Ok(None));
        *store.storage().bytes.borrow_mut() = Some(b"not-json".to_vec());
        chk! { block_on(store.load()) => Err(WorkspaceError::Corrupt { .. }); }
        let s = &rec.sessions[0];
        let mut future = Workspace::new(Vec::new(), BTreeMap::new());
        future.version = 999;
        let err = serde_json::from_str::<Value>("{").unwrap_err();
        eqs! {
            item => before; (s.revision, &s.snapshot.status) => (9, &SessionStatus::Idle);
            text_of(s) => "Partial\n\nSample reply interrupted when the app closed.";
            (!is_streaming(&s.snapshot.items[0]), rec.drafts["running"].as_str()) => (true, "Next question");
            rec.clone().recovering_interrupted_replies() => rec;
            text_of(&rec_empty.sessions[0]) => INTERRUPTED_REPLY_NOTE;
            (store.storage().bytes.borrow().as_deref(), *store.storage().writes.borrow()) => (Some(&b"not-json"[..]), 0);
            encode_error(&err) => WorkspaceError::Encode { message: err.to_string() };
        }
        block_on(store.save(&future)).unwrap();
        let saved = store.storage().bytes.borrow().clone();
        eqs! { block_on(store.load()) => Err(WorkspaceError::UnsupportedVersion { version: 999 }); *store.storage().bytes.borrow() => saved; }
        let demo = crate::demo::sample_workspace().unwrap().sessions[0].clone();
        block_on(store.save(&Workspace::new(vec![demo.clone(), demo], BTreeMap::new()))).unwrap();
        assert_eq!(
            block_on(store.load()),
            Err(WorkspaceError::DuplicateSession {
                id: "demo-design".into()
            })
        );
    }
}
