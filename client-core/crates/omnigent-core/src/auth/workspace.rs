//! Databricks workspace mount discovery by probe.

use url::Url;

use super::mode::ServerAuthentication;
use crate::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use crate::macros::{build, choose, fmt, methods, pub_consts};
use crate::server_url;

pub_consts! { pub const MAX_PROBE_REDIRECTS: usize = 5 => "Same-origin redirects followed before giving up."; }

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
    let mut target = fmt! { "{origin}/" };
    for _ in 0..=MAX_PROBE_REDIRECTS {
        let response = transport.send(probe_request(&target)).await?;
        let Some(next) = next_probe_target(&origin, &target, &response) else {
            return Ok(
                choose! { is_databricks_response(&response) => server_url::with_workspace_mount(url); url.clone() },
            );
        };
        target = next;
    }
    Ok(url.clone())
}

methods! {
    #[must_use] pub fn probe_request(target: &str) -> HttpRequest => "`HEAD target`, no cookies." { build! { HttpRequest { method: "HEAD".into(), url: target.to_owned(), headers: Vec::new(), body: None } } }
    #[must_use] pub fn next_probe_target(origin: &str, current: &str, response: &HttpResponse) -> Option<String> => "The same-origin target a 3xx points at, or `None` when the response is final (not a redirect, no usable `Location`, or a different origin)." {
        if !(300..=399).contains(&response.status) { return None; }
        let next = Url::parse(current).ok()?.join(response.header("Location")?).ok()?;
        (server_url::origin(&next) == origin).then(|| next.into())
    }
    #[must_use] pub fn is_databricks_response(response: &HttpResponse) -> bool => "Whether the response came from Databricks: `server: databricks`, any case." {
        response.header("server").is_some_and(|s| s.eq_ignore_ascii_case("databricks"))
    }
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

    #[test]
    fn probe_expansion_skips_redirects_and_timeouts() {
        let head = |status, hdrs: &[(&str, &str)]| {
            Ok(
                build! { HttpResponse { status, headers: hdrs.iter().map(|(n, v)| HttpHeader::new(*n, *v)).collect(), body: Vec::new() } },
            )
        };
        let exp = |t: &ScriptedTransport, u: &str| {
            block_on(expand_if_needed(t, &Url::parse(u).unwrap()))
                .unwrap()
                .to_string()
        };
        let (t, skipped) = (ScriptedTransport::new(), ScriptedTransport::new());
        t.push(head(200, &[("server", "databricks")]));
        let (w1, req) = (exp(&t, "https://workspace.example.com"), t.take().remove(0));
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
        t.push(head(302, &[("location", "/elsewhere")]))
            .push(head(200, &[("server", "databricks")]));
        let (r2, r2_url) = (exp(&t, "https://localhost:8443"), t.take()[1].url.clone());
        for _ in 0..=MAX_PROBE_REDIRECTS {
            t.push(head(302, &[("location", "/loop")]));
        }
        let (looped, to) = (
            exp(&t, "https://h.example.com"),
            TransportError::Timeout {
                message: "8s".into(),
            },
        );
        t.fail(to.clone());
        eqs! {
            (w1.as_str(), req.method.as_str(), req.headers, w2.as_str()) => ("https://workspace.example.com/omnigent", "HEAD", vec![], "https://app.example.com/");
            (s1.as_str(), s2, st, f1) => (mounted, format!("{app}/"), vec![], format!("{fake}/omnigent"));
            (r1.as_str(), r1_n, r2.as_str(), r2_url.as_str(), looped.as_str()) => ("https://localhost:8443/", 1, "https://localhost:8443/omnigent", "https://localhost:8443/elsewhere", "https://h.example.com/");
            block_on(expand_if_needed(&t, &Url::parse("https://h.example.com").unwrap())) => Err(to);
        }
    }
}
