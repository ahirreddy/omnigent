//! Authenticated workspace operations available to a paired device.

use url::Url;

use super::{ClientCore, SessionError, State, lock};
use crate::attachments::policy::is_identifier;
use crate::auth::endpoint::{ADMIN_VIEW_OFF_COOKIE, ServerEndpoint};
use crate::auth::hosted::{ConnectedServer, HostedConnection};
use crate::deeplink::percent_decoded;
use crate::http::{HttpHeader, HttpRequest, HttpTransport};

/// The transport that will execute an authorized request on the Mac.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum PairedRequestKind {
    /// A finite HTTP response.
    Http,
    /// A session event stream.
    EventStream,
    /// Session updates, a terminal, or a session's Chrome stream.
    WebSocket,
}

impl<T: HttpTransport> ClientCore<T> {
    /// Confirms the paired account with the server through the Mac's transport.
    ///
    /// # Errors
    /// Returns the same identity and transport failures as a direct connection.
    #[allow(clippy::future_not_send, reason = "WASM transports are not Send")]
    pub async fn connect_paired_workspace(
        &self,
        endpoint: ServerEndpoint,
        user_id: String,
        single_user: bool,
    ) -> Result<ConnectedServer, SessionError> {
        let connection = HostedConnection::paired(endpoint, user_id, single_user)?;
        let result = self.run_connect(connection, None).await;
        self.dispatch();
        result
    }

    /// Pins an invitation to this live connection. Reconnecting the same account retires it.
    ///
    /// # Errors
    /// Returns an error if this direct connection no longer belongs to the selected account.
    pub fn paired_workspace_generation(&self, account_id: &str) -> Result<u64, SessionError> {
        let state = lock(&self.state);
        sharing_connection(&state, account_id)?;
        Ok(state.epoch)
    }

    /// Builds an upstream request for the Mac transport, with this generation's live credential.
    ///
    /// # Errors
    /// Rejects a replaced connection or a request outside the paired workspace contract.
    pub fn prepare_paired_workspace_request(
        &self,
        account_id: &str,
        generation: u64,
        kind: PairedRequestKind,
        mut request: HttpRequest,
    ) -> Result<HttpRequest, SessionError> {
        let state = lock(&self.state);
        let connection = sharing_connection(&state, account_id)?;
        if state.epoch != generation {
            return Err(SessionError::NotConnected);
        }
        let endpoint = connection.endpoint();
        let mut target = workspace_target(endpoint, kind, &request)?;
        request.headers.retain(forwarded_header);
        if let Some(host) = paired_slice_key(&state, endpoint, &target) {
            if kind == PairedRequestKind::WebSocket {
                target
                    .query_pairs_mut()
                    .append_pair(super::SLICE_KEY_QUERY, &host);
            } else {
                request
                    .headers
                    .push(HttpHeader::new(super::SLICE_KEY_HEADER, host));
            }
        }
        super::events::add_connection_headers(Some(connection), &mut request);
        if !endpoint.admin_view_off() {
            request
                .headers
                .push(HttpHeader::new("Cookie", ADMIN_VIEW_OFF_COOKIE));
        }
        request.url = target.into();
        Ok(request)
    }
}

/// Source replica keys only from the sharing Mac's authenticated session inventory.
fn paired_slice_key(state: &State, endpoint: &ServerEndpoint, target: &Url) -> Option<String> {
    if !endpoint.routes_by_host() {
        return None;
    }
    let path = target
        .path()
        .strip_prefix(endpoint.mount())?
        .strip_prefix("/v1/")?;
    let mut parts = path.split('/');
    let host = match (parts.next(), parts.next()) {
        (Some("sessions"), Some("updates" | "projects")) => state.routing.modal(),
        (Some("sessions"), Some(id)) => state.routing.session_host(id),
        (Some("hosts"), Some(host)) => state.routing.has_session_host(host).then_some(host),
        _ => state.routing.modal(),
    }?;
    let addressing = state.routing.addressed_to(host);
    addressing.keyed.then_some(addressing.host).flatten()
}

fn sharing_connection<'a>(
    state: &'a State,
    account_id: &str,
) -> Result<&'a HostedConnection, SessionError> {
    state
        .connection
        .as_ref()
        .filter(|connection| {
            connection.is_connected()
                && !connection.is_paired()
                && state.scope_id().as_deref() == Some(account_id)
        })
        .ok_or(SessionError::NotConnected)
}

