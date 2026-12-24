//! Host traits implemented in Swift and callback sinks owned by Rust.

use std::future::Future;
use std::pin::Pin;
use std::sync::{Arc, Mutex};

use omnigent_core as core;
pub use omnigent_core::auth::{SecureStoreError, SecureStoreKey};
pub use omnigent_core::http::{HttpHeader, HttpRequest, HttpResponse, TransportError};
pub use omnigent_core::realtime::SocketMessage;

use crate::macros::debug_name;

/// Sends one HTTP request and returns its final response without following redirects.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait HttpTransport: Send + Sync {
    /// Sends `request` and returns the final response.
    async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError>;
}

/// Why a stream or socket failed without an HTTP response.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(
    missing_docs,
    reason = "variants mirror transport connection failure kinds"
)]
pub enum ConnectionFailure {
    Offline { message: String },
    Timeout { message: String },
    Cancelled,
    Tls { message: String },
    Other { message: String },
    AuthenticationRequired { message: String },
}

/// Opens event-stream requests whose body is pushed into a [`ByteSink`].
#[uniffi::export(with_foreign)]
pub trait EventStreamTransport: Send + Sync {
    /// Starts `request`; every later outcome arrives through `sink`.
    ///
    /// # Errors
    ///
    /// Returns [`TransportError`] if the stream could not be started.
    fn open_stream(
        &self,
        request: HttpRequest,
        sink: Arc<ByteSink>,
    ) -> Result<Arc<dyn StreamHandle>, TransportError>;
}

/// A running event stream the core can cancel.
#[uniffi::export(with_foreign)]
pub trait StreamHandle: Send + Sync {
    /// Stops the request.
    fn cancel(&self);
}

/// Opens WebSocket connections whose events are pushed into a [`MessageSink`].
#[uniffi::export(with_foreign)]
pub trait WebSocketTransport: Send + Sync {
    /// Starts the upgrade `request`; every later outcome arrives through `sink`.
    ///
    /// # Errors
    ///
    /// Returns [`TransportError`] if the socket could not be started.
    fn open_socket(
        &self,
        request: HttpRequest,
        sink: Arc<MessageSink>,
    ) -> Result<Arc<dyn WebSocketHandle>, TransportError>;
}

/// An open WebSocket handle.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait WebSocketHandle: Send + Sync {
    /// Sends one text frame.
    async fn send_text(&self, text: String) -> Result<(), TransportError>;
    /// Sends one binary frame.
    async fn send_binary(&self, bytes: Vec<u8>) -> Result<(), TransportError>;
    /// Starts the closing handshake.
    fn close(&self, code: u16, reason: String);
}

/// Monotonic and wall-clock time sources.
#[uniffi::export(with_foreign)]
pub trait Clock: Send + Sync {
    /// Monotonic milliseconds since an arbitrary origin.
    fn monotonic_ms(&self) -> u64;
    /// Milliseconds since the Unix epoch.
    fn unix_time_ms(&self) -> u64;
}

/// Timers and background task execution on the host executor.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait Scheduler: Send + Sync {
    /// Resolves after at least `delay_ms`.
    async fn sleep(&self, delay_ms: u64);
    /// Runs `task` to completion in the background.
    fn spawn(&self, task: Arc<CoreTask>);
}

/// One unit of background work the host runs once.
#[derive(uniffi::Object)]
pub struct CoreTask {
    future: Mutex<Option<Pin<Box<dyn Future<Output = ()> + Send>>>>,
}

impl CoreTask {
    pub(crate) fn new(future: impl Future<Output = ()> + Send + 'static) -> Arc<Self> {
        Arc::new(Self {
            future: Mutex::new(Some(Box::pin(future))),
        })
    }
}

#[uniffi::export]
impl CoreTask {
    /// Runs the work; subsequent calls return immediately.
    pub async fn run(&self) {
        let future = crate::engine::lock(&self.future).take();
        if let Some(future) = future {
            future.await;
        }
    }
}

/// Host secure storage for credentials.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait SecureStore: Send + Sync {
    /// Reads the bytes under `key`.
    async fn get(&self, key: SecureStoreKey) -> Result<Option<Vec<u8>>, SecureStoreError>;
    /// Stores `value` under `key`.
    async fn set(&self, key: SecureStoreKey, value: Vec<u8>) -> Result<(), SecureStoreError>;
    /// Removes `key`.
    async fn delete(&self, key: SecureStoreKey) -> Result<(), SecureStoreError>;
}

