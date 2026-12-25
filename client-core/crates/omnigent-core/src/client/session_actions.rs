use serde_json::json;

use super::requests::{refused_write, validate_identifier};
use super::{ClientEvent, SessionError, State, lock};
use crate::auth::pkce::percent_encode;

client_methods! {
    pub async fn stop_session(&self, session_id: &str) -> () =>
        dispatch!(self, self.post_session_event(session_id, "stop_session").await).map(drop);
    pub async fn delete_session(&self, session_id: &str) -> () =>
        self.delete_session_with_branch(session_id, false).await;
    pub dispatched delete_session_with_branch(&self, session_id: &str, delete_branch: bool) -> () => {
        validate_identifier(session_id)?;
        let cached = self.cached_summary(session_id);
        if cached.as_ref().is_some_and(|s| !s.can_archive()) { return Err(SessionError::ReadOnly); }
        let family = cached.as_ref().and_then(|s| s.family.as_ref()).map(|f| f.id.clone());
        let hidden = self.hide_row(session_id)?;
        if cached.is_some_and(|s| s.is_stoppable()) {
            let path = format!("/v1/sessions/{session_id}/events");
            let body = json!({"type": "stop_session", "data": {}});
            // Best effort so a wedged or stopped runner does not block the delete.
            drop(self.write(self.prepare("POST", &path, &[], Some(&body))?).await);
        }
        let query: Vec<_> = delete_branch.then(|| ("delete_branch", "true".to_owned())).into_iter().collect();
        self.remove_hidden(hidden, &format!("/v1/sessions/{session_id}"), &query).await.map_err(refused_write(session_id))?;
        if let Some(family_id) = family { self.refresh_family(&family_id, session_id).await; }
        Ok(())
    };
    pub dispatched leave_session(&self, session_id: &str) -> () => {
        validate_identifier(session_id)?;
        let user_id = lock(&self.state).connected.as_ref().map(|s| s.user_id.clone()).ok_or(SessionError::NotConnected)?;
        let path = format!("/v1/sessions/{session_id}/permissions/{}", percent_encode(&user_id));
        let hidden = self.hide_row(session_id)?;
        self.remove_hidden(hidden, &path, &[]).await
    };
    pub(super) fn forget(&self, session_id: &str) => lock(&self.state).forget_session(session_id);
}

impl_fns! {
    State {
        pub(super) fn forget_session(&mut self, session_id: &str) => {
            self.remove_summary(session_id);
            self.live_sessions.remove(session_id);
            self.events.push(ClientEvent::SessionsRemoved { ids: vec![session_id.to_owned()] });
            self.events.push(ClientEvent::InventoryInvalidated);
        };
    }
}

#[cfg(test)]
#[path = "session_actions_tests.rs"]
mod tests;
