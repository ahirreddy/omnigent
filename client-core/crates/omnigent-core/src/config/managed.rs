//! Organization-provided (MDM) server lists and feature flags (iOS and macOS/desktop dialects).

use std::borrow::Cow;
use std::collections::HashSet;
use std::fmt;

use serde_json::Value;

use crate::config::origin_identity;
use crate::deeplink::{OriginScheme, ServerOrigin, ServerOriginError, UrlParts, percent_decoded};
use crate::macros::{build, choose, fmt, lut, methods, pub_consts, pub_enums, pub_structs};
use crate::server_url::{self, ServerUrlError};

/// Boolean gating internal features. Only an explicit `true` enables them.
pub const DATABRICKS_INTERNAL_FEATURES_KEY: &str = "databricksInternalFeaturesEnabled";

pub_consts! {
    pub const SERVER_URLS_KEY: &str = "serverUrls" => "The array of server URL strings.";
    pub const SERVER_NAME_PARAMETER: &str = "omnigentServerName" => "Query parameter naming a server inside a desktop `serverUrls` entry.";
    pub const MAX_SERVER_URLS: usize = 10 => "Bounds the list so it cannot crowd the user's own servers off the connect screen.";
    pub const IOS_LEGACY_DEFAULTS_KEY: &str = "com.apple.configuration.managed" => "iOS classic managed app configuration defaults key.";
    pub const DESKTOP_DEFAULT_DOMAINS: [&str; 2] = ["ai.omnigent.mac", "ai.omnigent.desktop"] => "Native macOS domain first, then Electron, so existing profiles keep working.";
    pub const IOS_INVALID_URL_CODE: u16 = 100 => "Published iOS error code: invalid server URL.";
    pub const IOS_NOT_HTTPS_CODE: u16 = 101 => "Published iOS error code: scheme is not https.";
    pub const IOS_TOO_MANY_ENTRIES_CODE: u16 = 102 => "Published iOS error code: more than [`MAX_SERVER_URLS`] entries.";
    pub const IOS_WRONG_TYPE_CODE: u16 = 103 => "Published iOS error code: `serverUrls` is not an array of strings.";
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum ManagedDialect => "Which shell's managed-configuration rules to apply." { Ios, Desktop }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum ManagedEntryError => "Why one `serverUrls` entry was rejected." {
        NotAString, Empty, InvalidUrl, NotHttps, Credentials, NoHost, InvalidOrigin(ServerOriginError),
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum ManagedConfigError => "Why a managed configuration was rejected as a unit." {
        NotADictionary,
        ServerUrlsNotAnArray { domain: Option<String> },
        TooManyServers { domain: Option<String>, count: usize },
        InvalidServer { domain: Option<String>, index: usize, entry: String, error: ManagedEntryError },
        NotABoolean { domain: Option<String>, key: String },
    }
}

impl fmt::Display for ManagedEntryError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        lut! { self;
            Self::NotAString => f.write_str("is not a string");
            Self::Empty => f.write_str("is empty");
            Self::InvalidUrl => f.write_str("is not a valid URL");
            Self::NotHttps => f.write_str("must use https://");
            Self::Credentials => f.write_str("must not contain credentials");
            Self::NoHost => f.write_str("has no host");
            Self::InvalidOrigin(e) => write!(f, "has an invalid host or port ({e})");
        }
    }
}
impl std::error::Error for ManagedEntryError {}

impl ManagedConfigError {
    methods! {
        #[must_use] pub const fn ios_code(&self) -> u16 => "Published iOS `ManagedAppConfigurationDecodingErrorCode` raw value." {
            lut! { self;
                Self::NotADictionary | Self::ServerUrlsNotAnArray { .. } | Self::NotABoolean { .. } => IOS_WRONG_TYPE_CODE;
                Self::TooManyServers { .. } => IOS_TOO_MANY_ENTRIES_CODE;
                Self::InvalidServer { error: ManagedEntryError::NotHttps, .. } => IOS_NOT_HTTPS_CODE;
                Self::InvalidServer { .. } => IOS_INVALID_URL_CODE;
            }
        }
        #[must_use] pub fn domain(&self) -> Option<&str> => "The preferences domain the value came from, if any." {
            lut! { self;
                Self::NotADictionary => None;
                Self::ServerUrlsNotAnArray { domain } | Self::TooManyServers { domain, .. } | Self::InvalidServer { domain, .. } | Self::NotABoolean { domain, .. } => domain.as_deref();
            }
        }
    }
}

