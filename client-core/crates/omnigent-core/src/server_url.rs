//! User-entered server URLs. Port of `web/ios/Omnigent/ServerURL.swift`.

use crate::macros::pub_enums;
use url::Url;

const LOCAL_HOSTS: [&str; 4] = ["localhost", "127.0.0.1", "[::1]", "::1"];

pub_enums! {
    /// Why a user-entered server URL was rejected.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum ServerUrlError {
        #[error("Server URL is empty.")] Empty => "Nothing but whitespace was entered.",
        #[error("Invalid URL: {0}")] Invalid(String) => "The input (with any default scheme added) does not parse as a URL with a host.",
        #[error("Unsupported scheme '{0}'. Use https.")] UnsupportedScheme(String) => "A scheme other than http or https.",
        #[error("This build requires https:// server URLs.")] InsecureHttpNotAllowed => "`http://` while insecure http is not allowed.",
    }
}

/// Trims, adds a default scheme when none is typed, and enforces the http/https policy.
/// # Errors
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

/// `route` (absolute, e.g. `/auth/login`) under `server`'s mount, without its query or fragment: `https://h/omnigent/` + `/v1/me` is `https://h/omnigent/v1/me`.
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

/// Path the Omnigent SPA is mounted at inside a Databricks workspace (Android and Electron's `WORKSPACE_UI_PATH`).
pub const WORKSPACE_UI_PATH: &str = "/omnigent";

/// The SPA-mount URL for a **bare** Databricks workspace root, or `None` for anything else.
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

/// `url` with its path replaced by [`WORKSPACE_UI_PATH`], keeping scheme, host, port, query and fragment.
#[must_use]
pub fn with_workspace_mount(url: &Url) -> Url {
    let mut mounted = url.clone();
    mounted.set_path(WORKSPACE_UI_PATH);
    mounted
}

/// The Omnigent REST mount inside a Databricks workspace.
pub const DATABRICKS_API_MOUNT: &str = "/api/2.0/omnigent";

/// Whether `url` is an https URL on a Databricks workspace host, where sign-in is the workspace's own OAuth and the Omnigent routes need a bearer even for discovery.
#[must_use]
pub fn is_databricks_workspace(url: &Url) -> bool {
    url.scheme() == "https"
        && crate::auth::mode::ServerAuthentication::for_url(url)
            == crate::auth::mode::ServerAuthentication::DatabricksWorkspace
}

/// The API root for a Databricks workspace URL typed as the workspace root or as the Omnigent UI ([`WORKSPACE_UI_PATH`]): its path becomes [`DATABRICKS_API_MOUNT`] and `?o=` is kept.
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
    fn normalize_endpoint_and_workspace_rewriting() {
        for (raw, http, exp) in [
            ("example.com", false, "https://example.com"),
            ("LOCALHOST:6767", true, "http://localhost:6767"),
            ("[::1]:6767", true, "http://[::1]:6767"),
            ("https://example.com/", false, "https://example.com"),
        ] {
            assert_eq!(display(&normalize(raw, http).unwrap()), exp, "{raw}");
        }
        assert_eq!(
            normalize("http://example.com", false),
            Err(ServerUrlError::InsecureHttpNotAllowed)
        );
        assert_eq!(
            normalize("ftp://example.com", true),
            Err(ServerUrlError::UnsupportedScheme("ftp".into()))
        );
        assert_eq!(normalize(" \n", true), Err(ServerUrlError::Empty));
        assert_eq!(
            endpoint(&url("https://h/omni///"), "/v1/me")
                .unwrap()
                .as_str(),
            "https://h/omni/v1/me"
        );
        assert_eq!(endpoint(&url("https://h/omni"), "login"), None);
        assert_eq!(
            host_label(&url("https://H.example.com:443/")),
            "h.example.com"
        );

        let ws = format!("https://dbc-1.cloud.{WORKSPACE_DOMAIN}");
        let az = format!("https://adb-9.{AZURE_WORKSPACE_DOMAIN}");
        assert_eq!(
            databricks_api_root(&url(&format!("{ws}/?o=42"))).as_str(),
            format!("{ws}/api/2.0/omnigent?o=42")
        );
        assert_eq!(
            databricks_api_root(&url(&format!("{az}/omnigent/#c"))).as_str(),
            format!("{az}/api/2.0/omnigent")
        );
        assert_eq!(
            workspace_ui_url_for_bare_root(&url(&ws)).map(|u| u.to_string()),
            Some(format!("{ws}/omnigent"))
        );
        assert_eq!(
            workspace_ui_url_for_bare_root(&url(&format!("https://a.{APPS_DOMAIN}/"))),
            None
        );
    }
}
