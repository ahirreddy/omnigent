//! The offline sample workspace: its saved form, recovery after an interrupted run, and the host storage it is read from and written to.

use std::collections::{BTreeMap, BTreeSet};
use std::future::Future;

use omnigent_protocol::sessions::{SessionSnapshot, SessionStatus};
use omnigent_protocol::{ContentPart, ItemData, ItemStatus, TextPartKind};
use serde_json::{Map, Value};

use crate::client::json::{as_object, opt_array, opt_object, opt_u64};
use crate::macros::{pub_enums, pub_structs};

/// The only workspace format this build reads and writes.
pub const WORKSPACE_VERSION: u64 = 1;

/// The note appended to a reply interrupted by the app closing.
pub const INTERRUPTED_REPLY_NOTE: &str = "Sample reply interrupted when the app closed.";

pub_structs! {
    #[derive(Debug, Clone, PartialEq)] pub struct WorkspaceSession { pub revision: u64, pub snapshot: SessionSnapshot }
    #[derive(Debug, Clone, PartialEq)] pub struct Workspace { pub version: u64, pub sessions: Vec<WorkspaceSession>, pub drafts: BTreeMap<String, String> }
}

impl Workspace {
    /// A current-version workspace.
    #[must_use]
    pub const fn new(sessions: Vec<WorkspaceSession>, drafts: BTreeMap<String, String>) -> Self {
        Self {
            version: WORKSPACE_VERSION,
            sessions,
            drafts,
        }
    }

    /// The workspace with every reply that was still streaming finished: its partial text keeps a note (or becomes the note), it stops streaming, its session goes idle, and that session's revision is bumped.
    #[must_use]
    pub fn recovering_interrupted_replies(mut self) -> Self {
        for session in &mut self.sessions {
            let streaming = session.snapshot.items.iter().any(is_streaming);
            if !streaming && !session.snapshot.status.is_busy() {
                continue;
            }
            for item in &mut session.snapshot.items {
                if is_streaming(item) {
                    append_text(item, INTERRUPTED_REPLY_NOTE);
                    item.status = Some(ItemStatus::Completed);
                }
            }
            session.snapshot.status = SessionStatus::Idle;
            session.revision = session.revision.saturating_add(1);
        }
        self
    }
}

pub(crate) fn is_streaming(item: &omnigent_protocol::ConversationItem) -> bool {
    item.status == Some(ItemStatus::InProgress) && matches!(item.data, ItemData::Message(_))
}

