//! Read state in the engine (`omnigent_core::read_state`): every session summary feeds it, the
//! view marks the open session seen, and `UnreadChanged` reports the unread sessions.
//!
//! - **Opened:** `set_view` naming another session in a focused window marks it seen and clears
//!   an explicit unread.
//! - **Viewing:** focus returning, the app returning to the foreground, or new activity in the
//!   open session while the window is focused marks it seen (an explicit unread stays).
//! - The write goes to the server only when its rows report read state; a failed write is an
//!   `Error` event for the session (or the `mark_session_seen` result) and the device-local mark
//!   stays as the fallback.

use futures::channel::oneshot;
use omnigent_core::SessionError;
use omnigent_core::read_state::{ReadMark, SeenReason};
use omnigent_core::sessions::SessionSummary;

use crate::client::ClientCore;
use crate::engine::{Engine, Msg, View};
use crate::errors::CoreError;
use crate::events::{CoreEvent, ErrorScope};
use crate::message_cache::read_marks::MarkEdit;
use crate::runtime::post;

/// Where a mark's outcome goes: the `mark_session_seen` caller, or an `Error` event.
pub(crate) type ReadReply = Option<oneshot::Sender<Result<(), CoreError>>>;

/// A read-state input for the engine.
pub(crate) enum ReadMsg {
    /// Mark a session seen for a caller (`mark_session_seen`).
    MarkSeen {
        session_id: String,
        reply: oneshot::Sender<Result<(), CoreError>>,
    },
    /// Mark a session unread for a caller (`set_session_unread`).
    MarkUnread {
        session_id: String,
        reply: oneshot::Sender<Result<(), CoreError>>,
    },
    /// A write finished.
    Written {
        epoch: u64,
        mark: ReadMark,
        result: Result<(), SessionError>,
        reply: ReadReply,
    },
}

fn answer(reply: ReadReply, result: Result<(), CoreError>) {
    if let Some(reply) = reply {
        // A dropped receiver is a caller that stopped waiting; the mark is kept either way.
        if let Err(unheard) = reply.send(result) {
            drop(unheard);
        }
    }
}

impl Engine {
    pub(crate) fn read_message(&mut self, message: ReadMsg) {
        match message {
            ReadMsg::MarkSeen { session_id, reply } => {
                self.mark(&session_id, SeenReason::Opened, Some(reply));
            }
            ReadMsg::MarkUnread { session_id, reply } => {
                let mark = self.read.mark_unread(&session_id);
                self.write_mark(mark, Some(reply));
            }
            ReadMsg::Written {
                epoch,
                mark,
                result,
                reply,
            } => {
                if self.read_epoch == epoch && self.is_connected() {
                    self.read_written(&mark, result, reply);
                } else {
                    answer(reply, result.map_err(CoreError::from));
                }
            }
        }
    }

    /// The view changed: mark the newly viewed session, then update notifications.
    pub(crate) fn set_view(&mut self, view: View) {
        let previous = std::mem::replace(&mut self.attention.view, view);
        self.read_view_changed(&previous);
        self.observe_attention();
    }

    /// New or changed summaries.
    pub(crate) fn read_observe(&mut self, sessions: &[SessionSummary]) {
        self.observe_read_rows(sessions, true);
    }

    pub(crate) fn observe_read_rows(&mut self, sessions: &[SessionSummary], live: bool) {
        for session in sessions {
            if let Some(mark) = self.read.observe_row(session, live) {
                self.save_mark(MarkEdit::Confirm {
                    mark,
                    observed: true,
                });
            }
        }
        self.mark_viewed(SeenReason::Viewing);
        self.publish_unread();
    }

    /// Sessions that were deleted or lost access.
    pub(crate) fn read_removed(&mut self, ids: &[String]) {
        self.read.remove(ids);
        self.save_mark(MarkEdit::Remove(ids.to_vec()));
        self.publish_unread();
    }

    /// A new connection starts from the server's state.
    pub(crate) fn read_reset(&mut self) {
        self.read.clear();
        self.publish_unread();
    }

    pub(crate) fn restore_read_marks(&mut self) {
        if let Some((cache, scope)) = self.cached() {
            match cache.read_marks(&scope) {
                Ok(marks) => self.read.restore_marks(marks),
                Err(error) => self.error(ErrorScope::SessionList, error.into()),
            }
        }
    }

    fn save_mark(&self, edit: MarkEdit) {
        if (self.is_connected() || self.saved.early.is_some() || self.saved.offline.is_some())
            && let Some((cache, scope)) = self.cached()
        {
            cache.edit_marks(scope, edit, self.host.unix_ms());
        }
    }

    /// The view changed from `previous`.
    fn read_view_changed(&mut self, previous: &View) {
        let view = &self.attention.view;
        let Some(id) = view.active_session_id.clone().filter(|_| view.focused) else {
            return;
        };
        if previous.active_session_id.as_deref() != Some(id.as_str()) {
            self.mark(&id, SeenReason::Opened, None);
        } else if !previous.focused {
            self.mark(&id, SeenReason::Viewing, None);
        }
    }

