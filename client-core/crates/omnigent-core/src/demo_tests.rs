//! Smoke tests for [`DemoTransport`] exercised through [`ClientCore`].

use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet};
use std::future::{Future, ready};

use omnigent_protocol::{ItemData, ItemStatus};

use super::*;
use crate::client::sessions::{SessionChange, SummaryStatus};
use crate::client::test_support::{DEBUG, record, run};
use crate::creation::CreationSelection;
use crate::workspace_store::{WorkspaceStorage, WorkspaceStore, decode, encode};
use crate::{ClientCore, ClientEvent, SessionError};

fn demo_core(transport: DemoTransport) -> ClientCore<DemoTransport> {
    let core = ClientCore::new(transport, DEBUG);
    run(core.connect(demo_endpoint().unwrap(), None, None)).unwrap();
    core
}

fn sample() -> ClientCore<DemoTransport> {
    demo_core(DemoTransport::sample().unwrap())
}

fn sel() -> CreationSelection {
    CreationSelection {
        host_id: DEMO_HOST_ID.into(),
        agent_id: "demo-codex".into(),
        workspace: "/demo".into(),
        ..CreationSelection::default()
    }
}

fn send(core: &ClientCore<DemoTransport>, id: &str, text: &str) -> Result<(), SessionError> {
    core.set_live_session(id, true);
    run(core.send_message(id, text)).map(|_| ())
}

fn texts(session: &WorkspaceSession) -> Vec<String> {
    session
        .snapshot
        .items
        .iter()
        .map(|i| match &i.data {
            ItemData::Message(m) => m.visible_text(),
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
fn sample_sessions_stream_and_interrupt() {
    let core = sample();
    let demo = core.transport();
    let ids: BTreeSet<String> = run(core.sessions())
        .unwrap()
        .into_iter()
        .map(|s| s.id)
        .collect();
    let want = ["demo-design", "demo-question", "demo-notes"].map(str::to_owned);
    assert_eq!(ids, BTreeSet::from(want));

    let rec = record(&core);
    let r = run(core.create_session(&sel(), "  Streaming  ")).unwrap();
    let created = r.summary.clone().unwrap();
    assert_eq!(created.title, "Streaming");
    assert!(rec.take().contains(&ClientEvent::SessionsChanged {
        sessions: vec![created]
    }));

    send(&core, &r.session_id, "Hello").unwrap();
    let mut prev = demo.session(&r.session_id).unwrap().revision;
    while demo.is_replying() {
        assert_eq!(demo.advance_replies(), [r.session_id.as_str()]);
        let rev = demo.session(&r.session_id).unwrap().revision;
        assert!(rev > prev);
        prev = rev;
    }
    let done = demo.session(&r.session_id).unwrap();
    assert_eq!(texts(&done), ["Hello", DEMO_REPLY_TEXT]);
    assert!(
        done.snapshot
            .items
            .iter()
            .all(|i| i.status != Some(ItemStatus::InProgress))
    );

    send(&core, &r.session_id, "Stop me").unwrap();
    run(core.interrupt(&r.session_id)).unwrap();
    let after = texts(&demo.session(&r.session_id).unwrap());
    assert_eq!(after.last().map(String::as_str), Some(REPLY_STOPPED));
}

#[test]
fn guards_persistence_and_harness_catalog() {
    let core = sample();
    assert_eq!(
        send(&core, "demo-notes", "Nope"),
        Err(SessionError::ReadOnly)
    );
    assert!(run(core.delete_session("demo-notes")).is_err());
    let approve = crate::decisions::DecisionResponse::Approve;
    run(core.resolve_decision("demo-design", "decision-design", &approve)).unwrap();
    assert_eq!(
        run(core.conversation_snapshot("demo-design"))
            .unwrap()
            .decisions,
        []
    );

    run(core.edit_session("demo-design", SessionChange::Title("Mobile review".into()))).unwrap();
    let snap = core.transport().session("demo-design").unwrap();
    let ws = Workspace::new(
        vec![snap.clone()],
        BTreeMap::from([("demo-design".into(), "Draft 👋".into())]),
    );
    let store = WorkspaceStore::new(MemoryFile::default());
    run(store.save(&ws)).unwrap();
    let loaded = run(store.load()).unwrap().unwrap();
    assert_eq!(loaded, ws);
    assert_eq!(decode(&encode(&ws).unwrap()), Ok(ws));
    assert_eq!(
        demo_core(DemoTransport::new(loaded))
            .transport()
            .session("demo-design"),
        Some(snap)
    );

    let arch = SessionChange::Archived {
        archived: true,
        delete_worktree: false,
    };
    assert!(
        run(core.edit_session("demo-design", arch))
            .unwrap()
            .is_archived
    );
    assert_eq!(
        send(&core, "demo-design", "Blocked"),
        Err(SessionError::Archived)
    );
    run(core.delete_session("demo-design")).unwrap();
    assert!(core.transport().session("demo-design").is_none());

    assert_eq!(demo_catalog().host.unwrap().host_id, DEMO_HOST_ID);
    let created = run(core.create_session(&sel(), "Switch"))
        .unwrap()
        .session_id;
    core.set_live_session(&created, true);
    let sw = run(core.switch_harness("demo-claude", &demo_configuration(), &created)).unwrap();
    assert_eq!(
        sw.configuration.unwrap().harness.as_deref(),
        Some("claude-native")
    );
    assert_eq!(
        run(core.conversation_snapshot(&created))
            .unwrap()
            .summary
            .status,
        SummaryStatus::Idle
    );
}
