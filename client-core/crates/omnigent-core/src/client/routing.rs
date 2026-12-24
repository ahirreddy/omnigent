//! Replica routing for host-sharded deployments (Databricks workspaces).
//!
//! A host's control tunnel and its runners' tunnels register on one replica, keyed by the host id,
//! so a request for a session or host must carry that id
//! ([`SLICE_KEY_HEADER`], or [`SLICE_KEY_QUERY`] on a WebSocket) to reach the replica holding the
//! tunnel. A request that reached the wrong one answers 400 `wrong_replica`. Port of the web
//! client's rules (`web/src/lib/identity.ts`, `sessionHost.ts`):
//!
//! - Session routes key by the session's host (or the requested sandbox host, or the nearest
//!   ancestor's for a side chat); host routes by the host in the path; a create, import or managed
//!   fork by the host in its body; anything else by the modal host (the host most of the user's
//!   sessions run on), frozen after the first successful session list.
//! - A keyed request answered `wrong_replica` is retried once without the key; when that works,
//!   the host is remembered as keyless (its tunnels dialed in without a key and live on the
//!   default replica). A keyless one answered `wrong_replica` for a session whose host was unknown
//!   learns the host from the session snapshot and is retried once with it.
//! - A sub-agent or side chat has no host of its own: it is keyed by its parent's, so the parent
//!   link is recorded wherever a child is seen (its snapshot, its parent's child list and stream
//!   events), and a session whose host is unknown is looked up before its first request.

#![allow(
    clippy::redundant_pub_crate,
    reason = "crate-internal helpers of a private module; `pub` would trip rustc's unreachable_pub"
)]

use std::collections::{BTreeMap, BTreeSet};

use serde_json::Value;

#[cfg(test)]
use super::session_tools::SIDE_CHAT_SOURCE_LABEL;
use super::session_tools::side_chat_source_id;

/// The header that carries the host id on REST and event-stream requests.
pub const SLICE_KEY_HEADER: &str = "X-Databricks-Omnigent-Slice-Key";
/// The query parameter that carries the host id on WebSocket URLs.
pub const SLICE_KEY_QUERY: &str = "omnigent_slice_key";
/// The label a managed create records the host id it chose in, until that host binds.
const REQUESTED_HOST_LABEL: &str = "omnigent.sandbox.requested_host_id";
const WRONG_REPLICA: &str = "wrong_replica";

/// What the client knows about where sessions run. Reset with the connection.
#[derive(Debug, Default)]
pub(crate) struct ReplicaRouting {
    hosts: BTreeMap<String, String>,
    parents: BTreeMap<String, String>,
    keyless: BTreeSet<String>,
    /// Sessions whose snapshots were read up the parent chain and named no host.
    hostless: BTreeSet<String>,
    modal: Modal,
}

/// The modal host: not yet frozen, or frozen (to nothing when no session had a host).
#[derive(Debug, Default)]
enum Modal {
    #[default]
    Unresolved,
    Frozen(Option<String>),
}

/// What a session payload said about a field.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Reported<'a> {
    /// The payload did not carry it: keep what is known.
    Unsaid,
    /// It was `null`: clear it.
    Cleared,
    /// Its value.
    Value(&'a str),
}

/// How a request was addressed, for the `wrong_replica` retry.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct Addressing {
    /// The host the request is for, if known.
    pub(crate) host: Option<String>,
    /// Whether the key was sent.
    pub(crate) keyed: bool,
    /// The session whose host was unknown, for a session route.
    pub(crate) unresolved_session: Option<String>,
}

