//! Fake host traits and deterministic executor for FFI driver tests.

use std::cell::RefCell;
use std::collections::{HashMap, VecDeque};
use std::future::Future;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use futures::channel::oneshot;
use futures::executor::LocalPool;
use futures::task::LocalSpawnExt;
use serde_json::{Value, json as jv};

use crate::client::ClientCore;
use crate::connection::{DatabricksOAuthSettings, HostConfig, OidcRedirect, UrlPolicy};
use crate::engine::lock;
use crate::errors::CoreError;
use crate::events::{ConnectionPhase, CoreEvent, CoreListener, ErrorScope};
use crate::host::{
    ByteSink, Clock, ConnectionFailure, CoreTask, EntropyError, EntropySource,
    EventStreamTransport, HttpHeader, HttpRequest, HttpResponse, HttpTransport, MessageSink,
    Scheduler, SecureStore, SecureStoreError, SecureStoreKey, StreamHandle, TransportError,
    WebSocketHandle, WebSocketTransport,
};
use crate::sessions::SessionListChange;
use crate::transcript::{Row, apply_row_ops};

pub(crate) const LOCAL_SERVER: &str = "http://127.0.0.1:6767";
pub(crate) const RECORDED_SESSION: &str = "facbcc05b00f4321b98b1929d217abc5";
pub(crate) const HEARTBEAT: &[u8] =
    b"event: session.heartbeat\ndata: {\"type\":\"session.heartbeat\"}\n\n";

macro_rules! eqs { ($($a:expr => $b:expr;)+) => { $(assert_eq!($a, $b);)+ }; }
macro_rules! asserts { ($($c:expr;)+) => { $(assert!($c);)+ }; }
macro_rules! chk {
    (@arm $e:expr => ($($p:tt)+) if $g:expr) => { assert!(matches!($e, $($p)+ if $g)); };
    (@arm $e:expr => ($($p:tt)+)) => { assert!(matches!($e, $($p)+)); };
    (@scan $e:expr => ($($acc:tt)*) if $g:expr; $($rest:tt)*) => {
        $crate::test_support::chk!(@arm $e => ($($acc)*) if $g);
        $crate::test_support::chk!($($rest)*);
    };
    (@scan $e:expr => ($($acc:tt)*); $($rest:tt)*) => {
        $crate::test_support::chk!(@arm $e => ($($acc)*));
        $crate::test_support::chk!($($rest)*);
    };
    (@scan $e:expr => ($($acc:tt)*) $t:tt $($rest:tt)*) => {
        $crate::test_support::chk!(@scan $e => ($($acc)* $t) $($rest)*);
    };
    () => {};
    ($e:expr => $($rest:tt)+) => { $crate::test_support::chk!(@scan $e => () $($rest)+); };
}
macro_rules! has_event {
    ($ev:expr, $pat:pat $(if $g:expr)?) => { $ev.iter().any(|e| matches!(e, $pat $(if $g)?)) };
}
macro_rules! events_of {
    ($ev:expr, $pat:pat => $val:expr) => {
        $ev.iter()
            .filter_map(|e| match e {
                $pat => Some($val),
                _ => None,
            })
            .collect::<Vec<_>>()
    };
}
macro_rules! call {
    ($h:expr, $c:ident => $body:expr) => {
        $h.call(|$c| async move { $body })
    };
}
pub(crate) use {asserts, call, chk, eqs, events_of, has_event};

