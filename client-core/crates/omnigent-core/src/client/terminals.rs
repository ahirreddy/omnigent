//! Terminal REST calls and the attach upgrade on [`ClientCore`]'s connection.
//!
//! The requests come from [`TerminalEndpoint`]; the connection adds its bearer and Databricks
//! org header. The session client's rules hold: nothing is sent while disconnected, a result
//! that arrives after the connection ended is [`TerminalError::NotConnected`], a `401` ends the
//! connection, and redirects are never followed.

use std::collections::BTreeSet;

use url::Url;

use super::{ClientCore, lock};
use crate::auth::endpoint::DATABRICKS_ORG_HEADER;
use crate::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use crate::terminal::{
    AttachOptions, CreateTerminal, DeleteOutcome, ListTerminals, ShellActivity, TerminalEndpoint,
    TerminalError, TerminalResource, delete_response, list_response, resource_response,
    shell_activity_response,
};

/// Credential headers a terminal request carries; `Cookie` is the admin view's.
const CREDENTIAL_HEADERS: [&str; 3] = ["Authorization", DATABRICKS_ORG_HEADER, "Cookie"];

/// A request built with the connection's credentials, the epoch it belongs to, and how it was
/// addressed on a host-sharded server.
pub(super) type Credentialed = (HttpRequest, u64, Option<super::routing::Addressing>);

