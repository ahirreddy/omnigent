//! Smoke tests for [`DemoTransport`] exercised through [`ClientCore`].

use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet};
use std::future::{Future, ready};

use futures::executor::block_on;
use omnigent_protocol::{ItemData, ItemStatus};

use super::*;
use crate::client::sessions::{SessionChange, SummaryStatus};
use crate::client::test_support::{DEBUG, record};
use crate::creation::CreationSelection;
use crate::workspace_store::{WorkspaceStorage, WorkspaceStore, decode, encode};
use crate::{ClientCore, ClientEvent, SessionError};

fn demo_core(transport: DemoTransport) -> ClientCore<DemoTransport> {
    let core = ClientCore::new(transport, DEBUG);
    block_on(core.connect(demo_endpoint().unwrap(), None, None)).unwrap();
    core
}

fn sample() -> ClientCore<DemoTransport> {
    demo_core(DemoTransport::sample().unwrap())
}

fn selection() -> CreationSelection {
    CreationSelection {
        host_id: DEMO_HOST_ID.into(),
        agent_id: "demo-codex".into(),
        workspace: "/demo".into(),
        model: None,
        ..CreationSelection::default()
    }
}

fn send(
    core: &ClientCore<DemoTransport>,
    session_id: &str,
    text: &str,
) -> Result<(), SessionError> {
    core.set_live_session(session_id, true);
    block_on(core.send_message(session_id, text)).map(|_| ())
}

fn texts(session: &WorkspaceSession) -> Vec<String> {
    session
        .snapshot
        .items
        .iter()
        .map(|item| match &item.data {
            ItemData::Message(message) => message.visible_text(),
            other => format!("{other:?}"),
        })
        .collect()
}

#[derive(Debug, Default)]
struct MemoryFile(RefCell<Option<Vec<u8>>>);

impl WorkspaceStorage for MemoryFile {
    fn read(&self) -> impl Future<Output = Result<Option<Vec<u8>>, WorkspaceError>> {
        ready(Ok(self.0.borrow().clone()))
    }

    fn write(&self, bytes: Vec<u8>) -> impl Future<Output = Result<(), WorkspaceError>> {
        *self.0.borrow_mut() = Some(bytes);
        ready(Ok(()))
    }
}

#[test]
fn sample_sessions_create_stream_and_interrupt() {
    let core = sample();
    let demo = core.transport();
    let ids: BTreeSet<String> = block_on(core.sessions())
        .unwrap()
        .into_iter()
        .map(|summary| summary.id)
        .collect();
    assert_eq!(
        ids,
        BTreeSet::from([
            "demo-design".into(),
            "demo-question".into(),
            "demo-notes".into(),
        ])
    );

    let recorder = record(&core);
    let receipt = block_on(core.create_session(&selection(), "  Streaming  ")).unwrap();
    let created = receipt.summary.clone().unwrap();
    assert_eq!(created.title, "Streaming");
    assert!(recorder.take().contains(&ClientEvent::SessionsChanged {
        sessions: vec![created],
    }));

    send(&core, &receipt.session_id, "Hello").unwrap();
    let mut prev_rev = demo.session(&receipt.session_id).unwrap().revision;
    while demo.is_replying() {
        assert_eq!(demo.advance_replies(), vec![receipt.session_id.clone()]);
        let rev = demo.session(&receipt.session_id).unwrap().revision;
        assert!(rev > prev_rev);
        prev_rev = rev;
    }
    let finished = demo.session(&receipt.session_id).unwrap();
    assert_eq!(texts(&finished), ["Hello", DEMO_REPLY_TEXT]);
    assert!(
        finished
            .snapshot
            .items
            .iter()
            .all(|item| item.status != Some(ItemStatus::InProgress))
    );

    send(&core, &receipt.session_id, "Stop me").unwrap();
    block_on(core.interrupt(&receipt.session_id)).unwrap();
    assert_eq!(
        texts(&demo.session(&receipt.session_id).unwrap())
            .last()
            .map(String::as_str),
        Some(REPLY_STOPPED)
    );
}

#[test]
fn edit_decision_and_delete_guards() {
    let core = sample();
    assert_eq!(
        send(&core, "demo-notes", "Nope"),
        Err(SessionError::ReadOnly)
    );
    assert!(block_on(core.delete_session("demo-notes")).is_err());

    block_on(core.resolve_decision(
        "demo-design",
        "decision-design",
        &crate::decisions::DecisionResponse::Approve,
    ))
    .unwrap();
    assert_eq!(
        block_on(core.conversation_snapshot("demo-design"))
            .unwrap()
            .decisions,
        []
    );

    let archived = block_on(core.edit_session(
        "demo-design",
        SessionChange::Archived {
            archived: true,
            delete_worktree: false,
        },
    ))
    .unwrap();
    assert!(archived.is_archived);
    assert_eq!(
        send(&core, "demo-design", "Blocked"),
        Err(SessionError::Archived)
    );

    block_on(core.delete_session("demo-design")).unwrap();
    assert!(core.transport().session("demo-design").is_none());
}

#[test]
fn persistence_and_harness_catalog_round_trip() {
    let store = WorkspaceStore::new(MemoryFile::default());
    let core = sample();
    block_on(core.edit_session("demo-design", SessionChange::Title("Mobile review".into())))
        .unwrap();
    let snapshot = core.transport().session("demo-design").unwrap();
    let workspace = Workspace::new(
        vec![snapshot.clone()],
        BTreeMap::from([("demo-design".to_owned(), "Draft 👋".to_owned())]),
    );
    block_on(store.save(&workspace)).unwrap();
    let loaded = block_on(store.load()).unwrap().unwrap();
    assert_eq!(loaded, workspace);
    assert_eq!(decode(&encode(&workspace).unwrap()), Ok(workspace));

    let restarted = demo_core(DemoTransport::new(loaded));
    assert_eq!(restarted.transport().session("demo-design"), Some(snapshot));

    let catalog = demo_catalog();
    assert_eq!(catalog.host.unwrap().host_id, DEMO_HOST_ID);
    let created = block_on(core.create_session(&selection(), "Switch"))
        .unwrap()
        .session_id;
    core.set_live_session(&created, true);
    let switched =
        block_on(core.switch_harness("demo-claude", &demo_configuration(), &created)).unwrap();
    assert_eq!(
        switched.configuration.unwrap().harness.as_deref(),
        Some("claude-native")
    );
    assert_eq!(
        block_on(core.conversation_snapshot(&created))
            .unwrap()
            .summary
            .status,
        SummaryStatus::Idle
    );
}