pub(crate) fn fixture(path: &str) -> String {
    let full = format!("{}/../../fixtures/{path}", env!("CARGO_MANIFEST_DIR"));
    std::fs::read_to_string(&full).unwrap_or_else(|e| panic!("{full}: {e}"))
}
pub(crate) fn envelope_response(path: &str) -> String {
    serde_json::from_str::<Value>(&fixture(path)).unwrap()["response"].to_string()
}
pub(crate) fn hdr(name: &str, value: &str) -> HttpHeader {
    HttpHeader {
        name: name.into(),
        value: value.into(),
    }
}
pub(crate) fn json(status: u16, body: &str) -> HttpResponse {
    HttpResponse {
        status,
        headers: vec![hdr("Content-Type", "application/json")],
        body: body.as_bytes().to_vec(),
    }
}
pub(crate) fn event_stream_head() -> Vec<HttpHeader> {
    vec![hdr("Content-Type", "text/event-stream")]
}
pub(crate) fn locked() -> SecureStoreError {
    SecureStoreError::Unavailable {
        message: "device locked".into(),
    }
}
pub(crate) fn offline() -> TransportError {
    TransportError::Offline {
        message: "no route".into(),
    }
}
pub(crate) fn offline_failure() -> ConnectionFailure {
    ConnectionFailure::Offline {
        message: "gone".into(),
    }
}
pub(crate) fn row_json(id: &str, pinned: bool) -> Value {
    let mut r =
        jv!({"id": id, "status": "idle", "created_at": 1, "updated_at": 1, "permission_level": 4});
    if pinned {
        r["labels"] = jv!({"omnigent.pinned": "1700000000000"});
    }
    r
}
pub(crate) fn list_json(rows: &[Value], has_more: bool) -> String {
    jv!({"data": rows, "last_id": rows.last().map(|r| r["id"].clone()), "has_more": has_more})
        .to_string()
}
pub(crate) fn go_live(h: &mut Harness) {
    let (sink, _, _) = h.streams.last();
    sink.response(200, event_stream_head());
    sink.chunk(HEARTBEAT.to_vec());
    h.pump();
}

pub(crate) fn rows_from(events: &[CoreEvent], session_id: &str) -> Vec<Row> {
    let mut rows = Vec::new();
    for event in events {
        match event {
            CoreEvent::TranscriptReset {
                session_id: id,
                rows: reset,
                ..
            } if id == session_id => {
                rows.clone_from(reset);
            }
            CoreEvent::TranscriptChanged {
                session_id: id,
                change,
                ..
            } if id == session_id => {
                rows = apply_row_ops(rows, change.rows.clone()).unwrap();
            }
            _ => {}
        }
    }
    rows
}

pub(crate) fn resets(events: &[CoreEvent]) -> Vec<Vec<String>> {
    events_of! { events, CoreEvent::SessionListChanged { change: SessionListChange::Reset { sessions } } => sessions.iter().map(|s| s.id.clone()).collect() }
}

#[derive(Default)]
struct HttpRoutes {
    routes: HashMap<String, HttpResponse>,
    method_routes: HashMap<(String, String), HttpResponse>,
    query_routes: HashMap<(String, String, String), HttpResponse>,
    gates: HashMap<String, VecDeque<oneshot::Receiver<()>>>,
    failures: HashMap<String, VecDeque<TransportError>>,
}

#[derive(Default)]
pub(crate) struct FakeHttp {
    state: Mutex<HttpRoutes>,
    pub(crate) requests: Mutex<Vec<HttpRequest>>,
    pub(crate) offline: AtomicBool,
}

