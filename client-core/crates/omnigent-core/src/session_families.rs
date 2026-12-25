//! Session families ("nested agents"): independent root sessions grouped under one representative, as the server reports them on each owned row (`family`).

use serde_json::{Map, Value};

use crate::client::sessions::SessionSummary;
use crate::macros::{lut, methods, pub_consts, pub_enums};

pub use omnigent_protocol::sessions::SessionFamily;

pub_consts! {
    pub const NESTED_MEMBER_EDIT_REFUSAL: &str = "Only the family representative can move or pin the family" => "The server's answer to a nested member pinned or moved on its own; the client refuses the same edits with it before sending them.";
}
pub_enums! {
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "SiblingSessionDestinations"))] pub enum SiblingDestinations { CurrentHost, CurrentHostOrNewSandbox, #[default] AnyHost }
}

impl SiblingDestinations {
    methods! {
        #[must_use] pub fn from_info(info: &Map<String, Value>) -> Self => "Reads `sibling_session_destinations`: missing (or `null`) and `any_host` allow any host, `current_host_or_new_sandbox` is itself, and anything else falls back to the current host." {
            lut! { info.get("sibling_session_destinations");
                None | Some(Value::Null) => Self::AnyHost;
                Some(Value::String(v)) if v == "any_host" => Self::AnyHost;
                Some(Value::String(v)) if v == "current_host_or_new_sandbox" => Self::CurrentHostOrNewSandbox;
                Some(_) => Self::CurrentHost;
            }
        }
    }
}

methods! {
    #[must_use] pub fn sibling_sessions_enabled(info: &Map<String, Value>) -> bool => "Whether the server lets the caller add nested agents (`sibling_sessions`): only `true` turns it on." { info.get("sibling_sessions") == Some(&Value::Bool(true)) }
    #[must_use] pub fn shows_pinned(session: &SessionSummary, representative: Option<&SessionSummary>) -> bool => "Whether `session` shows pinned." {
        let Some(family) = session.family.as_ref().filter(|_| session.is_nested_member()) else { return session.is_pinned; };
        representative.filter(|r| family.representative_id.as_deref() == Some(r.id.as_str())).map_or(family.pinned, |r| r.is_pinned)
    }
    #[must_use] pub fn is_pin_unit(session: &SessionSummary) -> bool => "Whether `session` takes a pin slot when pinned (the web's `isPinOrderUnit`): a standalone session, or its family's representative." {
        session.family.as_ref().is_none_or(|f| f.representative_id.as_deref() == Some(session.id.as_str()))
    }
    #[must_use] pub fn can_move_together(selected: &[SessionSummary]) -> bool => "Whether `selected` can move to a project together (the web's bulk move): every nested member among them has its representative selected too, which moves the family." {
        selected.iter().filter(|r| r.is_nested_member()).all(|m| {
            let rep = m.family.as_ref().and_then(|f| f.representative_id.as_deref());
            selected.iter().any(|r| Some(r.id.as_str()) == rep)
        })
    }
    #[must_use] pub fn pinned_units(sessions: &[SessionSummary]) -> Vec<&SessionSummary> => "The pinned rows that take pin slots: what the pin limit counts and pin order rewrites." {
        sessions.iter().filter(|s| s.is_pinned && !s.is_archived && is_pin_unit(s)).collect()
    }
}

#[cfg(test)]
#[path = "session_families_tests.rs"]
mod tests;
