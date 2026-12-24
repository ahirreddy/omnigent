//! The REST half of the hydration handoff: the history read a
//! [`ConversationSync`](crate::reconcile::ConversationSync) asks for, and changed-file results
//! folded into it.
//!
//! The stream driver opens the stream, takes the [`HydrationRequest`] from
//! [`ConversationSync::open_stream`] (or a later [`SyncUpdate::hydrate`]), and calls
//! [`ClientCore::hydrate`]. On success the session becomes the core's live session, so sends and
//! configuration changes are allowed; on failure the sync is told
//! ([`ConversationSync::hydration_failed`]) and the driver reconnects.

use super::events::ChangedFilesUpdate;
use super::sessions::{DEFAULT_PAGE_LIMIT, OLDER_HISTORY_PAGE_LIMIT};
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;
use crate::reconcile::{ConversationSync, HydrationRequest, OlderHistoryRequest, SyncUpdate};
use crate::reducer::{ChangedFile, ChangedFiles};

impl From<ChangedFilesUpdate> for ChangedFiles {
    fn from(update: ChangedFilesUpdate) -> Self {
        match update {
            ChangedFilesUpdate::Loaded(files) => Self::Loaded {
                entries: files
                    .into_iter()
                    .map(|file| ChangedFile {
                        path: file.path,
                        status: file.status,
                    })
                    .collect(),
            },
            ChangedFilesUpdate::Unavailable(message) => Self::Failed { message },
        }
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Reads `request`'s session (`include_items=false`) and newest history page, and folds them
    /// into `sync`. The session then becomes the live session.
    ///
    /// # Errors
    ///
    /// The read errors, or [`SessionError::Sync`] when the history cannot be applied.
    /// Either way `sync` has been told the read failed, and the session is not live.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn hydrate(
        &self,
        sync: &mut ConversationSync,
        request: &HydrationRequest,
    ) -> Result<SyncUpdate, SessionError> {
        let result = self.read_history(sync, request).await;
        if result.is_err() {
            sync.hydration_failed(request);
            let mut state = lock(&self.state);
            state.live_sessions.remove(&request.session_id);
        }
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn read_history(
        &self,
        sync: &mut ConversationSync,
        request: &HydrationRequest,
    ) -> Result<SyncUpdate, SessionError> {
        let page = self
            .conversation(&request.session_id, DEFAULT_PAGE_LIMIT)
            .await?;
        let update = sync.finish_hydration_page(
            request,
            &page.snapshot,
            &page.items,
            page.next_cursor.as_deref(),
        )?;
        lock(&self.state)
            .live_sessions
            .insert(request.session_id.clone());
        Ok(update)
    }

    /// Reads the page of history above what `sync` holds and prepends it.
    ///
    /// # Errors
    ///
    /// The read errors, or [`SessionError::Sync`] when the page cannot be shown. Either way
    /// `sync` stops loading and the reader can try again.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn load_older_history(
        &self,
        sync: &mut ConversationSync,
        request: &OlderHistoryRequest,
    ) -> Result<SyncUpdate, SessionError> {
        let result = match self
            .history_page(
                &request.session_id,
                Some(&request.cursor),
                OLDER_HISTORY_PAGE_LIMIT,
            )
            .await
        {
            Ok(page) => sync
                .finish_older_history(request, &page.items, page.next_cursor.as_deref())
                .map_err(SessionError::from),
            Err(error) => Err(error),
        };
        if result.is_err() {
            sync.older_history_failed(request);
        }
        result
    }

    /// [`ClientCore::invalidate_changed_files`] for the watched session, folded into `sync`.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn refresh_changed_files(
        &self,
        sync: &mut ConversationSync,
        environment_id: &str,
    ) -> Option<SyncUpdate> {
        let session_id = sync.session_id().to_owned();
        let update = self.load_changed_files(&session_id, environment_id).await;
        self.dispatch();
        update.map(|update| sync.set_changed_files(environment_id, update.into()))
    }
}

#[cfg(test)]
mod tests {
    use std::pin::pin;

    use futures::executor::block_on;
    use omnigent_protocol::{ConversationItem, FromWire};

    use super::*;
    use crate::client::test_support::{
        Reply, RouteTransport, connected, query_value, still_pending,
    };
    use crate::http::TransportError;
    use crate::reconcile::{HistoryPaging, SyncError};
    use crate::reducer::ProjectionError;

    const ITEMS: &str = "/v1/sessions/conv_a/items";
    const SESS: &str = "/v1/sessions/conv_a";

    fn transport() -> RouteTransport {
        let t = RouteTransport::local();
        t.ok(
            SESS,
            r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4}"#,
        );
        t.ok(ITEMS, r#"{"data":[{"id":"m1","type":"message","role":"assistant","content":"Ready"}],"has_more":false}"#);
        let ch = "/v1/sessions/conv_a/resources/environments/default/changes";
        t.ok(
            ch,
            r#"{"entries":[{"path":"App.swift","status":"modified"}]}"#,
        );
        t
    }

    fn offline() -> Reply {
        Reply::Fail(TransportError::Offline {
            message: "lost".into(),
        })
    }