impl FakeHttp {
    pub(crate) fn route(&self, path: &str, response: HttpResponse) {
        lock(&self.state).routes.insert(path.to_owned(), response);
    }
    pub(crate) fn ok(&self, path: &str, body: &str) {
        self.route(path, json(200, body));
    }
    pub(crate) fn ok_all(&self, routes: &[(&str, &str)]) {
        for &(path, body) in routes {
            self.ok(path, body);
        }
    }
    pub(crate) fn route_method(&self, method: &str, path: &str, response: HttpResponse) {
        lock(&self.state)
            .method_routes
            .insert((method.to_owned(), path.to_owned()), response);
    }
    pub(crate) fn route_query(&self, path: &str, name: &str, value: &str, response: HttpResponse) {
        lock(&self.state).query_routes.insert(
            (path.to_owned(), name.to_owned(), value.to_owned()),
            response,
        );
    }
    pub(crate) fn hold(&self, path: &str) -> oneshot::Sender<()> {
        let (tx, rx) = oneshot::channel();
        lock(&self.state)
            .gates
            .entry(path.to_owned())
            .or_default()
            .push_back(rx);
        tx
    }
    pub(crate) fn fail_next(&self, path: &str, error: TransportError) {
        lock(&self.state)
            .failures
            .entry(path.to_owned())
            .or_default()
            .push_back(error);
    }
    pub(crate) fn count(&self, path: &str) -> usize {
        lock(&self.requests)
            .iter()
            .filter(|r| url::Url::parse(&r.url).unwrap().path() == path)
            .count()
    }
}