pub(super) const fn invalid_request(detail: String) -> TerminalError {
    TerminalError::InvalidRequest { detail }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Builds a request against the connected server's root URL with the connection's
    /// credential headers, and the connection epoch it belongs to. Shared by the terminal and
    /// remote browser calls.
    pub(super) fn credentialed_request<E>(
        &self,
        build: impl FnOnce(Url) -> Result<HttpRequest, E>,
        not_connected: E,
        invalid: impl Fn(String) -> E,
    ) -> Result<Credentialed, E> {
        let state = lock(&self.state);
        let Some(connection) = state
            .connection
            .as_ref()
            .filter(|connection| connection.is_connected())
        else {
            return Err(not_connected);
        };
        let server = connection.endpoint();
        let root = Url::parse(&format!("{}{}", server.origin(), server.mount()))
            .map_err(|error| invalid(format!("the server URL cannot be parsed: {error}")))?;
        let mut request = build(root)?;
        let credentials = connection
            .request("GET", "/v1/info", &[], "application/json")
            .map_err(|error| invalid(error.to_string()))?;
        request.headers.extend(
            credentials
                .headers
                .into_iter()
                .filter(|header| CREDENTIAL_HEADERS.contains(&header.name.as_str())),
        );
        let addressing = super::requests::address_built_request(&state, &mut request);
        Ok((request, state.epoch, addressing))
    }

    /// Whether a result that arrived for `epoch` still belongs to the live connection.
    pub(super) fn is_current_epoch(&self, epoch: u64) -> bool {
        let state = lock(&self.state);
        state.epoch == epoch && state.is_connected()
    }

    /// Builds a terminal request for `session_id` with the connection's credentials, and the
    /// connection epoch it belongs to.
    fn terminal_request(
        &self,
        session_id: &str,
        build: impl FnOnce(&TerminalEndpoint) -> Result<HttpRequest, TerminalError>,
    ) -> Result<Credentialed, TerminalError> {
        self.credentialed_request(
            |root| build(&TerminalEndpoint::new(root, session_id)?),
            TerminalError::NotConnected,
            invalid_request,
        )
    }

    /// Sends a prepared terminal request; a result from an ended connection is discarded.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn send_terminal<R>(
        &self,
        (request, epoch, addressing): Credentialed,
        decode: impl FnOnce(Result<HttpResponse, TransportError>) -> Result<R, TerminalError>,
    ) -> Result<R, TerminalError> {
        let result = self.send_routed(request, addressing).await;
        if !self.is_current_epoch(epoch) {
            return Err(TerminalError::NotConnected);
        }
        let decoded = decode(result);
        if matches!(decoded, Err(TerminalError::Unauthorized { .. })) {
            self.disconnect();
        }
        decoded
    }

    /// Every terminal of `session_id`, oldest first (the agent's own terminal leads).
    ///
    /// # Errors
    ///
    /// [`TerminalError`]; [`TerminalError::MalformedResponse`] for a cursor that does not advance.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn list_terminals(
        &self,
        session_id: &str,
    ) -> Result<Vec<TerminalResource>, TerminalError> {
        let mut terminals = Vec::new();
        let mut query = ListTerminals::default();
        let mut cursors = BTreeSet::new();
        loop {
            let prepared =
                self.terminal_request(session_id, |endpoint| endpoint.list_request(&query))?;
            let page = self.send_terminal(prepared, list_response).await?;
            terminals.extend(page.terminals);
            match page.last_id {
                Some(last) if page.has_more => {
                    if !cursors.insert(last.clone()) {
                        return Err(TerminalError::MalformedResponse {
                            detail: format!("the terminal list cursor {last:?} repeated"),
                        });
                    }
                    query.after = Some(last);
                }
                _ => return Ok(terminals),
            }
        }
    }

    /// Launches (or, for a known session key, returns) a terminal of `session_id`.
    ///
    /// # Errors
    ///
    /// [`TerminalError`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn create_terminal(
        &self,
        session_id: &str,
        create: &CreateTerminal,
    ) -> Result<TerminalResource, TerminalError> {
        let prepared =
            self.terminal_request(session_id, |endpoint| endpoint.create_request(create))?;
        self.send_terminal(prepared, resource_response).await
    }

    /// Reads a terminal's jobs from its session runner.
    ///
    /// # Errors
    ///
    /// Returns the terminal error from a failed read.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport"
    )]
    pub async fn terminal_shell_activity(
        &self,
        session_id: &str,
        terminal_id: &str,
    ) -> Result<ShellActivity, TerminalError> {
        let prepared = self.terminal_request(session_id, |endpoint| {
            endpoint.shell_activity_request(terminal_id)
        })?;
        self.send_terminal(prepared, shell_activity_response).await
    }

    /// Closes a terminal of `session_id`.
    ///
    /// # Errors
    ///
    /// [`TerminalError`]. A terminal that is already gone is [`DeleteOutcome::AlreadyGone`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn delete_terminal(
        &self,
        session_id: &str,
        terminal_id: &str,
    ) -> Result<DeleteOutcome, TerminalError> {
        let prepared =
            self.terminal_request(session_id, |endpoint| endpoint.delete_request(terminal_id))?;
        self.send_terminal(prepared, |result| delete_response(terminal_id, result))
            .await
    }

    /// The attach WebSocket upgrade for `terminal_id`, with the connection's current bearer and
    /// org header (a rotated bearer is used from the next attempt on).
    ///
    /// # Errors
    ///
    /// [`TerminalError::NotConnected`], [`TerminalError::InvalidIdentifier`].
    pub fn terminal_attach_request(
        &self,
        session_id: &str,
        terminal_id: &str,
        options: &AttachOptions,
    ) -> Result<HttpRequest, TerminalError> {
        self.terminal_request(session_id, |endpoint| {
            endpoint.attach_request(terminal_id, options)
        })
        .map(|(request, _, _)| request)
    }
}

#[cfg(test)]
mod tests {
    use futures::executor::block_on;

    use super::*;
    use crate::client::test_support::{
        MOUNT, Reply, RouteTransport, connected_hosted, header, still_pending,
    };
    use crate::terminal::attach_options;

    const TERMINALS: &str = "/api/2.0/omnigent/v1/sessions/conv_a/resources/terminals";

