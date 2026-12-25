//! User-facing connection-error text and recovery bookkeeping.

use url::Url;

use crate::macros::{pub_enums, pub_structs};
use crate::server_url;

/// Foundation's `NSURLErrorDomain`.
pub const NS_URL_ERROR_DOMAIN: &str = "NSURLErrorDomain";
/// `NSURLErrorCancelled`.
pub const NS_URL_ERROR_CANCELLED: i64 = -999;
/// `NSURLErrorCannotFindHost`.
pub const NS_URL_ERROR_CANNOT_FIND_HOST: i64 = -1003;
/// `NSURLErrorDNSLookupFailed`.
pub const NS_URL_ERROR_DNS_LOOKUP_FAILED: i64 = -1006;

/// The message for a DNS failure on a managed (Jamf-compliance-gated) device.
pub const JAMF_COMPLIANCE_MESSAGE: &str =
    "Couldn\u{2019}t reach the server. Check your device\u{2019}s compliance status in Jamf.";

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct PlatformError => "A platform error as the host reports it." {
        pub domain: String => "The error domain (`NSURLErrorDomain` for URL loading).",
        pub code: i64 => "The domain's code.",
        pub localized_description: String => "The platform's localized description, shown verbatim when nothing better applies.",
    }
}

impl PlatformError {
    /// Whether this is a URL-loading DNS failure (cannot find host, DNS lookup failed).
    #[must_use]
    pub fn is_dns_failure(&self) -> bool {
        self.domain == NS_URL_ERROR_DOMAIN
            && matches!(
                self.code,
                NS_URL_ERROR_CANNOT_FIND_HOST | NS_URL_ERROR_DNS_LOOKUP_FAILED
            )
    }

    /// Whether this is URL loading's own cancellation.
    #[must_use]
    pub fn is_cancellation(&self) -> bool {
        self.domain == NS_URL_ERROR_DOMAIN && self.code == NS_URL_ERROR_CANCELLED
    }
}

/// The message for a failed connection: the Jamf compliance hint for DNS failures when internal features are enabled, otherwise the platform's own message.
#[must_use]
pub fn connection_error_message(error: &PlatformError, internal_features: bool) -> String {
    if internal_features && error.is_dns_failure() {
        JAMF_COMPLIANCE_MESSAGE.to_owned()
    } else {
        error.localized_description.clone()
    }
}

/// What a page-load failure should show, or `None` when it must be ignored.
#[must_use]
pub fn navigation_failure_message(
    error: &PlatformError,
    failed_url: &Url,
    pinned_origin: &str,
    internal_features: bool,
) -> Option<String> {
    if error.is_cancellation() || server_url::origin(failed_url) != pinned_origin {
        return None;
    }
    Some(connection_error_message(error, internal_features))
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct RecoveryPage => "A page to restore after recovery, valid only for the destination it was recorded for." {
        pub url: String => "The page to restore.",
        pub initial_url: String => "The connection destination it was recorded under.",
    }
}

impl RecoveryPage {
    /// The page, if `current_initial_url` is exactly the recorded destination.
    #[must_use]
    pub fn url_for(&self, current_initial_url: &str) -> Option<&str> {
        (current_initial_url == self.initial_url).then_some(self.url.as_str())
    }
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum ConnectionIntent => "Whether a connection is a silent recovery or an explicit connect." {
        Recover => "Re-establish the session the user was already in.",
        Connect => "A fresh connect.",
    }
}

/// A recovery started for one destination.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecoveryIntent {
    /// The destination the recovery was started for.
    pub initial_url: String,
}

impl RecoveryIntent {
    /// The intent for `current_initial_url`.
    #[must_use]
    pub fn intent_for(&self, current_initial_url: &str) -> ConnectionIntent {
        if current_initial_url == self.initial_url {
            ConnectionIntent::Recover
        } else {
            ConnectionIntent::Connect
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn error_messages_and_recovery_matching() {
        let err = |domain: &str, code, desc: &str| PlatformError {
            domain: domain.into(),
            code,
            localized_description: desc.into(),
        };
        let dns = err(
            NS_URL_ERROR_DOMAIN,
            NS_URL_ERROR_CANNOT_FIND_HOST,
            "Serveur introuvable",
        );
        let timeout = err(NS_URL_ERROR_DOMAIN, -1001, "timeout");
        let other = err("Other", NS_URL_ERROR_DNS_LOOKUP_FAILED, "x");
        assert_eq!(
            connection_error_message(&dns, true),
            JAMF_COMPLIANCE_MESSAGE
        );
        assert_eq!(connection_error_message(&dns, false), "Serveur introuvable");
        assert_eq!(connection_error_message(&timeout, true), "timeout");
        assert_eq!(connection_error_message(&other, true), "x");
        let nav = |e, u| {
            navigation_failure_message(e, &Url::parse(u).unwrap(), "https://server.invalid", true)
        };
        let cancel = err(NS_URL_ERROR_DOMAIN, NS_URL_ERROR_CANCELLED, "c");
        assert_eq!(
            nav(&dns, "https://server.invalid").as_deref(),
            Some(JAMF_COMPLIANCE_MESSAGE)
        );
        assert_eq!(nav(&cancel, "https://server.invalid"), None);
        assert_eq!(nav(&dns, "https://other.invalid"), None);
        let page = RecoveryPage {
            url: "https://omnigent.example.com/c/old".into(),
            initial_url: "https://omnigent.example.com".into(),
        };
        assert_eq!(
            page.url_for("https://omnigent.example.com"),
            Some("https://omnigent.example.com/c/old")
        );
        assert_eq!(page.url_for("https://other.example.com"), None);
        let ws = "https://workspace.example.com/ml/omnigents?o=1";
        let intent = RecoveryIntent {
            initial_url: ws.into(),
        };
        assert_eq!(intent.intent_for(ws), ConnectionIntent::Recover);
        assert_eq!(
            intent.intent_for("https://workspace.example.com/ml/omnigents/c/x?o=1"),
            ConnectionIntent::Connect
        );
    }
}
