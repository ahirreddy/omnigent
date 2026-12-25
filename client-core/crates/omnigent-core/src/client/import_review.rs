//! What a newly connected host brings with it (the web's `ImportContextModal`).

use super::harness_inventory::InventoryRead;
use super::requests::{invalid_input, malformed_detail, validate_identifier};
use super::{ClientCore, SessionError};
use crate::harness_setup::{HarnessAvailability, SetupHost};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

/// The harnesses the review covers, with the names it shows: the web's brand harnesses.
pub const REVIEW_HARNESSES: [(&str, &str); 3] = [
    ("claude-native", "Claude Code"),
    ("codex-native", "Codex"),
    ("cursor-native", "Cursor"),
];

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ImportReviewHarness => "One harness's part of the review." {
        pub harness: String => "The harness (`claude-native`).",
        pub label: String => "What the review calls it (\"Claude Code\").",
        pub credential: Option<String> => "Where its credential comes from (\"Signed in\", \"Databricks Unity Gateway\"); `None` without one.",
        pub mcp_servers: Vec<String> => "Its MCP servers' names.",
        pub skills: Vec<String> => "Its skills, as the composer names them.",
        pub plugins: Vec<String> => "Its plugins' names.",
        pub notices: Vec<String> => "Why some of it couldn't be read.",
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ImportReview => "A host's review." {
        pub host_name: String => "The host's name.",
        pub online: bool => "The host is online; offline, nothing can be read.",
        pub harnesses: Vec<ImportReviewHarness> => "The harnesses with a credential or anything to carry over.",
    }
}

fn notice(read: InventoryRead, what: &str) -> Option<String> {
    match read {
        InventoryRead::Loaded => None,
        InventoryRead::Unsupported => Some("Please update this host to list MCP servers.".into()),
        InventoryRead::Failed => Some(format!("Couldn't read {what} from this machine.")),
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// The review of `host_id`'s harnesses.
    /// # Errors
    /// `InvalidIdentifier` before any request; the host list's read errors; [`SessionError::InvalidInput`] for a host the server doesn't list.
    pub async fn import_review(&self, host_id: &str) -> Result<ImportReview, SessionError> {
        dispatched!(self, {
            validate_identifier(host_id)?;
            let host = self
                .host_rows()
                .await?
                .iter()
                .map(SetupHost::from_value)
                .collect::<Result<Vec<_>, String>>()
                .map_err(malformed_detail)?
                .into_iter()
                .find(|host| host.host_id == host_id)
                .ok_or_else(|| invalid_input("The server doesn't list this machine."))?;
            let mut review = ImportReview {
                host_name: host.name.clone(),
                online: host.status == "online",
                harnesses: Vec::new(),
            };
            if !review.online {
                return Ok(review);
            }
            for (harness, label) in REVIEW_HARNESSES {
                if let Some(entry) = self.review_harness(&host, harness, label).await? {
                    review.harnesses.push(entry);
                }
            }
            Ok(review)
        })
    }

    async fn review_harness(
        &self,
        host: &SetupHost,
        harness: &str,
        label: &str,
    ) -> Result<Option<ImportReviewHarness>, SessionError> {
        let readiness = host
            .harnesses
            .as_ref()
            .and_then(|harnesses| harnesses.get(harness));
        if readiness == Some(&HarnessAvailability::BinaryMissing) {
            return Ok(None);
        }
        let gateway = host
            .gateway_inference
            .as_ref()
            .and_then(|gateways| gateways.get(harness))
            .copied()
            .unwrap_or(false);
        // Active plugins only, from their skills and MCP servers, as the web's review lists them.
        let read = self.host_inventory(&host.host_id, harness, false).await?;
        let entry = ImportReviewHarness {
            harness: harness.to_owned(),
            label: label.to_owned(),
            credential: (readiness == Some(&HarnessAvailability::Ready)).then(|| {
                if gateway {
                    "Databricks Unity Gateway".to_owned()
                } else {
                    "Signed in".to_owned()
                }
            }),
            mcp_servers: read
                .inventory
                .mcp_servers
                .iter()
                .map(|row| row.title.clone())
                .collect(),
            skills: read
                .inventory
                .skills
                .iter()
                .map(|row| row.title.clone())
                .collect(),
            plugins: read
                .inventory
                .plugins
                .iter()
                .map(|row| row.name.clone())
                .collect(),
            notices: [
                notice(read.mcp_servers, "MCP servers"),
                notice(read.skills, "skills and plugins"),
                notice(read.plugins, "plugins"),
            ]
            .into_iter()
            .flatten()
            .collect(),
        };
        let carries =
            !entry.mcp_servers.is_empty() || !entry.skills.is_empty() || !entry.plugins.is_empty();
        Ok((entry.credential.is_some() || carries).then_some(entry))
    }
}

#[cfg(test)]
#[path = "import_review_tests.rs"]
mod tests;
