//! Where a session runs, as the sidebar's Environment detail names it (the web's `sessionEnvironmentLabel` and `resolveThisMachineHostId`).

use url::Url;

use crate::creation::CreationHost;
use crate::deeplink::LOOPBACK_HOSTS;
use crate::macros::{choose, methods, pub_enums};

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SessionEnvironment { LocalMachine, ThisMachine, Remote, Sandbox { label: String } }
}

methods! {
    #[must_use] pub fn sandbox_label(provider: Option<&str>) -> String => "The new-session label of a sandbox provider: \"Modal Sandbox\", or \"New Sandbox\" for none." { crate::sandbox::sandbox_option_label(provider) }
    #[must_use] pub fn server_is_local(server_url: &str) -> bool => "Whether `server_url` is on this machine (a loopback host)." {
        Url::parse(server_url).ok().and_then(|u| u.host_str().map(str::to_owned)).is_some_and(|h| LOOPBACK_HOSTS.contains(&h.as_str()))
    }
    #[must_use] pub fn session_environment(host_id: Option<&str>, hosts: &[CreationHost], this_machine: Option<&str>) -> SessionEnvironment => "Where the session on `host_id` runs." {
        let Some(host_id) = host_id.filter(|id| !id.is_empty()) else { return SessionEnvironment::LocalMachine; };
        if let Some(provider) = hosts.iter().find(|h| h.host_id == host_id).and_then(|h| h.sandbox_provider.as_deref()) {
            return SessionEnvironment::Sandbox { label: sandbox_label(Some(provider)) };
        }
        choose! { this_machine == Some(host_id) => SessionEnvironment::ThisMachine; SessionEnvironment::Remote }
    }
}

/// The host on this device: `known` when the app knows it, else the only online machine of a local server (a guess the web makes too); `None` when unsure.
#[must_use]
pub fn this_machine_host_id<'a>(
    known: Option<&'a str>,
    server_is_local: bool,
    hosts: &'a [CreationHost],
) -> Option<&'a str> {
    if known.is_some() {
        return known;
    }
    let mut online = hosts
        .iter()
        .filter(|h| h.status == "online" && h.sandbox_provider.is_none());
    match (server_is_local, online.next(), online.next()) {
        (true, Some(only), None) => Some(only.host_id.as_str()),
        _ => None,
    }
}

/// This machine's host id in the CLI's `config.yaml`.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "host_id_from_cli_config"))]
pub fn host_id_from_config(config_yaml: &str) -> Option<String> {
    let (mut in_host, mut child_indent, mut raw) = (false, None, None);
    for line in config_yaml.lines() {
        let content = line.split(" #").next().unwrap_or_default().trim_end();
        if content.trim().is_empty() || content.trim_start().starts_with('#') {
            continue;
        }
        let indent = content.len() - content.trim_start().len();
        if in_host && indent > 0 && *child_indent.get_or_insert(indent) != indent {
            continue;
        }
        if indent == 0 {
            (in_host, child_indent) = (false, None);
            let Some(rest) = content.strip_prefix("host:").map(str::trim) else {
                continue;
            };
            if let Some(flow) = rest.strip_prefix('{').and_then(|r| r.strip_suffix('}')) {
                raw = flow
                    .split(',')
                    .find_map(|p| p.trim().strip_prefix("host_id:").map(str::to_owned));
                break;
            }
            in_host = rest.is_empty();
        } else if in_host && let Some(v) = content.trim_start().strip_prefix("host_id:") {
            raw = Some(v.to_owned());
            break;
        }
    }
    let value = raw?.trim().trim_matches(['"', '\'']).to_owned();
    let bare = value
        .strip_prefix("host_")
        .unwrap_or(&value)
        .replace('-', "");
    (bare.len() == 32 && bare.chars().all(|c| c.is_ascii_hexdigit()))
        .then(|| bare.to_ascii_lowercase())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::macros::build;
    use crate::testing::{asserts, eqs, for_cases};

    #[test]
    fn config_host_id_environment_and_sandbox_labels() {
        let id = "ab12cd34ef56ab12cd34ef56ab12cd34";
        for_cases! { yaml in {
            format!("# top\n\nhost:\n\n  # the id\n  host_id: {id}\n");
            format!("server: x\nhost:\n  name: my-mac\n  host_id: {id}\nother: 1\n");
            "host:\n  host_id: 'host_AB12CD34-EF56-AB12-CD34-EF56AB12CD34' # old\n".into();
            format!("host: {{name: box, host_id: \"{id}\"}}\n");
        } { assert_eq!(host_id_from_config(&yaml).as_deref(), Some(id)); }}
        for_cases! { bad in {
            "host:\n  name: my-mac\n".into(); "other:\n  host_id: abc\n".into(); "host:\n  host_id: not-a-uuid\n".into();
            format!("x:\n  host:\n    host_id: {id}\n"); format!("host:\n  name: a\n  extra:\n    host_id: {id}\n");
        } { assert_eq!(host_id_from_config(&bad), None); }}
        let host = |hid: &str, st: &str, sb: Option<&str>| build! { CreationHost { host_id: hid.into(), name: hid.into(), status: st.into(), sandbox_provider: sb.map(str::to_owned), configured_harnesses: None, is_available: st == "online" && sb.is_none() } };
        let hosts = [
            host("mac", "online", None),
            host("other", "offline", None),
            host("box", "online", Some("modal")),
        ];
        let this = this_machine_host_id(None, true, &hosts);
        let (one, two) = (
            [host("mac", "online", None), host("old", "offline", None)],
            [host("a", "online", None), host("b", "online", None)],
        );
        let modal = SessionEnvironment::Sandbox {
            label: "Modal Sandbox".into(),
        };
        for_cases! { (hid, want) in {
            (None, SessionEnvironment::LocalMachine); (Some("mac"), SessionEnvironment::ThisMachine);
            (Some("other"), SessionEnvironment::Remote); (Some("unknown"), SessionEnvironment::Remote); (Some("box"), modal);
        } { assert_eq!(session_environment(hid, &hosts, this), want); }}
        eqs! {
            this => Some("mac"); this_machine_host_id(None, false, &one) => None; this_machine_host_id(None, true, &two) => None; this_machine_host_id(Some("b"), false, &two) => Some("b");
            sandbox_label(Some("e2b")) => "E2B Sandbox"; sandbox_label(Some("acme")) => "Acme Sandbox"; sandbox_label(None) => "New Sandbox";
        }
        asserts! { server_is_local("http://127.0.0.1:6767"); server_is_local("http://localhost:6767/omni"); !server_is_local("https://omni.example.com"); !server_is_local("not a url"); }
    }
}
