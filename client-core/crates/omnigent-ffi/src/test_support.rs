//! Fake host traits and deterministic executor for FFI driver tests.

use std::cell::RefCell;
use std::collections::{HashMap, VecDeque};
use std::future::Future;
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use futures::channel::mpsc::UnboundedReceiver;
use futures::channel::oneshot;
use futures::executor::LocalPool;
use futures::task::LocalSpawnExt;

use crate::client::ClientCore;
use crate::connection::{DatabricksOAuthSettings, HostConfig, OidcRedirect, UrlPolicy};
use crate::engine::{Engine, Listeners, Msg, Transports, lock};
use crate::errors::CoreError;
use crate::events::{ConnectionPhase, CoreEvent, CoreListener, ErrorScope};
use crate::host::{
    ByteSink, Clock, CoreTask, EntropyError, EntropySource, EventStreamTransport, ForeignHttp,
    HttpHeader, HttpRequest, HttpResponse, HttpTransport, MessageSink, Scheduler, SecureStore,
    SecureStoreError, SecureStoreKey, StreamHandle, TransportError, WebSocketHandle,
    WebSocketTransport,
};
use crate::runtime::{CoreTransport, Host, Sessions};
use crate::transcript::{Row, apply_row_ops};

pub(crate) const LOCAL_SERVER: &str = "http://127.0.0.1:6767";
pub(crate) const HEARTBEAT: &[u8] =
    b"event: session.heartbeat\ndata: {\"type\":\"session.heartbeat\"}\n\n";

pub(crate) fn fixture(path: &str) -> String {
    let full = format!("{}/../../fixtures/{path}", env!("CARGO_MANIFEST_DIR"));
    std::fs::read_to_string(&full).unwrap_or_else(|e| panic!("{full}: {e}"))
}

pub(crate) fn envelope_response(path: &str) -> String {
    serde_json::from_str::<serde_json::Value>(&fixture(path)).unwrap()["response"].to_string()
}

pub(crate) fn json(status: u16, body: &str) -> HttpResponse {
    HttpResponse {
        status,
        headers: vec![HttpHeader {
            name: "Content-Type".into(),
            value: "application/json".into(),
        }],
        body: body.as_bytes().to_vec(),
    }
}

