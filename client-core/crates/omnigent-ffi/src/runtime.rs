use std::collections::HashMap;
use std::fmt;
use std::future::Future;
use std::sync::Arc;

use futures::StreamExt;
use futures::channel::mpsc::{self, UnboundedSender};
use futures::future::{AbortHandle, Abortable};
use omnigent_core as core;
use omnigent_core::demo::DemoTransport;
use omnigent_core::realtime::{AttemptId, SocketMessage};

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
        let handle = open(MessageSink::new(move |ev| post(&sink_tx, on_event(ev))))?;
        let err_tx = tx.clone();
        let (outbox, mut queued) = mpsc::unbounded::<SocketMessage>();
        let writer = Arc::clone(&handle);
        self.spawn(async move {
            while let Some(msg) = queued.next().await {
                let sent = match msg {
                    SocketMessage::Text(text) => writer.send_text(text).await,
                    SocketMessage::Binary(bytes) => writer.send_binary(bytes).await,
                };
                if let Err(error) = sent {
                    post(&err_tx, on_send_err(error));
                    break;
                }
            }
        });
        Ok((handle, outbox))
    }
}

pub(crate) enum AttachMsg<I> {
    Input(I),
    Shutdown,
}

macro_rules! socket_callbacks {
    ($wrap:path, $In:path, $attempt:expr) => {{
        use $In as In;
        (
            move |ev| {
                $wrap(match ev {
                    $crate::host::SocketEvent::Opened => In::Opened { attempt: $attempt },
                    $crate::host::SocketEvent::Message(message) => In::Message {
                        attempt: $attempt,
                        message,
                    },
                    $crate::host::SocketEvent::Ended(end) => In::Ended {
                        attempt: $attempt,
                        end,
                    },
                })
            },
            move |error| {
                $wrap(In::SendFailed {
                    attempt: $attempt,
                    error,
                })
            },
        )
    }};
}
pub(crate) use socket_callbacks;

pub(crate) struct SocketIo {
    pub(crate) host: Host,
    sockets: HashMap<AttemptId, (Arc<dyn WebSocketHandle>, UnboundedSender<SocketMessage>)>,
    timers: HashMap<u64, AbortHandle>,
}

impl SocketIo {
    pub(crate) fn new(host: Host) -> Self {
        Self {
            host,
            sockets: HashMap::new(),
            timers: HashMap::new(),
        }
    }

    pub(crate) fn send(&self, attempt: AttemptId, message: SocketMessage) {
        if let Some((_, outbox)) = self.sockets.get(&attempt) {
            post(outbox, message);
        }
    }

    pub(crate) fn close(&mut self, attempt: AttemptId, code: u16, reason: String) {
        if let Some((handle, _)) = self.sockets.remove(&attempt) {
            handle.close(code, reason);
        }
    }

    pub(crate) fn ended(&mut self, attempt: AttemptId) {
        self.sockets.remove(&attempt);
    }

    pub(crate) fn schedule<M: Send + 'static>(
        &mut self,
        id: u64,
        delay_ms: u64,
        tx: &UnboundedSender<M>,
        msg: M,
    ) {
        self.timers
            .insert(id, self.host.post_after(delay_ms, tx, msg));
    }

    pub(crate) fn cancel_timer(&mut self, id: u64) {
        if let Some(timer) = self.timers.remove(&id) {
            timer.abort();
        }
    }

    pub(crate) fn fired(&mut self, id: u64) {
        self.timers.remove(&id);
    }

    pub(crate) fn clear_timers(&mut self) {
        abort_map(&mut self.timers);
    }

    pub(crate) fn open<M: Send + 'static>(
        &mut self,
        attempt: AttemptId,
        tx: &UnboundedSender<M>,
        on_event: impl Fn(SocketEvent) -> M + Send + Sync + 'static,
        open: impl FnOnce(
            Arc<MessageSink>,
        ) -> Result<Arc<dyn WebSocketHandle>, core::http::TransportError>,
        on_send_err: impl FnOnce(core::http::TransportError) -> M + Send + 'static,
    ) -> Result<(), core::http::TransportError> {
        let pair = self.host.open_socket(tx, on_event, open, on_send_err)?;
        self.sockets.insert(attempt, pair);
        Ok(())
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
        f.write_str(match self {
            Self::Foreign(_) => "CoreTransport::Foreign",
            Self::Demo(_) => "CoreTransport::Demo",
        })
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