#[async_trait::async_trait]
impl HttpTransport for FakeHttp {
    async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
        let url = url::Url::parse(&request.url).unwrap();
        let (path, method) = (url.path().to_owned(), request.method.clone());
        let (query_route, gate) = {
            let mut s = lock(&self.state);
            let q = url.query_pairs().find_map(|(k, v)| {
                s.query_routes
                    .get(&(path.clone(), k.into_owned(), v.into_owned()))
                    .cloned()
            });
            let g = s.gates.get_mut(&path).and_then(VecDeque::pop_front);
            drop(s);
            (q, g)
        };
        lock(&self.requests).push(request);
        if let Some(gate) = gate {
            gate.await.unwrap_or(());
        }
        let failure = lock(&self.state)
            .failures
            .get_mut(&path)
            .and_then(VecDeque::pop_front);
        if let Some(err) = failure {
            return Err(err);
        }
        if self.offline.load(Ordering::SeqCst) {
            return Err(offline());
        }
        if let Some(resp) = query_route {
            return Ok(resp);
        }
        let resp = {
            let s = lock(&self.state);
            s.method_routes
                .get(&(method, path.clone()))
                .or_else(|| s.routes.get(&path))
                .cloned()
        };
        Ok(resp.unwrap_or_else(|| json(404, r#"{"detail":"not found"}"#)))
    }
}

#[derive(Default)]
pub(crate) struct FakeHandle {
    pub(crate) cancels: AtomicUsize,
}
impl StreamHandle for FakeHandle {
    fn cancel(&self) {
        self.cancels.fetch_add(1, Ordering::SeqCst);
    }
}

type OpenedStream = (HttpRequest, Arc<ByteSink>, Arc<FakeHandle>);

#[derive(Default)]
pub(crate) struct FakeStreams {
    opened: Mutex<Vec<OpenedStream>>,
}
impl FakeStreams {
    pub(crate) fn last(&self) -> (Arc<ByteSink>, Arc<FakeHandle>, HttpRequest) {
        lock(&self.opened)
            .last()
            .map(|(r, s, h)| (Arc::clone(s), Arc::clone(h), r.clone()))
            .expect("no stream opened")
    }
    pub(crate) fn count(&self) -> usize {
        lock(&self.opened).len()
    }
}
impl EventStreamTransport for FakeStreams {
    fn open_stream(
        &self,
        request: HttpRequest,
        sink: Arc<ByteSink>,
    ) -> Result<Arc<dyn StreamHandle>, TransportError> {
        let handle = Arc::new(FakeHandle::default());
        lock(&self.opened).push((request, sink, Arc::clone(&handle)));
        Ok(handle)
    }
}

#[derive(Default)]
pub(crate) struct FakeSocket {
    pub(crate) sent: Mutex<Vec<String>>,
    pub(crate) sent_binary: Mutex<Vec<Vec<u8>>>,
    pub(crate) closes: Mutex<Vec<u16>>,
}
#[async_trait::async_trait]
impl WebSocketHandle for FakeSocket {
    async fn send_text(&self, text: String) -> Result<(), TransportError> {
        lock(&self.sent).push(text);
        Ok(())
    }
    async fn send_binary(&self, bytes: Vec<u8>) -> Result<(), TransportError> {
        lock(&self.sent_binary).push(bytes);
        Ok(())
    }
    fn close(&self, code: u16, _reason: String) {
        lock(&self.closes).push(code);
    }
}

pub(crate) type OpenedSocket = (HttpRequest, Arc<MessageSink>, Arc<FakeSocket>);

#[derive(Default)]
pub(crate) struct FakeSockets {
    pub(crate) opened: Mutex<Vec<OpenedSocket>>,
}
impl FakeSockets {
    pub(crate) fn last(&self) -> OpenedSocket {
        lock(&self.opened)
            .last()
            .map(|(r, s, sock)| (r.clone(), Arc::clone(s), Arc::clone(sock)))
            .expect("no socket opened")
    }
    pub(crate) fn count(&self) -> usize {
        lock(&self.opened).len()
    }
}
impl WebSocketTransport for FakeSockets {
    fn open_socket(
        &self,
        request: HttpRequest,
        sink: Arc<MessageSink>,
    ) -> Result<Arc<dyn WebSocketHandle>, TransportError> {
        let socket = Arc::new(FakeSocket::default());
        lock(&self.opened).push((request, sink, Arc::clone(&socket)));
        Ok(socket)
    }
}

#[derive(Default)]
pub(crate) struct ManualClock {
    now: AtomicU64,
}
impl Clock for ManualClock {
    fn monotonic_ms(&self) -> u64 {
        self.now.load(Ordering::SeqCst)
    }
    fn unix_time_ms(&self) -> u64 {
        1_800_000_000_000 + self.now.load(Ordering::SeqCst)
    }
}

pub(crate) struct TestScheduler {
    clock: Arc<ManualClock>,
    tasks: Mutex<Vec<Arc<CoreTask>>>,
    timers: Mutex<Vec<(u64, oneshot::Sender<()>)>>,
}
impl TestScheduler {
    pub(crate) fn new(clock: Arc<ManualClock>) -> Self {
        Self {
            clock,
            tasks: Mutex::new(Vec::new()),
            timers: Mutex::new(Vec::new()),
        }
    }
    fn fire_due(&self) {
        let now = self.clock.monotonic_ms();
        let due = {
            let mut timers = lock(&self.timers);
            let (due, pending): (Vec<_>, Vec<_>) = timers.drain(..).partition(|(at, _)| *at <= now);
            *timers = pending;
            due
        };
        for (_, tx) in due {
            tx.send(()).unwrap_or(());
        }
    }
}
#[async_trait::async_trait]
impl Scheduler for TestScheduler {
    async fn sleep(&self, delay_ms: u64) {
        let (tx, rx) = oneshot::channel();
        lock(&self.timers).push((self.clock.monotonic_ms() + delay_ms, tx));
        rx.await.unwrap_or(());
    }
    fn spawn(&self, task: Arc<CoreTask>) {
        lock(&self.tasks).push(task);
    }
}

#[derive(Default)]
pub(crate) struct MemoryStore {
    pub(crate) items: Mutex<HashMap<(String, String), Vec<u8>>>,
    pub(crate) get_failure: Mutex<Option<SecureStoreError>>,
    pub(crate) set_failure: Mutex<Option<SecureStoreError>>,
}
fn check_store(slot: &Mutex<Option<SecureStoreError>>) -> Result<(), SecureStoreError> {
    lock(slot).clone().map_or(Ok(()), Err)
}
#[async_trait::async_trait]
impl SecureStore for MemoryStore {
    async fn get(&self, key: SecureStoreKey) -> Result<Option<Vec<u8>>, SecureStoreError> {
        check_store(&self.get_failure)?;
        Ok(lock(&self.items)
            .get(&(key.namespace, key.account))
            .cloned())
    }
    async fn set(&self, key: SecureStoreKey, value: Vec<u8>) -> Result<(), SecureStoreError> {
        check_store(&self.set_failure)?;
        lock(&self.items).insert((key.namespace, key.account), value);
        Ok(())
    }
    async fn delete(&self, key: SecureStoreKey) -> Result<(), SecureStoreError> {
        lock(&self.items).remove(&(key.namespace, key.account));
        Ok(())
    }
}

#[derive(Default)]
pub(crate) struct FixedEntropy {
    pub(crate) failing: AtomicBool,
}
impl EntropySource for FixedEntropy {
    fn random_bytes(&self, len: u32) -> Result<Vec<u8>, EntropyError> {
        if self.failing.load(Ordering::SeqCst) {
            return Err(EntropyError::Unavailable {
                message: "no randomness".into(),
            });
        }
        Ok((0..len).map(|i| u8::try_from(i % 251).unwrap()).collect())
    }
}

#[derive(Default)]
pub(crate) struct Recorder {
    pub(crate) events: Mutex<Vec<CoreEvent>>,
}
impl CoreListener for Recorder {
    fn on_event(&self, event: CoreEvent) {
        lock(&self.events).push(event);
    }
}
impl Recorder {
    pub(crate) fn take(&self) -> Vec<CoreEvent> {
        std::mem::take(&mut *lock(&self.events))
    }
    pub(crate) fn all(&self) -> Vec<CoreEvent> {
        lock(&self.events).clone()
    }
}

pub(crate) fn phases(events: &[CoreEvent]) -> Vec<ConnectionPhase> {
    events_of! { events, CoreEvent::ConnectionChanged { phase } => phase.clone() }
}
pub(crate) fn last_phase(h: &Harness) -> ConnectionPhase {
    phases(&h.events.all()).pop().expect("a phase")
}
pub(crate) fn connection_errors(events: &[CoreEvent]) -> Vec<CoreError> {
    events_of! { events, CoreEvent::Error { scope: ErrorScope::Connection, error } => error.clone() }
}

pub(crate) struct TempFolder(pub(crate) PathBuf);
impl TempFolder {
    pub(crate) fn new(name: &str) -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        let path = std::env::temp_dir().join(format!(
            "omnigent-ffi-{name}-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::SeqCst)
        ));
        if path.exists() {
            std::fs::remove_dir_all(&path).unwrap();
        }
        Self(path)
    }
}
impl Drop for TempFolder {
    fn drop(&mut self) {
        std::fs::remove_dir_all(&self.0).unwrap_or(());
    }
}

pub(crate) fn connected() -> Harness {
    let mut h = Harness::new(UrlPolicy::Development);
    h.local_server();
    chk! { h.connect_to(LOCAL_SERVER).unwrap() => ConnectionPhase::Connected { .. }; }
    h
}

pub(crate) struct Harness {
    pub(crate) core: Arc<ClientCore>,
    pub(crate) http: Arc<FakeHttp>,
    pub(crate) streams: Arc<FakeStreams>,
    pub(crate) sockets: Arc<FakeSockets>,
    pub(crate) clock: Arc<ManualClock>,
    pub(crate) scheduler: Arc<TestScheduler>,
    pub(crate) events: Arc<Recorder>,
    pub(crate) store: Arc<MemoryStore>,
    pub(crate) entropy: Arc<FixedEntropy>,
    pool: LocalPool,
}

impl Harness {
    pub(crate) fn new(policy: UrlPolicy) -> Self {
        Self::with_databricks(policy, None)
    }
    pub(crate) fn with_databricks(
        policy: UrlPolicy,
        databricks: Option<DatabricksOAuthSettings>,
    ) -> Self {
        Self::build(Some(HostConfig {
            url_policy: policy,
            oidc_redirect: OidcRedirect::Loopback {
                path: "/oauth/callback".into(),
            },
            databricks,
            cache_directory: None,
            timezone: None,
        }))
    }
    pub(crate) fn with_cache(dir: &Path) -> Self {
        Self::build(Some(HostConfig {
            url_policy: UrlPolicy::Development,
            oidc_redirect: OidcRedirect::None,
            databricks: None,
            cache_directory: Some(dir.to_string_lossy().into_owned()),
            timezone: None,
        }))
    }
    pub(crate) fn demo() -> Self {
        Self::build(None)
    }
    fn build(config: Option<HostConfig>) -> Self {
        let (http, streams, sockets, clock, store, entropy) = (
            Arc::new(FakeHttp::default()),
            Arc::new(FakeStreams::default()),
            Arc::new(FakeSockets::default()),
            Arc::new(ManualClock::default()),
            Arc::new(MemoryStore::default()),
            Arc::new(FixedEntropy::default()),
        );
        let scheduler = Arc::new(TestScheduler::new(Arc::clone(&clock)));
        let core = config
            .map_or_else(
                || ClientCore::new_demo(clock.clone(), scheduler.clone()),
                |cfg| {
                    ClientCore::new(
                        http.clone(),
                        streams.clone(),
                        sockets.clone(),
                        clock.clone(),
                        scheduler.clone(),
                        store.clone(),
                        entropy.clone(),
                        cfg,
                    )
                },
            )
            .unwrap();
        let events = Arc::new(Recorder::default());
        core.subscribe(events.clone());
        let mut h = Self {
            core,
            http,
            streams,
            sockets,
            clock,
            scheduler,
            events,
            store,
            entropy,
            pool: LocalPool::new(),
        };
        h.pump();
        h
    }
    pub(crate) fn pump(&mut self) {
        loop {
            self.scheduler.fire_due();
            let ready = std::mem::take(&mut *lock(&self.scheduler.tasks));
            for task in ready {
                self.pool
                    .spawner()
                    .spawn_local(async move { task.run().await })
                    .unwrap();
            }
            self.pool.run_until_stalled();
            if lock(&self.scheduler.tasks).is_empty() {
                break;
            }
        }
    }
    pub(crate) fn run<T: 'static>(&mut self, future: impl Future<Output = T> + 'static) -> T {
        let slot = self.start(future);
        for _ in 0..100 {
            if slot.borrow().is_some() {
                break;
            }
            self.pump();
        }
        slot.borrow_mut().take().expect("the call did not finish")
    }
    pub(crate) fn start<T: 'static>(
        &mut self,
        future: impl Future<Output = T> + 'static,
    ) -> Rc<RefCell<Option<T>>> {
        let result = Rc::new(RefCell::new(None));
        let slot = Rc::clone(&result);
        self.pool
            .spawner()
            .spawn_local(async move { *slot.borrow_mut() = Some(future.await) })
            .unwrap();
        self.pump();
        result
    }
    pub(crate) fn call<T: 'static, F: Future<Output = T> + 'static>(
        &mut self,
        call: impl FnOnce(Arc<ClientCore>) -> F,
    ) -> T {
        let future = call(Arc::clone(&self.core));
        self.run(future)
    }
    pub(crate) fn connect_to(&mut self, url: &str) -> Result<ConnectionPhase, CoreError> {
        let url = url.to_owned();
        call!(self, c => c.connect(url, None).await)
    }
    pub(crate) fn disconnect(&mut self) {
        self.core.disconnect();
        self.pump();
    }
    pub(crate) fn open_live(&mut self, session_id: &str) {
        self.core.open_session(session_id.to_owned());
        self.pump();
        go_live(self);
    }
    pub(crate) fn last_query(&self, name: &str) -> Option<String> {
        let req = lock(&self.http.requests)
            .last()
            .expect("no request")
            .clone();
        url::Url::parse(&req.url)
            .unwrap()
            .query_pairs()
            .find(|(k, _)| k == name)
            .map(|(_, v)| v.into_owned())
    }
    pub(crate) fn route_recorded_session(&self, session_id: &str, items: &str) {
        let snap = envelope_response("sessions/recorded-session-get-no-items.json");
        self.http.ok_all(&[
            (&format!("/v1/sessions/{session_id}"), &snap),
            (&format!("/v1/sessions/{session_id}/items"), items),
            (
                &format!("/v1/sessions/{session_id}/resources/environments/default/changes"),
                r#"{"entries":[]}"#,
            ),
        ]);
    }
    pub(crate) fn writable_session(&self, session_id: &str) {
        let body = format!(
            r#"{{"id":"{session_id}","status":"idle","created_at":1,"permission_level":4,"pending_elicitations":[]}}"#
        );
        self.http.ok_all(&[
            (&format!("/v1/sessions/{session_id}"), &body),
            (
                &format!("/v1/sessions/{session_id}/items"),
                r#"{"data":[],"has_more":false}"#,
            ),
            (
                &format!("/v1/sessions/{session_id}/events"),
                r#"{"queued":true,"item_id":"i1","pending_id":"p1"}"#,
            ),
        ]);
        self.core.sessions().set_live_session(session_id, true);
    }
    pub(crate) fn advance(&mut self, ms: u64) {
        self.clock.now.fetch_add(ms, Ordering::SeqCst);
        self.pump();
    }
    pub(crate) fn local_server(&self) {
        let (manifest, list) = (
            envelope_response("sessions/recorded-well-known-manifest.json"),
            envelope_response("sessions/recorded-sessions-list.json"),
        );
        self.http.ok_all(&[
            ("/.well-known/omnigent.json", &manifest),
            (
                "/v1/info",
                r#"{"single_user":true,"accounts_enabled":false}"#,
            ),
            ("/v1/me", r#"{"user_id":"local"}"#),
            ("/v1/sessions", &list),
        ]);
    }
    pub(crate) fn route_project_server(&self) {
        self.local_server();
        let list = list_json(&[row_json("a", false)], false);
        self.http.ok_all(&[
            ("/v1/sessions", &list),
            ("/v1/sessions/projects", r#"[{"id":"p1","name":"Alpha"}]"#),
            (
                "/v1/projects/order",
                r#"{"sort_mode":"manual","ordered_project_ids":["p1"]}"#,
            ),
        ]);
        self.http.route_query(
            "/v1/sessions",
            "project",
            "Alpha",
            json(200, &list_json(&[row_json("f1", false)], false)),
        );
    }
}

pub(crate) fn workspace_host() -> String {
    format!("https://dbc-1.cloud.{}", "databricks.com")
}

pub(crate) fn databricks() -> Harness {
    Harness::with_databricks(
        UrlPolicy::Release,
        Some(DatabricksOAuthSettings {
            client_id: "omnigent-app".into(),
            redirect_url: "https://login.databricks.com/mobile-redirect".into(),
        }),
    )
}

pub(crate) fn route_databricks(h: &Harness, access: &str, expires_in: u64) {
    let host = workspace_host();
    let oidc = format!(r#"{{"issuer":"{host}/oidc","token_endpoint":"{host}/oidc/v1/token"}}"#);
    let tok = format!(
        r#"{{"access_token":"{access}","refresh_token":"refresh-{access}","token_type":"Bearer","expires_in":{expires_in}}}"#
    );
    h.http.ok_all(&[
        ("/oidc/.well-known/openid-configuration", &oidc),
        ("/oidc/v1/token", &tok),
        (
            "/api/2.0/omnigent/v1/info",
            r#"{"single_user":false,"accounts_enabled":false}"#,
        ),
        ("/api/2.0/omnigent/v1/me", r#"{"user_id":"ada"}"#),
        (
            "/api/2.0/omnigent/v1/sessions",
            r#"{"object":"list","data":[],"has_more":false}"#,
        ),
    ]);
}
