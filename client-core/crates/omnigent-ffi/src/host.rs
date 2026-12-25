//! Host traits implemented in Swift and callback sinks owned by Rust.

use std::future::Future;
use std::pin::Pin;
use std::sync::{Arc, Mutex};

use omnigent_core as core;
pub use omnigent_core::auth::{SecureStoreError, SecureStoreKey};
pub use omnigent_core::http::{HttpHeader, HttpRequest, HttpResponse, TransportError};
pub use omnigent_core::realtime::SocketMessage;

use crate::macros::{debug_name, enum_from, export_impl, ffi_enums};

#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait HttpTransport: Send + Sync {
    async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError>;
}

ffi_enums! {
    pub enum ConnectionFailure {
        Offline { message: String }, Timeout { message: String }, Cancelled,
        Tls { message: String }, Other { message: String }, AuthenticationRequired { message: String },
    }
    pub enum SocketEnd {
        Closed { code: u16, reason: String }, HandshakeRejected { status: u16 },
        Failed { failure: ConnectionFailure },
    }
}

#[uniffi::export(with_foreign)]
pub trait EventStreamTransport: Send + Sync {
    fn open_stream(
        &self,
        request: HttpRequest,
        sink: Arc<ByteSink>,
    ) -> Result<Arc<dyn StreamHandle>, TransportError>;
}

#[uniffi::export(with_foreign)]
pub trait StreamHandle: Send + Sync {
    fn cancel(&self);
}

#[uniffi::export(with_foreign)]
pub trait WebSocketTransport: Send + Sync {
    fn open_socket(
        &self,
        request: HttpRequest,
        sink: Arc<MessageSink>,
    ) -> Result<Arc<dyn WebSocketHandle>, TransportError>;
}

#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait WebSocketHandle: Send + Sync {
    async fn send_text(&self, text: String) -> Result<(), TransportError>;
    async fn send_binary(&self, bytes: Vec<u8>) -> Result<(), TransportError>;
    fn close(&self, code: u16, reason: String);
}

#[uniffi::export(with_foreign)]
pub trait Clock: Send + Sync {
    fn monotonic_ms(&self) -> u64;
    fn unix_time_ms(&self) -> u64;
}

#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait Scheduler: Send + Sync {
    async fn sleep(&self, delay_ms: u64);
    fn spawn(&self, task: Arc<CoreTask>);
}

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

export_impl! { CoreTask {
    async fn run() -> () => |this| {
        let future = crate::engine::lock(&this.future).take();
        if let Some(future) = future { future.await; }
    };
} }

#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait SecureStore: Send + Sync {
    async fn get(&self, key: SecureStoreKey) -> Result<Option<Vec<u8>>, SecureStoreError>;
    async fn set(&self, key: SecureStoreKey, value: Vec<u8>) -> Result<(), SecureStoreError>;
    async fn delete(&self, key: SecureStoreKey) -> Result<(), SecureStoreError>;
}