/// Why the host could not supply random bytes.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
#[allow(
    missing_docs,
    reason = "single error variant described by its display text"
)]
pub enum EntropyError {
    #[error("random bytes unavailable: {message}")]
    Unavailable { message: String },
}

impl From<uniffi::UnexpectedUniFFICallbackError> for EntropyError {
    fn from(error: uniffi::UnexpectedUniFFICallbackError) -> Self {
        Self::Unavailable {
            message: format!("unexpected entropy error: {}", error.reason),
        }
    }
}

/// Cryptographically secure random bytes provider.
#[uniffi::export(with_foreign)]
pub trait EntropySource: Send + Sync {
    /// Returns exactly `len` random bytes.
    ///
    /// # Errors
    ///
    /// Returns [`EntropyError`] when the platform RNG fails.
    fn random_bytes(&self, len: u32) -> Result<Vec<u8>, EntropyError>;
}

/// Why host settings storage failed.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
#[allow(
    missing_docs,
    reason = "single error variant described by its display text"
)]
pub enum SettingsStorageError {
    #[error("{message}")]
    Failed { message: String },
}

impl From<uniffi::UnexpectedUniFFICallbackError> for SettingsStorageError {
    fn from(error: uniffi::UnexpectedUniFFICallbackError) -> Self {
        Self::Failed {
            message: format!("unexpected settings storage error: {}", error.reason),
        }
    }
}

/// Persistent non-secret JSON preferences storage.
#[uniffi::export(with_foreign)]
pub trait SettingsStorage: Send + Sync {
    /// Reads the JSON value under `key`.
    ///
    /// # Errors
    ///
    /// Returns [`SettingsStorageError`] when storage fails.
    fn get(&self, key: String) -> Result<Option<String>, SettingsStorageError>;
    /// Stores or removes the JSON `value` under `key`.
    ///
    /// # Errors
    ///
    /// Returns [`SettingsStorageError`] when storage fails.
    fn set(&self, key: String, value: Option<String>) -> Result<(), SettingsStorageError>;
}

/// Organization-managed preference source across domains.
#[uniffi::export(with_foreign)]
pub trait ManagedPreferenceSource: Send + Sync {
    /// Returns the JSON value of `key` in `domain`, if set.
    fn value(&self, key: String, domain: String) -> Option<String>;
    /// Returns whether an administrator forces `key` in `domain`.
    fn is_forced(&self, key: String, domain: String) -> bool;
}

/// Receives one event-stream response, body chunks, and completion.
#[derive(uniffi::Object)]
pub struct ByteSink {
    deliver: Box<dyn Fn(SinkEvent) + Send + Sync>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum SinkEvent {
    Response(core::realtime::StreamResponseHead),
    Chunk(Vec<u8>),
    Finished(Result<(), core::realtime::ConnectionFailure>),
}

impl ByteSink {
    pub(crate) fn new(deliver: impl Fn(SinkEvent) + Send + Sync + 'static) -> Arc<Self> {
        Arc::new(Self {
            deliver: Box::new(deliver),
        })
    }
}

#[uniffi::export]
impl ByteSink {
    /// Delivers the response status and headers.
    pub fn response(&self, status: u16, headers: Vec<HttpHeader>) {
        (self.deliver)(SinkEvent::Response(core::realtime::StreamResponseHead {
            status,
            headers,
        }));
    }

    /// Delivers body bytes as received.
    pub fn chunk(&self, bytes: Vec<u8>) {
        (self.deliver)(SinkEvent::Chunk(bytes));
    }

    /// Delivers stream completion or failure.
    pub fn finish(&self, failure: Option<ConnectionFailure>) {
        (self.deliver)(SinkEvent::Finished(
            failure.map_or(Ok(()), |f| Err(f.into())),
        ));
    }
}

/// How a WebSocket connection ended.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror socket termination causes")]
pub enum SocketEnd {
    Closed { code: u16, reason: String },
    HandshakeRejected { status: u16 },
    Failed { failure: ConnectionFailure },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum SocketEvent {
    Opened,
    Message(SocketMessage),
    Ended(core::realtime::SocketEnd),
}

/// Receives one WebSocket's lifecycle and inbound frame events.
#[derive(uniffi::Object)]
pub struct MessageSink {
    deliver: Box<dyn Fn(SocketEvent) + Send + Sync>,
}

impl MessageSink {
    pub(crate) fn new(deliver: impl Fn(SocketEvent) + Send + Sync + 'static) -> Arc<Self> {
        Arc::new(Self {
            deliver: Box::new(deliver),
        })
    }
}

#[uniffi::export]
impl MessageSink {
    /// Delivers the completed 101 handshake.
    pub fn opened(&self) {
        (self.deliver)(SocketEvent::Opened);
    }

