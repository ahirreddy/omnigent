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
const REQUESTED_HOST_LABEL: &str = "omnigent.sandbox.requested_host_id";
const WRONG_REPLICA: &str = "wrong_replica";

#[derive(Debug, Default)]
pub(crate) struct ReplicaRouting {
    hosts: BTreeMap<String, String>,
    parents: BTreeMap<String, String>,
    keyless: BTreeSet<String>,
    hostless: BTreeSet<String>,
    modal: Modal,
}

#[derive(Debug, Default)]
enum Modal {
    #[default]
    Unresolved,
    Frozen(Option<String>),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Reported<'a> {
    Unsaid,
    Cleared,
    Value(&'a str),
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct Addressing {
    pub(crate) host: Option<String>,
    pub(crate) keyed: bool,
    pub(crate) unresolved_session: Option<String>,
}

impl ReplicaRouting {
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

    pub(super) fn has_session_host(&self, host: &str) -> bool {
        self.hosts.values().any(|known| known == host)
    }

    pub(crate) fn parent(&self, session_id: &str) -> Option<&str> {
        self.parents.get(session_id).map(String::as_str)
    }

    pub(crate) fn record_parent(&mut self, child: &str, parent: &str) {
        if child.is_empty() || parent.is_empty() || child == parent {
            return;
        }
        self.parents.insert(child.to_owned(), parent.to_owned());
        self.hostless.remove(child);
    }

    pub(crate) fn record_ancestor(&mut self, child: &str, ancestor: &str) {
        if !self.parents.contains_key(child) {
            self.record_parent(child, ancestor);
        }
    }

    pub(crate) fn mark_hostless(&mut self, session_id: &str) {
        self.hostless.insert(session_id.to_owned());
    }

    pub(crate) fn needs_lookup(&self, session_id: &str) -> bool {
        self.session_host(session_id).is_none() && !self.hostless.contains(session_id)
    }

    pub(crate) fn addressed_to(&self, host: &str) -> Addressing {
        Addressing {
            host: Some(host.to_owned()),
            keyed: !self.keyless.contains(host),
            unresolved_session: None,
        }
    }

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

    pub(crate) fn modal(&self) -> Option<&str> {
        match &self.modal {
            Modal::Frozen(host) => host.as_deref(),
            Modal::Unresolved => None,
        }
    }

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

    pub(crate) fn mark_keyless(&mut self, host: &str) {
        self.keyless.insert(host.to_owned());
    }

    pub(crate) fn clear_keyless(&mut self, host: &str) {
        self.keyless.remove(host);
    }
}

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

fn session_tail(path: &str) -> Option<&str> {
    path.strip_prefix("/v1/sessions/")
        .and_then(|rest| rest.split_once('/'))
        .map(|(_, tail)| tail)
}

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
    use serde_json::json;

    use super::*;

    fn labels(pairs: &[(&str, &str)]) -> BTreeMap<String, String> {
        pairs
            .iter()
            .map(|(k, v)| ((*k).into(), (*v).into()))
            .collect()
    }

    #[test]
    fn host_ancestors_skills_and_managed_host() {
        use Reported as R;

        let mut rt = ReplicaRouting::default();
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
        let u = rt.address("GET", "/v1/sessions/conv_unknown/items", &[], None);
        assert_eq!(u.unresolved_session.as_deref(), Some("conv_unknown"));
        assert_eq!(
            rt.address("GET", "/v1/sessions/conv_unknown", &[], None)
                .unresolved_session,
            None
        );
        rt.record("conv_x", R::Cleared, R::Value("conv_y"), None);
        rt.record("conv_y", R::Cleared, R::Value("conv_x"), None);
        assert_eq!(rt.session_host("conv_x"), None);
        rt.mark_hostless("conv_gc");
        assert!(!rt.needs_lookup("conv_gc"));
        rt.record_parent("conv_gc", "conv_unknown");
        assert!(rt.needs_lookup("conv_gc"));
        rt.record_ancestor("conv_deep", "conv_a");
        assert_eq!(rt.session_host("conv_deep"), Some("host_a"));

        let q = [("host_id", "host_b".into()), ("session_id", String::new())];
        assert_eq!(
            rt.address("GET", "/v1/skills", &q, None).host.as_deref(),
            Some("host_b")
        );
        let body = json!({"sandbox_provider": "modal", "host_id": "host_new"});
        let mh = "/v1/sessions/conv_a/managed-host";
        assert_eq!(
            rt.address("POST", mh, &[], Some(&body)).host.as_deref(),
            Some("host_new")
        );
        assert_eq!(rt.address("POST", mh, &[], Some(&json!({}))).host, None);
    }

    #[test]
    fn modal_routing_and_wrong_replica() {
        use Reported as R;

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
        m.record("conv_4", R::Value("host_c"), R::Unsaid, None);
        m.record("conv_5", R::Value("host_c"), R::Unsaid, None);
        m.resolve_modal();
        assert_eq!(m.modal(), Some("host_b"));
        let q3 = [("session_id", "conv_3".into())];
        let mgd = json!({"host_type": "managed", "host_id": "host_m"});
        let hq = json!({"host_id": "host_q"});
        let empty = json!({});
        let cases = [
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
        ];
        for (meth, p, q, b, want) in cases {
            assert_eq!(m.address(meth, p, q, b).host.as_deref(), want, "{meth} {p}");
        }
        let wr = br#"{"error":{"code":"wrong_replica","message":"elsewhere"}}"#;
        assert!(is_wrong_replica(400, wr) && !is_wrong_replica(409, wr));
        assert!(!is_wrong_replica(
            400,
            br#"{"error":{"code":"runner_unavailable"}}"#
        ));
    }
}