    #[test]
    fn list_create_delete_invalid_id_and_cursor_cycle() {
        let t = RouteTransport::with_prefix(MOUNT, false);
        let p1 = Reply::json(
            200,
            r#"{"data":[{"id":"terminal_a"}],"has_more":true,"last_id":"terminal_a"}"#,
        );
        let p2 = Reply::json(200, r#"{"data":[{"id":"terminal_b"}],"has_more":false}"#);
        t.enqueue("GET", TERMINALS, vec![p1, p2]);
        let created = Reply::json(201, r#"{"id":"terminal_new","type":"terminal"}"#);
        t.respond(Some("POST"), TERMINALS, None, created);
        t.enqueue(
            "DELETE",
            &format!("{TERMINALS}/terminal_new"),
            vec![
                Reply::json(200, r#"{"id":"terminal_new","deleted":true}"#),
                Reply::json(404, r#"{"detail":"gone"}"#),
            ],
        );
        let core = connected_hosted(t);
        let list = block_on(core.list_terminals("conv_a")).unwrap();
        let ids: Vec<_> = list.into_iter().map(|x| x.id).collect();
        assert_eq!(ids, ["terminal_a", "terminal_b"]);
        let req = CreateTerminal {
            terminal: "bash".into(),
            session_key: "u-1".into(),
        };
        assert_eq!(
            block_on(core.create_terminal("conv_a", &req)).unwrap().id,
            "terminal_new"
        );
        assert_eq!(
            block_on(core.delete_terminal("conv_a", "terminal_new")),
            Ok(DeleteOutcome::Deleted)
        );
        assert_eq!(
            block_on(core.delete_terminal("conv_a", "terminal_new")),
            Ok(DeleteOutcome::AlreadyGone)
        );

        let invalid = connected_hosted(RouteTransport::with_prefix(MOUNT, false));
        assert!(block_on(invalid.list_terminals("../x")).is_err());
        assert_eq!(invalid.transport().writes(), []);

        let pg = |last: &str| {
            let b = format!(r#"{{"object":"list","data":[],"has_more":true,"last_id":"{last}"}}"#);
            Reply::json(200, b)
        };
        core.transport()
            .enqueue("GET", TERMINALS, vec![pg("a"), pg("b"), pg("a")]);
        let cyc = block_on(core.list_terminals("conv_a"));
        assert!(
            matches!(cyc, Err(TerminalError::MalformedResponse { detail }) if detail.contains("repeated"))
        );
    }

    #[test]
    fn auth_disconnect_and_attach_credentials() {
        let t1 = RouteTransport::with_prefix(MOUNT, false);
        t1.enqueue(
            "GET",
            TERMINALS,
            vec![Reply::json(401, r#"{"detail":"expired"}"#)],
        );
        let c1 = connected_hosted(t1);
        assert!(matches!(
            block_on(c1.list_terminals("conv_a")),
            Err(TerminalError::Unauthorized { .. })
        ));
        assert_eq!(
            block_on(c1.list_terminals("conv_a")),
            Err(TerminalError::NotConnected)
        );

        let t2 = RouteTransport::with_prefix(MOUNT, false);
        t2.ok(TERMINALS, r#"{"data":[],"has_more":false}"#);
        let gate = t2.gate("GET", TERMINALS);
        let c2 = connected_hosted(t2);
        let mut listing = std::pin::pin!(c2.list_terminals("conv_a"));
        assert!(still_pending(listing.as_mut()));
        c2.disconnect();
        gate.open();
        assert_eq!(block_on(listing), Err(TerminalError::NotConnected));

        let t3 = RouteTransport::with_prefix(MOUNT, false);
        let body = r#"{"object":"list","data":[{"id":"terminal_codex_main","type":"terminal","metadata":{"running":true}}],"has_more":false}"#;
        t3.ok(TERMINALS, body);
        let c3 = connected_hosted(t3);
        assert_eq!(
            block_on(c3.list_terminals("conv_a")).unwrap()[0].id,
            "terminal_codex_main"
        );
        assert!(header(c3.transport().taken().last().unwrap(), "Authorization").is_some());
        let opts = attach_options(Some(2), Some("host_1"));
        let att = c3
            .terminal_attach_request("conv_a", "terminal_codex_main", &opts)
            .unwrap();
        assert!(att.url.starts_with("wss://") && att.url.contains("read_only=true"));
        assert!(att.url.contains("omnigent_slice_key=host_1"));
        assert!(header(&att, "Authorization").is_some());
        let bad = c3.terminal_attach_request("conv_a", "../x", &AttachOptions::default());
        assert_eq!(
            bad,
            Err(TerminalError::InvalidIdentifier {
                value: "../x".into()
            })
        );
        c3.disconnect();
        assert_eq!(
            block_on(c3.list_terminals("conv_a")),
            Err(TerminalError::NotConnected)
        );
    }
}
