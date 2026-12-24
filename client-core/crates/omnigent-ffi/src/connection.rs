//! Host connection policy, server resolution, deep links, and local host alias parsing.

use omnigent_core as core;
use omnigent_core::auth::endpoint::ServerEndpoint;
use omnigent_core::auth::mode::{self, AuthenticationMode, ServerInfo};
use omnigent_core::deeplink as deeplink_core;
pub use omnigent_core::deeplink::{DeepLinkPolicy, DeepLinkRoute};
use omnigent_core::http::HttpTransport as _;
use omnigent_core::server_url;
use omnigent_protocol::manifest::ManifestAuth;
use url::Url;

use crate::errors::{CoreError, core_error};
use crate::events::SignInMethod;
use crate::host::Clock;
use crate::macros::{export_fns, ffi_records};
use crate::runtime::CoreTransport;

/// Which server URLs a build accepts.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "build URL policy variants")]
pub enum UrlPolicy {
    Development,
    Release,
}

/// How this app receives the native OIDC callback.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "OIDC redirect strategy variants")]
pub enum OidcRedirect {
    PrivateScheme { redirect_uri: String },
    Loopback { path: String },
    None,
}

ffi_records! {
    /// Public Databricks OAuth client settings.
    [Clone, PartialEq, Eq]
    pub struct DatabricksOAuthSettings { client_id: String, redirect_url: String }
    /// Host build configuration and feature paths.
    [Clone, PartialEq, Eq]
    pub struct HostConfig {
        url_policy: UrlPolicy,
        oidc_redirect: OidcRedirect,
        #[uniffi(default)] databricks: Option<DatabricksOAuthSettings>,
        #[uniffi(default)] cache_directory: Option<String>,
        #[uniffi(default)] timezone: Option<String>,
    }
    /// A desktop launcher's acknowledgment request.
    [Clone, PartialEq, Eq]
    pub struct DeepLinkAcknowledgment { port: u16, nonce: String, callback_path: String }
    /// A parsed `omnigent://` link.
    [Clone, PartialEq, Eq]
    pub struct DeepLink {
        origin: String, host: String, port: Option<u16>, is_loopback: bool,
        route: DeepLinkRoute, path: String, acknowledgment: Option<DeepLinkAcknowledgment>,
    }
}

const LOOPBACK_HOSTS: [&str; 4] = ["localhost", "127.0.0.1", "[::1]", "::1"];

pub(crate) fn normalize(raw: &str, policy: UrlPolicy) -> Result<Url, CoreError> {
    let invalid = |message: String| CoreError::InvalidUrl { message };
    let url = server_url::normalize(raw, true).map_err(|error| invalid(error.to_string()))?;
    let loopback = url
        .host_str()
        .is_some_and(|host| LOOPBACK_HOSTS.contains(&host));
    if policy == UrlPolicy::Release && url.scheme() == "http" && !loopback {
        return Err(invalid(
            server_url::ServerUrlError::InsecureHttpNotAllowed.to_string(),
        ));
    }
    Ok(url)
}

export_fns! {
    /// Normalizes `server_url` without making a network request.
    fn normalize_server_url(server_url: String, policy: UrlPolicy) -> Result<String, CoreError>
        => normalize(&server_url, policy).map(|url| server_url::display(&url));
    /// Reads host alias keys from the local provider's TOML configuration.
    fn configured_host_aliases(document: String) -> Option<Vec<String>> => {
        let root = document.parse::<toml::Table>().ok()?;
        let Some(instances) = root.get("instance") else {
            return Some(Vec::new());
        };
        instances
            .as_table()?
            .iter()
            .map(|(name, settings)| settings.as_table().map(|_| name.clone()))
            .collect()
    };
    /// Parses an `omnigent://` link with `policy`.
    fn parse_deep_link(raw: String, policy: DeepLinkPolicy) -> Result<DeepLink, CoreError> => {
        let link = deeplink_core::OmnigentDeepLink::parse_with(&raw, policy).map_err(core_error)?;
        Ok(DeepLink {
            origin: link.origin.serialized(),
            host: link.origin.host().to_owned(),
            port: link.origin.port(),
            is_loopback: link.origin.is_loopback(),
            path: link.route.path(),
            route: link.route,
            acknowledgment: link.acknowledgment.map(|ack| DeepLinkAcknowledgment {
                port: ack.port(),
                nonce: ack.nonce().to_owned(),
                callback_path: ack.callback_path(),
            }),
        })
    };
    /// Builds the web URL that opens `route` on `server_url`.
    fn conversation_url(server_url: String, route: DeepLinkRoute) -> Result<String, CoreError> => {
        let url = Url::parse(&server_url).map_err(|error| CoreError::InvalidUrl {
            message: format!("{server_url}: {error}"),
        })?;
        deeplink_core::conversation_url(&url, &route)
            .map(String::from)
            .map_err(|error| CoreError::InvalidUrl { message: error.to_string() })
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
            .filter(|(_, read_at_ms)| now_ms.saturating_sub(*read_at_ms) < RECENT_READ_MS)
            .map(|(info, _)| info.clone())
    }
}

