use std::collections::HashMap;
use std::fmt;
use std::future::Future;
use std::sync::Arc;

use futures::StreamExt;
use futures::channel::mpsc::{self, UnboundedSender};
use futures::future::{AbortHandle, Abortable};
use omnigent_core as core;
use omnigent_core::demo::DemoTransport;
use omnigent_core::realtime::SocketMessage;

use crate::host::{
    Clock, CoreTask, ForeignHttp, MessageSink, Scheduler, SocketEvent, WebSocketHandle,
};
use crate::macros::debug_name;

#[derive(Clone)]
pub(crate) struct Host {
    pub(crate) clock: Arc<dyn Clock>,
    pub(crate) scheduler: Arc<dyn Scheduler>,
}

debug_name!(Host);

impl Host {
    pub(crate) fn spawn(&self, future: impl Future<Output = ()> + Send + 'static) {
        self.scheduler.spawn(CoreTask::new(future));
    }

    pub(crate) fn after(&self, delay_ms: u64, fire: impl FnOnce() + Send + 'static) -> AbortHandle {
        let (handle, registration) = AbortHandle::new_pair();
        let scheduler = Arc::clone(&self.scheduler);
        self.spawn(async move {
            let timer = Abortable::new(
                async move {
                    scheduler.sleep(delay_ms).await;
                    fire();
                },
                registration,
            );
            timer.await.unwrap_or(());
        });
        handle
    }

    pub(crate) fn post_after<M: Send + 'static>(
        &self,
        delay_ms: u64,
        tx: &UnboundedSender<M>,
        msg: M,
    ) -> AbortHandle {
        let tx = tx.clone();
        self.after(delay_ms, move || post(&tx, msg))
    }

    pub(crate) fn now_ms(&self) -> u64 {
        self.clock.monotonic_ms()
    }

    pub(crate) fn unix_ms(&self) -> u64 {
        self.clock.unix_time_ms()
    }

    pub(crate) fn open_socket<M: Send + 'static>(
        &self,
        tx: &UnboundedSender<M>,
        on_event: impl Fn(SocketEvent) -> M + Send + Sync + 'static,
        open: impl FnOnce(
            Arc<MessageSink>,
        ) -> Result<Arc<dyn WebSocketHandle>, core::http::TransportError>,
        on_send_err: impl FnOnce(core::http::TransportError) -> M + Send + 'static,
    ) -> Result<
        (Arc<dyn WebSocketHandle>, UnboundedSender<SocketMessage>),
        core::http::TransportError,
    > {
        let sink_tx = tx.clone();
        let handle = open(MessageSink::new(move |event| {
            post(&sink_tx, on_event(event));
        }))?;
        let err_tx = tx.clone();
        let outbox = self.spawn_socket_writer(Arc::clone(&handle), move |error| {
            post(&err_tx, on_send_err(error));
        });
        Ok((handle, outbox))
    }

    pub(crate) fn spawn_socket_writer(
        &self,
        handle: Arc<dyn WebSocketHandle>,
        on_error: impl FnOnce(core::http::TransportError) + Send + 'static,
    ) -> UnboundedSender<SocketMessage> {
        let (outbox, mut queued) = mpsc::unbounded::<SocketMessage>();
        self.spawn(async move {
            while let Some(message) = queued.next().await {
                let sent = match message {
                    SocketMessage::Text(text) => handle.send_text(text).await,
                    SocketMessage::Binary(bytes) => handle.send_binary(bytes).await,
                };
                if let Err(error) = sent {
                    on_error(error);
                    break;
                }
            }
        });
        outbox
    }
}

pub(crate) fn abort_opt(slot: &mut Option<AbortHandle>) {
    if let Some(timer) = slot.take() {
        timer.abort();
    }
}

pub(crate) fn abort_map<K>(map: &mut HashMap<K, AbortHandle>) {
    for timer in map.values() {
        timer.abort();
    }
    map.clear();
}

pub(crate) fn post<T>(sender: &UnboundedSender<T>, message: T) {
    if let Err(error) = sender.unbounded_send(message) {
        drop(error.into_inner());
    }
}

#[derive(Clone)]
pub(crate) enum CoreTransport {
    Foreign(ForeignHttp),
    Demo(Arc<DemoTransport>),
}

impl fmt::Debug for CoreTransport {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Foreign(_) => f.write_str("CoreTransport::Foreign"),
            Self::Demo(_) => f.write_str("CoreTransport::Demo"),
        }
    }
}

impl core::http::HttpTransport for CoreTransport {
    fn send(
        &self,
        request: core::http::HttpRequest,
    ) -> impl Future<Output = Result<core::http::HttpResponse, core::http::TransportError>> {
        let transport = self.clone();
        async move {
            match transport {
                Self::Foreign(http) => core::http::HttpTransport::send(&http, request).await,
                Self::Demo(demo) => core::http::HttpTransport::send(&*demo, request).await,
            }
        }
    }
}

pub(crate) type Sessions = core::ClientCore<CoreTransport>;