impl ReplicaRouting {
    /// Records a session's host and routing parent from a session row or snapshot. A bound host
    /// wins; else the host a managed create requested (label); a side chat's parent comes from
    /// its labels when the payload names none.
    pub(crate) fn record(
        &mut self,
        session_id: &str,
        host: Reported<'_>,
        parent: Reported<'_>,
        labels: Option<&BTreeMap<String, String>>,
    ) {
        let requested = labels
            .and_then(|labels| labels.get(REQUESTED_HOST_LABEL))
            .map(String::as_str)
            .filter(|id| !id.is_empty());
        match (host, requested) {
            (Reported::Value(host), _) if !host.is_empty() => {
                self.hosts.insert(session_id.to_owned(), host.to_owned());
            }
            (_, Some(requested)) => {
                self.hosts
                    .insert(session_id.to_owned(), requested.to_owned());
            }
            (Reported::Cleared | Reported::Value(_), None) => {
                self.hosts.remove(session_id);
            }
            (Reported::Unsaid, None) => {}
        }
        let label_parent = labels.and_then(side_chat_source_id).map(str::to_owned);
        let parent = match parent {
            Reported::Value(parent) if !parent.is_empty() => Some(parent.to_owned()),
            Reported::Unsaid if label_parent.is_none() => return,
            Reported::Unsaid | Reported::Cleared | Reported::Value(_) => label_parent,
        };
        match parent {
            Some(parent) if parent != session_id => {
                self.parents.insert(session_id.to_owned(), parent);
            }
            Some(_) | None => {
                self.parents.remove(session_id);
            }
        }
    }

    /// The host a session routes by: its own, else the nearest host-bound ancestor's.
    pub(crate) fn session_host(&self, session_id: &str) -> Option<&str> {
        let mut visited = BTreeSet::new();
        let mut id = Some(session_id);
        while let Some(current) = id {
            if !visited.insert(current) {
                return None;
            }
            if let Some(host) = self.hosts.get(current) {
                return Some(host);
            }
            id = self.parents.get(current).map(String::as_str);
        }
        None
    }

    /// Whether an authenticated Mac session row has identified this host for replica routing.
    pub(super) fn has_session_host(&self, host: &str) -> bool {
        self.hosts.values().any(|known| known == host)
    }

    /// The routing parent recorded for `session_id`, if any.
    pub(crate) fn parent(&self, session_id: &str) -> Option<&str> {
        self.parents.get(session_id).map(String::as_str)
    }

    /// Records that `child` runs on `parent`'s runner: a row of the parent's child list, or a
    /// child event on the parent's stream. Such rows carry no host, so the link is all there is.
    pub(crate) fn record_parent(&mut self, child: &str, parent: &str) {
        if child.is_empty() || parent.is_empty() || child == parent {
            return;
        }
        self.parents.insert(child.to_owned(), parent.to_owned());
        self.hostless.remove(child);
    }

    /// Records that `child` runs under `ancestor` when no nearer parent is known: a request
    /// mirrored into `ancestor`'s chat is answered on the child, on the ancestor's replica.
    pub(crate) fn record_ancestor(&mut self, child: &str, ancestor: &str) {
        if !self.parents.contains_key(child) {
            self.record_parent(child, ancestor);
        }
    }

    /// A lookup up `session_id`'s parent chain found no host, so the next request for it goes
    /// straight out instead of repeating the lookup.
    pub(crate) fn mark_hostless(&mut self, session_id: &str) {
        self.hostless.insert(session_id.to_owned());
    }

    /// Whether a request for `session_id` should first look its host up: none is known and no
    /// lookup has come back empty yet.
    pub(crate) fn needs_lookup(&self, session_id: &str) -> bool {
        self.session_host(session_id).is_none() && !self.hostless.contains(session_id)
    }

    /// How a request for `host`, learned after the request was built, is addressed.
    pub(crate) fn addressed_to(&self, host: &str) -> Addressing {
        Addressing {
            host: Some(host.to_owned()),
            keyed: !self.keyless.contains(host),
            unresolved_session: None,
        }
    }

    /// Freezes the modal host after the first successful session list; later calls do nothing.
    pub(crate) fn resolve_modal(&mut self) {
        if matches!(self.modal, Modal::Frozen(_)) {
            return;
        }
        let mut counts: BTreeMap<&str, usize> = BTreeMap::new();
        let mut best: Option<(&str, usize)> = None;
        for host in self.hosts.values() {
            let count = counts.entry(host.as_str()).or_default();
            *count += 1;
            if best.is_none_or(|(_, top)| *count > top) {
                best = Some((host.as_str(), *count));
            }
        }
        self.modal = Modal::Frozen(best.map(|(host, _)| host.to_owned()));
    }

