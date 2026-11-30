//! Older history for an open session: the page above its rows, read through the REST client
//! and prepended by its `ConversationSync`.

use std::sync::Arc;

use omnigent_core::SessionError;
use omnigent_core::items::HistoryPage;
use omnigent_core::reconcile::OlderHistoryRequest;
use omnigent_core::sessions::OLDER_HISTORY_PAGE_LIMIT;

use crate::engine::{Engine, Msg};
use crate::errors::CoreError;
use crate::events::{CoreEvent, ErrorScope};
use crate::runtime::post;
use crate::stream_driver::DriverInstance;

/// One request or decoded page per open session, scoped to the current cursor and generation.
pub(crate) enum PageAhead {
    Fetching {
        request: OlderHistoryRequest,
        publish: bool,
    },
    Ready {
        request: OlderHistoryRequest,
        page: HistoryPage,
    },
}

/// Older-history messages for the engine.
pub(crate) enum HistoryMsg {
    /// Load the page above an open session's rows.
    Load(String),
    /// A read finished.
    Loaded {
        session_id: String,
        driver: DriverInstance,
        request: OlderHistoryRequest,
        result: Box<Result<HistoryPage, SessionError>>,
    },
}

impl Engine {
    pub(crate) fn history_message(&mut self, message: HistoryMsg) {
        match message {
            HistoryMsg::Load(session_id) => self.load_older(&session_id),
            HistoryMsg::Loaded {
                session_id,
                driver,
                request,
                result,
            } => {
                if self.is_current_driver(&session_id, driver) {
                    self.history_read_finished(&session_id, &request, *result);
                }
            }
        }
    }

    /// Starts reading the page above `session_id`'s rows, unless there is none or one is loading.
    fn load_older(&mut self, session_id: &str) {
        if self.read_older(session_id) {
            self.emit_paging(session_id);
        }
    }

    /// Pages containing only activity are consumed immediately. Otherwise, keep the next
    /// page decoded and offscreen until the viewport approaches it.
    pub(crate) fn prepare_older_history(&mut self, session_id: &str) {
        let empty = self
            .drivers
            .get(session_id)
            .is_some_and(|driver| driver.sync.transcript_row_count_raw() == 0);
        self.request_older(session_id, empty);
    }

    fn read_older(&mut self, session_id: &str) -> bool {
        self.request_older(session_id, true)
    }

    fn request_older(&mut self, session_id: &str, publish: bool) -> bool {
        if self.saved.offline.is_some() {
            return false;
        }
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return false;
        };
        let request = if publish {
            driver.sync.begin_older_history_raw()
        } else {
            driver.sync.next_older_history_raw()
        };
        let Some(request) = request else {
            return false;
        };
        let instance = driver.instance;
        match driver.history_ahead.take() {
            Some(PageAhead::Fetching {
                request: active, ..
            }) if active == request => {
                driver.history_ahead = Some(PageAhead::Fetching { request, publish });
                return publish;
            }
            Some(PageAhead::Ready {
                request: cached,
                page,
            }) if cached == request => {
                if publish {
                    // Keep the same loading/completion order even on a cache hit.
                    driver.history_ahead = Some(PageAhead::Fetching {
                        request: request.clone(),
                        publish,
                    });
                    post(
                        &self.sender(),
                        Msg::History(HistoryMsg::Loaded {
                            session_id: session_id.to_owned(),
                            driver: instance,
                            request,
                            result: Box::new(Ok(page)),
                        }),
                    );
                } else {
                    driver.history_ahead = Some(PageAhead::Ready { request, page });
                }
                return publish;
            }
            _ => {}
        }
        driver.history_ahead = Some(PageAhead::Fetching {
            request: request.clone(),
            publish,
        });
        let sessions = Arc::clone(&self.sessions);
        let tx = self.sender();
        let id = session_id.to_owned();
        self.host.spawn(async move {
            let result = sessions
                .history_page(&id, Some(&request.cursor), OLDER_HISTORY_PAGE_LIMIT)
                .await;
            post(
                &tx,
                Msg::History(HistoryMsg::Loaded {
                    session_id: id,
                    driver: instance,
                    request,
                    result: Box::new(result),
                }),
            );
        });
        true
    }

    fn history_read_finished(
        &mut self,
        session_id: &str,
        request: &OlderHistoryRequest,
        result: Result<HistoryPage, SessionError>,
    ) {
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        let Some(PageAhead::Fetching {
            request: active,
            publish,
        }) = &driver.history_ahead
        else {
            return;
        };
        if active != request {
            return;
        }
        let publish = *publish;
        driver.history_ahead = None;
        if publish {
            self.older_loaded(session_id, request, result);
        } else if driver.sync.next_older_history_raw().as_ref() == Some(request)
            && let Ok(page) = result
        {
            driver.history_ahead = Some(PageAhead::Ready {
                request: request.clone(),
                page,
            });
        }
    }

    fn older_loaded(
        &mut self,
        session_id: &str,
        request: &OlderHistoryRequest,
        result: Result<HistoryPage, SessionError>,
    ) {
        let Some(sync) = self
            .drivers
            .get(session_id)
            .map(|driver| Arc::clone(&driver.sync))
        else {
            return;
        };
        // A read that paging was restarted under is no longer waited for.
        let awaited = sync.history_paging_raw().is_loading;
        let shown_before = sync.transcript_row_count_raw();
        let applied = result.map_err(CoreError::from).and_then(|page| {
            sync.finish_older_history_raw(request, &page.items, page.next_cursor.as_deref())
        });
        match applied {
            Ok(applied) => {
                self.publish(session_id, applied);
                self.save_conversation(session_id);
                // A page of hidden items or activity rows gave the reader nothing to read: the
                // read goes on above it.
                let shows_nothing = sync.transcript_row_count_raw() == shown_before;
                if awaited && shows_nothing && self.read_older(session_id) {
                    return;
                }
                self.request_older(session_id, false);
            }
            Err(error) => {
                if sync.older_history_failed_raw(request) {
                    self.error(
                        ErrorScope::Session {
                            session_id: session_id.to_owned(),
                        },
                        error,
                    );
                }
            }
        }
        self.emit_paging(session_id);
    }

    /// Reports `session_id`'s history paging state when it changed since last reported.
    pub(crate) fn emit_paging(&mut self, session_id: &str) {
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        let paging = driver.sync.history_paging_raw();
        if driver.paging == Some(paging) {
            return;
        }
        driver.paging = Some(paging);
        self.emit(CoreEvent::HistoryPagingChanged {
            session_id: session_id.to_owned(),
            has_older: paging.has_older,
            is_loading: paging.is_loading,
        });
    }
}

#[cfg(test)]
#[path = "history_driver_tests.rs"]
mod tests;
