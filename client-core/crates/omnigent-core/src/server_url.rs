//! User-entered server URLs. Port of `web/ios/Omnigent/ServerURL.swift`.

use std::fmt;

use url::Url;

/// Loopback hosts where plain http is the norm. Mirrors `LOCAL_HOSTS` in `web/electron/src/url.js`.
const LOCAL_HOSTS: [&str; 4] = ["localhost", "127.0.0.1", "[::1]", "::1"];

/// Why a user-entered server URL was rejected.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ServerUrlError {
    /// Nothing but whitespace was entered.
    Empty,
    /// The input (with any default scheme added) does not parse as a URL with a host.
    Invalid(String),
    /// A scheme other than http or https.
    UnsupportedScheme(String),
    /// `http://` while insecure http is not allowed.
    InsecureHttpNotAllowed,
}

impl fmt::Display for ServerUrlError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Empty => f.write_str("Server URL is empty."),
            Self::Invalid(input) => write!(f, "Invalid URL: {input}"),
            Self::UnsupportedScheme(scheme) => {
                write!(f, "Unsupported scheme '{scheme}'. Use https.")
            }
            Self::InsecureHttpNotAllowed => {
                f.write_str("This build requires https:// server URLs.")
            }
        }
    }
}

impl std::error::Error for ServerUrlError {}

/// Trims, adds a default scheme when none is typed, and enforces the http/https policy.
///
/// A schemeless remote host defaults to https even when `allows_insecure_http` is set: that flag
/// lets a debug build reach a local dev server, it must not downgrade a pasted remote host.
///
/// # Errors
///
/// See [`ServerUrlError`].
pub fn normalize(raw: &str, allows_insecure_http: bool) -> Result<Url, ServerUrlError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(ServerUrlError::Empty);
    }
    let with_scheme = if trimmed.contains("://") {
        trimmed.to_owned()
    } else {
        format!(
            "{}://{trimmed}",
            default_scheme(trimmed, allows_insecure_http)
        )
    };
    let url = Url::parse(&with_scheme)
        .map_err(|error| ServerUrlError::Invalid(format!("{with_scheme} ({error})")))?;
    match url.scheme() {
        "https" => {}
        "http" if allows_insecure_http => {}
        "http" => return Err(ServerUrlError::InsecureHttpNotAllowed),
        other => return Err(ServerUrlError::UnsupportedScheme(other.to_owned())),
    }
    require_host(url, with_scheme)
}

/// `url`, unless it has no host to connect to.
fn require_host(url: Url, raw: String) -> Result<Url, ServerUrlError> {
    if url.host_str().is_none_or(str::is_empty) {
        return Err(ServerUrlError::Invalid(raw));
    }
    Ok(url)
}

/// The URL as users typed it: no trailing slash on a bare origin.
#[must_use]
pub fn display(url: &Url) -> String {
    let serialized = url.as_str();
    if url.path() == "/" && url.query().is_none() && url.fragment().is_none() {
        serialized.trim_end_matches('/').to_owned()
    } else {
        serialized.to_owned()
    }
}

/// `scheme://host[:port]`, dropping any mount path, query and fragment.
#[must_use]
pub fn origin(url: &Url) -> String {
    url.origin().ascii_serialization()
}

/// The server URL's mount: its path without trailing slashes; empty at the origin root.
#[must_use]
pub fn mount_path(url: &Url) -> &str {
    url.path().trim_end_matches('/')
}

/// `route` (absolute, e.g. `/auth/login`) under `server`'s mount, without its query or fragment:
/// `https://h/omnigent/` + `/v1/me` is `https://h/omnigent/v1/me`. Port of `omnigentEndpoint`.
///
/// `None` when `route` is not absolute.
#[must_use]
pub fn endpoint(server: &Url, route: &str) -> Option<Url> {
    if !route.starts_with('/') {
        return None;
    }
    let mut url = server.clone();
    let path = format!("{}{route}", mount_path(server));
    url.set_path(&path);
    url.set_query(None);
    url.set_fragment(None);
    Some(url)
}

