//! Sidebar Inbox badge counts for agent-posted items and failed automation runs.

use serde_json::Value;

use super::json::Obj;
use super::requests::cursor_query;

const ITEMS_PATH: &str = "/v1/inbox/items";
const AUTOMATION_INBOX_PATH: &str = "/v1/scheduled-tasks/inbox";
pub const INBOX_PAGE_SIZE: u32 = 50;
const OPEN_STATUSES: [&str; 2] = ["unread", "read"];

client_records! {
    [Clone, Copy, PartialEq, Eq] uniffi("AgentInboxUnreadRecord") pub struct AgentInboxUnread {
        unread_count: u64, unread_count_capped: bool,
    }
    [Clone, PartialEq, Eq] uniffi("AutomationFailureRecord") pub struct AutomationFailure {
        task_id: String, run_id: String,
    }
    [Clone, PartialEq, Eq] uniffi("AutomationFailurePageRecord") pub struct AutomationFailurePage {
        failures: Vec<AutomationFailure>, next_cursor: Option<String>,
    }
}

impl_fns! {
    AgentInboxUnread {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, ITEMS_PATH)?;
            Ok(Self { unread_count: obj.u64("unread_count")?, unread_count_capped: obj.bool("unread_count_capped")? })
        };
    }
    AutomationFailurePage {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, AUTOMATION_INBOX_PATH)?;
            let failures = obj.req_list("data", |row| {
                let row = Obj::of(row, "failure")?;
                decode_obj! { row => AutomationFailure { task_id: req_str, run_id: req_str } }
            })?;
            Ok(Self { failures, next_cursor: obj.non_empty("next_cursor")? })
        };
    }
}

client_methods! {
    pub async fn agent_inbox_unread(&self) -> AgentInboxUnread => {
        let mut query = vec![("limit", "1".to_owned())];
        query.extend(OPEN_STATUSES.iter().map(|s| ("status", (*s).to_owned())));
        self.get_decoded(ITEMS_PATH, &query, AgentInboxUnread::from_value).await
    };
    pub get automation_failures(&self, after: Option<&str>) -> AutomationFailurePage =>
        (AUTOMATION_INBOX_PATH, &cursor_query(INBOX_PAGE_SIZE, after), AutomationFailurePage::from_value);
}

#[cfg(test)]
#[path = "inbox_items_tests.rs"]
mod tests;
