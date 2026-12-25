//! Credential scopes: which saved grant a workspace URL uses.

use url::Url;

use super::config::OAuthConfiguration;
use super::error::DatabricksError;
use super::query;
use crate::auth::{SecureStoreKey, mode::ServerAuthentication};
use crate::macros::{build, fmt, lut, methods, pub_structs};

pub_structs! {
    /// One saved grant: the normalized workspace origin, the optional `o=` id, and the client id.
    #[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)] pub struct CredentialScope { workspace_origin: String, origin_url: Url, client_id: String, workspace_id: Option<String> }
}

impl CredentialScope {
    methods! {
        pub fn new(workspace_url: &Url, configuration: &OAuthConfiguration) -> Result<Self, DatabricksError> => "The scope for `workspace_url` under `configuration`.\n# Errors\n[`DatabricksError::InvalidWorkspace`] unless the URL is `https` on a Databricks workspace host with no userinfo and no port other than 443, and carries at most one `o=` whose value is a non-empty ASCII decimal string." {
            let host = workspace_url.host_str().filter(|h| !h.is_empty()).ok_or(DatabricksError::InvalidWorkspace)?;
            if workspace_url.scheme() != "https" || ServerAuthentication::for_host(Some(host)) != ServerAuthentication::DatabricksWorkspace || !workspace_url.username().is_empty() || workspace_url.password().is_some() || workspace_url.port().is_some_and(|p| p != 443) {
                return Err(DatabricksError::InvalidWorkspace);
            }
            let workspace_origin = fmt! { "https://{}", host.to_ascii_lowercase() };
            let origin_url = Url::parse(&workspace_origin).map_err(|_| DatabricksError::InvalidWorkspace)?;
            Ok(build! { Self { workspace_origin, origin_url, client_id: configuration.client_id().to_owned(), workspace_id: workspace_id(workspace_url)? } })
        }
        #[must_use] pub fn workspace_origin(&self) -> &str => "`https://<host>`, without a trailing slash." { &self.workspace_origin }
        #[must_use] pub const fn workspace_origin_url(&self) -> &Url => "The workspace origin as a URL (path `/`)." { &self.origin_url }
        #[must_use] pub fn host(&self) -> &str => "The workspace host, lowercase." { self.workspace_origin.strip_prefix("https://").unwrap_or(&self.workspace_origin) }
        #[must_use] pub fn client_id(&self) -> &str => "The exact OAuth client id." { &self.client_id }
        #[must_use] pub fn workspace_id(&self) -> Option<&str> => "The `o=` workspace id, when the URL selected one." { self.workspace_id.as_deref() }
        #[must_use] pub fn account(&self) -> String => "The Keychain account string." {
            let base = fmt! { "{}:{}{}", self.workspace_origin.len(), self.workspace_origin, self.client_id };
            self.workspace_id.as_ref().map_or_else(|| base.clone(), |id| fmt! { "o:{}:{id}:{base}", id.len() })
        }
        #[must_use] pub fn store_key(&self) -> SecureStoreKey => "Where the host's secure store keeps this scope's credential record." { SecureStoreKey::new(SecureStoreKey::DATABRICKS_NAMESPACE, self.account()) }
    }
}

methods! {
    fn workspace_id(url: &Url) -> Result<Option<String>, DatabricksError> {
        let Some(raw) = url.query() else { return Ok(None); };
        let items = query::items(raw).ok_or(DatabricksError::InvalidWorkspace)?;
        lut! { query::values(&items, "o").as_slice(); [] => Ok(None); [Some(v)] if is_decimal_id(v) => Ok(Some((*v).to_owned())); _ => Err(DatabricksError::InvalidWorkspace); }
    }
    pub(super) fn is_decimal_id(value: &str) -> bool { !value.is_empty() && value.bytes().all(|b| b.is_ascii_digit()) }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::databricks::test_support::{config_with, scope};
    use crate::auth::testing::{AZURE_WORKSPACE_DOMAIN, WORKSPACE_DOMAIN};
    use crate::testing::eqs;

    #[test]
    fn scope_canonicalizes_isolates_org_and_client_and_validates_org_query() {
        let base = format!("https://dbc-123.cloud.{WORKSPACE_DOMAIN}");
        let legacy = scope(&format!(
            "https://DBC-123.cloud.{WORKSPACE_DOMAIN}:443/omnigent?view=chat#view"
        ));
        let org1 = scope(&format!("{base}/omnigent?o=123"));
        let org1_same = scope(&format!("{base}/omnigent/c/abc?view=chat&o=123#frag"));
        eqs! {
            legacy => scope(&base); legacy.store_key().namespace => SecureStoreKey::DATABRICKS_NAMESPACE;
            legacy.account() => format!("{}:{base}test-client", base.len());
            (&org1, org1.workspace_id()) => (&org1_same, Some("123"));
            org1.account() => format!("o:3:123:{}:{base}test-client", base.len());
        }
        assert_ne!(
            legacy,
            CredentialScope::new(&Url::parse(&base).unwrap(), &config_with("other-client"))
                .unwrap()
        );
        assert_ne!(
            legacy,
            scope(&format!("https://adb-123.{AZURE_WORKSPACE_DOMAIN}"))
        );
        assert_ne!(
            org1.account(),
            scope(&format!("{base}/omnigent?o=456")).account()
        );
        let cfg = config_with("test-client");
        for bad in ["o=", "o=123&o=456", "o=abc", "o=-1"] {
            assert_eq!(
                CredentialScope::new(
                    &Url::parse(&format!("{base}/omnigent?{bad}")).unwrap(),
                    &cfg
                ),
                Err(DatabricksError::InvalidWorkspace),
                "{bad}"
            );
        }
    }
}
