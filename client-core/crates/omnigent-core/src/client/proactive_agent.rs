//! Omni Advisor, the server's proactive agent (`/v1/proactive-agent`).

use serde_json::{Value, json};

use super::json::Obj;

const SETTINGS_PATH: &str = "/v1/proactive-agent/settings";
const ME_SETTINGS_PATH: &str = "/v1/proactive-agent/settings/me";

client_records! {
    uniffi("AdvisorSettingsRecord") pub struct AdvisorSettings {
        enabled: bool, workspace_enabled: bool, shows_on: bool,
    }
}
impl_fns! {
    AdvisorSettings {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, SETTINGS_PATH)?;
            let (workspace_enabled, user_enabled) = (obj.bool_or("workspace_enabled", true)?, obj.bool_or("user_enabled", true)?);
            decode_obj! { obj => Self {
                enabled: bool_or("enabled", workspace_enabled && user_enabled),
                = workspace_enabled,
                shows_on = user_enabled && workspace_enabled,
            }}
        };
        #[must_use] pub const fn shows_on(&self) -> bool => self.shows_on;
    }
}
client_methods! {
    pub get advisor_settings(&self) -> AdvisorSettings => (SETTINGS_PATH, &[], AdvisorSettings::from_value);
    pub write_ack set_advisor_enabled(&self, enabled: bool) -> AdvisorSettings =>
        ("PUT", ME_SETTINGS_PATH, &json!({ "enabled": enabled }), AdvisorSettings::from_value);
}