pub(crate) fn append_text(item: &mut omnigent_protocol::ConversationItem, note: &str) {
    let ItemData::Message(message) = &mut item.data else {
        return;
    };
    let partial = message.visible_text();
    let text = if partial.is_empty() {
        note.to_owned()
    } else {
        format!("{partial}\n\n{note}")
    };
    message.content = vec![ContentPart::Text {
        kind: TextPartKind::OutputText,
        text,
    }];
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

fn encode_error(error: &serde_json::Error) -> WorkspaceError {
    WorkspaceError::Encode {
        message: error.to_string(),
    }
}

/// Encodes `workspace` as JSON.
/// # Errors
/// [`WorkspaceError::Encode`].
pub fn encode(workspace: &Workspace) -> Result<Vec<u8>, WorkspaceError> {
    let sessions = workspace
        .sessions
        .iter()
        .map(|session| {
            let mut entry = Map::new();
            entry.insert("revision".into(), Value::from(session.revision));
            entry.insert(
                "session".into(),
                serde_json::to_value(&session.snapshot).map_err(|error| encode_error(&error))?,
            );
            Ok(Value::Object(entry))
        })
        .collect::<Result<Vec<_>, WorkspaceError>>()?;
    let mut object = Map::new();
    object.insert("version".into(), Value::from(workspace.version));
    object.insert("sessions".into(), Value::Array(sessions));
    object.insert(
        "drafts".into(),
        Value::Object(
            workspace
                .drafts
                .iter()
                .map(|(id, text)| (id.clone(), Value::String(text.clone())))
                .collect(),
        ),
    );
    serde_json::to_vec(&Value::Object(object)).map_err(|error| encode_error(&error))
}

/// Decodes [`encode`]'s output, without recovery.
/// # Errors
/// [`WorkspaceError::Corrupt`], [`WorkspaceError::UnsupportedVersion`] and [`WorkspaceError::DuplicateSession`].
pub fn decode(bytes: &[u8]) -> Result<Workspace, WorkspaceError> {
    let corrupt = |message: String| WorkspaceError::Corrupt { message };
    let value: Value = serde_json::from_slice(bytes).map_err(|error| corrupt(error.to_string()))?;
    let object = as_object(&value, "workspace").map_err(corrupt)?;
    let version = opt_u64(object, "version")
        .map_err(corrupt)?
        .ok_or_else(|| corrupt("`version` is missing".into()))?;
    if version != WORKSPACE_VERSION {
        return Err(WorkspaceError::UnsupportedVersion { version });
    }
    let mut ids = BTreeSet::new();
    let sessions = opt_array(object, "sessions")
        .map_err(corrupt)?
        .ok_or_else(|| corrupt("`sessions` is missing".into()))?
        .iter()
        .map(|entry| {
            let entry = as_object(entry, "session entry").map_err(corrupt)?;
            let revision = opt_u64(entry, "revision")
                .map_err(corrupt)?
                .ok_or_else(|| corrupt("`revision` is missing".into()))?;
            let snapshot: SessionSnapshot = omnigent_protocol::FromWire::from_value(
                entry
                    .get("session")
                    .cloned()
                    .ok_or_else(|| corrupt("`session` is missing".into()))?,
            )
            .map_err(|error| corrupt(error.to_string()))?;
            if !ids.insert(snapshot.id.clone()) {
                return Err(WorkspaceError::DuplicateSession { id: snapshot.id });
            }
            Ok(WorkspaceSession { revision, snapshot })
        })
        .collect::<Result<Vec<_>, WorkspaceError>>()?;
    let drafts = opt_object(object, "drafts")
        .map_err(corrupt)?
        .map(|drafts| {
            drafts
                .iter()
                .map(|(id, text)| {
                    text.as_str()
                        .map(|text| (id.clone(), text.to_owned()))
                        .ok_or_else(|| corrupt(format!("draft {id:?} is not a string")))
                })
                .collect::<Result<BTreeMap<_, _>, WorkspaceError>>()
        })
        .transpose()?
        .unwrap_or_default();
    Ok(Workspace {
        version,
        sessions,
        drafts,
    })
}

/// The host's storage for the workspace file (on Apple, an atomic write with complete file protection unless open).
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
    /// A store over `storage`.
    pub const fn new(storage: S) -> Self {
        Self { storage }
    }

    /// The storage.
    pub const fn storage(&self) -> &S {
        &self.storage
    }

    /// The saved workspace, recovered, or `None` when nothing was saved.
    /// # Errors
    /// The storage error, or see [`decode`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host storage; WASM hosts are !Send by design"
    )]
    pub async fn load(&self) -> Result<Option<Workspace>, WorkspaceError> {
        let Some(bytes) = self.storage.read().await? else {
            return Ok(None);
        };
        Ok(Some(decode(&bytes)?.recovering_interrupted_replies()))
    }

    /// Saves `workspace`.
    /// # Errors
    /// [`WorkspaceError::Encode`] or the storage error.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host storage; WASM hosts are !Send by design"
    )]
    pub async fn save(&self, workspace: &Workspace) -> Result<(), WorkspaceError> {
        self.storage.write(encode(workspace)?).await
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
        WorkspaceSession {
            revision: 8,
            snapshot,
        }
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
        let s = &rec.sessions[0];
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
        eqs! {
            item => before; (s.revision, &s.snapshot.status) => (9, &SessionStatus::Idle);
            text_of(s) => "Partial\n\nSample reply interrupted when the app closed.";
            (!is_streaming(&s.snapshot.items[0]), rec.drafts["running"].as_str()) => (true, "Next question");
            rec.clone().recovering_interrupted_replies() => rec;
            text_of(&rec_empty.sessions[0]) => INTERRUPTED_REPLY_NOTE;
            (store.storage().bytes.borrow().as_deref(), *store.storage().writes.borrow()) => (Some(&b"not-json"[..]), 0);
        }
        let mut future = Workspace::new(Vec::new(), BTreeMap::new());
        future.version = 999;
        block_on(store.save(&future)).unwrap();
        let saved = store.storage().bytes.borrow().clone();
        let err = serde_json::from_str::<Value>("{").unwrap_err();
        eqs! {
            block_on(store.load()) => Err(WorkspaceError::UnsupportedVersion { version: 999 });
            *store.storage().bytes.borrow() => saved;
            encode_error(&err) => WorkspaceError::Encode { message: err.to_string() };
        }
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
