//! Databricks workspace mount discovery by probe.

use url::Url;

use super::mode::ServerAuthentication;
use crate::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use crate::server_url;

/// Same-origin redirects followed before giving up.
pub const MAX_PROBE_REDIRECTS: usize = 5;

/// The workspace UI URL for `url`, or `url` unchanged.
/// # Errors
/// The host transport's error: an unreachable server is reported, not mistaken for "not a workspace".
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

/// The same-origin target a 3xx points at, or `None` when the response is final (not a redirect, no usable `Location`, or a different origin).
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
    use super::*;
    use crate::{
        auth::testing::{APPS_DOMAIN, ScriptedTransport},
        http::HttpHeader,
        testing::eqs,
    };
    use futures::executor::block_on;
    #[allow(clippy::unnecessary_wraps, reason = "matches ScriptedTransport::push")]
    fn head(status: u16, headers: &[(&str, &str)]) -> Result<HttpResponse, TransportError> {
        Ok(HttpResponse {
            status,
            headers: headers
                .iter()
                .map(|(n, v)| HttpHeader::new(*n, *v))
                .collect(),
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
        let (t, skipped) = (ScriptedTransport::new(), ScriptedTransport::new());
        t.push(head(200, &[("server", "databricks")]));
        let w1 = exp(&t, "https://workspace.example.com");
        let req = t.take().remove(0);
        t.push(head(200, &[("server", "nginx")]));
        let w2 = exp(&t, "https://app.example.com");
        let (mounted, app, fake) = (
            "https://workspace.example.com/omnigent",
            format!("https://my-app.aws.{APPS_DOMAIN}"),
            "https://databricksapps.com.example.org",
        );
        let (s1, s2, st) = (exp(&skipped, mounted), exp(&skipped, &app), skipped.take());
        t.push(head(200, &[("server", "databricks")]));
        let f1 = exp(&t, fake);
        t.take();
        t.push(head(302, &[("location", "https://localhost:9999/")]));
        let (r1, r1_n) = (exp(&t, "https://localhost:8443"), t.take().len());
        t.push(head(302, &[("location", "/elsewhere")]));
        t.push(head(200, &[("server", "databricks")]));
        let (r2, r2_url) = (exp(&t, "https://localhost:8443"), t.take()[1].url.clone());
        for _ in 0..=MAX_PROBE_REDIRECTS {
            t.push(head(302, &[("location", "/loop")]));
        }
        let looped = exp(&t, "https://h.example.com");
        let to = TransportError::Timeout {
            message: "8s".into(),
        };
        t.fail(to.clone());
        eqs! {
            (w1.as_str(), req.method.as_str(), req.headers, w2.as_str()) => ("https://workspace.example.com/omnigent", "HEAD", vec![], "https://app.example.com/");
            (s1.as_str(), s2, st, f1) => (mounted, format!("{app}/"), vec![], format!("{fake}/omnigent"));
            (r1.as_str(), r1_n, r2.as_str(), r2_url.as_str(), looped.as_str()) => ("https://localhost:8443/", 1, "https://localhost:8443/omnigent", "https://localhost:8443/elsewhere", "https://h.example.com/");
            block_on(expand_if_needed(&t, &Url::parse("https://h.example.com").unwrap())) => Err(to);
        }
    }
}