impl fmt::Display for ManagedConfigError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        if let Some(domain) = self.domain() {
            write!(f, "[{domain}] ")?;
        }
        lut! { self;
            Self::NotADictionary => f.write_str("The managed configuration must be a dictionary.");
            Self::ServerUrlsNotAnArray { .. } => write!(f, "'{SERVER_URLS_KEY}' must be an array of strings.");
            Self::TooManyServers { count, .. } => write!(f, "'{SERVER_URLS_KEY}' has {count} entries; at most {MAX_SERVER_URLS} are allowed.");
            Self::InvalidServer { index, entry, error, .. } => write!(f, "'{SERVER_URLS_KEY}' entry {index}: server URL '{entry}' {error}.");
            Self::NotABoolean { key, .. } => write!(f, "'{key}' must be a boolean.");
        }
    }
}
impl std::error::Error for ManagedConfigError {}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct ManagedServer => "A server offered by the organization." {
        pub url: String, pub name: Option<String>, pub origin: String, pub authority: String,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct ManagedConfiguration => "The decoded configuration from one channel." {
        pub servers: Vec<ManagedServer>, pub internal_features_enabled: bool, pub issues: Vec<ManagedConfigError>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct ManagedPreferencesSnapshot => "The effective `serverUrls` and where it came from." {
        pub servers_domain: Option<String>, pub servers_are_forced: bool, pub servers: Vec<ManagedServer>,
    }
}

impl ManagedServer {
    methods! {
        #[must_use] pub fn display_name(&self) -> &str => "The name, or the host when unnamed." { self.name.as_deref().unwrap_or(&self.authority) }
    }
}

impl ManagedConfiguration {
    /// No servers, features off.
    pub const EMPTY: Self = Self {
        servers: Vec::new(),
        internal_features_enabled: false,
        issues: Vec::new(),
    };
    /// Decodes a flat configuration dictionary.
    /// # Errors
    /// [`ManagedConfigError`] when the dictionary, `serverUrls`, or (desktop) flag is invalid.
    pub fn decode(value: &Value, dialect: ManagedDialect) -> Result<Self, ManagedConfigError> {
        let Value::Object(map) = value else {
            return Err(ManagedConfigError::NotADictionary);
        };
        let mut issues = Vec::new();
        let flag = map.get(DATABRICKS_INTERNAL_FEATURES_KEY);
        let internal_features_enabled = lut! { (dialect, flag);
            (_, None) => false;
            (_, Some(Value::Bool(enabled))) => *enabled;
            (ManagedDialect::Ios, Some(_)) => { issues.push(not_a_boolean(None)); false };
            (ManagedDialect::Desktop, Some(_)) => return Err(not_a_boolean(None));
        };
        let servers = map
            .get(SERVER_URLS_KEY)
            .map_or_else(|| Ok(Vec::new()), |raw| parse_servers(raw, dialect, None))?;
        Ok(build! { Self { servers, internal_features_enabled, issues } })
    }
    methods! {
        #[must_use] pub fn decode_ios_legacy(value: Option<&Value>) -> Self => "Reads iOS classic channel; invalid values fail closed into `issues`." {
            value.map_or(Self::EMPTY, |v| Self::decode(v, ManagedDialect::Ios).unwrap_or_else(|e| build! { Self { issues: vec![e], ..Self::EMPTY } }))
        }
        #[must_use] pub fn resolve(declarative: Option<Self>, legacy: Self) -> Self => "Combines declarative and legacy iOS channels." {
            let Some(mut d) = declarative else { return legacy; };
            d.issues.extend(legacy.issues);
            build! { Self { servers: resolve_servers(d.servers, legacy.servers), internal_features_enabled: d.internal_features_enabled, issues: d.issues } }
        }
        #[must_use] pub fn server_urls(&self) -> Vec<&str> => "The server URLs, in order." { self.servers.iter().map(|s| s.url.as_str()).collect() }
    }
}

#[derive(Clone, Copy)]
enum Component {
    Authority,
    Path,
    Query,
}