/// Compare the wire spelling before URL parsing can normalize a slash or traversal segment.
fn workspace_target(
    endpoint: &ServerEndpoint,
    kind: PairedRequestKind,
    request: &HttpRequest,
) -> Result<Url, SessionError> {
    let root = if kind == PairedRequestKind::WebSocket {
        endpoint.websocket_url("/v1", &[])?
    } else {
        endpoint.url("/v1", &[])?
    };
    let relative = request
        .url
        .strip_prefix(&root)
        .and_then(|tail| tail.strip_prefix('/'))
        .ok_or(SessionError::Forbidden)?;
    if request.url.contains(['#', '\\']) || request.url.chars().any(char::is_control) {
        return Err(SessionError::Forbidden);
    }
    let path = relative.split('?').next().unwrap_or_default();
    let segments: Vec<&str> = path.split('/').collect();
    let mut target = Url::parse(&request.url).map_err(|_| SessionError::Forbidden)?;
    if target.path() != format!("{}/v1/{path}", endpoint.mount())
        || !route_allowed(kind, &request.method, &segments)
        || request.method == "GET" && request.body.is_some()
        || !target
            .query_pairs()
            .all(|(name, value)| query_allowed(&segments, &name, &value))
    {
        return Err(SessionError::Forbidden);
    }
    if target
        .query_pairs()
        .any(|(name, _)| name == super::SLICE_KEY_QUERY)
    {
        let query: Vec<_> = target
            .query_pairs()
            .into_owned()
            .filter(|(name, _)| name != super::SLICE_KEY_QUERY)
            .collect();
        target.set_query(None);
        if !query.is_empty() {
            target.query_pairs_mut().extend_pairs(query);
        }
    }
    if matches!(
        segments.as_slice(),
        [
            "sessions",
            _,
            "resources",
            "environments",
            _,
            "filesystem",
            ..
        ]
    ) && !target.query_pairs().any(|(name, _)| name == "scope")
    {
        // Owners may ordinarily follow links outside a workspace. Pairing grants its files only.
        target.query_pairs_mut().append_pair("scope", "workspace");
    }
    Ok(target)
}

fn query_allowed(path: &[&str], name: &str, value: &str) -> bool {
    if matches!(
        path,
        ["sessions", _, "resources", "chrome_browser", "attach"]
    ) {
        return match name {
            super::SLICE_KEY_QUERY => is_identifier(value),
            "read_only" => matches!(value, "true" | "false"),
            _ => false,
        };
    }
    match name {
        "scope" => (path == ["agents"] && value == "user") || value == "workspace",
        super::SLICE_KEY_QUERY => is_identifier(value),
        "type" => matches!(path, ["sessions", _, "items"]) && value == "message",
        _ => matches!(
            name,
            "limit"
                | "after"
                | "before"
                | "order"
                | "sort_by"
                | "include_archived"
                | "visibility"
                | "kind"
                | "expand_families"
                | "project"
                | "pinned"
                | "folder"
                | "search_query"
                | "search_scope"
                | "include_items"
                | "include_usage"
                | "include_liveness"
                | "include_live_status"
                | "refresh_state"
                | "status"
                | "agent_name"
                | "agent_id"
                | "download"
                | "read_only"
                | "since"
                | "since_seq"
                | "q"
                | "include"
                | "exclude"
                | "case_sensitive"
                | "regex"
        ),
    }
}

fn forwarded_header(header: &HttpHeader) -> bool {
    !header.value.chars().any(char::is_control)
        && matches!(
            header.name.to_ascii_lowercase().as_str(),
            "content-type"
                | "accept"
                | "range"
                | "if-match"
                | "last-event-id"
                | "connect-protocol-version"
                | "x-omnigent-timezone"
                | "x-omnigent-background-session-titles"
                | "x-omnigent-hold-when-host-offline"
                | "x-omnigent-codex-goal-read"
        )
}

fn workspace_filename(segment: &str) -> bool {
    percent_decoded(segment).is_some_and(|name| {
        !name.is_empty()
            && !matches!(name.as_str(), "." | "..")
            && !name.contains(['/', '\\', '%', ':'])
            && !name.chars().any(char::is_control)
    })
}

