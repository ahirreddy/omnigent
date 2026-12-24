//! Host HTTP transport contract.

use std::fmt;
use std::future::Future;

/// One HTTP header. Names compare case-insensitively.
#[derive(Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct HttpHeader {
    /// Header name as sent or received.
    pub name: String,
    /// Header value.
    pub value: String,
}

impl HttpHeader {
    /// A header from a name and value.
    pub fn new(name: impl Into<String>, value: impl Into<String>) -> Self {
        Self {
            name: name.into(),
            value: value.into(),
        }
    }
}

/// A request the core asks the host to send.
///
/// `Debug` redacts the query string, credential headers and the body, which can carry tokens.
#[derive(Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct HttpRequest {
    /// HTTP method, upper case.
    pub method: String,
    /// Absolute URL.
    pub url: String,
    /// Headers to send, in order.
    pub headers: Vec<HttpHeader>,
    /// Request body, if any.
    pub body: Option<Vec<u8>>,
}

/// The final response to an [`HttpRequest`], whatever its status.
///
/// `Debug` redacts credential headers and the body, which can carry tokens.
#[derive(Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct HttpResponse {
    /// HTTP status code.
    pub status: u16,
    /// Response headers, in order.
    pub headers: Vec<HttpHeader>,
    /// Response body.
    pub body: Vec<u8>,
}

impl HttpResponse {
    /// First header named `name`, compared case-insensitively.
    #[must_use]
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|header| header.name.eq_ignore_ascii_case(name))
            .map(|header| header.value.as_str())
    }
}

const SENSITIVE_HEADERS: [&str; 5] = [
    "authorization",
    "cookie",
    "set-cookie",
    "proxy-authorization",
    "x-omnigent-code-verifier",
];

impl fmt::Debug for HttpHeader {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let sensitive = SENSITIVE_HEADERS
            .iter()
            .any(|name| self.name.eq_ignore_ascii_case(name));
        let value = if sensitive {
            "<redacted>"
        } else {
            self.value.as_str()
        };
        formatter
            .debug_struct("HttpHeader")
            .field("name", &self.name)
            .field("value", &value)
            .finish()
    }
}

struct RedactedHeaders<'a>(&'a [HttpHeader]);

impl fmt::Debug for RedactedHeaders<'_> {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_list()
            .entries(self.0.iter().map(|header| {
                let sensitive = SENSITIVE_HEADERS
                    .iter()
                    .any(|name| header.name.eq_ignore_ascii_case(name));
                let value = if sensitive {
                    "<redacted>"
                } else {
                    header.value.as_str()
                };
                (header.name.as_str(), value)
            }))
            .finish()
    }
}

struct RedactedBody(Option<usize>);

impl fmt::Debug for RedactedBody {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.0 {
            Some(length) => write!(formatter, "<{length} bytes>"),
            None => formatter.write_str("None"),
        }
    }
}

impl fmt::Debug for HttpRequest {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let url = self.url.split_once('?').map_or_else(
            || self.url.clone(),
            |(path, _)| format!("{path}?<redacted>"),
        );
        formatter
            .debug_struct("HttpRequest")
            .field("method", &self.method)
            .field("url", &url)
            .field("headers", &RedactedHeaders(&self.headers))
            .field("body", &RedactedBody(self.body.as_ref().map(Vec::len)))
            .finish()
    }
}

impl fmt::Debug for HttpResponse {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("HttpResponse")
            .field("status", &self.status)
            .field("headers", &RedactedHeaders(&self.headers))
            .field("body", &RedactedBody(Some(self.body.len())))
            .finish()
    }
}

/// Why the host could not produce an HTTP response. Any status code, including 4xx/5xx, is a
/// response, not a transport error.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Error))]
pub enum TransportError {
    /// No connection to the server was made, so nothing was sent: no network path, or the
    /// server refused the connection or could not be found.
    Offline {
        /// Host-provided detail.
        message: String,
    },
    /// The request did not finish in time.
    Timeout {
        /// Host-provided detail.
        message: String,
    },
    /// The request was cancelled.
    Cancelled,
    /// TLS negotiation or certificate validation failed.
    Tls {
        /// Host-provided detail.
        message: String,
    },
    /// Any other transport failure.
    Other {
        /// Host-provided detail.
        message: String,
    },
}

impl TransportError {
    /// Whether the request never left the host, so a write that failed this way was not
    /// delivered. Every other failure may have reached the server.
    #[must_use]
    pub const fn is_unsent(&self) -> bool {
        matches!(self, Self::Offline { .. })
    }
}

impl fmt::Display for TransportError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Offline { message } => write!(f, "offline: {message}"),
            Self::Timeout { message } => write!(f, "timed out: {message}"),
            Self::Cancelled => f.write_str("request cancelled"),
            Self::Tls { message } => write!(f, "TLS error: {message}"),
            Self::Other { message } => f.write_str(message),
        }
    }
}

impl std::error::Error for TransportError {}

#[cfg(feature = "uniffi")]
impl From<uniffi::UnexpectedUniFFICallbackError> for TransportError {
    fn from(error: uniffi::UnexpectedUniFFICallbackError) -> Self {
        Self::Other {
            message: format!("unexpected transport error: {}", error.reason),
        }
    }
}

/// Sends one request and returns the final response.
///
/// Hosts must not follow redirects (a 3xx is returned as-is), must not add cookies or caching the
/// request did not ask for, and must report cancellation as [`TransportError::Cancelled`].
pub trait HttpTransport {
    /// Sends `request`.
    fn send(
        &self,
        request: HttpRequest,
    ) -> impl Future<Output = Result<HttpResponse, TransportError>>;
}

#[cfg(test)]
mod tests {
    use super::{HttpHeader, HttpRequest, HttpResponse, TransportError};

    #[test]
    fn transport_errors_unsent_and_debug_redaction() {
        use TransportError as E;

        let tls = E::Tls {
            message: "bad cert".into(),
        };
        let other = E::Other {
            message: "odd".into(),
        };
        assert_eq!(tls.to_string(), "TLS error: bad cert");
        assert_eq!(other.to_string(), "odd");
        assert!(
            E::Offline {
                message: "d".into()
            }
            .is_unsent()
        );
        for sent in [
            E::Timeout {
                message: "d".into(),
            },
            E::Cancelled,
            tls,
            other,
        ] {
            assert!(!sent.is_unsent(), "{sent}");
        }

        let req = HttpRequest {
            method: "POST".into(),
            url: "https://example.test/oauth/token?code=secret-code".into(),
            headers: vec![
                HttpHeader::new("Authorization", "Bearer secret-token"),
                HttpHeader::new("Accept", "application/json"),
            ],
            body: Some(b"refresh_token=secret-refresh".to_vec()),
        };
        let dbg = format!("{req:?}");
        assert!(!dbg.contains("secret") && dbg.contains("application/json"));
        assert!(dbg.contains("<28 bytes>"));
        let resp = HttpResponse {
            status: 200,
            headers: vec![HttpHeader::new("Set-Cookie", "session=secret-cookie")],
            body: b"{\"access_token\":\"secret-access\"}".to_vec(),
        };
        assert!(!format!("{resp:?}").contains("secret"));
    }
}
