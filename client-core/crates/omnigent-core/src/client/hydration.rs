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
    /// Reads `request`'s session (`include_items=false`) and newest history page, and folds them into `sync`.
    ///
    /// # Errors
    /// The read errors, or [`SessionError::Sync`] when the history cannot be applied.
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
    /// The read errors, or [`SessionError::Sync`] when the page cannot be shown.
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
        t.ok(
            "/v1/sessions/conv_a/resources/environments/default/changes",
            r#"{"entries":[{"path":"App.swift","status":"modified"}]}"#,
        );
        t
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
        sync.published()
            .map_or(&[][..], |s| &s.rows)
            .iter()
            .map(|r| r.id.clone())
            .collect()
    }

    fn offline() -> Reply {
        Reply::Fail(TransportError::Offline {
            message: "lost".into(),
        })
    }

    #[test]
    fn hydration_parallel_read_and_failures() {
        let t = transport();
        let gate = t.gate("GET", SESS);
        let core = connected(t);
        let mut read = pin!(core.conversation_page("conv_a", 50));
        assert!(still_pending(read.as_mut()));
        let sent = core.transport().lines();
        assert_eq!(
            &sent[sent.len() - 2..],
            [format!("GET {SESS}"), format!("GET {ITEMS}")]
        );
        gate.open();
        assert_eq!(block_on(read).unwrap().items.len(), 1);

        let mut sync = open_sync(&core);
        assert!(core.is_live_session("conv_a"));
        assert!(
            block_on(core.refresh_changed_files(&mut sync, "default"))
                .unwrap()
                .revision
                > 0
        );

        let bad_role = transport();
        bad_role.ok(ITEMS, r#"{"data":[{"id":"m1","type":"message","role":"narrator","content":"Hi"}],"has_more":false}"#);
        let c1 = connected(bad_role);
        let mut s1 = ConversationSync::new("conv_a");
        let r1 = s1.open_stream();
        let err = block_on(c1.hydrate(&mut s1, &r1)).unwrap_err();
        assert!(matches!(
            err,
            SessionError::Sync(SyncError::Projection(ProjectionError::UnknownRole { .. }))
        ));
        assert!(!c1.is_live_session("conv_a"));

        let fail_t = transport();
        fail_t.respond(None, ITEMS, None, offline());
        let c2 = connected(fail_t);
        let mut s2 = ConversationSync::new("conv_a");
        let r2 = s2.open_stream();
        assert!(matches!(
            block_on(c2.hydrate(&mut s2, &r2)),
            Err(SessionError::Transport(_))
        ));
        assert!(!s2.hydration_failed(&r2));
    }

    #[test]
    fn hydration_older_paging_and_side_chat_cutoff() {
        let pt = transport();
        pt.ok(ITEMS, page(&[("m5", 0), ("m4", 0)], true));
        pt.respond(
            None,
            ITEMS,
            Some("m4"),
            Reply::json(200, page(&[("m3", 0), ("m2", 0)], true)),
        );
        let pc = connected(pt);
        let mut ps = open_sync(&pc);
        let older = ps.begin_older_history().unwrap();
        assert!(older.cursor == "m4" && ps.begin_older_history().is_none());
        let r = ps.request_hydration().unwrap();
        block_on(pc.hydrate(&mut ps, &r)).unwrap();
        block_on(pc.load_older_history(&mut ps, &older)).unwrap();
        assert_eq!(
            query_value(&pc.transport().taken().pop().unwrap(), "limit").as_deref(),
            Some("200")
        );
        assert_eq!(ids(&ps), ["m2", "m3", "m4", "m5"]);

        let stale = ps.begin_older_history().unwrap();
        pc.transport()
            .ok(ITEMS, page(&[("m9", 0), ("m8", 0)], true));
        let r = ps.request_hydration().unwrap();
        block_on(pc.hydrate(&mut ps, &r)).unwrap();
        let item = ConversationItem::from_json(
            br#"{"id":"m1","type":"message","role":"assistant","content":"m1"}"#,
        )
        .unwrap();
        assert_eq!(
            ps.finish_older_history(&stale, &[item], None)
                .unwrap()
                .changes
                .rows
                .len(),
            0
        );
        pc.transport().respond(None, ITEMS, Some("m8"), offline());
        let fail_req = ps.begin_older_history().unwrap();
        assert!(block_on(pc.load_older_history(&mut ps, &fail_req)).is_err());
        assert_eq!(
            ps.history_paging(),
            HistoryPaging {
                has_older: true,
                is_loading: false
            }
        );

        let side = RouteTransport::local();
        side.ok(SESS, r#"{"id":"conv_a","status":"idle","created_at":10,"permission_level":4,"harness":"claude-native","labels":{"omnigent.side_chat":"1"}}"#);
        side.ok(ITEMS, page(&[("m4", 13), ("m3", 12)], true));
        side.respond(
            None,
            ITEMS,
            Some("m3"),
            Reply::json(200, page(&[("m2", 11), ("m1", 5)], true)),
        );
        let sc = connected(side);
        let mut ss = open_sync(&sc);
        let so = ss.begin_older_history().unwrap();
        block_on(sc.load_older_history(&mut ss, &so)).unwrap();
        assert_eq!(ids(&ss), ["m2", "m3", "m4"]);
        assert!(!ss.history_paging().has_older);
    }
}
