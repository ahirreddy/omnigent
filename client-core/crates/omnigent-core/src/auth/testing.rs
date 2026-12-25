//! Test doubles for auth host traits; shared with `auth::databricks` tests.

#![allow(clippy::redundant_pub_crate, reason = "test-only helpers")]
#![allow(clippy::future_not_send, reason = "single-threaded test executors")]

use std::cell::{Cell, RefCell};
use std::collections::{BTreeMap, VecDeque};
use std::future::{Future, poll_fn, ready};
use std::pin::Pin;
use std::rc::Rc;
use std::task::{Context, Poll, Waker};

use super::{EntropyError, EntropySource, SecureStore, SecureStoreError, SecureStoreKey};
use crate::http::{HttpHeader, HttpRequest, HttpResponse, HttpTransport, TransportError};
use crate::macros::{build, choose, fmt, lut, methods, pub_enums, pub_structs};

pub(crate) const WORKSPACE_DOMAIN: &str = super::mode::WORKSPACE_DOMAINS[0];
pub(crate) const AZURE_WORKSPACE_DOMAIN: &str = super::mode::WORKSPACE_DOMAINS[1];
pub(crate) const APPS_DOMAIN: &str = super::mode::APPS_DOMAIN;

pub_enums! {
    #[derive(Debug)] enum EntropyMode { Counting, Short(usize), Failing }
}
pub_structs! {
    #[derive(Debug)] pub(crate) struct FixedEntropy { mode: EntropyMode, counter: Cell<u8> }
    #[derive(Debug, Default)] pub(crate) struct MemoryStore { pub(crate) items: RefCell<BTreeMap<(String, String), Vec<u8>>>, pub(crate) fail_get: Cell<bool>, pub(crate) fail_set: Cell<bool>, pub(crate) fail_delete: Cell<bool> }
    #[derive(Debug, Default)] pub(crate) struct ScriptedTransport { replies: RefCell<VecDeque<Result<HttpResponse, TransportError>>>, pub(crate) requests: RefCell<Vec<HttpRequest>> }
    #[derive(Debug)] pub(crate) struct GatedTransport { pub(crate) inner: ScriptedTransport, pub(crate) gate: Rc<Gate>, gated: String }
    #[derive(Debug, Default)] pub(crate) struct Gate { open: Cell<bool>, wakers: RefCell<Vec<Waker>> }
    struct GatedReply { gate: Rc<Gate>, reply: Option<Result<HttpResponse, TransportError>> }
}

impl FixedEntropy {
    methods! {
        const fn with(mode: EntropyMode) -> Self { Self { mode, counter: Cell::new(0) } }
        pub(crate) const fn counting() -> Self { Self::with(EntropyMode::Counting) }
        pub(crate) const fn short(len: usize) -> Self { Self::with(EntropyMode::Short(len)) }
        pub(crate) const fn failing() -> Self { Self::with(EntropyMode::Failing) }
    }
}
impl EntropySource for FixedEntropy {
    fn random_bytes(&self, len: usize) -> Result<Vec<u8>, EntropyError> {
        let len = lut! { self.mode; EntropyMode::Counting => len; EntropyMode::Short(short) => short; EntropyMode::Failing => return Err(EntropyError::Unavailable { message: "rng down".into() }); };
        Ok((0..len)
            .map(|_| {
                let v = self.counter.get();
                self.counter.set(v.wrapping_add(1));
                v
            })
            .collect())
    }
}

impl MemoryStore {
    methods! {
        pub(crate) fn insert(&self, key: &SecureStoreKey, value: &[u8]) { self.items.borrow_mut().insert((key.namespace.clone(), key.account.clone()), value.to_vec()); }
        pub(crate) fn value(&self, key: &SecureStoreKey) -> Option<Vec<u8>> { self.items.borrow().get(&(key.namespace.clone(), key.account.clone())).cloned() }
        fn failure(op: &str) -> SecureStoreError { SecureStoreError::Other { message: fmt! { "{op} failed (-25308)" } } }
    }
}
impl SecureStore for MemoryStore {
    fn get(
        &self,
        key: SecureStoreKey,
    ) -> impl Future<Output = Result<Option<Vec<u8>>, SecureStoreError>> {
        ready(choose! { self.fail_get.get() => Err(Self::failure("get")); Ok(self.value(&key)) })
    }
    fn set(
        &self,
        key: SecureStoreKey,
        value: Vec<u8>,
    ) -> impl Future<Output = Result<(), SecureStoreError>> {
        ready(
            choose! { self.fail_set.get() => Err(Self::failure("set")); { self.insert(&key, &value); Ok(()) } },
        )
    }
    fn delete(&self, key: SecureStoreKey) -> impl Future<Output = Result<(), SecureStoreError>> {
        ready(
            choose! { self.fail_delete.get() => Err(Self::failure("delete")); { self.items.borrow_mut().remove(&(key.namespace, key.account)); Ok(()) } },
        )
    }
}

