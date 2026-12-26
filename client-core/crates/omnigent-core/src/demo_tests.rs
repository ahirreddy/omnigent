//! Smoke tests for [`DemoTransport`] exercised through [`ClientCore`].

use super::*;
use crate::client::{
    events::SendPayload,
    sessions::{DEFAULT_PAGE_LIMIT, ListedSessions, SessionChange, SummaryStatus},
    test_support::{DEBUG, record, run},
};
use crate::creation::CreationSelection;
use crate::testing::{asserts, eqs};
use crate::workspace_store::{WorkspaceStorage, WorkspaceStore, decode, encode};
use crate::{ClientCore, ClientEvent, SessionError};
use omnigent_protocol::{ItemData, ItemStatus};
use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet};
use std::future::{Future, ready};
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
    run(core.send_command(id, text, SendPayload::Message)).map(|_| ())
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
    let ids: BTreeSet<String> =
        run(core.listed_page(None, DEFAULT_PAGE_LIMIT, ListedSessions::WithArchived))
            .unwrap()
            .sessions
            .into_iter()
            .map(|s| s.id)
            .collect();
    let rec = record(&core);
    let r = run(core.create_session(&sel(), "  Streaming  ")).unwrap();
    let created = r.summary.clone().unwrap();
    eqs! { ids => BTreeSet::from(["demo-design", "demo-question", "demo-notes"].map(str::to_owned)); created.title => "Streaming"; }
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
    send(&core, &r.session_id, "Stop me").unwrap();
    run(core.interrupt(&r.session_id)).unwrap();
    let after = texts(&demo.session(&r.session_id).unwrap());
    eqs! { texts(&done) => ["Hello", DEMO_REPLY_TEXT]; after.last().map(String::as_str) => Some(REPLY_STOPPED); }
    assert!(
        done.snapshot
            .items
            .iter()
            .all(|i| i.status != Some(ItemStatus::InProgress))
    );
}

#[test]
fn guards_persistence_and_harness_catalog() {
    let core = sample();
    run(core.resolve_decision(
        "demo-design",
        "decision-design",
        &crate::decisions::DecisionResponse::Approve,
    ))
    .unwrap();
    run(core.edit_session("demo-design", SessionChange::Title("Mobile review".into()))).unwrap();
    let snap = core.transport().session("demo-design").unwrap();
    let ws = Workspace::new(
        vec![snap.clone()],
        BTreeMap::from([("demo-design".into(), "Draft 👋".into())]),
    );
    let store = WorkspaceStore::new(MemoryFile::default());
    run(store.save(&ws)).unwrap();
    let loaded = run(store.load()).unwrap().unwrap();
    let arch = SessionChange::Archived {
        archived: true,
        delete_worktree: false,
    };
    let archived_flag = run(core.edit_session("demo-design", arch))
        .unwrap()
        .is_archived;
    let blocked = send(&core, "demo-design", "Blocked");
    run(core.delete_session("demo-design")).unwrap();
    let created = run(core.create_session(&sel(), "Switch"))
        .unwrap()
        .session_id;
    core.set_live_session(&created, true);
    let sw = run(core.switch_harness("demo-claude", &demo_configuration(), &created)).unwrap();
    eqs! {
        send(&core, "demo-notes", "Nope") => Err(SessionError::ReadOnly);
        run(core.conversation_snapshot("demo-design")).unwrap().decisions => [];
        demo_core(DemoTransport::new(loaded.clone())).transport().session("demo-design") => Some(snap);
        blocked => Err(SessionError::Archived);
        sw.configuration.unwrap().harness.as_deref() => Some("claude-native");
        run(core.conversation_snapshot(&created)).unwrap().summary.status => SummaryStatus::Idle;
    }
    asserts! { run(core.delete_session("demo-notes")).is_err(); loaded == ws; decode(&encode(&ws).unwrap()) == Ok(ws); archived_flag; core.transport().session("demo-design").is_none(); }
}