fn not_a_boolean(domain: Option<&str>) -> ManagedConfigError {
    ManagedConfigError::NotABoolean {
        domain: domain.map(str::to_owned),
        key: DATABRICKS_INTERNAL_FEATURES_KEY.to_owned(),
    }
}

methods! {
    #[must_use] pub fn resolve_servers(declarative: Vec<ManagedServer>, legacy: Vec<ManagedServer>) -> Vec<ManagedServer> => "Picks declarative servers when non-empty, else legacy." {
        choose! { declarative.is_empty() => legacy; declarative }
    }
    /// Validates a `serverUrls` value as one configuration.
    /// # Errors
    /// [`ManagedConfigError`] for a wrong type, too many entries or any invalid entry.
    pub fn parse_servers(value: &Value, dialect: ManagedDialect, domain: Option<&str>) -> Result<Vec<ManagedServer>, ManagedConfigError> {
        let dom = || domain.map(str::to_owned);
        let Value::Array(entries) = value else { return Err(ManagedConfigError::ServerUrlsNotAnArray { domain: dom() }); };
        if dialect == ManagedDialect::Ios && !entries.iter().all(Value::is_string) {
            return Err(ManagedConfigError::ServerUrlsNotAnArray { domain: dom() });
        }
        if entries.len() > MAX_SERVER_URLS {
            return Err(ManagedConfigError::TooManyServers { domain: dom(), count: entries.len() });
        }
        let (mut origins, mut servers) = (HashSet::new(), Vec::with_capacity(entries.len()));
        for (index, entry) in entries.iter().enumerate() {
            let invalid = |error| build! { ManagedConfigError::InvalidServer { domain: dom(), index, entry: entry.as_str().map_or_else(|| entry.to_string(), str::to_owned), error } };
            let text = entry.as_str().ok_or_else(|| invalid(ManagedEntryError::NotAString))?;
            let server = parse_server(text, dialect).map_err(invalid)?;
            if origins.insert(server.origin.clone()) { servers.push(server); }
        }
        Ok(servers)
    }
    /// Normalizes one entry. A schemeless host becomes https.
    /// # Errors
    /// [`ManagedEntryError`] describing the problem.
    pub fn parse_server(text: &str, dialect: ManagedDialect) -> Result<ManagedServer, ManagedEntryError> {
        lut! { dialect; ManagedDialect::Ios => parse_ios_server(text); ManagedDialect::Desktop => parse_desktop_server(text); }
    }
    fn parse_ios_server(text: &str) -> Result<ManagedServer, ManagedEntryError> {
        let url = server_url::normalize(text, false).map_err(|e| lut! { e;
            ServerUrlError::Empty => ManagedEntryError::Empty;
            ServerUrlError::Invalid(_) => ManagedEntryError::InvalidUrl;
            ServerUrlError::UnsupportedScheme(_) | ServerUrlError::InsecureHttpNotAllowed => ManagedEntryError::NotHttps;
        })?;
        let display = server_url::display(&url);
        let origin = origin_identity(&display).ok_or(ManagedEntryError::InvalidUrl)?;
        let host = url.host_str().ok_or(ManagedEntryError::NoHost)?;
        let authority = url.port().map_or_else(|| host.to_owned(), |p| fmt! { "{host}:{p}" });
        Ok(build! { ManagedServer { url: display, name: None, origin, authority } })
    }
    fn parse_desktop_server(text: &str) -> Result<ManagedServer, ManagedEntryError> {
        let trimmed = text.trim();
        if trimmed.is_empty() { return Err(ManagedEntryError::Empty); }
        let with_scheme = choose! { trimmed.contains("://") => trimmed.to_owned(); fmt! { "https://{trimmed}" } };
        let parts = UrlParts::split(&with_scheme).ok_or(ManagedEntryError::InvalidUrl)?;
        let well_formed = parts.authority.is_none_or(|a| valid_component(a, Component::Authority))
            && valid_component(parts.path, Component::Path)
            && parts.query.is_none_or(|q| valid_component(q, Component::Query))
            && parts.fragment.is_none_or(|f| valid_component(f, Component::Query));
        if !well_formed { return Err(ManagedEntryError::InvalidUrl); }
        if !parts.scheme.eq_ignore_ascii_case("https") { return Err(ManagedEntryError::NotHttps); }
        let authority = parts.authority.unwrap_or_default();
        if authority.contains('@') { return Err(ManagedEntryError::Credentials); }
        if authority.is_empty() { return Err(ManagedEntryError::NoHost); }
        let (host, port) = crate::deeplink::split_authority(authority).map_err(ManagedEntryError::InvalidOrigin)?;
        if host.is_empty() { return Err(ManagedEntryError::NoHost); }
        let origin = ServerOrigin::new(OriginScheme::Https, host, port).map_err(ManagedEntryError::InvalidOrigin)?;
        let path = choose! { parts.path.is_empty() => "/"; parts.path };
        let (query, name) = extract_server_name(parts.query);
        let mut url = fmt! { "https://{}{path}", origin.authority() };
        if let Some(q) = query { url.push('?'); url.push_str(q.as_ref()); }
        if let Some(f) = parts.fragment { url.push('#'); url.push_str(f); }
        Ok(build! { ManagedServer { url, name, origin: origin.serialized(), authority: origin.authority() } })
    }
    fn valid_component(text: &str, component: Component) -> bool {
        let (bytes, mut i) = (text.as_bytes(), 0);
        while let Some(&b) = bytes.get(i) {
            if b == b'%' {
                if !(bytes.get(i + 1).is_some_and(u8::is_ascii_hexdigit) && bytes.get(i + 2).is_some_and(u8::is_ascii_hexdigit)) { return false; }
                i += 3;
                continue;
            }
            let common = b.is_ascii_alphanumeric() || b"-._~!$&'()*+,;=:".contains(&b);
            let extra = lut! { component; Component::Authority => b"@[]".contains(&b); Component::Path => b"@/".contains(&b); Component::Query => b"@/?".contains(&b); };
            if !(common || extra) { return false; }
            i += 1;
        }
        true
    }
    fn form_decoded(text: &str) -> Option<String> { percent_decoded(&text.replace('+', " ")) }
    #[must_use] pub fn recents_excluding_managed(recents: &[String], managed: &[ManagedServer], dialect: ManagedDialect) -> Vec<String> => "User recents minus origins already preset by the organization." {
        if managed.is_empty() { return recents.to_vec(); }
        let origins: HashSet<&str> = managed.iter().map(|s| s.origin.as_str()).collect();
        recents.iter().filter(|r| {
            let origin = lut! { dialect; ManagedDialect::Ios => origin_identity(r); ManagedDialect::Desktop => ServerOrigin::from_url_str(r).ok().map(|o| o.serialized()); };
            origin.is_none_or(|o| !origins.contains(o.as_str()))
        }).cloned().collect()
    }
    #[must_use] pub fn merged_servers(managed: &[ManagedServer], recents: &[String], dialect: ManagedDialect) -> Vec<String> => "Organization servers first, then remaining recents." {
        managed.iter().map(|s| s.url.clone()).chain(recents_excluding_managed(recents, managed, dialect)).collect()
    }
    #[must_use] pub fn desktop_domains(bundle_identifier: Option<&str>) -> Vec<String> => "App domain first, then [`DESKTOP_DEFAULT_DOMAINS`], deduplicated." {
        let mut domains = Vec::with_capacity(DESKTOP_DEFAULT_DOMAINS.len() + 1);
        for d in bundle_identifier.into_iter().chain(DESKTOP_DEFAULT_DOMAINS) {
            if !domains.iter().any(|existing| existing == d) { domains.push(d.to_owned()); }
        }
        domains
    }
}

