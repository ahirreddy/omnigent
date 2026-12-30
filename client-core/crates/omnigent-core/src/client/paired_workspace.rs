//! Authenticated workspace operations available to a paired device.

use url::Url;

use super::{SessionError, State, lock};
use crate::attachments::policy::is_identifier;
use crate::auth::endpoint::{ADMIN_VIEW_OFF_COOKIE, ServerEndpoint};
use crate::auth::hosted::{ConnectedServer, HostedConnection};
use crate::deeplink::percent_decoded;
use crate::http::{HttpHeader, HttpRequest};

client_enums! {
    #[derive(Clone, Copy, Debug, Eq, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PairedRequestKind {
        Http, EventStream, WebSocket,
    }
}
client_methods! {
    pub async fn connect_paired_workspace(&self, endpoint: ServerEndpoint, user_id: String, single_user: bool) -> ConnectedServer => {
        let connection = HostedConnection::paired(endpoint, user_id, single_user)?;
        dispatch!(self, self.run_connect(connection, None).await)
    };
    pub fn paired_workspace_generation(&self, account_id: &str) -> Result<u64, SessionError> => {
        let state = lock(&self.state);
        sharing_connection(&state, account_id)?;
        Ok(state.epoch)
    };
    pub fn prepare_paired_workspace_request(&self, account_id: &str, generation: u64, kind: PairedRequestKind, mut request: HttpRequest) -> Result<HttpRequest, SessionError> => {
        let state = lock(&self.state);
        let connection = sharing_connection(&state, account_id)?;
        if state.epoch != generation { return Err(SessionError::NotConnected); }
        let endpoint = connection.endpoint();
        let mut target = workspace_target(endpoint, kind, &request)?;
        request.headers.retain(forwarded_header);
        if let Some(host) = paired_slice_key(&state, endpoint, &target) {
            if kind == PairedRequestKind::WebSocket { target.query_pairs_mut().append_pair(super::SLICE_KEY_QUERY, &host); }
            else { request.headers.push(HttpHeader::new(super::SLICE_KEY_HEADER, host)); }
        }
        super::events::add_connection_headers(Some(connection), &mut request);
        if !endpoint.admin_view_off() { request.headers.push(HttpHeader::new("Cookie", ADMIN_VIEW_OFF_COOKIE)); }
        request.url = target.into();
        Ok(request)
    };
    /// Builds an authenticated upstream request for the local embedded web SPA bridge.
    pub fn prepare_embedded_web_request(
        &self,
        kind: PairedRequestKind,
        method: &str,
        path_and_query: &str,
        mut headers: Vec<HttpHeader>,
        body: Option<Vec<u8>>,
    ) -> Result<HttpRequest, SessionError> => {
        let state = lock(&self.state);
        let connection = state.connection.as_ref().filter(|c| c.is_connected()).ok_or(SessionError::NotConnected)?;
        let endpoint = connection.endpoint();
        let (mut target, logical_path) = embedded_web_target(endpoint, kind, method, path_and_query)?;
        headers.retain(embedded_web_header);
        let has_slice_header = headers.iter().any(|h| h.name.eq_ignore_ascii_case(super::SLICE_KEY_HEADER));
        let has_slice_query = target.query_pairs().any(|(k, _)| k == super::SLICE_KEY_QUERY);
        if endpoint.routes_by_host() && logical_path.starts_with("/v1/") {
            let query_pairs: Vec<(String, String)> = target.query_pairs().map(|(k, v)| (k.into_owned(), v.into_owned())).collect();
            let query_refs: Vec<(&str, String)> = query_pairs.iter().map(|(k, v)| (k.as_str(), v.clone())).collect();
            let json_body = body.as_deref().and_then(|b| serde_json::from_slice::<serde_json::Value>(b).ok());
            let addressing = state.routing.address(method, &logical_path, &query_refs, json_body.as_ref());
            if let (Some(host), true) = (addressing.host, addressing.keyed) {
                if kind == PairedRequestKind::WebSocket && !has_slice_query {
                    target.query_pairs_mut().append_pair(super::SLICE_KEY_QUERY, &host);
                } else if kind != PairedRequestKind::WebSocket && !has_slice_header {
                    headers.push(HttpHeader::new(super::SLICE_KEY_HEADER, host));
                }
            }
        }
        let mut request = HttpRequest { method: method.to_owned(), url: target.into(), headers, body };
        super::events::add_connection_headers(Some(connection), &mut request);
        Ok(request)
    };
}
fns! {
    fn embedded_web_target(endpoint: &ServerEndpoint, kind: PairedRequestKind, method: &str, path_and_query: &str) -> Result<(Url, String), SessionError> => {
        if !matches!(method, "GET" | "HEAD" | "POST" | "PUT" | "PATCH" | "DELETE" | "OPTIONS")
            || !path_and_query.starts_with('/')
            || path_and_query.starts_with("//")
            || path_and_query.contains(['#', '\\'])
            || path_and_query.chars().any(char::is_control)
        { return Err(SessionError::Forbidden); }
        let (raw_path, raw_query) = path_and_query.split_once('?').map_or((path_and_query, None), |(p, q)| (p, Some(q)));
        if raw_path.split('/').any(|s| s == "." || s == "..") { return Err(SessionError::Forbidden); }
        let mount = endpoint.mount();
        let logical_path = if mount.is_empty() {
            raw_path
        } else if raw_path == mount {
            "/"
        } else if let Some(rest) = raw_path.strip_prefix(mount)
            && rest.starts_with('/')
        {
            rest
        } else {
            raw_path
        }
        .to_owned();
        let base_root = if kind == PairedRequestKind::WebSocket { endpoint.websocket_url("/", &[])? } else { endpoint.url("/", &[])? };
        let expected_origin = Url::parse(&base_root).map_err(|_| SessionError::Forbidden)?.origin();
        let mut full = format!("{}{logical_path}", base_root.trim_end_matches('/'));
        if let Some(q) = raw_query {
            full.push('?');
            full.push_str(q);
        }
        let target = Url::parse(&full).map_err(|_| SessionError::Forbidden)?;
        if target.origin() != expected_origin || (!mount.is_empty() && !target.path().starts_with(mount)) {
            return Err(SessionError::Forbidden);
        }
        Ok((target, logical_path))
    };
    fn embedded_web_header(header: &HttpHeader) -> bool =>
        !header.name.is_empty()
        && !header.name.chars().any(char::is_control)
        && !header.value.chars().any(char::is_control)
        && !is_any!(header.name.to_ascii_lowercase().as_str();
            "host", "connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
            "proxy-connection", "te", "trailer", "transfer-encoding", "upgrade",
            "sec-websocket-key", "sec-websocket-version", "sec-websocket-extensions",
            "sec-websocket-protocol", "authorization", "cookie", "origin", "referer",
            "content-length", "accept-encoding", "x-databricks-org-id", "x-forwarded-email"
        );
    fn paired_slice_key(state: &State, endpoint: &ServerEndpoint, target: &Url) -> Option<String> => {
        if !endpoint.routes_by_host() { return None; }
        let mut parts = target.path().strip_prefix(endpoint.mount())?.strip_prefix("/v1/")?.split('/');
        let host: Option<String> = match (parts.next(), parts.next()) {
            (Some("sessions"), Some("updates" | "projects")) => state.routing.modal().map(str::to_owned),
            (Some("sessions"), Some(id)) => state.routing.session_host(id).map(str::to_owned),
            (Some("hosts"), Some(host)) => state.routing.has_session_host(host).then(|| host.to_owned()),
            (Some("skills"), None) => target.query_pairs()
                .find_map(|(k, v)| match k.as_ref() {
                    "session_id" => state.routing.session_host(&v).map(str::to_owned),
                    "host_id" => state.routing.has_session_host(&v).then(|| v.into_owned()),
                    _ => None,
                })
                .or_else(|| state.routing.modal().map(str::to_owned)),
            _ => state.routing.modal().map(str::to_owned),
        };
        let addressing = state.routing.addressed_to(host.as_deref()?);
        addressing.keyed.then_some(addressing.host).flatten()
    };
    fn sharing_connection<'a>(state: &'a State, account_id: &str) -> Result<&'a HostedConnection, SessionError> =>
        state.connection.as_ref()
            .filter(|c| c.is_connected() && !c.is_paired() && state.scope_id().as_deref() == Some(account_id))
            .ok_or(SessionError::NotConnected);
    fn workspace_target(endpoint: &ServerEndpoint, kind: PairedRequestKind, request: &HttpRequest) -> Result<Url, SessionError> => {
        let root = if kind == PairedRequestKind::WebSocket { endpoint.websocket_url("/v1", &[])? } else { endpoint.url("/v1", &[])? };
        let relative = request.url.strip_prefix(&root).and_then(|t| t.strip_prefix('/')).ok_or(SessionError::Forbidden)?;
        if request.url.contains(['#', '\\']) || request.url.chars().any(char::is_control) { return Err(SessionError::Forbidden); }
        let path = relative.split('?').next().unwrap_or_default();
        let segments: Vec<&str> = path.split('/').collect();
        let mut target = Url::parse(&request.url).map_err(|_| SessionError::Forbidden)?;
        if target.path() != format!("{}/v1/{path}", endpoint.mount())
            || segments.iter().any(|s| s.is_empty() || matches!(*s, "." | ".."))
            || !route_allowed(kind, &request.method, &segments)
            || request.method == "GET" && request.body.is_some()
            || !target.query_pairs().all(|(n, v)| query_allowed(&segments, &n, &v))
        { return Err(SessionError::Forbidden); }
        if target.query_pairs().any(|(n, _)| n == super::SLICE_KEY_QUERY) {
            let query: Vec<_> = target.query_pairs().into_owned().filter(|(n, _)| n != super::SLICE_KEY_QUERY).collect();
            target.set_query(None);
            if !query.is_empty() { target.query_pairs_mut().extend_pairs(query); }
        }
        if matches!(segments.as_slice(), ["sessions", _, "resources", "environments", _, "filesystem", ..])
            && !target.query_pairs().any(|(n, _)| n == "scope")
        { target.query_pairs_mut().append_pair("scope", "workspace"); }
        Ok(target)
    };
    fn query_allowed(path: &[&str], name: &str, value: &str) -> bool => {
        if matches!(path, ["sessions", _, "resources", "chrome_browser", "attach"]) {
            return match name {
                super::SLICE_KEY_QUERY => is_identifier(value),
                "read_only" => matches!(value, "true" | "false"),
                _ => false,
            };
        }
        if name == super::SLICE_KEY_QUERY { return is_identifier(value); }
        let lower = name.to_ascii_lowercase();
        if is_any!(lower.as_str(); "o", "authorization", "token", "access_token", "refresh_token", "id_token", "api_key", "password") {
            return false;
        }
        if lower == "scope" && matches!(path, ["sessions", _, "resources", "environments", _, "filesystem", ..]) {
            return value == "workspace";
        }
        !name.is_empty()
            && name.len() <= 64
            && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
            && !value.chars().any(char::is_control)
    };
    fn forwarded_header(header: &HttpHeader) -> bool =>
        !header.value.chars().any(char::is_control) && is_any!(header.name.to_ascii_lowercase().as_str();
            "content-type", "accept", "range", "if-match", "if-none-match", "last-event-id", "connect-protocol-version",
            "x-omnigent-timezone", "x-omnigent-background-session-titles",
            "x-omnigent-hold-when-host-offline", "x-omnigent-codex-goal-read"
        );
    fn workspace_filename(segment: &str) -> bool => percent_decoded(segment).is_some_and(|name| {
        !name.is_empty() && !matches!(name.as_str(), "." | "..")
            && !name.contains(['/', '\\', '%', ':']) && !name.chars().any(char::is_control)
    });
    fn route_allowed(kind: PairedRequestKind, method: &str, path: &[&str]) -> bool => match (kind, method, path) {
        (PairedRequestKind::WebSocket, "GET", ["sessions", "updates"] | ["dictation", "stream"] | ["factory", "updates"]) => true,
        (PairedRequestKind::WebSocket, "GET", ["projects", id, "factory", "updates"] | ["sessions", id, "resources", "chrome_browser", "attach"]) => is_identifier(id),
        (PairedRequestKind::WebSocket, "GET", ["sessions", id, "resources", "terminals", terminal, "attach"]) =>
            is_identifier(id) && is_identifier(terminal),
        (PairedRequestKind::EventStream, "GET", ["imports", "local", "stream"] | ["factory", "updates"]) => true,
        (PairedRequestKind::EventStream, "GET", ["sessions", id, "stream"] | ["projects", id, "factory", "updates"]) => is_identifier(id),
        (PairedRequestKind::Http, _, _) => http_route_allowed(method, path),
        _ => false,
    };
    fn http_route_allowed(method: &str, path: &[&str]) -> bool => {
        if !matches!(method, "GET" | "HEAD" | "POST" | "PUT" | "PATCH" | "DELETE") { return false; }
        match (method, path) {
            (_, ["sessions", id, tail @ ..]) if is_identifier(id) => session_route_allowed(method, tail),
            ("GET", ["sessions"] | ["sessions", "projects"]) | ("POST", ["sessions"]) => true,
            ("GET", ["info" | "me" | "sidebar" | "harnesses" | "sharing" | "usage" | "main-session" | "policy-registry" | "skills"]
                | ["branding", "logo", "main" | "favicon" | "loading"]
                | ["factory", "shared-projects"]
                | ["runners"]) => true,
            ("GET", ["runners", id, "status"]) => is_identifier(id),
            ("PUT", ["main-session" | "sharing"]) | ("POST", ["imports", "local"]) => true,
            ("GET", ["hosts"]) => true,
            (_, ["hosts", id, "tunnel", ..]) if is_identifier(id) => false,
            ("GET", ["hosts", id, "filesystem", ..]) => is_identifier(id),
            (_, ["hosts", id, "filesystem", ..]) if is_identifier(id) => false,
            (_, ["hosts", id, ..]) => is_identifier(id),
            ("GET" | "POST" | "PUT" | "PATCH" | "DELETE",
                ["agents" | "projects" | "inbox" | "scheduled-tasks" | "workflows" | "gadgets"
                | "sandbox-profiles" | "sandbox-providers" | "extensions" | "policies"
                | "saved-views" | "memory" | "connections" | "mcp-registry" | "preferences", ..]) => true,
            ("GET" | "PUT" | "PATCH", ["settings", ..]) => true,
            ("GET" | "POST" | "PUT", ["proactive-agent", "prompt" | "runs" | "settings"] | ["proactive-agent", "settings", "me"]) => true,
            ("GET" | "POST" | "PUT" | "DELETE", ["spaces", id, "permissions"]) => is_identifier(id),
            _ => false,
        }
    };
    fn session_route_allowed(method: &str, tail: &[&str]) -> bool => match (method, tail) {
        ("GET", ["resources", "environments", id, "filesystem" | "diff", segments @ ..]) =>
            is_identifier(id) && segments.iter().all(|s| workspace_filename(s)),
        (_, ["resources", "environments", _, "filesystem" | "diff", ..]) => false,
        ("GET" | "PATCH" | "DELETE", []) | ("GET", ["resources", "environments" | "repository-branches" | "github"])
        | ("GET", ["resources", "github", "review-threads"]) | ("POST", ["resources", "github", "prs"])
        | ("GET" | "PUT" | "DELETE", ["codex_goal"]) | ("PATCH", ["codex_goal", "status"])
        | ("PUT", ["read-state"]) | ("GET" | "POST", ["resources", "files" | "terminals"])
        | ("GET" | "POST" | "DELETE", ["pull-requests"])
        | ("GET" | "POST", ["comments" | "policies" | "permissions"])
        | ("POST", ["comments", "send"] | ["live-mcp-servers", "reconnect" | "enabled"])
        | ("GET" | "POST", ["agent", "mcp-servers"])
        | ("GET" | "POST" | "PUT", ["resources", "chrome_browser", ..]) => true,
        ("GET", [segment]) => is_any!(*segment;
            "items", "agent", "native_queue", "native_submission_modes", "child_sessions",
            "side_chats", "agent_costs", "journal", "live-mcp-servers", "sign-in-link"
        ),
        ("POST", [segment]) => is_any!(*segment; "events", "fork", "rewind", "side_chats", "switch-agent", "child-question-answer"),
        ("POST", ["workspace", super::workspace_connect::SERVICE, rpc]) => is_any!(*rpc;
            "GetCapabilities", "ListDirectory", "StatPath", "SearchFiles", "SearchText", "ReadFile",
            "ResolveWorkingCopyBase", "ListWorkingCopyChanges", "ReadBaseFile", "ReadLinkText",
            "ListRepositoryRefs", "ListBranchCommits", "ResolveRepositoryContext"
        ),
        ("GET", ["items", item, "images", index]) => item.len() <= 256 && is_identifier(item) && index.parse::<usize>().is_ok(),
        ("POST", ["elicitations", id, "resolve"] | ["native_queue", id] | ["browser", "action_claim" | "action_result", id])
        | ("GET", ["resources", "files", id, "content"] | ["resources", "environments", id] | ["resources", "environments", id, "changes"])
        | ("GET" | "DELETE", ["resources", "terminals", id])
        | ("PATCH" | "DELETE", ["comments", id])
        | ("GET" | "PATCH" | "DELETE", ["policies", id]) => is_identifier(id),
        ("DELETE", ["permissions", user]) => !user.is_empty(),
        ("PUT" | "DELETE", ["agent", "mcp-servers", name]) => !name.is_empty(),
        _ => false,
    };
}
