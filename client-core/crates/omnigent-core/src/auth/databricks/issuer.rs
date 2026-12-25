//! OAuth issuers and discovery.

use std::fmt;

use url::Url;

use super::error::DatabricksError;
use crate::auth::mode::ServerAuthentication;
use crate::http::{HttpHeader, HttpRequest, HttpResponse};
use crate::macros::{build, choose, fmt, methods};

const ACCOUNT_PREFIX: &str = "/oidc/accounts/";

/// A supported Databricks issuer: `https://<workspace host>/oidc` or `.../oidc/accounts/<id>`.
#[derive(Clone, PartialEq, Eq, Hash)]
pub struct OAuthIssuer {
    url: Url,
}

impl fmt::Debug for OAuthIssuer {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_tuple("OAuthIssuer")
            .field(&self.url.as_str())
            .finish()
    }
}

impl OAuthIssuer {
    methods! {
        /// Validates an issuer string.
        /// # Errors
        /// [`DatabricksError::InvalidIssuer`].
        pub fn parse(raw: &str) -> Result<Self, DatabricksError> {
            let url = Url::parse(raw).map_err(|_| DatabricksError::InvalidIssuer)?;
            if url.as_str() != raw { return Err(DatabricksError::InvalidIssuer); }
            Self::from_url(url)
        }
        /// The workspace issuer `https://<host>/oidc`.
        /// # Errors
        /// [`DatabricksError::InvalidIssuer`].
        pub fn workspace(workspace_origin: &Url) -> Result<Self, DatabricksError> {
            let mut url = workspace_origin.clone();
            url.set_path("/oidc");
            url.set_query(None);
            url.set_fragment(None);
            Self::from_url(url)
        }
        fn from_url(url: Url) -> Result<Self, DatabricksError> {
            let ok = url.scheme() == "https" && ServerAuthentication::for_url(&url) == ServerAuthentication::DatabricksWorkspace
                && url.username().is_empty() && url.password().is_none() && url.port().is_none()
                && url.query().is_none() && url.fragment().is_none() && is_supported_path(url.path());
            choose! { ok => Ok(Self { url }); Err(DatabricksError::InvalidIssuer) }
        }
        #[must_use] pub const fn url(&self) -> &Url => "Issuer URL." { &self.url }
        #[must_use] pub fn as_str(&self) -> &str => "Issuer string." { self.url.as_str() }
        #[must_use] pub fn is_account(&self) -> bool => "Whether account issuer (`/oidc/accounts/...`)." { self.url.path().starts_with(ACCOUNT_PREFIX) }
        #[must_use] pub fn discovery_url(&self) -> String => "`<issuer>/.well-known/openid-configuration`." { fmt! { "{}/.well-known/openid-configuration", self.url } }
        #[must_use] pub fn token_endpoint(&self) -> String => "`<issuer>/v1/token`." { fmt! { "{}/v1/token", self.url } }
        #[must_use] pub fn discovery_request(&self) -> HttpRequest => "Credential-free discovery `GET`." {
            build! { HttpRequest { method: "GET".into(), url: self.discovery_url(), headers: vec![HttpHeader::new("Accept", "application/json")], body: None } }
        }
        /// Checks discovery response status and JSON document.
        /// # Errors
        /// [`DatabricksError::InvalidDiscovery`].
        pub fn validate_discovery(&self, response: &HttpResponse) -> Result<(), DatabricksError> {
            if response.status != 200 { return Err(DatabricksError::InvalidDiscovery); }
            self.validate_discovery_document(&response.body)
        }
        /// Checks a discovery document body.
        /// # Errors
        /// [`DatabricksError::InvalidDiscovery`].
        pub fn validate_discovery_document(&self, body: &[u8]) -> Result<(), DatabricksError> {
            let doc: serde_json::Value = serde_json::from_slice(body).map_err(|_| DatabricksError::InvalidDiscovery)?;
            let ok = doc.get("issuer").and_then(serde_json::Value::as_str) == Some(self.as_str())
                && doc.get("token_endpoint").and_then(serde_json::Value::as_str) == Some(self.token_endpoint().as_str());
            choose! { ok => Ok(()); Err(DatabricksError::InvalidDiscovery) }
        }
    }
}

methods! {
    fn is_supported_path(path: &str) -> bool {
        path == "/oidc" || path.strip_prefix(ACCOUNT_PREFIX).is_some_and(|a| !a.is_empty() && a.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_'))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::testing::{APPS_DOMAIN, AZURE_WORKSPACE_DOMAIN, WORKSPACE_DOMAIN, response};
    use crate::testing::eqs;
    #[test]
    fn issuer_parsing_and_discovery_validation() {
        let (ws, acc, az) = (
            fmt! { "https://workspace.cloud.{WORKSPACE_DOMAIN}" },
            "https://accounts.cloud.databricks.com/oidc/accounts/test-account",
            fmt! { "https://accounts.{AZURE_WORKSPACE_DOMAIN}/oidc/accounts/test-account" },
        );
        for raw in [fmt! { "{ws}/oidc" }, acc.into(), az] {
            let iss = OAuthIssuer::parse(&raw).unwrap();
            eqs! { iss.discovery_url() => fmt! { "{raw}/.well-known/openid-configuration" }; iss.token_endpoint() => fmt! { "{raw}/v1/token" }; }
        }
        assert!(
            !OAuthIssuer::workspace(&Url::parse(&ws).unwrap())
                .unwrap()
                .is_account()
        );
        let host = fmt! { "workspace.cloud.{WORKSPACE_DOMAIN}" };
        for bad in [
            fmt! { "http://{host}/oidc" },
            "https://example.com/oidc".into(),
            fmt! { "https://my-app.{APPS_DOMAIN}/oidc" },
            fmt! { "https://{host}:8443/oidc" },
            "https://accounts.cloud.databricks.com/oidc/accounts/a/b".into(),
            "https://accounts.cloud.databricks.com/x/../oidc".into(),
            fmt! { "https://WORKSPACE.cloud.{WORKSPACE_DOMAIN}/oidc" },
        ] {
            assert_eq!(
                OAuthIssuer::parse(&bad),
                Err(DatabricksError::InvalidIssuer),
                "{bad}"
            );
        }
        let iss = OAuthIssuer::parse(acc).unwrap();
        let valid = fmt! { r#"{{"issuer":"{}","token_endpoint":"{}"}}"#, iss.as_str(), iss.token_endpoint() };
        let disc = |st| iss.validate_discovery(&response(st, "application/json", &valid));
        eqs! {
            (disc(200), disc(302)) => (Ok(()), Err(DatabricksError::InvalidDiscovery));
            iss.validate_discovery_document(br#"{"issuer":"https://example.com/oidc","token_endpoint":"https://example.com/t"}"#) => Err(DatabricksError::InvalidDiscovery);
        }
    }
}