pub(crate) fn event_stream_head() -> Vec<HttpHeader> {
    vec![HttpHeader {
        name: "Content-Type".into(),
        value: "text/event-stream".into(),
    }]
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

pub(crate) fn go_live(harness: &mut Harness) {
    let (sink, _, _) = harness.streams.last();
    sink.response(200, event_stream_head());
    sink.chunk(HEARTBEAT.to_vec());
    harness.pump();
}

pub(crate) fn rows_from(events: &[CoreEvent], session_id: &str) -> Vec<Row> {
    let mut rows = Vec::new();
    for event in events {
        match event {
            CoreEvent::TranscriptReset {
                session_id: id,
                rows: reset,
                ..
            } if id == session_id => rows.clone_from(reset),
            CoreEvent::TranscriptChanged {
                session_id: id,
                change,
                ..
            } if id == session_id => rows = apply_row_ops(rows, change.rows.clone()).unwrap(),
            _ => {}
        }
    }
    rows
}

#[derive(Default)]
pub(crate) struct FakeHttp {
    routes: Mutex<HashMap<String, HttpResponse>>,
    method_routes: Mutex<HashMap<(String, String), HttpResponse>>,
    query_routes: Mutex<HashMap<(String, String, String), HttpResponse>>,
    gates: Mutex<HashMap<String, VecDeque<oneshot::Receiver<()>>>>,
    failures: Mutex<HashMap<String, VecDeque<TransportError>>>,
    pub(crate) requests: Mutex<Vec<HttpRequest>>,
    pub(crate) offline: AtomicBool,
}

impl FakeHttp {
    pub(crate) fn route(&self, path: &str, response: HttpResponse) {
        lock(&self.routes).insert(path.to_owned(), response);
    }

    pub(crate) fn route_method(&self, method: &str, path: &str, response: HttpResponse) {
        lock(&self.method_routes).insert((method.to_owned(), path.to_owned()), response);
    }

    pub(crate) fn route_query(&self, path: &str, name: &str, value: &str, response: HttpResponse) {
        lock(&self.query_routes).insert(
            (path.to_owned(), name.to_owned(), value.to_owned()),
            response,
        );
    }

    pub(crate) fn hold(&self, path: &str) -> oneshot::Sender<()> {
        let (tx, rx) = oneshot::channel();
        lock(&self.gates)
            .entry(path.to_owned())
            .or_default()
            .push_back(rx);
        tx
    }

    pub(crate) fn fail_next(&self, path: &str, error: TransportError) {
        lock(&self.failures)
            .entry(path.to_owned())
            .or_default()
            .push_back(error);
    }

    pub(crate) fn count(&self, path: &str) -> usize {
        self.paths().iter().filter(|p| p.as_str() == path).count()
    }

    pub(crate) fn list_reads(&self) -> usize {
        lock(&self.requests)
            .iter()
            .filter(|r| {
                let u = url::Url::parse(&r.url).unwrap();
                u.path() == "/v1/sessions"
                    && !u.query_pairs().any(|(k, v)| k == "pinned" && v == "true")
            })
            .count()
    }

    pub(crate) fn paths(&self) -> Vec<String> {
        lock(&self.requests)
            .iter()
            .map(|r| url::Url::parse(&r.url).unwrap().path().to_owned())
            .collect()
    }
}

#[async_trait::async_trait]
impl HttpTransport for FakeHttp {
    async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
        let url = url::Url::parse(&request.url).unwrap();
        let path = url.path().to_owned();
        let query_route = {
            let routes = lock(&self.query_routes);
            url.query_pairs().find_map(|(k, v)| {
                routes
                    .get(&(path.clone(), k.into_owned(), v.into_owned()))
                    .cloned()
            })
        };
        let method = request.method.clone();
        lock(&self.requests).push(request);
        let gate = lock(&self.gates)
            .get_mut(&path)
            .and_then(VecDeque::pop_front);
        if let Some(gate) = gate {
            gate.await.unwrap_or(());
        }
        let failure = lock(&self.failures)
            .get_mut(&path)
            .and_then(VecDeque::pop_front);
        if let Some(error) = failure {
            return Err(error);
        }
        if self.offline.load(Ordering::SeqCst) {
            return Err(offline());
        }
        if let Some(resp) = query_route {
            return Ok(resp);
        }
        if let Some(resp) = lock(&self.method_routes).get(&(method, path.clone())) {
            return Ok(resp.clone());
        }
        Ok(lock(&self.routes)
            .get(&path)
            .cloned()
            .unwrap_or_else(|| json(404, r#"{"detail":"not found"}"#)))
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
        let mut timers = lock(&self.timers);
        let (due, pending): (Vec<_>, Vec<_>) = timers.drain(..).partition(|(at, _)| *at <= now);
        *timers = pending;
        drop(timers);
        for (_, tx) in due {
            tx.send(()).unwrap_or(());
        }
    }

    pub(crate) fn pending_timers(&self) -> usize {
        lock(&self.timers)
            .iter()
            .filter(|(_, tx)| !tx.is_canceled())
            .count()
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
    pub(crate) delete_failure: Mutex<Option<SecureStoreError>>,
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
        check_store(&self.delete_failure)?;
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
    events
        .iter()
        .filter_map(|e| match e {
            CoreEvent::ConnectionChanged { phase } => Some(phase.clone()),
            _ => None,
        })
        .collect()
}

pub(crate) fn last_phase(harness: &Harness) -> ConnectionPhase {
    phases(&harness.events.all()).pop().expect("a phase")
}

pub(crate) fn connection_errors(events: &[CoreEvent]) -> Vec<CoreError> {
    events
        .iter()
        .filter_map(|e| match e {
            CoreEvent::Error {
                scope: ErrorScope::Connection,
                error,
            } => Some(error.clone()),
            _ => None,
        })
        .collect()
}

pub(crate) struct TempFolder(pub(crate) std::path::PathBuf);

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
    let mut harness = Harness::new(UrlPolicy::Development);
    harness.local_server();
    assert!(matches!(
        harness.connect_to(LOCAL_SERVER).unwrap(),
        ConnectionPhase::Connected { .. }
    ));
    harness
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

    pub(crate) fn with_cache(directory: &std::path::Path) -> Self {
        Self::build(Some(HostConfig {
            url_policy: UrlPolicy::Development,
            oidc_redirect: OidcRedirect::None,
            databricks: None,
            cache_directory: Some(directory.to_string_lossy().into_owned()),
            timezone: None,
        }))
    }

    pub(crate) fn demo() -> Self {
        Self::build(None)
    }

    fn build(config: Option<HostConfig>) -> Self {
        let http = Arc::new(FakeHttp::default());
        let streams = Arc::new(FakeStreams::default());
        let sockets = Arc::new(FakeSockets::default());
        let clock = Arc::new(ManualClock::default());
        let scheduler = Arc::new(TestScheduler::new(Arc::clone(&clock)));
        let store = Arc::new(MemoryStore::default());
        let entropy = Arc::new(FixedEntropy::default());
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
            let tasks = std::mem::take(&mut *lock(&self.scheduler.tasks));
            for task in tasks {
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
        self.call(|c| async move { c.connect(url, None).await })
    }

    pub(crate) fn last_request(&self) -> (String, serde_json::Value) {
        let req = lock(&self.http.requests)
            .last()
            .expect("no request")
            .clone();
        let path = url::Url::parse(&req.url).unwrap().path().to_owned();
        let body = req.body.as_ref().map_or(serde_json::Value::Null, |b| {
            serde_json::from_slice(b).unwrap()
        });
        (format!("{} {path}", req.method), body)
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

    pub(crate) fn writable_session(&self, session_id: &str) {
        self.http.route(
            &format!("/v1/sessions/{session_id}"),
            json(200, &format!(r#"{{"id":"{session_id}","status":"idle","created_at":1,"permission_level":4,"pending_elicitations":[]}}"#)),
        );
        self.http.route(
            &format!("/v1/sessions/{session_id}/items"),
            json(200, r#"{"data":[],"has_more":false}"#),
        );
        self.http.route(
            &format!("/v1/sessions/{session_id}/events"),
            json(200, r#"{"queued":true,"item_id":"i1","pending_id":"p1"}"#),
        );
        self.core.sessions().set_live_session(session_id, true);
    }

    pub(crate) fn idle_engine(&self) -> (Engine, UnboundedReceiver<Msg>) {
        let listeners = Arc::new(Listeners::default());
        listeners.add(self.events.clone());
        let sessions = Arc::new(Sessions::new(
            CoreTransport::Foreign(ForeignHttp(self.http.clone())),
            omnigent_core::CoreConfig {
                allows_insecure_http: true,
            },
        ));
        Engine::new(
            Host {
                clock: self.clock.clone(),
                scheduler: self.scheduler.clone(),
            },
            Transports {
                streams: Some(self.streams.clone()),
                sockets: Some(self.sockets.clone()),
                demo: None,
            },
            sessions,
            listeners,
            1,
        )
    }

    pub(crate) fn advance(&mut self, ms: u64) {
        self.clock.now.fetch_add(ms, Ordering::SeqCst);
        self.pump();
    }

    pub(crate) fn local_server(&self) {
        self.http.route(
            "/.well-known/omnigent.json",
            json(
                200,
                &envelope_response("sessions/recorded-well-known-manifest.json"),
            ),
        );
        self.http.route(
            "/v1/info",
            json(200, r#"{"single_user":true,"accounts_enabled":false}"#),
        );
        self.http
            .route("/v1/me", json(200, r#"{"user_id":"local"}"#));
        self.http.route(
            "/v1/sessions",
            json(
                200,
                &envelope_response("sessions/recorded-sessions-list.json"),
            ),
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

pub(crate) fn route_databricks(harness: &Harness, access: &str, expires_in: u64) {
    let host = workspace_host();
    harness.http.route(
        "/oidc/.well-known/openid-configuration",
        json(
            200,
            &format!(r#"{{"issuer":"{host}/oidc","token_endpoint":"{host}/oidc/v1/token"}}"#),
        ),
    );
    harness.http.route(
        "/oidc/v1/token",
        json(
            200,
            &format!(r#"{{"access_token":"{access}","refresh_token":"refresh-{access}","token_type":"Bearer","expires_in":{expires_in}}}"#),
        ),
    );
    harness.http.route(
        "/api/2.0/omnigent/v1/info",
        json(200, r#"{"single_user":false,"accounts_enabled":false}"#),
    );
    harness
        .http
        .route("/api/2.0/omnigent/v1/me", json(200, r#"{"user_id":"ada"}"#));
    harness.http.route(
        "/api/2.0/omnigent/v1/sessions",
        json(200, r#"{"object":"list","data":[],"has_more":false}"#),
    );
}
