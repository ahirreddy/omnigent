//! What a newly connected host brings with it (the web's `ImportContextModal`).

use super::harness_inventory::InventoryRead;
use super::requests::{invalid_input, validate_identifier};
use crate::harness_setup::{HarnessAvailability, SetupHost};

pub const REVIEW_HARNESSES: [(&str, &str); 3] = [
    ("claude-native", "Claude Code"),
    ("codex-native", "Codex"),
    ("cursor-native", "Cursor"),
];

client_records! {
    [Clone, Default, PartialEq, Eq, Hash] uniffi pub struct ImportReviewHarness {
        harness: String, label: String, credential: Option<String>,
        mcp_servers: Vec<String>, skills: Vec<String>, plugins: Vec<String>, notices: Vec<String>,
    }
    [Clone, Default, PartialEq, Eq, Hash] uniffi pub struct ImportReview {
        host_name: String, online: bool, harnesses: Vec<ImportReviewHarness>,
    }
}

fns! {
    fn notice(read: InventoryRead, what: &str) -> Option<String> => match read {
        InventoryRead::Loaded => None,
        InventoryRead::Unsupported => Some("Please update this host to list MCP servers.".into()),
        InventoryRead::Failed => Some(format!("Couldn't read {what} from this machine.")),
    };
}

client_methods! {
    pub dispatched import_review(&self, host_id: &str) -> ImportReview => {
        validate_identifier(host_id)?;
        let host = self.decoded_hosts(SetupHost::from_value).await?.into_iter()
            .find(|h| h.host_id == host_id)
            .ok_or_else(|| invalid_input("The server doesn't list this machine."))?;
        let mut review = ImportReview { host_name: host.name.clone(), online: host.status == "online", harnesses: Vec::new() };
        if !review.online { return Ok(review); }
        for (harness, label) in REVIEW_HARNESSES {
            if let Some(entry) = self.review_harness(&host, harness, label).await? { review.harnesses.push(entry); }
        }
        Ok(review)
    };
    async fn review_harness(&self, host: &SetupHost, harness: &str, label: &str) -> Option<ImportReviewHarness> => {
        let readiness = host.harnesses.as_ref().and_then(|h| h.get(harness));
        if readiness == Some(&HarnessAvailability::BinaryMissing) { return Ok(None); }
        let gateway = host.gateway_inference.as_ref().and_then(|g| g.get(harness)).copied().unwrap_or(false);
        let read = self.host_inventory(&host.host_id, harness, false).await?;
        let entry = ImportReviewHarness {
            harness: harness.to_owned(), label: label.to_owned(),
            credential: (readiness == Some(&HarnessAvailability::Ready)).then(|| {
                if gateway { "Databricks Unity Gateway".to_owned() } else { "Signed in".to_owned() }
            }),
            mcp_servers: read.inventory.mcp_servers.iter().map(|r| r.title.clone()).collect(),
            skills: read.inventory.skills.iter().map(|r| r.title.clone()).collect(),
            plugins: read.inventory.plugins.iter().map(|r| r.name.clone()).collect(),
            notices: [
                notice(read.mcp_servers, "MCP servers"),
                notice(read.skills, "skills and plugins"),
                notice(read.plugins, "plugins"),
            ].into_iter().flatten().collect(),
        };
        let carries = !entry.mcp_servers.is_empty() || !entry.skills.is_empty() || !entry.plugins.is_empty();
        Ok((entry.credential.is_some() || carries).then_some(entry))
    };
}

#[cfg(test)]
#[path = "import_review_tests.rs"]
mod tests;
