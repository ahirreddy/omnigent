//! Host connection policy, server resolution, deep links, and local host alias parsing.

use omnigent_core as core;
use omnigent_core::auth::endpoint::ServerEndpoint;
use omnigent_core::auth::mode::{self, AuthenticationMode, ServerInfo};
use omnigent_core::deeplink as deeplink_core;
pub use omnigent_core::deeplink::DeepLinkRoute;
use omnigent_core::http::HttpTransport as _;
use omnigent_core::server_url;
use omnigent_protocol::manifest::ManifestAuth;
use url::Url;

use crate::errors::CoreError;
use crate::events::SignInMethod;
use crate::host::Clock;
use crate::macros::{export_fns, ffi_enums, ffi_records};
use crate::runtime::CoreTransport;

ffi_enums! {
    [Clone, Copy, PartialEq, Eq]
    pub enum UrlPolicy { Development, Release }
    pub enum OidcRedirect { PrivateScheme { redirect_uri: String }, Loopback { path: String }, None }
}

ffi_records! {
    [Clone, PartialEq, Eq]
    pub struct DatabricksOAuthSettings { client_id: String, redirect_url: String }
    [Clone, PartialEq, Eq]
    pub struct HostConfig {
        url_policy: UrlPolicy, oidc_redirect: OidcRedirect,
        ?databricks: Option<DatabricksOAuthSettings>, ?cache_directory: Option<String>,
        ?timezone: Option<String>,
    }
}

const LOOPBACK_HOSTS: [&str; 4] = ["localhost", "127.0.0.1", "[::1]", "::1"];

fn invalid_url(message: impl ToString) -> CoreError {
    CoreError::InvalidUrl {
        message: message.to_string(),
    }
}

pub(crate) fn normalize(raw: &str, policy: UrlPolicy) -> Result<Url, CoreError> {
    let url = server_url::normalize(raw, true).map_err(invalid_url)?;
    let loopback = url.host_str().is_some_and(|h| LOOPBACK_HOSTS.contains(&h));
    if policy == UrlPolicy::Release && url.scheme() == "http" && !loopback {
        return Err(invalid_url(
            server_url::ServerUrlError::InsecureHttpNotAllowed,
        ));
    }
    Ok(url)
}

export_fns! {
    fn normalize_server_url(server_url: String, policy: UrlPolicy) -> Result<String, CoreError>
        => normalize(&server_url, policy).map(|url| server_url::display(&url));
    fn configured_host_aliases(document: String) -> Option<Vec<String>> => {
        let root = document.parse::<toml::Table>().ok()?;
        let Some(instances) = root.get("instance") else { return Some(Vec::new()) };
        instances.as_table()?.iter().map(|(name, s)| s.as_table().map(|_| name.clone())).collect()
    };
    fn conversation_url(server_url: String, route: DeepLinkRoute) -> Result<String, CoreError> => {
        let url = Url::parse(&server_url).map_err(|e| invalid_url(format!("{server_url}: {e}")))?;
        deeplink_core::conversation_url(&url, &route).map(String::from).map_err(invalid_url)
    };
}

pub(crate) const RECENT_READ_MS: u64 = 30_000;

#[derive(Debug, Clone)]
pub(crate) struct Resolved {
    pub(crate) discovery: core::ServerDiscovery,
    pub(crate) endpoint: ServerEndpoint,
    pub(crate) mode: AuthenticationMode,
    pub(crate) manifest_auth: Option<ManifestAuth>,
    pub(crate) databricks_workspace: Option<Url>,
    pub(crate) needs_setup: bool,
    pub(crate) info: Option<(ServerInfo, u64)>,
}

impl Resolved {
    pub(crate) fn recent_info(&self, now_ms: u64) -> Option<ServerInfo> {
        self.info
            .as_ref()
            .filter(|(_, at)| now_ms.saturating_sub(*at) < RECENT_READ_MS)
            .map(|(info, _)| info.clone())
    }
}

#[derive(Debug, Clone)]
pub(crate) struct RecentManifest {
    pub(crate) url: Url,
    pub(crate) discovery: core::ServerDiscovery,
    pub(crate) read_at_ms: u64,
}

pub(crate) fn databricks_discovery(url: &Url) -> core::ServerDiscovery {
    core::ServerDiscovery {
        base_url: server_url::display(&server_url::databricks_api_root(url)),
        server_name: None,
        server_version: None,
        min_client_version: None,
        auth_mode: None,
        native_redirect_uris: Vec::new(),
    }
}

