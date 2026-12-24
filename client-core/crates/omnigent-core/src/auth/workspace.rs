//! Databricks workspace mount discovery by probe.
//!
//! Port of `WorkspaceURLExpander.expandIfNeeded` and `SameOriginRedirectHandler`. A bare https
//! root whose `HEAD /` answers `server: databricks` is a workspace, so the Omnigent UI lives
//! under [`server_url::WORKSPACE_UI_PATH`]. The host transport never follows redirects, so the
//! core follows only same-origin ones itself: a cross-origin 3xx is the final answer and the
//! probe never talks to a host the user did not approve.

use url::Url;

use super::mode::ServerAuthentication;
use crate::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use crate::server_url;

/// Same-origin redirects followed before giving up.
pub const MAX_PROBE_REDIRECTS: usize = 5;

/// The workspace UI URL for `url`, or `url` unchanged.
///
/// No probe is sent for non-https URLs, URLs that already carry a path, or Databricks Apps hosts
/// (which share the workspace server header but serve their UI at the root).
///
/// # Errors
///
/// The host transport's error: an unreachable server is reported, not mistaken for "not a
/// workspace".
#[allow(
    clippy::future_not_send,
    reason = "Send-ness follows the host transport; WASM transports are !Send by design"
)]
pub async fn expand_if_needed<T: HttpTransport>(
    transport: &T,
    url: &Url,
) -> Result<Url, TransportError> {
    if url.scheme() != "https"
        || !server_url::is_bare_root(url)
        || ServerAuthentication::for_url(url) == ServerAuthentication::DatabricksApp
    {
        return Ok(url.clone());
    }
    let origin = server_url::origin(url);
    let mut target = format!("{origin}/");
    for _ in 0..=MAX_PROBE_REDIRECTS {
        let response = transport.send(probe_request(&target)).await?;
        match next_probe_target(&origin, &target, &response) {
            Some(next) => target = next,
            None => {
                return Ok(if is_databricks_response(&response) {
                    server_url::with_workspace_mount(url)
                } else {
                    url.clone()
                });
            }
        }
    }
    Ok(url.clone())
}

/// `HEAD target`, no cookies.
#[must_use]
pub fn probe_request(target: &str) -> HttpRequest {
    HttpRequest {
        method: "HEAD".into(),
        url: target.to_owned(),
        headers: Vec::new(),
        body: None,
    }
}

/// The same-origin target a 3xx points at, or `None` when the response is final (not a
/// redirect, no usable `Location`, or a different origin).
#[must_use]
pub fn next_probe_target(origin: &str, current: &str, response: &HttpResponse) -> Option<String> {
    if !(300..=399).contains(&response.status) {
        return None;
    }
    let location = response.header("Location")?;
    let next = Url::parse(current).ok()?.join(location).ok()?;
    (server_url::origin(&next) == origin).then(|| next.into())
}

/// Whether the response came from Databricks: `server: databricks`, any case.
#[must_use]
pub fn is_databricks_response(response: &HttpResponse) -> bool {
    response
        .header("server")
        .is_some_and(|server| server.eq_ignore_ascii_case("databricks"))
}

#[cfg(test)]
mod tests {
    use futures::executor::block_on;

    use super::*;
    use crate::auth::testing::{APPS_DOMAIN, ScriptedTransport};
    use crate::http::HttpHeader;

    #[allow(clippy::unnecessary_wraps, reason = "matches ScriptedTransport::push")]
    fn head(status: u16, headers: &[(&str, &str)]) -> Result<HttpResponse, TransportError> {
        let headers = headers
            .iter()
            .map(|(n, v)| HttpHeader::new(*n, *v))
            .collect();
        Ok(HttpResponse {
            status,
            headers,
            body: Vec::new(),
        })
    }

    #[test]
    fn probe_expansion_skips_redirects_and_timeouts() {
        let exp = |t: &ScriptedTransport, u: &str| {
            block_on(expand_if_needed(t, &Url::parse(u).unwrap()))
                .unwrap()
                .to_string()
        };
        let t = ScriptedTransport::new();
        t.push(head(200, &[("server", "databricks")]));
        assert_eq!(
            exp(&t, "https://workspace.example.com"),
            "https://workspace.example.com/omnigent"
        );
        let req = t.take().remove(0);
        assert_eq!((req.method.as_str(), req.headers), ("HEAD", vec![]));

        t.push(head(200, &[("server", "nginx")]));
        assert_eq!(
            exp(&t, "https://app.example.com"),
            "https://app.example.com/"
        );

        let skipped = ScriptedTransport::new();
        let mounted = "https://workspace.example.com/omnigent";
        assert_eq!(exp(&skipped, mounted), mounted);
        let app = format!("https://my-app.aws.{APPS_DOMAIN}");
        assert_eq!(exp(&skipped, &app), format!("{app}/"));
        assert_eq!(skipped.take(), []);
        t.push(head(200, &[("server", "databricks")]));
        let fake = "https://databricksapps.com.example.org";
        assert_eq!(exp(&t, fake), format!("{fake}/omnigent"));
        t.take();

        t.push(head(302, &[("location", "https://localhost:9999/")]));
        assert_eq!(
            (exp(&t, "https://localhost:8443"), t.take().len()),
            ("https://localhost:8443/".into(), 1)
        );
        t.push(head(302, &[("location", "/elsewhere")]));
        t.push(head(200, &[("server", "databricks")]));
        assert_eq!(
            exp(&t, "https://localhost:8443"),
            "https://localhost:8443/omnigent"
        );
        assert_eq!(t.take()[1].url, "https://localhost:8443/elsewhere");

        for _ in 0..=MAX_PROBE_REDIRECTS {
            t.push(head(302, &[("location", "/loop")]));
        }
        assert_eq!(exp(&t, "https://h.example.com"), "https://h.example.com/");
        let to = TransportError::Timeout {
            message: "8s".into(),
        };
        t.fail(to.clone());
        let u = Url::parse("https://h.example.com").unwrap();
        assert_eq!(block_on(expand_if_needed(&t, &u)), Err(to));
    }
}
