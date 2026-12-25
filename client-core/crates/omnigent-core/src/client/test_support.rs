use super::{ClientCore, ClientEvent, ClientListener, CoreConfig};
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::http::{HttpHeader, HttpRequest, HttpResponse, HttpTransport, TransportError};
use futures::executor::block_on;
use serde_json::Value;
use std::cell::{Cell, RefCell};
use std::collections::VecDeque;
use std::future::Future;
use std::pin::Pin;
use std::rc::Rc;
use std::sync::{Arc, Mutex};
use std::task::{Context, Poll, Waker};
use url::Url;

#[allow(
    unused_imports,
    reason = "re-exported test prelude for client test modules"
)]
pub(crate) mod prelude {
    pub(crate) use super::super::{ClientCore, ClientEvent, SessionError};
    pub(crate) use super::{
        DEBUG, LOCAL, MOUNT, Recorder, Reply, RouteTransport, TOKEN, body_json, cache_row,
        connected, connected_hosted, core, core_local, core_ok, core_on, core_queue, core_queue_ok,
        envelopes, fixture_json, fixture_lines, fixture_text, header, json_str,
        lines_after_connect, live, merge, path_of, query_value, record, run, still_pending,
    };
    pub(crate) use crate::testing::{asserts, chk, eqs, for_cases};
    pub(crate) use serde_json::{Value, json};
}
pub(crate) const LOCAL: &str = "http://127.0.0.1:6767";
pub(crate) const MOUNT: &str = "/api/2.0/omnigent";
pub(crate) const TOKEN: &str = "fixture-token-not-a-real-credential";
pub(crate) const DEBUG: CoreConfig = CoreConfig {
    allows_insecure_http: true,
};
#[derive(Debug, Clone)]
pub(crate) enum Reply {
    Response {
        status: u16,
        body: String,
    },
    Typed {
        status: u16,
        content_type: String,
        body: Vec<u8>,
    },
    Fail(TransportError),
}
impl Reply {
    pub(crate) fn json(status: u16, body: impl Into<String>) -> Self {
        Self::Response {
            status,
            body: body.into(),
        }
    }
}
#[derive(Debug, Clone)]
struct Route {
    method: Option<String>,
    path: String,
    after: Option<String>,
    reply: Reply,
}
type Queue = ((String, String), VecDeque<Reply>);
#[derive(Debug, Default)]
pub(crate) struct Gate {
    open: Cell<bool>,
    wakers: RefCell<Vec<Waker>>,
}
impl Gate {
    pub(crate) fn open(&self) {
        self.open.set(true);
        for waker in self.wakers.borrow_mut().drain(..) {
            waker.wake();
        }
    }
}
#[derive(Debug, Default)]
pub(crate) struct RouteTransport {
    routes: RefCell<Vec<Route>>,
    queues: RefCell<Vec<Queue>>,
    gates: RefCell<Vec<(String, String, Rc<Gate>)>>,
    pub(crate) requests: RefCell<Vec<HttpRequest>>,
}
impl RouteTransport {
    pub(crate) fn with_prefix(prefix: &str, single_user: bool) -> Self {
        let t = Self::default();
        let (info, user) = if single_user {
            (r#"{"single_user":true,"accounts_enabled":false}"#, "local")
        } else {
            (
                r#"{"single_user":false,"accounts_enabled":false,"login_url":"/auth/login"}"#,
                "user-1",
            )
        };
        t.ok(&format!("{prefix}/v1/info"), info).ok(
            &format!("{prefix}/v1/me"),
            format!(r#"{{"user_id":"{user}","is_admin":true}}"#),
        );
        t
    }
    pub(crate) fn local() -> Self {
        Self::with_prefix("", true)
    }
    pub(crate) fn local_ok(path: &str, body: impl Into<String>) -> Self {
        let t = Self::local();
        t.ok(path, body);
        t
    }
    pub(crate) fn respond(
        &self,
        method: Option<&str>,
        path: &str,
        after: Option<&str>,
        reply: Reply,
    ) -> &Self {
        let mut routes = self.routes.borrow_mut();
        routes.retain(|r| {
            !(r.method.as_deref() == method && r.path == path && r.after.as_deref() == after)
        });
        routes.push(Route {
            method: method.map(str::to_owned),
            path: path.to_owned(),
            after: after.map(str::to_owned),
            reply,
        });
        self
    }
    pub(crate) fn ok(&self, path: &str, body: impl Into<String>) -> &Self {
        self.respond(None, path, None, Reply::json(200, body))
    }
    pub(crate) fn on(
        &self,
        method: &str,
        path: &str,
        status: u16,
        body: impl Into<String>,
    ) -> &Self {
        self.respond(Some(method), path, None, Reply::json(status, body))
    }
    pub(crate) fn on_ok(&self, method: &str, path: &str, body: impl Into<String>) -> &Self {
        self.on(method, path, 200, body)
    }
    pub(crate) fn enqueue(&self, method: &str, path: &str, replies: Vec<Reply>) -> &Self {
        self.queues
            .borrow_mut()
            .push(((method.to_owned(), path.to_owned()), replies.into()));
        self
    }
    pub(crate) fn queue<S: Into<String>>(
        &self,
        method: &str,
        path: &str,
        replies: impl IntoIterator<Item = (u16, S)>,
    ) -> &Self {
        self.enqueue(
            method,
            path,
            replies
                .into_iter()
                .map(|(status, body)| Reply::json(status, body))
                .collect(),
        )
    }
    pub(crate) fn queue_ok<S: Into<String>>(
        &self,
        method: &str,
        path: &str,
        bodies: impl IntoIterator<Item = S>,
    ) -> &Self {
        self.queue(method, path, bodies.into_iter().map(|b| (200, b)))
    }
    pub(crate) fn gate(&self, method: &str, path: &str) -> Rc<Gate> {
        let gate = Rc::new(Gate::default());
        self.gates
            .borrow_mut()
            .push((method.to_owned(), path.to_owned(), Rc::clone(&gate)));
        gate
    }
    pub(crate) fn writable_session(&self, pending: &str) -> &Self {
        self.ok(
            "/v1/sessions/conv_a",
            format!(
                r#"{{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"pending_elicitations":{pending}}}"#
            ),
        )
        .ok(
            "/v1/sessions/conv_a/items",
            r#"{"data":[],"has_more":false}"#,
        )
    }
    pub(crate) fn load(&self, fixture: &str) -> &Self {
        let queue = is_script(fixture);
        for e in envelopes(fixture) {
            if queue {
                self.enqueue(&e.method, &e.path, vec![e.reply]);
            } else {
                self.respond(Some(&e.method), &e.path, e.after.as_deref(), e.reply);
            }
        }
        self
    }
    pub(crate) fn script(&self, fixture: &str) -> &Self {
        let all = envelopes(fixture);
        for e in &all {
            self.enqueue(&e.method, &e.path, vec![e.reply.clone()]);
        }
        for e in all.iter().rev() {
            let exists = self
                .routes
                .borrow()
                .iter()
                .any(|r| r.method.as_deref() == Some(e.method.as_str()) && r.path == e.path);
            if !exists {
                self.respond(Some(&e.method), &e.path, None, e.reply.clone());
            }
        }
        self
    }
    pub(crate) fn taken(&self) -> Vec<HttpRequest> {
        self.requests.borrow().clone()
    }
    pub(crate) fn lines(&self) -> Vec<String> {
        self.requests
            .borrow()
            .iter()
            .map(|r| format!("{} {}", r.method, path_of(r)))
            .collect()
    }
    pub(crate) fn writes(&self) -> Vec<HttpRequest> {
        self.requests
            .borrow()
            .iter()
            .filter(|r| r.method != "GET")
            .cloned()
            .collect()
    }
    pub(crate) fn write_paths(&self) -> Vec<String> {
        self.writes().iter().map(path_of).collect()
    }
    pub(crate) fn write_bodies(&self) -> Vec<Value> {
        self.writes().iter().map(body_json).collect()
    }
    pub(crate) fn last_body(&self) -> Value {
        body_json(self.writes().last().unwrap())
    }
    fn reply_for(&self, request: &HttpRequest) -> Reply {
        let path = path_of(request);
        let method = request.method.clone();
        if let Some((_, q)) = self
            .queues
            .borrow_mut()
            .iter_mut()
            .find(|((m, p), q)| *m == method && *p == path && !q.is_empty())
            && let Some(reply) = q.pop_front()
        {
            return reply;
        }
        let after = query_value(request, "after");
        let routes = self.routes.borrow();
        let find = |m: Option<&str>, a: Option<&str>| {
            routes
                .iter()
                .find(|r| r.method.as_deref() == m && r.path == path && r.after.as_deref() == a)
                .map(|r| r.reply.clone())
        };
        [
            (Some(method.as_str()), after.as_deref()),
            (None, after.as_deref()),
            (Some(method.as_str()), None),
            (None, None),
        ]
        .iter()
        .find_map(|(m, a)| find(*m, *a))
        .unwrap_or_else(|| Reply::json(404, "{}"))
    }
}
struct Pending {
    gate: Option<Rc<Gate>>,
    reply: Option<Result<HttpResponse, TransportError>>,
}
impl Future for Pending {
    type Output = Result<HttpResponse, TransportError>;
    fn poll(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Self::Output> {
        if let Some(gate) = &self.gate
            && !gate.open.get()
        {
            gate.wakers.borrow_mut().push(cx.waker().clone());
            return Poll::Pending;
        }
        Poll::Ready(self.reply.take().unwrap_or_else(|| {
            Err(TransportError::Other {
                message: "polled after completion".into(),
            })
        }))
    }
}
impl HttpTransport for RouteTransport {
    fn send(
        &self,
        request: HttpRequest,
    ) -> impl Future<Output = Result<HttpResponse, TransportError>> {
        let path = path_of(&request);
        let gate = self
            .gates
            .borrow()
            .iter()
            .find(|(m, gated, g)| *m == request.method && *gated == path && !g.open.get())
            .map(|(_, _, g)| Rc::clone(g));
        let reply = self.reply_for(&request);
        self.requests.borrow_mut().push(request);
        let result = match reply {
            Reply::Response { status, body } => Ok(HttpResponse {
                status,
                headers: vec![HttpHeader::new("Content-Type", "application/json")],
                body: body.into_bytes(),
            }),
            Reply::Typed {
                status,
                content_type,
                body,
            } => Ok(HttpResponse {
                status,
                headers: vec![HttpHeader::new("Content-Type", content_type)],
                body,
            }),
            Reply::Fail(error) => Err(error),
        };
        Pending {
            gate,
            reply: Some(result),
        }
    }
}
pub(crate) fn run<F: Future>(future: F) -> F::Output {
    block_on(future)
}
pub(crate) fn path_of(request: &HttpRequest) -> String {
    Url::parse(&request.url)
        .map(|u| u.path().to_owned())
        .unwrap_or_default()
}
pub(crate) fn query_value(request: &HttpRequest, name: &str) -> Option<String> {
    Url::parse(&request.url).ok().and_then(|u| {
        u.query_pairs()
            .find(|(k, _)| k == name)
            .map(|(_, v)| v.into_owned())
    })
}
pub(crate) fn body_json(request: &HttpRequest) -> Value {
    request
        .body
        .as_deref()
        .map_or(Value::Null, |b| serde_json::from_slice(b).unwrap())
}
pub(crate) fn json_str(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap()
}
pub(crate) fn merge(mut base: Value, extra: &Value) -> Value {
    for (k, v) in extra.as_object().unwrap() {
        base[k] = v.clone();
    }
    base
}
pub(crate) fn header<'a>(request: &'a HttpRequest, name: &str) -> Option<&'a str> {
    request
        .headers
        .iter()
        .find(|h| h.name.eq_ignore_ascii_case(name))
        .map(|h| h.value.as_str())
}
#[derive(Debug, Clone)]
pub(crate) struct Envelope {
    pub(crate) method: String,
    pub(crate) path: String,
    pub(crate) after: Option<String>,
    pub(crate) reply: Reply,
    pub(crate) body: Option<Value>,
}
fn transport_error(name: &str) -> TransportError {
    match name {
        "timedOut" => TransportError::Timeout {
            message: name.to_owned(),
        },
        "cancelled" => TransportError::Cancelled,
        other => TransportError::Other {
            message: other.to_owned(),
        },
    }
}
pub(crate) fn fixture_text(path: &str) -> String {
    let full = format!("{}/../../fixtures/{path}", env!("CARGO_MANIFEST_DIR"));
    std::fs::read_to_string(&full).unwrap_or_else(|e| panic!("reading {full}: {e}"))
}
pub(crate) fn fixture_json(path: &str) -> Value {
    json_str(&fixture_text(path))
}
pub(crate) fn fixture_lines(path: &str) -> Vec<Value> {
    fixture_text(path)
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(json_str)
        .collect()
}
fn is_script(path: &str) -> bool {
    std::path::Path::new(path)
        .extension()
        .is_some_and(|e| e.eq_ignore_ascii_case("jsonl"))
}
pub(crate) fn envelopes(path: &str) -> Vec<Envelope> {
    let values = if is_script(path) {
        fixture_lines(path)
    } else {
        vec![fixture_json(path)]
    };
    values
        .iter()
        .map(|v| {
            let req = &v["request"];
            let reply = v.get("error").and_then(Value::as_str).map_or_else(
                || {
                    let status = u16::try_from(v["status"].as_u64().unwrap()).unwrap();
                    let body = match &v["response"] {
                        Value::String(s) => s.clone(),
                        other => other.to_string(),
                    };
                    Reply::json(status, body)
                },
                |e| Reply::Fail(transport_error(e)),
            );
            Envelope {
                method: req["method"].as_str().unwrap_or("GET").to_owned(),
                path: req["path"].as_str().unwrap().to_owned(),
                after: req
                    .get("query")
                    .and_then(|q| q.get("after"))
                    .and_then(Value::as_str)
                    .map(str::to_owned),
                reply,
                body: req.get("body").cloned(),
            }
        })
        .collect()
}
pub(crate) fn core(transport: RouteTransport) -> ClientCore<RouteTransport> {
    ClientCore::new(transport, DEBUG)
}
pub(crate) fn connected(transport: RouteTransport) -> ClientCore<RouteTransport> {
    let c = core(transport);
    run(c.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    c
}
pub(crate) fn core_local() -> ClientCore<RouteTransport> {
    connected(RouteTransport::local())
}
pub(crate) fn core_ok(path: &str, body: impl Into<String>) -> ClientCore<RouteTransport> {
    connected(RouteTransport::local_ok(path, body))
}
pub(crate) fn core_on(
    method: &str,
    path: &str,
    status: u16,
    body: impl Into<String>,
) -> ClientCore<RouteTransport> {
    let t = RouteTransport::local();
    t.on(method, path, status, body);
    connected(t)
}
pub(crate) fn core_queue<S: Into<String>>(
    method: &str,
    path: &str,
    replies: impl IntoIterator<Item = (u16, S)>,
) -> ClientCore<RouteTransport> {
    let t = RouteTransport::local();
    t.queue(method, path, replies);
    connected(t)
}
pub(crate) fn core_queue_ok<S: Into<String>>(
    method: &str,
    path: &str,
    bodies: impl IntoIterator<Item = S>,
) -> ClientCore<RouteTransport> {
    let t = RouteTransport::local();
    t.queue_ok(method, path, bodies);
    connected(t)
}
pub(crate) fn connected_hosted(transport: RouteTransport) -> ClientCore<RouteTransport> {
    let c = core(transport);
    run(c.connect(
        ServerEndpoint::new(&format!("https://127.0.0.1:8443{MOUNT}")).unwrap(),
        Some(SecretString::new(TOKEN)),
        None,
    ))
    .unwrap();
    c
}
pub(crate) fn live(transport: RouteTransport) -> ClientCore<RouteTransport> {
    let c = connected(transport);
    c.set_live_session("conv_a", true);
    c
}
pub(crate) fn cache_row<T: HttpTransport>(core: &ClientCore<T>, row: &str) {
    core.apply_session_rows(vec![json_str(row)]).unwrap();
}
pub(crate) fn lines_after_connect(core: &ClientCore<RouteTransport>) -> Vec<String> {
    core.transport().lines().split_off(2)
}
#[derive(Debug, Default)]
pub(crate) struct Recorder {
    pub(crate) events: Mutex<Vec<ClientEvent>>,
}
impl Recorder {
    pub(crate) fn take(&self) -> Vec<ClientEvent> {
        std::mem::take(&mut self.events.lock().unwrap())
    }
}
impl ClientListener for Recorder {
    fn on_event(&self, event: ClientEvent) {
        self.events.lock().unwrap().push(event);
    }
}
pub(crate) fn record<T: HttpTransport>(core: &ClientCore<T>) -> Arc<Recorder> {
    let recorder = Arc::new(Recorder::default());
    let listener: Arc<dyn ClientListener> = recorder.clone();
    core.subscribe(listener);
    recorder
}
pub(crate) fn still_pending<F: Future>(future: Pin<&mut F>) -> bool {
    let mut cx = Context::from_waker(Waker::noop());
    future.poll(&mut cx).is_pending()
}