pub(crate) async fn discover(
    transport: &CoreTransport,
    raw: &str,
    policy: UrlPolicy,
) -> Result<(Url, core::ServerDiscovery), CoreError> {
    let url = normalize(raw, policy)?;
    if server_url::is_databricks_workspace(&url) {
        return Ok((url.clone(), databricks_discovery(&url)));
    }
    let resp = transport.send(core::manifest_request(&url)).await?;
    Ok((url.clone(), core::discovery_from_response(&url, &resp)?))
}

pub(crate) async fn resolve(
    transport: &CoreTransport,
    raw: &str,
    policy: UrlPolicy,
    recent: Option<RecentManifest>,
    clock: &dyn Clock,
) -> Result<Resolved, CoreError> {
    let url = normalize(raw, policy)?;
    let now = clock.monotonic_ms();
    let known = recent
        .filter(|r| r.url == url && now.saturating_sub(r.read_at_ms) < RECENT_READ_MS)
        .map(|r| r.discovery);
    let read_info = async |req| transport.send(req).await.map(|r| (r, clock.monotonic_ms()));
    let early = (known.is_none() && !server_url::is_databricks_workspace(&url))
        .then(|| ServerEndpoint::new(url.as_str()).ok())
        .flatten();
    let (url, discovery, info_read) = match (known, early) {
        (Some(d), _) => (url, d, None),
        (None, Some(ep)) => {
            let req = mode::info_request(&ep)?;
            let ((url, d), info) =
                futures::future::try_join(discover(transport, raw, policy), async {
                    Ok(read_info(req).await)
                })
                .await?;
            let same = d.base_url == ep.base_url();
            (url, d, same.then_some(info))
        }
        (None, None) => {
            let (url, d) = discover(transport, raw, policy).await?;
            (url, d, None)
        }
    };
    let endpoint = ServerEndpoint::new(&discovery.base_url)?;
    if server_url::is_databricks_workspace(&url) {
        let mut ws = Url::parse(endpoint.origin()).map_err(invalid_url)?;
        if let Some(org) = endpoint.databricks_org_id() {
            ws.set_query(Some(&format!("o={org}")));
        }
        return Ok(Resolved {
            databricks_workspace: Some(ws),
            discovery,
            endpoint,
            mode: AuthenticationMode::Proxy,
            manifest_auth: None,
            needs_setup: false,
            info: None,
        });
    }
    let manifest_auth = discovery.auth_mode.clone().map(|mode| ManifestAuth {
        mode,
        session_cookie: None,
        native_redirect_uris: discovery.native_redirect_uris.clone(),
    });
    let (resp, at) = match info_read {
        Some(read) => read,
        None => read_info(mode::info_request(&endpoint)?).await,
    }?;
    let info = mode::info_from_response(&resp)?;
    let resolved = mode::discovery_from_info(&endpoint, manifest_auth.as_ref(), &info);
    Ok(Resolved {
        discovery,
        endpoint,
        mode: resolved.mode,
        manifest_auth,
        databricks_workspace: None,
        needs_setup: resolved.needs_setup,
        info: Some((info, at)),
    })
}

pub(crate) fn sign_in_methods(resolved: &Resolved, config: &HostConfig) -> Vec<SignInMethod> {
    if let Some(ws) = &resolved.databricks_workspace {
        return config
            .databricks
            .as_ref()
            .and_then(|s| {
                core::auth::databricks::OAuthConfiguration::new(&s.client_id, &s.redirect_url).ok()
            })
            .map(|cfg| SignInMethod::DatabricksWorkspace {
                workspace_host: ws.host_str().unwrap_or_default().to_owned(),
                loopback: cfg.is_loopback(),
                callback_host: cfg.callback_host().to_owned(),
                callback_path: cfg.callback_path().to_owned(),
            })
            .into_iter()
            .collect();
    }
    match &resolved.mode {
        AuthenticationMode::Accounts => vec![SignInMethod::Password],
        AuthenticationMode::Oidc => {
            let mut methods = Vec::new();
            match &config.oidc_redirect {
                OidcRedirect::PrivateScheme { redirect_uri }
                    if resolved
                        .manifest_auth
                        .as_ref()
                        .is_some_and(|a| a.accepts_native_redirect(redirect_uri)) =>
                {
                    methods.push(SignInMethod::Browser {
                        redirect_uri: redirect_uri.clone(),
                    });
                }
                OidcRedirect::Loopback { path } if resolved.manifest_auth.is_some() => {
                    methods.push(SignInMethod::LoopbackBrowser { path: path.clone() });
                }
                OidcRedirect::PrivateScheme { .. }
                | OidcRedirect::Loopback { .. }
                | OidcRedirect::None => {}
            }
            methods.push(SignInMethod::BrowserTicket);
            methods
        }
        AuthenticationMode::LocalSingleUser
        | AuthenticationMode::Proxy
        | AuthenticationMode::Unsupported { .. } => Vec::new(),
    }
}
