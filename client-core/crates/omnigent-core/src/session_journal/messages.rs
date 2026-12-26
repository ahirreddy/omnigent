//! Stop-plan message recognition for the Tasks tab (`web/src/lib/workflow.ts`).

const STOP_PLAN_INSTRUCTIONS: &str = "Stop all background tasks, subagents, and other Omnigent sessions working on this workflow run. Tell each worker to stop its own background tasks, agents, and Omnigent sessions recursively, verify their shutdown, and report back before it stops. Cancel background commands through their original task/terminal handles and wait for their exit results. A missing handle or an empty process list in another sandbox is not proof of shutdown. Cancel this run's timers and queued follow-ups that could restart the work. Keep this main session available while you coordinate and verify that the work has stopped; report anything you could not stop or verify. Preserve completed results and record the worker/session IDs and what remains so the workflow can resume. Leave unfinished steps that were started as started, not done or failed. Do not ask for confirmation or resume the workflow until I explicitly tell you to continue.";

/// Whether `text` is a stop-plan message, whatever plan it names (`isStopPlanMessage`).
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn is_stop_plan_message(text: &str) -> bool {
    let Some(opening) = text.trim().strip_suffix(STOP_PLAN_INSTRUCTIONS) else {
        return false;
    };
    opening == "Stop the plan now. "
        || opening
            .strip_prefix("Stop the plan \"")
            .and_then(|rest| rest.strip_suffix("\" now. "))
            .is_some()
}