fn route_allowed(kind: PairedRequestKind, method: &str, path: &[&str]) -> bool {
    match (kind, method, path) {
        (PairedRequestKind::WebSocket, "GET", ["sessions", "updates"]) => true,
        (
            PairedRequestKind::WebSocket,
            "GET",
            ["sessions", id, "resources", "chrome_browser", "attach"],
        )
        | (PairedRequestKind::EventStream, "GET", ["sessions", id, "stream"]) => is_identifier(id),
        (
            PairedRequestKind::WebSocket,
            "GET",
            ["sessions", id, "resources", "terminals", terminal, "attach"],
        ) => is_identifier(id) && is_identifier(terminal),
        (PairedRequestKind::Http, _, _) => http_route_allowed(method, path),
        _ => false,
    }
}

fn http_route_allowed(method: &str, path: &[&str]) -> bool {
    match (method, path) {
        (
            "GET",
            [
                "info" | "me" | "sidebar" | "sessions" | "agents" | "hosts" | "harnesses"
                | "projects" | "sandbox-profiles" | "extensions",
            ]
            | ["branding", "logo", "main" | "favicon" | "loading"]
            | ["projects", "order"]
            | ["sessions", "projects"]
            | ["inbox", "items"]
            | ["scheduled-tasks", "inbox"],
        )
        | ("POST", ["sessions" | "projects"] | ["inbox", "items", "mark-read"])
        | ("PUT", ["projects", "order"])
        | ("GET" | "PUT", ["settings", "session-title-instructions"]) => true,
        ("PATCH", ["inbox", "items", id] | ["projects", id])
        | ("GET", ["hosts", id, "runners" | "worktrees"]) => is_identifier(id),
        (
            "GET",
            [
                "hosts" | "sandbox-providers",
                host,
                "harnesses",
                harness,
                "model-options",
            ],
        ) => is_identifier(host) && is_identifier(harness),
        (_, ["sessions", id, tail @ ..]) if is_identifier(id) => {
            session_route_allowed(method, tail)
        }
        _ => false,
    }
}

fn session_route_allowed(method: &str, tail: &[&str]) -> bool {
    match (method, tail) {
        ("GET" | "PATCH", [])
        | (
            "GET",
            [
                "items"
                | "agent"
                | "native_queue"
                | "native_submission_modes"
                | "child_sessions"
                | "side_chats"
                | "agent_costs"
                | "journal"
                | "pull-requests"
                | "comments",
            ]
            | ["resources", "environments"],
        )
        | ("GET" | "PUT" | "DELETE", ["codex_goal"])
        | ("PATCH", ["codex_goal", "status"])
        | ("PUT", ["read-state"])
        | ("GET" | "POST", ["resources", "files" | "terminals"])
        | (
            "POST",
            ["events" | "fork" | "rewind" | "side_chats" | "switch-agent"]
            | [
                "workspace",
                super::workspace_connect::SERVICE,
                "GetCapabilities"
                | "ListDirectory"
                | "StatPath"
                | "SearchFiles"
                | "SearchText"
                | "ReadFile"
                | "ResolveWorkingCopyBase"
                | "ListWorkingCopyChanges"
                | "ReadBaseFile"
                | "ReadLinkText"
                | "ListRepositoryRefs"
                | "ListBranchCommits"
                | "ResolveRepositoryContext",
            ],
        ) => true,
        ("GET", ["items", item, "images", index]) => {
            item.len() <= 256 && is_identifier(item) && index.parse::<usize>().is_ok()
        }
        ("POST", ["elicitations", id, "resolve"] | ["native_queue", id])
        | (
            "GET",
            ["resources", "files", id, "content"]
            | ["resources", "environments", id]
            | ["resources", "environments", id, "changes"],
        )
        | ("GET" | "DELETE", ["resources", "terminals", id]) => is_identifier(id),
        (
            "GET",
            [
                "resources",
                "environments",
                id,
                "filesystem" | "diff",
                segments @ ..,
            ],
        ) => is_identifier(id) && segments.iter().all(|segment| workspace_filename(segment)),
        _ => false,
    }
}