    /// Delivers one inbound data frame.
    pub fn message(&self, message: SocketMessage) {
        (self.deliver)(SocketEvent::Message(message));
    }

    /// Delivers socket termination.
    pub fn ended(&self, end: SocketEnd) {
        (self.deliver)(SocketEvent::Ended(end.into()));
    }
}

impl From<ConnectionFailure> for core::realtime::ConnectionFailure {
    fn from(failure: ConnectionFailure) -> Self {
        use core::http::TransportError as Core;
        match failure {
            ConnectionFailure::Offline { message } => Self::Transport(Core::Offline { message }),
            ConnectionFailure::Timeout { message } => Self::Transport(Core::Timeout { message }),
            ConnectionFailure::Cancelled => Self::Transport(Core::Cancelled),
            ConnectionFailure::Tls { message } => Self::Transport(Core::Tls { message }),
            ConnectionFailure::Other { message } => Self::Transport(Core::Other { message }),
            ConnectionFailure::AuthenticationRequired { message } => {
                Self::AuthenticationRequired { message }
            }
        }
    }
}

impl From<SocketEnd> for core::realtime::SocketEnd {
    fn from(end: SocketEnd) -> Self {
        match end {
            SocketEnd::Closed { code, reason } => Self::Closed { code, reason },
            SocketEnd::HandshakeRejected { status } => Self::HandshakeRejected { status },
            SocketEnd::Failed { failure } => Self::Failed(failure.into()),
        }
    }
}

#[derive(Clone)]
pub(crate) struct ForeignHttp(pub(crate) Arc<dyn HttpTransport>);

impl core::http::HttpTransport for ForeignHttp {
    fn send(
        &self,
        request: HttpRequest,
    ) -> impl Future<Output = Result<HttpResponse, TransportError>> {
        let transport = Arc::clone(&self.0);
        async move { transport.send(request).await }
    }
}

#[derive(Clone)]
pub(crate) struct ForeignStore(pub(crate) Arc<dyn SecureStore>);

impl core::auth::SecureStore for ForeignStore {
    fn get(
        &self,
        key: SecureStoreKey,
    ) -> impl Future<Output = Result<Option<Vec<u8>>, SecureStoreError>> {
        let store = Arc::clone(&self.0);
        async move { store.get(key).await }
    }

    fn set(
        &self,
        key: SecureStoreKey,
        value: Vec<u8>,
    ) -> impl Future<Output = Result<(), SecureStoreError>> {
        let store = Arc::clone(&self.0);
        async move { store.set(key, value).await }
    }

    fn delete(&self, key: SecureStoreKey) -> impl Future<Output = Result<(), SecureStoreError>> {
        let store = Arc::clone(&self.0);
        async move { store.delete(key).await }
    }
}

#[derive(Clone)]
pub(crate) struct ForeignEntropy(pub(crate) Arc<dyn EntropySource>);

impl core::auth::EntropySource for ForeignEntropy {
    fn random_bytes(&self, len: usize) -> Result<Vec<u8>, core::auth::EntropyError> {
        let requested = u32::try_from(len).map_err(|_| core::auth::EntropyError::ShortRead {
            requested: len,
            received: 0,
        })?;
        let bytes = self
            .0
            .random_bytes(requested)
            .map_err(|error| match error {
                EntropyError::Unavailable { message } => {
                    core::auth::EntropyError::Unavailable { message }
                }
            })?;
        if bytes.len() == len {
            Ok(bytes)
        } else {
            Err(core::auth::EntropyError::ShortRead {
                requested: len,
                received: bytes.len(),
            })
        }
    }
}

impl ForeignEntropy {
    pub(crate) fn seed(&self) -> Result<u64, core::auth::EntropyError> {
        let bytes = core::auth::EntropySource::random_bytes(self, 8)?;
        let mut seed = [0_u8; 8];
        for (slot, byte) in seed.iter_mut().zip(bytes) {
            *slot = byte;
        }
        Ok(u64::from_le_bytes(seed))
    }
}

debug_name!(
    CoreTask,
    ByteSink,
    MessageSink,
    ForeignHttp,
    ForeignStore,
    ForeignEntropy
);