    /// The modal host, once frozen.
    pub(crate) fn modal(&self) -> Option<&str> {
        match &self.modal {
            Modal::Frozen(host) => host.as_deref(),
            Modal::Unresolved => None,
        }
    }

    /// How to address `method path?query` with `body`: the host it is for and whether to key it.
    pub(crate) fn address(
        &self,
        method: &str,
        path: &str,
        query: &[(&str, String)],
        body: Option<&Value>,
    ) -> Addressing {
        let mut unresolved_session = None;
        let host = if path == "/v1/skills" {
            let param = |name: &str| {
                query
                    .iter()
                    .find(|(key, _)| *key == name)
                    .map(|(_, value)| value.as_str())
                    .filter(|value| !value.is_empty())
            };
            param("session_id").map_or_else(
                || param("host_id").map(str::to_owned),
                |session| {
                    let host = self.session_host(session).map(str::to_owned);
                    if host.is_none() {
                        unresolved_session = Some(session.to_owned());
                    }
                    host
                },
            )
        } else if let Some(host) = segment_after(path, "/v1/hosts/") {
            Some(host.to_owned())
        } else if let Some(session) = segment_after(path, "/v1/sessions/") {
            // A managed fork or a move into a sandbox goes where the new sandbox will live.
            if (is_fork(path) && body_str(body, "host_type") == Some("managed"))
                || is_managed_host(path)
            {
                body_str(body, "host_id").map(str::to_owned)
            } else {
                let host = self.session_host(session).map(str::to_owned);
                if host.is_none() && path.len() > "/v1/sessions/".len() + session.len() {
                    unresolved_session = Some(session.to_owned());
                }
                host
            }
        } else if is_body_host_keyed(method, path) {
            body_str(body, "host_id").map(str::to_owned)
        } else {
            self.modal().map(str::to_owned)
        };
        let keyed = host
            .as_ref()
            .is_some_and(|host| !self.keyless.contains(host));
        Addressing {
            host,
            keyed,
            unresolved_session,
        }
    }

    /// A keyless retry of a keyed request to `host` worked: its tunnels live on the default
    /// replica.
    pub(crate) fn mark_keyless(&mut self, host: &str) {
        self.keyless.insert(host.to_owned());
    }

    /// A request sent keyless because `host` was demoted still reached the wrong replica.
    pub(crate) fn clear_keyless(&mut self, host: &str) {
        self.keyless.remove(host);
    }
}

/// Whether a response body is the server's `wrong_replica` refusal.
pub(crate) fn is_wrong_replica(status: u16, body: &[u8]) -> bool {
    if status != 400 {
        return false;
    }
    serde_json::from_slice::<Value>(body).is_ok_and(|value| {
        value
            .get("error")
            .and_then(|error| error.get("code"))
            .or_else(|| value.get("code"))
            .and_then(Value::as_str)
            == Some(WRONG_REPLICA)
    })
}

/// The path segment after `prefix`, for `prefix<segment>[/...]`.
fn segment_after<'a>(path: &'a str, prefix: &str) -> Option<&'a str> {
    let rest = path.strip_prefix(prefix)?;
    let segment = rest.split('/').next().unwrap_or_default();
    (!segment.is_empty()).then_some(segment)
}

fn is_fork(path: &str) -> bool {
    session_tail(path) == Some("fork")
}

fn is_managed_host(path: &str) -> bool {
    session_tail(path) == Some("managed-host")
}

/// The part of `/v1/sessions/{id}/<tail>` after the id.
fn session_tail(path: &str) -> Option<&str> {
    path.strip_prefix("/v1/sessions/")
        .and_then(|rest| rest.split_once('/'))
        .map(|(_, tail)| tail)
}