fn extract_server_name(query: Option<&str>) -> (Option<Cow<'_, str>>, Option<String>) {
    let Some(query) = query else {
        return (None, None);
    };
    let pairs: Vec<&str> = query.split('&').collect();
    let (mut kept, mut names) = (Vec::with_capacity(pairs.len()), Vec::new());
    for pair in &pairs {
        let (k, v) = pair
            .split_once('=')
            .map_or((*pair, None), |(k, v)| (k, Some(v)));
        if form_decoded(k).as_deref() == Some(SERVER_NAME_PARAMETER) {
            names.push(v.and_then(form_decoded).unwrap_or_default());
        } else {
            kept.push(*pair);
        }
    }
    if kept.len() == pairs.len() {
        return (Some(Cow::Borrowed(query)), None);
    }
    let query = (!kept.is_empty()).then(|| Cow::Owned(kept.join("&")));
    let name = names
        .first()
        .map(|n| n.trim().to_owned())
        .filter(|n| !n.is_empty());
    (query, name)
}

/// Host access to macOS preferences (`CFPreferencesCopyAppValue` / `CFPreferencesAppValueIsForced`).
pub trait ManagedPreferenceSource {
    /// The effective value of `key` in `domain`, forced values first; `None` when unset.
    fn value(&self, key: &str, domain: &str) -> Option<Value>;
    /// Whether a configuration profile forces `key` in `domain`.
    fn is_forced(&self, key: &str, domain: &str) -> bool;
}