    fn page(items: &[(&str, i64)], has_more: bool) -> String {
        let data: Vec<_> = items
            .iter()
            .map(|(id, ts)| {
                let ca = if *ts > 0 {
                    format!(r#","created_at":{ts}"#)
                } else {
                    String::new()
                };
                format!(
                    r#"{{"id":"{id}","type":"message","role":"assistant","content":"{id}"{ca}}}"#
                )
            })
            .collect();
        let last = items
            .last()
            .map_or(String::new(), |(id, _)| format!(r#","last_id":"{id}""#));
        format!(
            r#"{{"data":[{}],"has_more":{has_more}{last}}}"#,
            data.join(",")
        )
    }

    fn open_sync(core: &ClientCore<RouteTransport>) -> ConversationSync {
        let mut sync = ConversationSync::new("conv_a");
        let req = sync.open_stream();
        block_on(core.hydrate(&mut sync, &req)).unwrap();
        sync
    }

    fn ids(sync: &ConversationSync) -> Vec<String> {
        let rows = sync
            .published()
            .map(|s| s.rows.as_slice())
            .unwrap_or_default();
        rows.iter().map(|r| r.id.clone()).collect()
    }

    #[test]
    fn concurrent_hydration_and_failure_paths() {
        let t = transport();
        let gate = t.gate("GET", SESS);
        let core = connected(t);
        let mut read = pin!(core.conversation_page("conv_a", 50));
        assert!(still_pending(read.as_mut()));
        let sent = core.transport().lines();
        let tail = &[format!("GET {SESS}"), format!("GET {ITEMS}")][..];
        assert_eq!(sent.get(sent.len().saturating_sub(2)..), Some(tail));
        gate.open();
        assert_eq!(block_on(read).unwrap().items.len(), 1);

        let mut sync = open_sync(&core);
        assert!(core.is_live_session("conv_a") && sync.reducer().is_some());
        let cf = block_on(core.refresh_changed_files(&mut sync, "default")).unwrap();
        assert!(cf.revision > 0);
        assert_eq!(core.transport().writes(), []);

        let fail = |tr| {
            let c = connected(tr);
            let mut s = ConversationSync::new("conv_a");
            let r = s.open_stream();
            let err = block_on(c.hydrate(&mut s, &r)).unwrap_err();
            (c, s, r, err)
        };
        let bad = transport();
        bad.ok(ITEMS, r#"{"data":[{"id":"m1","type":"message","role":"narrator","content":"Hi"}],"has_more":false}"#);
        let (bc, _, _, berr) = fail(bad);
        assert!(matches!(
            berr,
            SessionError::Sync(SyncError::Projection(ProjectionError::UnknownRole { .. }))
        ));
        assert!(!bc.is_live_session("conv_a"));

        let off = transport();
        off.respond(None, ITEMS, None, offline());
        let (_, mut os, or, oerr) = fail(off);
        assert!(matches!(oerr, SessionError::Transport(_)));
        assert!(!os.hydration_failed(&or));
    }

    #[test]
    fn older_history_paging_restarts_and_side_chat() {
        let t = transport();
        t.ok(ITEMS, page(&[("m5", 0), ("m4", 0)], true));
        let p2 = Reply::json(200, page(&[("m3", 0), ("m2", 0)], true));
        t.respond(None, ITEMS, Some("m4"), p2);
        let core = connected(t);
        let mut sync = open_sync(&core);
        let rehydrate = |s: &mut ConversationSync| {
            let r = s.request_hydration().unwrap();
            block_on(core.hydrate(s, &r)).unwrap();
        };
        let older = sync.begin_older_history().unwrap();
        assert_eq!(older.cursor, "m4");
        assert_eq!(sync.begin_older_history(), None);
        rehydrate(&mut sync);
        block_on(core.load_older_history(&mut sync, &older)).unwrap();
        let last_req = core.transport().taken().pop().unwrap();
        assert_eq!(query_value(&last_req, "limit").as_deref(), Some("200"));
        assert_eq!(ids(&sync), ["m2", "m3", "m4", "m5"]);

        let stale = sync.begin_older_history().unwrap();
        core.transport()
            .ok(ITEMS, page(&[("m9", 0), ("m8", 0)], true));
        rehydrate(&mut sync);
        assert_eq!(ids(&sync), ["m8", "m9"]);
        let raw = br#"{"id":"m1","type":"message","role":"assistant","content":"m1"}"#;
        let item = ConversationItem::from_json(raw).unwrap();
        let upd = sync.finish_older_history(&stale, &[item], None).unwrap();
        assert_eq!(upd.changes.rows, []);
        core.transport().respond(None, ITEMS, Some("m8"), offline());
        let fail_req = sync.begin_older_history().unwrap();
        assert!(block_on(core.load_older_history(&mut sync, &fail_req)).is_err());
        let paging = HistoryPaging {
            has_older: true,
            is_loading: false,
        };
        assert_eq!(sync.history_paging(), paging);

        let side = RouteTransport::local();
        side.ok(SESS, r#"{"id":"conv_a","status":"idle","created_at":10,"permission_level":4,"harness":"claude-native","labels":{"omnigent.side_chat":"1"}}"#);
        side.ok(ITEMS, page(&[("m4", 13), ("m3", 12)], true));
        let prev_p = Reply::json(200, page(&[("m2", 11), ("m1", 5)], true));
        side.respond(None, ITEMS, Some("m3"), prev_p);
        let sc = connected(side);
        let mut ss = open_sync(&sc);
        let so = ss.begin_older_history().unwrap();
        block_on(sc.load_older_history(&mut ss, &so)).unwrap();
        assert_eq!(ids(&ss), ["m2", "m3", "m4"]);
        assert!(!ss.history_paging().has_older);
    }
}