/// A create or local import, which names its host in the body.
fn is_body_host_keyed(method: &str, path: &str) -> bool {
    method == "POST"
        && (path == "/v1/sessions"
            || path == "/v1/imports/local"
            || path.starts_with("/v1/imports/local/"))
}

fn body_str<'a>(body: Option<&'a Value>, key: &str) -> Option<&'a str> {
    body?.get(key)?.as_str().filter(|value| !value.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn labels(pairs: &[(&str, &str)]) -> BTreeMap<String, String> {
        pairs
            .iter()
            .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
            .collect()
    }

    #[test]
    fn session_ancestors_and_skill_routing() {
        use Reported as R;

        let mut rt = ReplicaRouting::default();
        let q_host = [("host_id", "host_b".into()), ("session_id", String::new())];
        let a = rt.address("GET", "/v1/skills", &q_host, None);
        assert_eq!(
            (a.host.as_deref(), a.unresolved_session),
            (Some("host_b"), None)
        );
        let unk = rt.address(
            "GET",
            "/v1/skills",
            &[("session_id", "conv_child".into())],
            None,
        );
        assert_eq!(
            (unk.host, unk.unresolved_session.as_deref()),
            (None, Some("conv_child"))
        );

        for (m, p, ok) in [
            ("POST", "/v1/sessions", true),
            ("POST", "/v1/imports/local", true),
            ("POST", "/v1/imports/local/scan", true),
            ("GET", "/v1/sessions", false),
            ("POST", "/v1/imports", false),
        ] {
            assert_eq!(is_body_host_keyed(m, p), ok);
        }

        let side = labels(&[(SIDE_CHAT_SOURCE_LABEL, "conv_child")]);
        let req_h = labels(&[(REQUESTED_HOST_LABEL, "host_new")]);
        rt.record("conv_a", R::Value("host_a"), R::Unsaid, None);
        rt.record("conv_child", R::Cleared, R::Value("conv_a"), None);
        rt.record("conv_side", R::Unsaid, R::Unsaid, Some(&side));
        rt.record("conv_new", R::Cleared, R::Unsaid, Some(&req_h));
        for (sid, h) in [
            ("conv_a", Some("host_a")),
            ("conv_child", Some("host_a")),
            ("conv_side", Some("host_a")),
            ("conv_new", Some("host_new")),
            ("conv_unknown", None),
        ] {
            let ad = rt.address("GET", &format!("/v1/sessions/{sid}/items"), &[], None);
            assert_eq!((ad.host.as_deref(), ad.keyed), (h, h.is_some()), "{sid}");
        }
        let g = |p| rt.address("GET", p, &[], None);
        assert_eq!(
            g("/v1/sessions/conv_unknown/items")
                .unresolved_session
                .as_deref(),
            Some("conv_unknown")
        );
        assert_eq!(g("/v1/sessions/conv_unknown").unresolved_session, None);
        rt.record("conv_x", R::Cleared, R::Value("conv_y"), None);
        rt.record("conv_y", R::Cleared, R::Value("conv_x"), None);
        assert_eq!(rt.session_host("conv_x"), None);
    }

    #[test]
    fn parent_lookup_sandbox_and_keyless() {
        use Reported as R;
        use serde_json::json;

        let mut tr = ReplicaRouting::default();
        tr.record("conv_a", R::Value("host_a"), R::Unsaid, None);
        assert!(tr.needs_lookup("conv_child"));
        tr.mark_hostless("conv_child");
        assert!(!tr.needs_lookup("conv_child"));
        tr.record_parent("conv_child", "conv_a");
        assert_eq!(tr.session_host("conv_child"), Some("host_a"));
        assert!(!tr.needs_lookup("conv_child"));
        let st = tr.address("GET", "/v1/sessions/conv_child/stream", &[], None);
        assert_eq!(
            (st.host.as_deref(), st.keyed, st.unresolved_session),
            (Some("host_a"), true, None)
        );
        tr.mark_hostless("conv_gc");
        tr.record_parent("conv_gc", "conv_unknown");
        assert!(tr.needs_lookup("conv_gc"));
        for (c, p) in [("conv_a", "conv_a"), ("", "conv_a"), ("conv_x", "")] {
            tr.record_parent(c, p);
        }
        assert_eq!((tr.parent("conv_a"), tr.parent("conv_x")), (None, None));
        tr.record_ancestor("conv_child", "conv_other");
        tr.record_ancestor("conv_deep", "conv_a");
        assert_eq!(
            (tr.parent("conv_child"), tr.session_host("conv_deep")),
            (Some("conv_a"), Some("host_a"))
        );

        let body = json!({"sandbox_provider": "modal", "host_id": "host_new"});
        let unm = json!({"sandbox_provider": "modal"});
        let mh = "/v1/sessions/conv_a/managed-host";
        assert_eq!(
            tr.address("POST", mh, &[], Some(&body)).host.as_deref(),
            Some("host_new")
        );
        assert_eq!(tr.address("POST", mh, &[], Some(&unm)).host, None);
        assert_eq!(
            tr.address("PATCH", "/v1/sessions/conv_a", &[], Some(&body))
                .host
                .as_deref(),
            Some("host_a")
        );
        assert!(tr.addressed_to("host_a").keyed);
        tr.mark_keyless("host_a");
        let kl = tr.address("GET", "/v1/sessions/conv_a/items", &[], None);
        assert_eq!(
            (
                kl.host.as_deref(),
                kl.keyed,
                tr.addressed_to("host_a").keyed
            ),
            (Some("host_a"), false, false)
        );
        tr.clear_keyless("host_a");
        assert!(
            tr.address("GET", "/v1/sessions/conv_a/items", &[], None)
                .keyed
        );
    }

    #[test]
    fn modal_routing_and_wrong_replica() {
        use Reported as R;
        use serde_json::json;

        let mut m = ReplicaRouting::default();
        for (s, h) in [
            ("conv_1", "host_b"),
            ("conv_2", "host_b"),
            ("conv_3", "host_c"),
        ] {
            m.record(s, R::Value(h), R::Unsaid, None);
        }
        assert_eq!(m.address("GET", "/v1/sessions", &[], None).host, None);
        m.resolve_modal();
        for s in ["conv_4", "conv_5"] {
            m.record(s, R::Value("host_c"), R::Unsaid, None);
        }
        m.resolve_modal();
        assert_eq!(m.modal(), Some("host_b"));
        let h_of = |meth, p, q: &[(&str, String)], b: Option<&Value>| m.address(meth, p, q, b).host;
        let q3 = [("session_id", "conv_3".into())];
        let mgd = json!({"host_type": "managed", "host_id": "host_m"});
        let hq = json!({"host_id": "host_q"});
        let empty = json!({});
        for (meth, p, q, b, want) in [
            ("GET", "/v1/sessions", &[][..], None, Some("host_b")),
            (
                "GET",
                "/v1/hosts/host_z/runners",
                &[][..],
                None,
                Some("host_z"),
            ),
            ("POST", "/v1/sessions", &[][..], Some(&hq), Some("host_q")),
            ("POST", "/v1/sessions", &[][..], Some(&empty), None),
            (
                "POST",
                "/v1/sessions/conv_1/fork",
                &[][..],
                Some(&mgd),
                Some("host_m"),
            ),
            (
                "POST",
                "/v1/sessions/conv_1/fork",
                &[][..],
                None,
                Some("host_b"),
            ),
            ("GET", "/v1/skills", &q3[..], None, Some("host_c")),
        ] {
            assert_eq!(h_of(meth, p, q, b).as_deref(), want, "{meth} {p}");
        }

        let wr = br#"{"error":{"code":"wrong_replica","message":"elsewhere"}}"#;
        assert!(is_wrong_replica(400, wr) && !is_wrong_replica(409, wr));
        assert!(!is_wrong_replica(
            400,
            br#"{"error":{"code":"runner_unavailable"}}"#
        ));
        assert!(!is_wrong_replica(400, b"not json"));
    }
}