/// Reads and validates macOS managed preferences across domains with desktop rules.
#[derive(Debug, Clone)]
pub struct ManagedPreferences<S> {
    domains: Vec<String>,
    source: S,
}

impl<S: ManagedPreferenceSource> ManagedPreferences<S> {
    methods! {
        pub const fn new(domains: Vec<String>, source: S) -> Self => "A reader over `domains` in precedence order." { Self { domains, source } }
        #[must_use] pub fn domains(&self) -> &[String] => "The domains, in precedence order." { &self.domains }
        fn first(&self, key: &str) -> Option<(&str, Value)> {
            self.domains.iter().find_map(|d| self.source.value(key, d).map(|v| (d.as_str(), v)))
        }
        /// Reads `serverUrls`. Empty when no domain sets it.
        /// # Errors
        /// [`ManagedConfigError`] when the winning domain's value is invalid.
        pub fn servers(&self) -> Result<ManagedPreferencesSnapshot, ManagedConfigError> {
            let Some((domain, value)) = self.first(SERVER_URLS_KEY) else { return Ok(ManagedPreferencesSnapshot::default()); };
            Ok(build! { ManagedPreferencesSnapshot {
                servers_domain: Some(domain.to_owned()),
                servers_are_forced: self.source.is_forced(SERVER_URLS_KEY, domain),
                servers: parse_servers(&value, ManagedDialect::Desktop, Some(domain))?,
            } })
        }
    }
    /// Reads the internal features key. Only an explicit boolean `true` enables it.
    /// # Errors
    /// [`ManagedConfigError::NotABoolean`] for non-boolean values.
    pub fn internal_features_enabled(&self) -> Result<bool, ManagedConfigError> {
        for domain in &self.domains {
            let Some(value) = self.source.value(DATABRICKS_INTERNAL_FEATURES_KEY, domain) else {
                continue;
            };
            return value.as_bool().ok_or_else(|| not_a_boolean(Some(domain)));
        }
        Ok(false)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, eqs, for_cases};
    use serde_json::json;
    use std::collections::{HashMap, HashSet};
    const IOS: ManagedDialect = ManagedDialect::Ios;
    const DESKTOP: ManagedDialect = ManagedDialect::Desktop;
    #[derive(Default)]
    struct FakeSource {
        values: HashMap<(String, String), Value>,
        forced: HashSet<(String, String)>,
    }
    impl ManagedPreferenceSource for FakeSource {
        fn value(&self, key: &str, domain: &str) -> Option<Value> {
            self.values
                .get(&(domain.to_owned(), key.to_owned()))
                .cloned()
        }
        fn is_forced(&self, key: &str, domain: &str) -> bool {
            self.forced.contains(&(domain.to_owned(), key.to_owned()))
        }
    }
    impl FakeSource {
        methods! {
            fn with(mut self, domain: &str, key: &str, value: Value) -> Self { self.values.insert((domain.to_owned(), key.to_owned()), value); self }
            fn forcing(mut self, domain: &str, key: &str) -> Self { self.forced.insert((domain.to_owned(), key.to_owned())); self }
        }
    }
    methods! {
        fn decode(v: &Value) -> ManagedConfiguration { ManagedConfiguration::decode(v, IOS).unwrap() }
        fn server(url: &str, d: ManagedDialect) -> ManagedServer { parse_server(url, d).unwrap() }
        fn strings(vals: &[&str]) -> Vec<String> { vals.iter().map(|v| (*v).to_owned()).collect() }
        fn urls(servers: &[ManagedServer]) -> Vec<&str> { servers.iter().map(|s| s.url.as_str()).collect() }
        fn desktop_servers(v: &Value) -> Result<Vec<ManagedServer>, ManagedConfigError> { parse_servers(v, DESKTOP, Some("d")) }
        fn reader(s: FakeSource) -> ManagedPreferences<FakeSource> { ManagedPreferences::new(desktop_domains(None), s) }
    }