    /// Marks the open session seen when its window is focused.
    pub(crate) fn mark_viewed(&mut self, reason: SeenReason) {
        let view = &self.attention.view;
        if let Some(id) = view.active_session_id.clone().filter(|_| view.focused) {
            self.mark(&id, reason, None);
        }
    }

    /// Marks `session_id` seen and writes it to the server.
    pub(crate) fn mark(&mut self, session_id: &str, reason: SeenReason, reply: ReadReply) {
        let now = i64::try_from(self.host.unix_ms() / 1_000).unwrap_or(i64::MAX);
        let mark = self.read.mark_seen(session_id, now, reason);
        self.write_mark(mark, reply);
    }

    /// Publishes a changed mark and writes it to the server when it keeps read state.
    fn write_mark(&mut self, mark: Option<ReadMark>, reply: ReadReply) {
        let Some(mark) = mark else {
            answer(reply, Ok(()));
            return;
        };
        if self.is_connected() && !self.read.server_tracks_reads() {
            self.read.mark_device_only(&mark);
        }
        if let Some(saved) = self.read.device_mark(&mark.session_id) {
            self.save_mark(MarkEdit::Set(mark.session_id.clone(), saved));
        }
        self.publish_unread();
        if !self.read.server_tracks_reads() || !self.is_connected() {
            answer(reply, Ok(()));
            return;
        }
        let sessions = std::sync::Arc::clone(&self.sessions);
        let tx = self.sender();
        let epoch = self.read_epoch;
        let account = sessions.connected_server().map(|server| server.scope);
        self.host.spawn(async move {
            let result = if account.is_some()
                && sessions
                    .connected_server()
                    .is_some_and(|server| Some(server.scope) == account)
            {
                sessions.put_read_state(&mark).await
            } else {
                Err(SessionError::NotConnected)
            };
            post(
                &tx,
                Msg::Read(ReadMsg::Written {
                    epoch,
                    mark,
                    result,
                    reply,
                }),
            );
        });
    }

    /// A read-state write finished.
    pub(crate) fn read_written(
        &mut self,
        mark: &ReadMark,
        result: Result<(), SessionError>,
        reply: ReadReply,
    ) {
        match result {
            Ok(()) => {
                self.read.mark_written(mark);
                self.save_mark(MarkEdit::Confirm {
                    mark: mark.clone(),
                    observed: false,
                });
                answer(reply, Ok(()));
            }
            Err(error) => {
                let error = CoreError::from(error);
                if reply.is_some() {
                    answer(reply, Err(error));
                } else {
                    self.error(
                        ErrorScope::Session {
                            session_id: mark.session_id.clone(),
                        },
                        error,
                    );
                }
            }
        }
    }

    /// Emits `UnreadChanged` and the badge when the unread sessions changed, and
    /// `MutedUnseenChanged` when the muted ones with unseen activity did.
    pub(crate) fn publish_unread(&mut self) {
        let unread = self.read.unread_ids();
        if unread != self.unread {
            self.unread.clone_from(&unread);
            self.emit(CoreEvent::UnreadChanged {
                session_ids: unread.into_iter().collect(),
            });
            self.publish_badge();
        }
        let muted_unseen = self.read.muted_unseen_ids();
        if muted_unseen != self.muted_unseen {
            self.muted_unseen.clone_from(&muted_unseen);
            self.emit(CoreEvent::MutedUnseenChanged {
                session_ids: muted_unseen.into_iter().collect(),
            });
        }
    }
}

#[uniffi::export]
impl ClientCore {
    /// Marks `session_id` seen now and clears an explicit unread, as opening it does. The view
    /// (`set_view`) already does this for the open session; call it for a session read
    /// elsewhere, for example from a notification. Succeeds without a request when nothing is
    /// unread or the server keeps no read state.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, `NotConnected`, `Unauthorized`, `Forbidden`,
    /// `Rejected` or `DeliveryUncertain` from `PUT /v1/sessions/{id}/read-state`. The mark is
    /// kept on this device either way.
    pub async fn mark_session_seen(&self, session_id: String) -> Result<(), CoreError> {
        let (reply, outcome) = oneshot::channel();
        self.post(Msg::Read(ReadMsg::MarkSeen { session_id, reply }));
        // The engine drops the reply only when it has shut down.
        outcome
            .await
            .map_err(|_| CoreError::from(SessionError::NotConnected))?
    }

    /// Marks `session_id` unread (the row menu's "Mark as unread") or read ("Mark as read",
    /// as [`Self::mark_session_seen`]). An unread mark stays while the session is open until it
    /// is opened again.
    ///
    /// # Errors
    ///
    /// As [`Self::mark_session_seen`]. The mark is kept on this device either way.
    pub async fn set_session_unread(
        &self,
        session_id: String,
        unread: bool,
    ) -> Result<(), CoreError> {
        if !unread {
            return self.mark_session_seen(session_id).await;
        }
        let (reply, outcome) = oneshot::channel();
        self.post(Msg::Read(ReadMsg::MarkUnread { session_id, reply }));
        // The engine drops the reply only when it has shut down.
        outcome
            .await
            .map_err(|_| CoreError::from(SessionError::NotConnected))?
    }
}
