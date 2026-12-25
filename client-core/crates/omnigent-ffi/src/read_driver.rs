//! Read-state tracking, unread/muted badge emission, and server read-mark writes.

use futures::channel::oneshot;
use omnigent_core::SessionError;
use omnigent_core::read_state::{ReadMark, SeenReason};
use omnigent_core::sessions::SessionSummary;

use crate::client::ClientCore;
use crate::engine::{Engine, Msg, View};
use crate::errors::CoreError;
use crate::events::{CoreEvent, ErrorScope};
use crate::macros::session_methods;
use crate::message_cache::MarkEdit;
use crate::runtime::post;

pub(crate) type ReadReply = Option<oneshot::Sender<Result<(), CoreError>>>;

pub(crate) enum ReadMsg {
    MarkSeen(String, oneshot::Sender<Result<(), CoreError>>),
    MarkUnread(String, oneshot::Sender<Result<(), CoreError>>),
    Written(u64, ReadMark, Result<(), SessionError>, ReadReply),
}

fn answer(reply: ReadReply, result: Result<(), CoreError>) {
    if let Some(reply) = reply
        && let Err(unheard) = reply.send(result)
    {
        drop(unheard);
    }
}

impl Engine {
    fn active_focused(&self) -> Option<String> {
        self.attention
            .view
            .active_session_id
            .clone()
            .filter(|_| self.attention.view.focused)
    }

    pub(crate) fn read_message(&mut self, message: ReadMsg) {
        match message {
            ReadMsg::MarkSeen(id, reply) => self.mark(&id, SeenReason::Opened, Some(reply)),
            ReadMsg::MarkUnread(id, reply) => {
                let mark = self.read.mark_unread(&id);
                self.write_mark(mark, Some(reply));
            }
            ReadMsg::Written(epoch, mark, result, reply) => {
                if self.read_epoch == epoch && self.is_connected() {
                    self.read_written(&mark, result, reply);
                } else {
                    answer(reply, result.map_err(CoreError::from));
                }
            }
        }
    }

    pub(crate) fn set_view(&mut self, view: View) {
        let previous = std::mem::replace(&mut self.attention.view, view);
        if let Some(id) = self.active_focused() {
            if previous.active_session_id.as_deref() != Some(id.as_str()) {
                self.mark(&id, SeenReason::Opened, None);
            } else if !previous.focused {
                self.mark(&id, SeenReason::Viewing, None);
            }
        }
        self.observe_attention();
    }

    pub(crate) fn read_observe(&mut self, sessions: &[SessionSummary]) {
        self.observe_read_rows(sessions, true);
    }

    pub(crate) fn observe_read_rows(&mut self, sessions: &[SessionSummary], live: bool) {
        for session in sessions {
            if let Some(mark) = self.read.observe_row(session, live) {
                self.save_mark(MarkEdit::Confirm(mark, true));
            }
        }
        self.mark_viewed(SeenReason::Viewing);
        self.publish_unread();
    }

    pub(crate) fn read_removed(&mut self, ids: &[String]) {
        self.read.remove(ids);
        self.save_mark(MarkEdit::Remove(ids.to_vec()));
        self.publish_unread();
    }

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

    pub(crate) fn mark_viewed(&mut self, reason: SeenReason) {
        if let Some(id) = self.active_focused() {
            self.mark(&id, reason, None);
        }
    }

    fn mark(&mut self, session_id: &str, reason: SeenReason, reply: ReadReply) {
        let now = i64::try_from(self.host.unix_ms() / 1_000).unwrap_or(i64::MAX);
        let mark = self.read.mark_seen(session_id, now, reason);
        self.write_mark(mark, reply);
    }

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
        let (sessions, tx, epoch) = (
            std::sync::Arc::clone(&self.sessions),
            self.sender(),
            self.read_epoch,
        );
        let account = sessions.connected_server().map(|s| s.scope);
        self.host.spawn(async move {
            let same = account.is_some()
                && sessions
                    .connected_server()
                    .is_some_and(|s| Some(s.scope) == account);
            let result = if same {
                sessions.put_read_state(&mark).await
            } else {
                Err(SessionError::NotConnected)
            };
            post(&tx, Msg::Read(ReadMsg::Written(epoch, mark, result, reply)));
        });
    }

    fn read_written(
        &mut self,
        mark: &ReadMark,
        result: Result<(), SessionError>,
        reply: ReadReply,
    ) {
        match result {
            Ok(()) => {
                self.read.mark_written(mark);
                self.save_mark(MarkEdit::Confirm(mark.clone(), false));
                answer(reply, Ok(()));
            }
            Err(error) => {
                let error = CoreError::from(error);
                if reply.is_some() {
                    answer(reply, Err(error));
                } else {
                    self.session_error(&mark.session_id, error);
                }
            }
        }
    }

    pub(crate) fn publish_unread(&mut self) {
        let unread = self.read.unread_ids();
        if unread != self.unread {
            self.unread.clone_from(&unread);
            self.emit(CoreEvent::UnreadChanged {
                session_ids: unread.into_iter().collect(),
            });
            self.publish_badge();
        }
        let muted = self.read.muted_unseen_ids();
        if muted != self.muted_unseen {
            self.muted_unseen.clone_from(&muted);
            self.emit(CoreEvent::MutedUnseenChanged {
                session_ids: muted.into_iter().collect(),
            });
        }
    }
}

impl ClientCore {
    async fn send_read_mark(
        &self,
        make: impl FnOnce(oneshot::Sender<Result<(), CoreError>>) -> ReadMsg,
    ) -> Result<(), CoreError> {
        let (reply, outcome) = oneshot::channel();
        self.post(Msg::Read(make(reply)));
        outcome
            .await
            .map_err(|_| CoreError::from(SessionError::NotConnected))?
    }
}

session_methods! {
    async fn mark_session_seen(session_id: String) -> () => raw |this|
        this.send_read_mark(|r| ReadMsg::MarkSeen(session_id, r)).await;
    async fn set_session_unread(session_id: String, unread: bool) -> () => raw |this| {
        if !unread {
            return this.mark_session_seen(session_id).await;
        }
        this.send_read_mark(|r| ReadMsg::MarkUnread(session_id, r)).await
    };
}