impl ScriptedTransport {
    methods! {
        pub(crate) fn new() -> Self { Self::default() }
        pub(crate) fn push(&self, reply: Result<HttpResponse, TransportError>) -> &Self { self.replies.borrow_mut().push_back(reply); self }
        pub(crate) fn json(&self, status: u16, body: &str) -> &Self { self.push(Ok(response(status, "application/json", body))) }
        pub(crate) fn fail(&self, error: TransportError) -> &Self { self.push(Err(error)) }
        pub(crate) fn take(&self) -> Vec<HttpRequest> { self.requests.take() }
        pub(crate) fn next_reply(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let summary = fmt! { "{} {}", request.method, request.url };
            self.requests.borrow_mut().push(request);
            self.replies.borrow_mut().pop_front().unwrap_or_else(|| Err(TransportError::Other { message: fmt! { "unscripted request {summary}" } }))
        }
    }
}
impl HttpTransport for ScriptedTransport {
    fn send(
        &self,
        request: HttpRequest,
    ) -> impl Future<Output = Result<HttpResponse, TransportError>> {
        ready(self.next_reply(request))
    }
}

impl Gate {
    pub(crate) fn open(&self) {
        self.open.set(true);
        for waker in self.wakers.borrow_mut().drain(..) {
            waker.wake();
        }
    }
}
impl GatedTransport {
    pub(crate) fn new(gated: &str) -> Self {
        build! { Self { inner: ScriptedTransport::new(), gate: Rc::default(), gated: gated.to_owned() } }
    }
}
impl Future for GatedReply {
    type Output = Result<HttpResponse, TransportError>;
    fn poll(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Self::Output> {
        if !self.gate.open.get() {
            self.gate.wakers.borrow_mut().push(cx.waker().clone());
            return Poll::Pending;
        }
        Poll::Ready(self.reply.take().unwrap_or_else(|| {
            Err(TransportError::Other {
                message: "polled after completion".into(),
            })
        }))
    }
}
impl HttpTransport for GatedTransport {
    fn send(
        &self,
        request: HttpRequest,
    ) -> impl Future<Output = Result<HttpResponse, TransportError>> {
        let gate = choose! { request.url.contains(&self.gated) => Rc::clone(&self.gate); Rc::new(build! { Gate { open: Cell::new(true), wakers: RefCell::default() } }) };
        build! { GatedReply { gate, reply: Some(self.inner.next_reply(request)) } }
    }
}

methods! {
    pub(crate) fn response(status: u16, content_type: &str, body: &str) -> HttpResponse { build! { HttpResponse { status, headers: vec![HttpHeader::new("Content-Type", content_type)], body: body.as_bytes().to_vec() } } }
    pub(crate) fn body_text(request: &HttpRequest) -> String { String::from_utf8(request.body.clone().unwrap_or_default()).unwrap_or_default() }
}
pub(crate) fn header<'a>(request: &'a HttpRequest, name: &str) -> Option<&'a str> {
    request
        .headers
        .iter()
        .find(|h| h.name.eq_ignore_ascii_case(name))
        .map(|h| h.value.as_str())
}
pub(crate) async fn join2<A: Future, B: Future>(a: A, b: B) -> (A::Output, B::Output) {
    let (mut a, mut b, mut a_out, mut b_out) = (Box::pin(a), Box::pin(b), None, None);
    poll_fn(|cx| {
        if a_out.is_none()
            && let Poll::Ready(v) = a.as_mut().poll(cx)
        {
            a_out = Some(v);
        }
        if b_out.is_none()
            && let Poll::Ready(v) = b.as_mut().poll(cx)
        {
            b_out = Some(v);
        }
        choose! { a_out.is_some() && b_out.is_some() => Poll::Ready(()); Poll::Pending }
    })
    .await;
    match (a_out, b_out) {
        (Some(a), Some(b)) => (a, b),
        _ => unreachable!(),
    }
}
pub(crate) async fn poll_once<F: Future + ?Sized>(future: Pin<&mut F>) -> Poll<F::Output> {
    let mut future = Some(future);
    poll_fn(|cx| Poll::Ready(future.take().map_or(Poll::Pending, |f| f.poll(cx)))).await
}
