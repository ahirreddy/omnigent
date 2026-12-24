use std::fmt;
use std::future::Future;
use std::sync::Arc;

use futures::StreamExt;
use futures::channel::mpsc::{self, UnboundedSender};
use futures::future::{AbortHandle, Abortable};
use omnigent_core as core;
use omnigent_core::demo::DemoTransport;
use omnigent_core::realtime::SocketMessage;

use crate::host::{Clock, CoreTask, ForeignHttp, Scheduler, WebSocketHandle};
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

    pub(crate) fn now_ms(&self) -> u64 {
        self.clock.monotonic_ms()
    }

    pub(crate) fn unix_ms(&self) -> u64 {
        self.clock.unix_time_ms()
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
