//! Server discovery from `/.well-known/omnigent.json`.

use omnigent_protocol::{AuthMode, ServerManifest, manifest::MANIFEST_PATH};
use url::Url;

use crate::error::CoreError;
use crate::http::{HttpHeader, HttpRequest, HttpResponse};
use crate::macros::{build, fmt, methods, pub_structs};
use crate::server_url;

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ServerDiscovery { pub base_url: String, pub server_name: Option<String>, pub server_version: Option<String>, pub min_client_version: Option<String>, pub auth_mode: Option<AuthMode>, pub native_redirect_uris: Vec<String> }
}

impl ServerDiscovery {
    methods! {
        fn baseline(base_url: &Url) -> Self { build! { Self { base_url: server_url::display(base_url), server_name: None, server_version: None, min_client_version: None, auth_mode: None, native_redirect_uris: Vec::new() } } }
        fn from_manifest(base_url: &Url, manifest: ServerManifest) -> Self {
            let (auth_mode, native_redirect_uris) = manifest.auth.map_or_else(|| (None, Vec::new()), |a| (Some(a.mode), a.native_redirect_uris));
            build! { Self { base_url: server_url::display(base_url), server_name: manifest.server_name, server_version: manifest.server_version, min_client_version: manifest.min_desktop_version, auth_mode, native_redirect_uris } }
        }
    }
}

methods! {
    #[must_use] pub fn manifest_request(server: &Url) -> HttpRequest => "`GET <origin>/.well-known/omnigent.json`; the manifest lives at the origin, not under the mount." {
        build! { HttpRequest { method: "GET".into(), url: fmt! { "{}{MANIFEST_PATH}", server_url::origin(server) }, headers: vec![HttpHeader::new("Accept", "application/json")], body: None } }
    }
    pub fn discovery_from_response(server: &Url, response: &HttpResponse) -> Result<ServerDiscovery, CoreError> => "Maps the response to [`manifest_request`].\n# Errors\n[`CoreError::HttpStatus`] for an unexpected status, [`CoreError::Decode`] for a body that is not a manifest." {
        if response.status == 404 { return Ok(ServerDiscovery::baseline(server)); }
        if !(200..300).contains(&response.status) { return Err(CoreError::HttpStatus { status: response.status, body: String::from_utf8_lossy(&response.body).into_owned() }); }
        let ct = response.header("Content-Type").map(str::to_ascii_lowercase).unwrap_or_default();
        if ct.contains("text/html") { return Ok(ServerDiscovery::baseline(server)); }
        if !ct.contains("json") { return Err(CoreError::Decode { message: fmt! { "expected a JSON manifest, got content-type {:?}", response.header("Content-Type").unwrap_or("<none>") } }); }
        let manifest = ServerManifest::from_json(&response.body).map_err(|e| CoreError::Decode { message: fmt! { "{MANIFEST_PATH}: {e}" } })?;
        Ok(ServerDiscovery::from_manifest(server, manifest))
    }
}
