//! The server operator's branding (`/v1/info.branding`, `GET /v1/branding/logo/{variant}`).

use serde_json::Value;

use super::requests::{invalid_identifier, malformed_detail};

const LOGO_PREFIX: &str = "/v1/branding/logo/";
pub const MAX_LOGO_BYTES: usize = 5 * 1024 * 1024;

client_records! {
    [Clone, Default, PartialEq, Eq, Hash] uniffi("ServerBranding") pub struct Branding {
        app_name: Option<String>, heading: Option<String>, logo_main: Option<String>,
        ?logo_loading: Option<String>, ?logo_favicon: Option<String>, powered_by: bool,
    }
}

impl_fns! {
    Branding {
        #[must_use]
        pub fn from_info(info: &Value) -> Option<Self> => {
            let b = info.get("branding")?.as_object()?;
            let text = |v: Option<&Value>| v.and_then(Value::as_str).filter(|t| !t.trim().is_empty()).map(str::to_owned);
            let logos = b.get("logos").and_then(Value::as_object);
            let logo = |v: &str| text(logos.and_then(|l| l.get(v))).filter(|p| p.starts_with(LOGO_PREFIX));
            let parsed = Self {
                app_name: text(b.get("app_name")),
                heading: b.get("heading").and_then(Value::as_str).map(str::to_owned),
                logo_main: logo("main"), logo_loading: logo("loading"), logo_favicon: logo("favicon"),
                powered_by: b.get("powered_by").and_then(Value::as_bool) != Some(false),
            };
            (parsed != Self { powered_by: true, ..Self::default() }).then_some(parsed)
        };
    }
}

client_methods! {
    pub dispatched branding_logo(&self, path: &str) -> Vec<u8> => {
        let variant = path.strip_prefix(LOGO_PREFIX)
            .filter(|v| !v.is_empty() && v.bytes().all(|b| b.is_ascii_lowercase()))
            .ok_or_else(|| invalid_identifier(path))?;
        let response = self.read(self.prepare("GET", &format!("{LOGO_PREFIX}{variant}"), &[], None)?).await?;
        if response.body.is_empty() || response.body.len() > MAX_LOGO_BYTES {
            return Err(malformed_detail(format!("{path}: {} bytes is not a logo", response.body.len())));
        }
        Ok(response.body)
    };
}

#[cfg(test)]
#[path = "branding_tests.rs"]
mod tests;