macro_rules! callback_error {
    ($( pub enum $Name:ident { #[error($fmt:literal)] $V:ident, $prefix:literal } )+) => {
        $(
            #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
            pub enum $Name { #[error($fmt)] $V { message: String } }
            impl From<uniffi::UnexpectedUniFFICallbackError> for $Name {
                fn from(e: uniffi::UnexpectedUniFFICallbackError) -> Self {
                    let (prefix, reason) = ($prefix, e.reason);
                    Self::$V { message: format!("{prefix}: {reason}") }
                }
            }
        )+
    };
}

callback_error! {
    pub enum EntropyError { #[error("random bytes unavailable: {message}")] Unavailable, "unexpected entropy error" }
    pub enum SettingsStorageError { #[error("{message}")] Failed, "unexpected settings storage error" }
}

#[uniffi::export(with_foreign)]
pub trait EntropySource: Send + Sync {
    fn random_bytes(&self, len: u32) -> Result<Vec<u8>, EntropyError>;
}

#[uniffi::export(with_foreign)]
pub trait SettingsStorage: Send + Sync {
    fn get(&self, key: String) -> Result<Option<String>, SettingsStorageError>;
    fn set(&self, key: String, value: Option<String>) -> Result<(), SettingsStorageError>;
}

#[uniffi::export(with_foreign)]
pub trait ManagedPreferenceSource: Send + Sync {
    fn value(&self, key: String, domain: String) -> Option<String>;
    fn is_forced(&self, key: String, domain: String) -> bool;
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum SinkEvent {
    Response(core::realtime::StreamResponseHead),
    Chunk(Vec<u8>),
    Finished(Result<(), core::realtime::ConnectionFailure>),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum SocketEvent {
    Opened,
    Message(SocketMessage),
    Ended(core::realtime::SocketEnd),
}

macro_rules! callback_sink {
    ($( pub struct $Name:ident($Ev:ty); )+) => {
        $(
            #[derive(uniffi::Object)]
            pub struct $Name { deliver: Box<dyn Fn($Ev) + Send + Sync> }
            impl $Name {
                pub(crate) fn new(deliver: impl Fn($Ev) + Send + Sync + 'static) -> Arc<Self> {
                    Arc::new(Self { deliver: Box::new(deliver) })
                }
            }
        )+
    };
}

callback_sink! {
    pub struct ByteSink(SinkEvent);
    pub struct MessageSink(SocketEvent);
}

export_impl! { ByteSink {
    fn response(status: u16, headers: Vec<HttpHeader>) -> () => |this|
        (this.deliver)(SinkEvent::Response(core::realtime::StreamResponseHead { status, headers }));
    fn chunk(bytes: Vec<u8>) -> () => |this| (this.deliver)(SinkEvent::Chunk(bytes));
    fn finish(failure: Option<ConnectionFailure>) -> () => |this|
        (this.deliver)(SinkEvent::Finished(failure.map_or(Ok(()), |f| Err(f.into()))));
} }

export_impl! { MessageSink {
    fn opened() -> () => |this| (this.deliver)(SocketEvent::Opened);
    fn message(message: SocketMessage) -> () => |this| (this.deliver)(SocketEvent::Message(message));
    fn ended(end: SocketEnd) -> () => |this| (this.deliver)(SocketEvent::Ended(end.into()));
} }

enum_from! {
    ConnectionFailure => core::realtime::ConnectionFailure {
        S::Offline { message } => Self::Transport(TransportError::Offline { message }),
        S::Timeout { message } => Self::Transport(TransportError::Timeout { message }),
        S::Cancelled => Self::Transport(TransportError::Cancelled),
        S::Tls { message } => Self::Transport(TransportError::Tls { message }),
        S::Other { message } => Self::Transport(TransportError::Other { message }),
        S::AuthenticationRequired { message } => Self::AuthenticationRequired { message },
    };
    SocketEnd => core::realtime::SocketEnd {
        S::Closed { code, reason } => Self::Closed { code, reason },
        S::HandshakeRejected { status } => Self::HandshakeRejected { status },
        S::Failed { failure } => Self::Failed(failure.into()),
    };
}

macro_rules! foreign_async {
    ($( $Wrap:ident($Dyn:ident) : $Trait:path {
        $( fn $m:ident($($a:ident : $t:ty),*) -> $r:ty; )+
    } )+) => {
        $(
            #[derive(Clone)]
            pub(crate) struct $Wrap(pub(crate) Arc<dyn $Dyn>);
            impl $Trait for $Wrap {
                $( fn $m(&self, $($a: $t),*) -> impl Future<Output = $r> {
                    let inner = Arc::clone(&self.0);
                    async move { inner.$m($($a),*).await }
                } )+
            }
        )+
    };
}

foreign_async! {
    ForeignHttp(HttpTransport): core::http::HttpTransport {
        fn send(request: HttpRequest) -> Result<HttpResponse, TransportError>;
    }
    ForeignStore(SecureStore): core::auth::SecureStore {
        fn get(key: SecureStoreKey) -> Result<Option<Vec<u8>>, SecureStoreError>;
        fn set(key: SecureStoreKey, value: Vec<u8>) -> Result<(), SecureStoreError>;
        fn delete(key: SecureStoreKey) -> Result<(), SecureStoreError>;
    }
}

#[derive(Clone)]
pub(crate) struct ForeignEntropy(pub(crate) Arc<dyn EntropySource>);
impl core::auth::EntropySource for ForeignEntropy {
    fn random_bytes(&self, len: usize) -> Result<Vec<u8>, core::auth::EntropyError> {
        let req = u32::try_from(len).map_err(|_| core::auth::EntropyError::ShortRead {
            requested: len,
            received: 0,
        })?;
        let bytes = self.0.random_bytes(req).map_err(|e| match e {
            EntropyError::Unavailable { message } => {
                core::auth::EntropyError::Unavailable { message }
            }
        })?;
        let received = bytes.len();
        (received == len)
            .then_some(bytes)
            .ok_or(core::auth::EntropyError::ShortRead {
                requested: len,
                received,
            })
    }
}

impl ForeignEntropy {
    pub(crate) fn seed(&self) -> Result<u64, core::auth::EntropyError> {
        let bytes = core::auth::EntropySource::random_bytes(self, 8)?;
        let seed: [u8; 8] =
            bytes
                .try_into()
                .map_err(|v: Vec<u8>| core::auth::EntropyError::ShortRead {
                    requested: 8,
                    received: v.len(),
                })?;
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