/// `host[:port]` for messages; the port only when it is not the scheme's default.
#[must_use]
pub fn host_label(url: &Url) -> String {
    let host = url.host_str().unwrap_or_default();
    url.port()
        .map_or_else(|| host.to_owned(), |port| format!("{host}:{port}"))
}

/// Path the Omnigent SPA is mounted at inside a Databricks workspace (Android and Electron's
/// `WORKSPACE_UI_PATH`).
pub const WORKSPACE_UI_PATH: &str = "/omnigent";

/// The SPA-mount URL for a **bare** Databricks workspace root, or `None` for anything else.
///
/// Anything else is a non-workspace host, a non-web scheme, or a URL that already carries a path
/// (a deliberate deep link). Query and fragment survive because `?o=<org>` selects the
/// workspace.
///
/// Port of `WorkspaceURLExpander.workspaceUIURL(forBareRoot:)`. Unlike Foundation, the `url`
/// crate lowercases the host.
#[must_use]
pub fn workspace_ui_url_for_bare_root(url: &Url) -> Option<Url> {
    if !matches!(url.scheme(), "https" | "http")
        || crate::auth::mode::ServerAuthentication::for_url(url)
            != crate::auth::mode::ServerAuthentication::DatabricksWorkspace
        || !is_bare_root(url)
    {
        return None;
    }
    Some(with_workspace_mount(url))
}

/// Whether `url` has no path beyond `/`.
#[must_use]
pub fn is_bare_root(url: &Url) -> bool {
    url.path().is_empty() || url.path() == "/"
}

/// `url` with its path replaced by [`WORKSPACE_UI_PATH`], keeping scheme, host, port, query and
/// fragment.
#[must_use]
pub fn with_workspace_mount(url: &Url) -> Url {
    let mut mounted = url.clone();
    mounted.set_path(WORKSPACE_UI_PATH);
    mounted
}

/// The Omnigent REST mount inside a Databricks workspace.
pub const DATABRICKS_API_MOUNT: &str = "/api/2.0/omnigent";

/// Whether `url` is an https URL on a Databricks workspace host, where sign-in is the
/// workspace's own OAuth and the Omnigent routes need a bearer even for discovery.
#[must_use]
pub fn is_databricks_workspace(url: &Url) -> bool {
    url.scheme() == "https"
        && crate::auth::mode::ServerAuthentication::for_url(url)
            == crate::auth::mode::ServerAuthentication::DatabricksWorkspace
}

/// The API root for a Databricks workspace URL typed as the workspace root or as the Omnigent UI
/// ([`WORKSPACE_UI_PATH`]): its path becomes [`DATABRICKS_API_MOUNT`] and `?o=` is kept.
///
/// `url` unchanged for anything else: a non-workspace host, or a path that already names a
/// mount. The fragment is dropped, since an API root never carries one.
#[must_use]
pub fn databricks_api_root(url: &Url) -> Url {
    let mut root = url.clone();
    root.set_fragment(None);
    if !is_databricks_workspace(url) {
        return root;
    }
    let path = mount_path(url);
    if path.is_empty() || path == WORKSPACE_UI_PATH {
        root.set_path(DATABRICKS_API_MOUNT);
    }
    root
}