    #[test]
    fn ios_decode_precedence_and_recents_merging() {
        let ws =
            fmt! { "https://ws.cloud.{}/ml/omnigents", crate::auth::testing::WORKSPACE_DOMAIN };
        let cfg = decode(
            &json!({"serverUrls": ["omnigent.corp.example.com", "https://OMNIGENT.corp.example.com/", ws]}),
        );
        let make_urls = |range: std::ops::RangeInclusive<usize>| {
            range
                .map(|n| fmt! { "https://s{n}.example.com" })
                .collect::<Vec<_>>()
        };
        eqs! {
            decode(&json!({})) => ManagedConfiguration::EMPTY;
            cfg.server_urls() => ["https://omnigent.corp.example.com", ws.as_str()];
            decode(&json!({"serverUrls": make_urls(1..=MAX_SERVER_URLS)})).servers.len() => MAX_SERVER_URLS;
            ManagedConfiguration::decode_ios_legacy(None) => ManagedConfiguration::EMPTY;
            cfg.issues.len() => 0;
        }
        for_cases! { (value, code) in {
            (json!({"serverUrls": ["https://"]}), IOS_INVALID_URL_CODE);
            (json!({"serverUrls": ["   "]}), IOS_INVALID_URL_CODE);
            (json!({"serverUrls": ["https://good.example.com", "http://bad.example.com"]}), IOS_NOT_HTTPS_CODE);
            (json!({"serverUrls": ["ftp://corp.example.com"]}), IOS_NOT_HTTPS_CODE);
            (json!({"serverUrls": make_urls(0..=MAX_SERVER_URLS)}), IOS_TOO_MANY_ENTRIES_CODE);
            (json!({"serverUrls": "https://corp.example.com"}), IOS_WRONG_TYPE_CODE);
            (json!({"serverUrls": ["https://a.example.com", 42]}), IOS_WRONG_TYPE_CODE);
            (json!([]), IOS_WRONG_TYPE_CODE);
        } {
            let err = ManagedConfiguration::decode(&value, IOS).unwrap_err();
            assert!(err.ios_code() == code && code < 10_000, "{value}");
        }}
        let invalid = ManagedConfiguration::decode_ios_legacy(Some(
            &json!({"serverUrls": ["http://insecure.example.com"]}),
        ));
        let (legacy_srv, decl, corp) = (
            decode(&json!({"serverUrls": ["https://legacy.example.com"]})),
            vec![server("https://declarative.example.com", IOS)],
            vec![server("https://corp.example.com", IOS)],
        );
        let desktop =
            desktop_servers(&json!(["https://workspace.example.com/ml/omnigents"])).unwrap();
        let legacy = decode(&json!({"databricksInternalFeaturesEnabled": true}));
        for d in [
            decode(&json!({})),
            decode(&json!({"databricksInternalFeaturesEnabled": false})),
            decode(&json!({"databricksInternalFeaturesEnabled": "true"})),
        ] {
            assert!(
                !ManagedConfiguration::resolve(Some(d), legacy.clone()).internal_features_enabled
            );
        }
        asserts! { invalid.servers.is_empty(); invalid.issues.len() == 1; }
        eqs! {
            resolve_servers(decl.clone(), legacy_srv.servers.clone()) => decl;
            resolve_servers(Vec::new(), legacy_srv.servers.clone()) => legacy_srv.servers;
            recents_excluding_managed(&strings(&["https://corp.example.com", "https://corp.example.com:8443", "https://mine.example.com", "not a url"]), &corp, IOS) => ["https://corp.example.com:8443", "https://mine.example.com", "not a url"];
            merged_servers(&corp, &strings(&["https://mine.example.com", "https://corp.example.com"]), IOS) => ["https://corp.example.com", "https://mine.example.com"];
            recents_excluding_managed(&strings(&["https://workspace.example.com/other", "https://personal.example.com/"]), &desktop, DESKTOP) => ["https://personal.example.com/"];
        }
    }

