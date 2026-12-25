//! How a failed turn recovers (the web's error card Retry): a turn the runner survived continues in place; one whose runner or terminal died resumes the session.

use crate::macros::{methods, pub_consts, pub_enums, str_table};
use crate::reducer::{Activity, ActivityKind};

pub_consts! { pub const CONTINUE_PROMPT: &str = "Please continue from where you left off." => "The text a continuation sends."; }
pub_enums! { #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum FailureRecovery { Continue, Resume } }

methods! {
    #[must_use] pub fn failure_recovery(code: &str) -> Option<FailureRecovery> => "What Retry does for an error with `code`; `None` when retrying would not help." {
        str_table! { code;
            "rate_limit_exceeded" | "transient_upstream_error" | "connection_error" => FailureRecovery::Continue,
            "required_terminal_exited" | "terminal_launch_failed" | "runner_disconnected" | "runner_failed_to_start" | "runner_process_crash" | "runner_unavailable" => FailureRecovery::Resume,
        }
    }
}

impl Activity {
    methods! {
        #[must_use] pub fn recovery(&self) -> Option<FailureRecovery> => "What Retry does for this error row; `None` for other rows and unretryable errors." {
            (self.kind == ActivityKind::Error).then(|| self.detail("code").and_then(failure_recovery)).flatten()
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{macros::build, reducer::DetailSection, testing::eqs};

    #[test]
    fn codes_map_to_continue_resume_or_nothing() {
        let err = |code: &str| build! { Activity { kind: ActivityKind::Error, title: "Response error".into(), summary: String::new(), status: Some("failed".into()), details: vec![DetailSection::new("code", "Code", code, true)] } };
        let mut tool = err("rate_limit_exceeded");
        tool.kind = ActivityKind::ToolResult;
        eqs! { err("rate_limit_exceeded").recovery() => Some(FailureRecovery::Continue); err("runner_process_crash").recovery() => Some(FailureRecovery::Resume); err("budget_exhausted").recovery() => None; tool.recovery() => None; }
    }
}