#[derive(Debug, Clone)]
pub(crate) struct RecentManifest {
    pub(crate) url: Url,
    pub(crate) discovery: core::ServerDiscovery,
    pub(crate) read_at_ms: u64,
}

impl RecentManifest {
    fn reusable(self, url: &Url, now_ms: u64) -> Option<core::ServerDiscovery> {
        (self.url == *url && now_ms.saturating_sub(self.read_at_ms) < RECENT_READ_MS)
            .then_some(self.discovery)
    }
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

pub(crate) fn invalid_origin(error: url::ParseError) -> CoreError {
    CoreError::InvalidUrl {
        message: error.to_string(),
    }
}

pub(crate) fn databricks_workspace(endpoint: &ServerEndpoint) -> Result<Url, CoreError> {
    let mut workspace = Url::parse(endpoint.origin()).map_err(invalid_origin)?;
    if let Some(org) = endpoint.databricks_org_id() {
        workspace.set_query(Some(&format!("o={org}")));
    }
    Ok(workspace)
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
    let response = transport
        .send(core::manifest_request(&url))
        .await
        .map_err(CoreError::from)?;
    let discovery = core::discovery_from_response(&url, &response).map_err(CoreError::from)?;
    Ok((url, discovery))
}

pub(crate) async fn resolve(
    transport: &CoreTransport,
    raw: &str,
    policy: UrlPolicy,
    recent: Option<RecentManifest>,
    clock: &dyn Clock,
) -> Result<Resolved, CoreError> {
    let url = normalize(raw, policy)?;
    let known = recent.and_then(|recent| recent.reusable(&url, clock.monotonic_ms()));
    let read_info = async |request| {
        transport
            .send(request)
            .await
            .map(|response| (response, clock.monotonic_ms()))
    };
    let early_info = (known.is_none() && !server_url::is_databricks_workspace(&url))
        .then(|| ServerEndpoint::new(url.as_str()))
        .and_then(Result::ok);
    let (url, discovery, info_read) = match (known, early_info) {
        (Some(discovery), _) => (url, discovery, None),
        (None, Some(endpoint)) => {
            let info_request = mode::info_request(&endpoint).map_err(CoreError::from)?;
            let ((url, discovery), info) =
                futures::future::try_join(discover(transport, raw, policy), async {
                    Ok(read_info(info_request).await)
                })
                .await?;
            let same = discovery.base_url == endpoint.base_url();
            (url, discovery, same.then_some(info))
        }
        (None, None) => {
            let (url, discovery) = discover(transport, raw, policy).await?;
            (url, discovery, None)
        }
    };
    let endpoint = ServerEndpoint::new(&discovery.base_url).map_err(CoreError::from)?;
    if server_url::is_databricks_workspace(&url) {
        return Ok(Resolved {
            databricks_workspace: Some(databricks_workspace(&endpoint)?),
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
    let (response, read_at_ms) = match info_read {
        Some(read) => read,
        None => read_info(mode::info_request(&endpoint).map_err(CoreError::from)?).await,
    }
    .map_err(CoreError::from)?;
    let info = mode::info_from_response(&response).map_err(CoreError::from)?;
    let resolved = mode::discovery_from_info(&endpoint, manifest_auth.as_ref(), &info);
    Ok(Resolved {
        discovery,
        endpoint,
        mode: resolved.mode,
        manifest_auth,
        databricks_workspace: None,
        needs_setup: resolved.needs_setup,
        info: Some((info, read_at_ms)),
    })
}

pub(crate) fn sign_in_methods(resolved: &Resolved, config: &HostConfig) -> Vec<SignInMethod> {
    let redirect = &config.oidc_redirect;
    if let Some(workspace) = &resolved.databricks_workspace {
        return config
            .databricks
            .as_ref()
            .and_then(|settings| {
                core::auth::databricks::OAuthConfiguration::new(
                    &settings.client_id,
                    &settings.redirect_url,
                )
                .ok()
            })
            .map(|configuration| SignInMethod::DatabricksWorkspace {
                workspace_host: workspace.host_str().unwrap_or_default().to_owned(),
                loopback: configuration.is_loopback(),
                callback_host: configuration.callback_host().to_owned(),
                callback_path: configuration.callback_path().to_owned(),
            })
            .into_iter()
            .collect();
    }
    match &resolved.mode {
        AuthenticationMode::Accounts => vec![SignInMethod::Password],
        AuthenticationMode::Oidc => {
            let mut methods = Vec::new();
            let accepts = |uri: &str| {
                resolved
                    .manifest_auth
                    .as_ref()
                    .is_some_and(|auth| auth.accepts_native_redirect(uri))
            };
            match redirect {
                OidcRedirect::PrivateScheme { redirect_uri } if accepts(redirect_uri) => {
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