    #[test]
    fn desktop_preferences_flags_and_url_validation() {
        let fb = reader(FakeSource::default().with(
            "ai.omnigent.desktop",
            SERVER_URLS_KEY,
            json!(["omnigent.example.com", "https://ws.example.com/ml?o=123"]),
        ))
        .servers()
        .unwrap();
        let forced = reader(
            FakeSource::default()
                .with(
                    "ai.omnigent.mac",
                    SERVER_URLS_KEY,
                    json!(["https://mac.example.com"]),
                )
                .with(
                    "ai.omnigent.desktop",
                    SERVER_URLS_KEY,
                    json!(["https://desktop.example.com"]),
                )
                .forcing("ai.omnigent.mac", SERVER_URLS_KEY),
        )
        .servers()
        .unwrap();
        let bad = reader(
            FakeSource::default()
                .with("ai.omnigent.mac", SERVER_URLS_KEY, json!("not-an-array"))
                .with(
                    "ai.omnigent.desktop",
                    SERVER_URLS_KEY,
                    json!(["https://desktop.example.com"]),
                ),
        )
        .servers();
        let key = DATABRICKS_INTERNAL_FEATURES_KEY;
        let enabled = |d: &str, v: Value| {
            reader(FakeSource::default().with(d, key, v)).internal_features_enabled()
        };
        let servers = desktop_servers(&json!([
            "https://workspace.example.com/?o=123&omnigentServerName=%20Team%20A%20",
            "https://workspace.example.com/dup?omnigentServerName=Dropped",
            "https://Example.com:8443/m/?a=%41&b#frag",
            "https://plus.example.com/?omnigentServerName=Team+B&x=a%2Bb",
        ]))
        .unwrap();
        asserts! { !fb.servers_are_forced; forced.servers_are_forced; bad.is_err(); desktop_servers(&json!([42])).is_err(); desktop_servers(&json!(["   "])).is_err(); }
        eqs! {
            (urls(&fb.servers), fb.servers_domain.as_deref(), urls(&forced.servers)) => (vec!["https://omnigent.example.com/", "https://ws.example.com/ml?o=123"], Some("ai.omnigent.desktop"), vec!["https://mac.example.com/"]);
            desktop_domains(Some("ai.omnigent.mac.lab")) => ["ai.omnigent.mac.lab", "ai.omnigent.mac", "ai.omnigent.desktop"];
            desktop_domains(Some("ai.omnigent.mac")) => ["ai.omnigent.mac", "ai.omnigent.desktop"];
            (enabled("ai.omnigent.desktop", json!(true)), enabled("ai.omnigent.mac", json!(false)), reader(FakeSource::default()).internal_features_enabled()) => (Ok(true), Ok(false), Ok(false));
            urls(&servers) => ["https://workspace.example.com/?o=123", "https://example.com:8443/m/?a=%41&b#frag", "https://plus.example.com/?x=a%2Bb"];
            servers.iter().map(ManagedServer::display_name).collect::<Vec<_>>() => ["Team A", "example.com:8443", "Team B"];
        }
        for value in [json!(1), json!("true"), json!([true])] {
            assert_eq!(
                enabled("ai.omnigent.mac", value),
                Err(ManagedConfigError::NotABoolean {
                    domain: Some("ai.omnigent.mac".into()),
                    key: key.into()
                })
            );
        }
        for_cases! { (entry, expected) in {
            ("https://user:pass@example.com", ManagedEntryError::Credentials);
            ("https://example.com:99999", ManagedEntryError::InvalidOrigin(ServerOriginError::InvalidPort("99999".into())));
            ("ftp://example.com", ManagedEntryError::NotHttps);
            ("https://", ManagedEntryError::NoHost);
            ("https://0x7f000001/", ManagedEntryError::InvalidOrigin(ServerOriginError::InvalidHost("0x7f000001".into())));
            ("https://example.com/a%zz", ManagedEntryError::InvalidUrl);
        } { assert_eq!(parse_server(entry, DESKTOP), Err(expected), "{entry}"); }}
    }
}
