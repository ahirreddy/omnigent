//! User-entered server URLs. Port of `web/ios/Omnigent/ServerURL.swift`.

use crate::auth::mode::ServerAuthentication;
use crate::macros::{choose, fmt, lut, methods, pub_consts, pub_enums};
use url::Url;

pub_consts! {
    const LOCAL_HOSTS: [&str; 4] = ["localhost", "127.0.0.1", "[::1]", "::1"];
    pub const WORKSPACE_UI_PATH: &str = "/omnigent" => "Path the Omnigent SPA is mounted at inside a Databricks workspace.";
    pub const DATABRICKS_API_MOUNT: &str = "/api/2.0/omnigent" => "Omnigent REST mount inside a Databricks workspace.";
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum ServerUrlError {
        #[error("Server URL is empty.")] Empty, #[error("Invalid URL: {0}")] Invalid(String),
        #[error("Unsupported scheme '{0}'. Use https.")] UnsupportedScheme(String),
        #[error("This build requires https:// server URLs.")] InsecureHttpNotAllowed
    }
}

methods! {
    /// Trims, adds a default scheme when omitted, and enforces the http/https policy.
    /// # Errors
    /// See [`ServerUrlError`].
    pub fn normalize(raw: &str, allows_insecure_http: bool) -> Result<Url, ServerUrlError> {
        let trimmed = raw.trim();
        if trimmed.is_empty() { return Err(ServerUrlError::Empty); }
        let with_scheme = choose! { trimmed.contains("://") => trimmed.to_owned(); fmt! { "{}://{trimmed}", default_scheme(trimmed, allows_insecure_http) } };
        let url = Url::parse(&with_scheme).map_err(|e| ServerUrlError::Invalid(fmt! { "{with_scheme} ({e})" }))?;
        lut! { url.scheme();
            "https" => {}; "http" if allows_insecure_http => {};
            "http" => return Err(ServerUrlError::InsecureHttpNotAllowed);
            other => return Err(ServerUrlError::UnsupportedScheme(other.to_owned()));
        }
        choose! { url.host_str().is_none_or(str::is_empty) => Err(ServerUrlError::Invalid(with_scheme)); Ok(url) }
    }
    #[must_use] pub fn display(url: &Url) -> String => "URL without trailing slash on a bare origin." {
        let s = url.as_str();
        choose! { url.path() == "/" && url.query().is_none() && url.fragment().is_none() => s.trim_end_matches('/').to_owned(); s.to_owned() }
    }
    #[must_use] pub fn origin(url: &Url) -> String => "`scheme://host[:port]`." { url.origin().ascii_serialization() }
    #[must_use] pub fn mount_path(url: &Url) -> &str => "Path without trailing slashes." { url.path().trim_end_matches('/') }
    #[must_use] pub fn endpoint(server: &Url, route: &str) -> Option<Url> => "`route` under `server`'s mount, without query or fragment." {
        if !route.starts_with('/') { return None; }
        let mut url = server.clone();
        url.set_path(&fmt! { "{}{route}", mount_path(server) });
        url.set_query(None);
        url.set_fragment(None);
        Some(url)
    }
    #[must_use] pub fn host_label(url: &Url) -> String => "`host[:port]` for messages." {
        let host = url.host_str().unwrap_or_default();
        url.port().map_or_else(|| host.to_owned(), |p| fmt! { "{host}:{p}" })
    }
    #[must_use] pub fn workspace_ui_url_for_bare_root(url: &Url) -> Option<Url> => "SPA-mount URL for a bare Databricks workspace root." {
        (matches!(url.scheme(), "https" | "http") && ServerAuthentication::for_url(url) == ServerAuthentication::DatabricksWorkspace && is_bare_root(url))
            .then(|| with_workspace_mount(url))
    }
    #[must_use] pub fn is_bare_root(url: &Url) -> bool => "Whether `url` has no path beyond `/`." { url.path().is_empty() || url.path() == "/" }
    #[must_use] pub fn with_workspace_mount(url: &Url) -> Url => "`url` with path replaced by [`WORKSPACE_UI_PATH`]." {
        let mut mounted = url.clone();
        mounted.set_path(WORKSPACE_UI_PATH);
        mounted
    }
    #[must_use] pub fn is_databricks_workspace(url: &Url) -> bool => "Whether `url` is an https Databricks workspace host." {
        url.scheme() == "https" && ServerAuthentication::for_url(url) == ServerAuthentication::DatabricksWorkspace
    }
    #[must_use] pub fn databricks_api_root(url: &Url) -> Url => "API root for a Databricks workspace URL." {
        let mut root = url.clone();
        root.set_fragment(None);
        if is_databricks_workspace(url) && matches!(mount_path(url), "" | WORKSPACE_UI_PATH) { root.set_path(DATABRICKS_API_MOUNT); }
        root
    }
    fn default_scheme(trimmed: &str, allows_insecure_http: bool) -> &'static str {
        if !allows_insecure_http { return "https"; }
        let host = Url::parse(&fmt! { "https://{trimmed}" }).ok().and_then(|u| u.host_str().map(str::to_ascii_lowercase)).unwrap_or_default();
        choose! { LOCAL_HOSTS.contains(&host.as_str()) => "http"; "https" }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::testing::{APPS_DOMAIN, AZURE_WORKSPACE_DOMAIN, WORKSPACE_DOMAIN};
    use crate::testing::eqs;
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
        let (ws, az) = (
            fmt! { "https://dbc-1.cloud.{WORKSPACE_DOMAIN}" },
            fmt! { "https://adb-9.{AZURE_WORKSPACE_DOMAIN}" },
        );
        eqs! {
            (normalize("http://example.com", false), normalize("ftp://example.com", true), normalize(" \n", true)) => (Err(ServerUrlError::InsecureHttpNotAllowed), Err(ServerUrlError::UnsupportedScheme("ftp".into())), Err(ServerUrlError::Empty));
            (endpoint(&url("https://h/omni///"), "/v1/me").unwrap().as_str(), endpoint(&url("https://h/omni"), "login"), host_label(&url("https://H.example.com:443/")).as_str()) => ("https://h/omni/v1/me", None, "h.example.com");
            (databricks_api_root(&url(&fmt! { "{ws}/?o=42" })).as_str(), databricks_api_root(&url(&fmt! { "{az}/omnigent/#c" })).as_str()) => (fmt! { "{ws}/api/2.0/omnigent?o=42" }.as_str(), fmt! { "{az}/api/2.0/omnigent" }.as_str());
            (workspace_ui_url_for_bare_root(&url(&ws)).map(|u| u.to_string()), workspace_ui_url_for_bare_root(&url(&fmt! { "https://a.{APPS_DOMAIN}/" }))) => (Some(fmt! { "{ws}/omnigent" }), None);
        }
    }
}