fn default_scheme(trimmed: &str, allows_insecure_http: bool) -> &'static str {
    if !allows_insecure_http {
        return "https";
    }
    let host = Url::parse(&format!("https://{trimmed}"))
        .ok()
        .and_then(|url| url.host_str().map(str::to_ascii_lowercase))
        .unwrap_or_default();
    if LOCAL_HOSTS.contains(&host.as_str()) {
        "http"
    } else {
        "https"
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::testing::{APPS_DOMAIN, AZURE_WORKSPACE_DOMAIN, WORKSPACE_DOMAIN};

    fn url(raw: &str) -> Url {
        Url::parse(raw).unwrap()
    }

    #[test]
    fn normalize_endpoint_host_label_and_origin() {
        use ServerUrlError as E;
        for (raw, http, expected) in [
            ("example.com", false, "https://example.com"),
            ("localhost:6767", false, "https://localhost:6767"),
            ("LOCALHOST:6767", true, "http://localhost:6767"),
            ("127.0.0.1:6767", true, "http://127.0.0.1:6767"),
            ("[::1]:6767", true, "http://[::1]:6767"),
            ("ws.example.com", true, "https://ws.example.com"),
            ("http://example.com", true, "http://example.com"),
            (
                "  https://h.example.com/omni/?o=1#c\n",
                false,
                "https://h.example.com/omni/?o=1#c",
            ),
            ("https://example.com/", false, "https://example.com"),
        ] {
            assert_eq!(display(&normalize(raw, http).unwrap()), expected, "{raw}");
        }
        assert_eq!(
            normalize("http://example.com", false),
            Err(E::InsecureHttpNotAllowed)
        );
        assert_eq!(
            normalize("ftp://example.com", true),
            Err(E::UnsupportedScheme("ftp".into()))
        );
        assert_eq!(normalize(" \n\t", true), Err(E::Empty));
        for bad in ["https://", "exa mple.com"] {
            assert!(matches!(normalize(bad, true), Err(E::Invalid(_))));
        }

        for (server, route, expected) in [
            ("https://h/omni///", "/v1/me", "https://h/omni/v1/me"),
            (
                "https://h:8443/a/b?o=1#f",
                "/logout",
                "https://h:8443/a/b/logout",
            ),
            (
                "https://h/my%20mount/",
                "/v1/me",
                "https://h/my%20mount/v1/me",
            ),
        ] {
            assert_eq!(endpoint(&url(server), route).unwrap().as_str(), expected);
        }
        assert_eq!(endpoint(&url("https://h/omni"), "login"), None);
        assert_eq!(
            host_label(&url("https://H.example.com:443/")),
            "h.example.com"
        );
        assert_eq!(host_label(&url("http://[::1]:6767")), "[::1]:6767");
        let norm = normalize("http://localhost:6767/omni/?o=1#chat", true).unwrap();
        assert_eq!(origin(&norm), "http://localhost:6767");
    }

    #[test]
    fn workspace_api_root_and_ui_mount_rewriting() {
        let host = format!("dbc-1234.cloud.{WORKSPACE_DOMAIN}");
        let ws = format!("https://{host}");
        let azure = format!("https://adb-99.{AZURE_WORKSPACE_DOMAIN}");
        let app = format!("https://my-app.aws.{APPS_DOMAIN}/");
        for (raw, expected) in [
            (format!("{ws}/?o=42"), format!("{ws}/api/2.0/omnigent?o=42")),
            (
                format!("{azure}/omnigent/#c/abc"),
                format!("{azure}/api/2.0/omnigent"),
            ),
            (
                format!("{ws}/api/2.0/omnigent?o=42"),
                format!("{ws}/api/2.0/omnigent?o=42"),
            ),
            (format!("{ws}/custom/mount"), format!("{ws}/custom/mount")),
            (app.clone(), app),
        ] {
            assert_eq!(
                databricks_api_root(&url(&raw)).to_string(),
                expected,
                "{raw}"
            );
        }
        assert!(is_databricks_workspace(&url(&ws)));
        assert!(!is_databricks_workspace(&url(&format!("http://{host}"))));

        let mount = |raw: &str| workspace_ui_url_for_bare_root(&url(raw)).map(|u| u.to_string());
        for (raw, expected) in [
            (ws.clone(), format!("{ws}/omnigent")),
            (format!("{azure}/"), format!("{azure}/omnigent")),
            (
                "https://databricks.com/".into(),
                "https://databricks.com/omnigent".into(),
            ),
            (
                format!("{ws}:8443/?o=1#f"),
                format!("{ws}:8443/omnigent?o=1#f"),
            ),
            (
                format!("https://{}/", host.to_ascii_uppercase()),
                format!("{ws}/omnigent"),
            ),
        ] {
            assert_eq!(mount(&raw), Some(expected), "{raw}");
        }
        for untouched in [
            format!("{ws}/omnigent"),
            format!("https://my-app.{APPS_DOMAIN}/"),
            format!("omnigent://{host}/"),
            "https://databricks.com.evil.example/".into(),
            "https://notdatabricks.com/".into(),
            "file:///tmp".into(),
        ] {
            assert_eq!(mount(&untouched), None, "{untouched}");
        }
    }
}
