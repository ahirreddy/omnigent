//! Host-only pull request state changes and read-only stack navigation.

use std::collections::{HashMap, HashSet};

use serde::Deserialize;
use serde_json::{Value, json};
use url::Url;

use super::pull_request_detail::{github_resource, pr_query};
use super::pull_requests::PullRequestStatus;
use super::workspace_pull_requests::method_missing;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;

/// A user-confirmed change to a pull request’s lifecycle.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
#[cfg_attr(feature = "uniffi", uniffi(name = "PullRequestLifecycleChange"))]
pub enum Change {
    /// Close an open pull request.
    Close,
    /// Reopen a closed pull request.
    Reopen,
    /// Mark an open pull request as a draft.
    MakeDraft,
    /// Mark a draft ready for review.
    MarkReady,
}

impl Change {
    fn request(self, url: &str) -> (&'static str, Value) {
        match self {
            Self::Close => ("state", json!({"pr_url":url,"state":"closed"})),
            Self::Reopen => ("state", json!({"pr_url":url,"state":"open"})),
            Self::MakeDraft => ("draft", json!({"pr_url":url,"draft":true})),
            Self::MarkReady => ("draft", json!({"pr_url":url,"draft":false})),
        }
    }
}

/// A navigable pull request that belongs to the same provider repository.
#[derive(Clone, Debug, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
#[cfg_attr(feature = "uniffi", uniffi(name = "PullRequestStackMember"))]
pub struct Member {
    /// Canonical provider URL.
    pub url: String,
    /// The provider's number.
    pub number: u64,
    /// Visible title.
    pub title: String,
    /// Provider lifecycle state.
    pub status: PullRequestStatus,
    /// Head branch where available.
    pub head: Option<String>,
    /// The immutable head used to compare stack members.
    pub head_sha: Option<String>,
    /// Repository owning the head, including forks.
    pub head_repository: Option<String>,
    /// Base branch where available.
    pub base: Option<String>,
}

/// An explicit native stack or the host's inferred branch relationships.
#[derive(Clone, Debug, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
#[cfg_attr(feature = "uniffi", uniffi(name = "PullRequestStack"))]
pub struct Stack {
    /// Visible members in stack order.
    pub members: Vec<Member>,
    /// Some members or branches were unavailable.
    pub partial: bool,
    /// These entries have positions assigned by the provider.
    pub native: bool,
}

#[derive(Deserialize)]
struct WireMember {
    #[serde(alias = "pr_url")]
    url: String,
    number: u64,
    title: String,
    state: String,
    is_draft: bool,
    head_ref: Option<String>,
    head_sha: Option<String>,
    head_repository: Option<String>,
    base_ref: Option<String>,
}

impl WireMember {
    fn member(self, root: &Url) -> Result<Member, SessionError> {
        let url = Url::parse(&self.url).map_err(|_| malformed())?;
        let parent = url.join(".").map_err(|_| malformed())?;
        let number = url
            .path_segments()
            .and_then(Iterator::last)
            .and_then(|id| id.parse().ok());
        if parent != *root
            || number != Some(self.number)
            || self.number == 0
            || url.query().is_some()
            || url.fragment().is_some()
        {
            return Err(malformed());
        }
        Ok(Member {
            url: self.url,
            number: self.number,
            title: self.title,
            status: PullRequestStatus::of(Some(&self.state), self.is_draft),
            head: self.head_ref,
            head_sha: self
                .head_sha
                .filter(|sha| sha.len() == 40 && sha.bytes().all(|b| b.is_ascii_hexdigit())),
            head_repository: self.head_repository,
            base: self.base_ref,
        })
    }
}

fn malformed() -> SessionError {
    SessionError::MalformedResponse {
        detail: "The host returned an unreadable pull request stack.".into(),
    }
}

fn repository(url: &str) -> Result<Url, SessionError> {
    let root = Url::parse(url)
        .map_err(|_| malformed())?
        .join(".")
        .map_err(|_| malformed())?;
    if !matches!(root.scheme(), "http" | "https")
        || root.host().is_none()
        || !root.username().is_empty()
        || root.password().is_some()
    {
        return Err(malformed());
    }
    Ok(root)
}

#[derive(Deserialize)]
struct Branches {
    pr_url: String,
    members: Vec<WireMember>,
    truncated: bool,
}

fn branch_stack(value: Value, url: &str) -> Result<Stack, SessionError> {
    if value.get("object").and_then(Value::as_str) != Some("session.github.pr_stack") {
        return Err(malformed());
    }
    let raw: Branches = serde_json::from_value(value).map_err(|_| malformed())?;
    if raw.pr_url != url {
        return Err(malformed());
    }
    let root = repository(url)?;
    let mut members = raw
        .members
        .into_iter()
        .map(|entry| entry.member(&root))
        .collect::<Result<Vec<_>, _>>()?;
    let ids: HashSet<_> = members.iter().map(|m| m.number).collect();
    if ids.len() != members.len() || !members.iter().any(|m| m.url == url) {
        return Err(malformed());
    }
    // A parent’s head equals its child’s base, even after a PR is renamed or reordered.
    let mut head_counts: HashMap<String, usize> = HashMap::new();
    for head in members.iter().filter_map(|member| member.head.as_ref()) {
        *head_counts.entry(head.clone()).or_default() += 1;
    }
    let mut ordered = Vec::with_capacity(members.len());
    while !members.is_empty() {
        let index = members.iter().position(|member| {
            member
                .base
                .as_ref()
                .is_none_or(|base| !head_counts.contains_key(base))
        });
        let Some(index) = index else {
            ordered.append(&mut members);
            return Ok(Stack {
                members: ordered,
                partial: true,
                native: false,
            });
        };
        let member = members.remove(index);
        if let Some(head) = &member.head
            && let Some(count) = head_counts.get_mut(head)
        {
            *count -= 1;
            if *count == 0 {
                head_counts.remove(head);
            }
        }
        ordered.push(member);
    }
    Ok(Stack {
        members: ordered,
        partial: raw.truncated,
        native: false,
    })
}

#[derive(Deserialize)]
struct NativeEntries {
    #[serde(rename = "hasNextPage")]
    has_next_page: bool,
    nodes: Vec<NativeEntry>,
}

#[derive(Deserialize)]
struct NativeEntry {
    position: i32,
    #[serde(rename = "pullRequest")]
    pull_request: Option<WireMember>,
}

fn native_stack(value: &Value, url: &str) -> Result<Option<Stack>, SessionError> {
    if value["object"] != "pull_request_native_stack" {
        return Err(malformed());
    }
    let supported = value["supported"].as_bool().ok_or_else(malformed)?;
    if !supported {
        return Ok(None);
    }
    let stack = value.pointer("/native_stack/stack").ok_or_else(malformed)?;
    if stack.is_null() {
        return Ok(None);
    }
    let root = repository(url)?;
    let size = stack["size"].as_u64().ok_or_else(malformed)?;
    let mut entries: NativeEntries =
        serde_json::from_value(stack["entries"].clone()).map_err(|_| malformed())?;
    entries.nodes.sort_by_key(|node| node.position);
    if entries
        .nodes
        .windows(2)
        .any(|pair| matches!(pair,[a,b] if a.position==b.position))
    {
        return Err(malformed());
    }
    let gaps = entries
        .nodes
        .windows(2)
        .any(|pair| matches!(pair,[first,second] if second.position.checked_sub(first.position) != Some(1)));
    let members = entries
        .nodes
        .into_iter()
        .filter_map(|node| node.pull_request)
        .map(|node| node.member(&root))
        .collect::<Result<Vec<_>, _>>()?;
    let numbers: HashSet<_> = members.iter().map(|m| m.number).collect();
    if numbers.len() != members.len() {
        return Err(malformed());
    }
    let partial = gaps
        || entries.has_next_page
        || usize::try_from(size) != Ok(members.len())
        || !members.iter().any(|m| m.url == url);
    Ok(Some(Stack {
        members,
        partial,
        native: true,
    }))
}

impl<T: HttpTransport> ClientCore<T> {
    /// Changes state or draft status on the session host.
    ///
    /// # Errors
    ///
    /// The host refused the change or its exact result could not be confirmed.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn change_pull_request_lifecycle(
        &self,
        session: &str,
        url: &str,
        change: Change,
    ) -> Result<(), SessionError> {
        let (operation, request) = change.request(url);
        let path = github_resource(session, &format!("lifecycle/{operation}"))?;
        self.write_pull_request_resource(&path, &request)
            .await
            .map(|_| ())
    }

    /// Gets the provider’s ordered native stack, or the session host’s branch-derived stack.
    ///
    /// # Errors
    ///
    /// Missing method, host failure or an inconsistent stack response.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn pull_request_stack(
        &self,
        session: &str,
        url: &str,
        native: bool,
    ) -> Result<Option<Stack>, SessionError> {
        let (resource, method) = if native {
            ("native-stack", "GetPullRequestNativeStack")
        } else {
            ("stack", "GetPullRequestStack")
        };
        let path = github_resource(session, resource)?;
        let value = self
            .read_host_pull_request_resource(&path, &[], &pr_query(Some(url)))
            .await?
            .ok_or_else(|| method_missing(method))?;
        if native {
            native_stack(&value, url)
        } else {
            branch_stack(value, url).map(Some)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{branch_stack, native_stack};
    use serde_json::{Value, json};
    const URL: &str = "https://example.org/o/r/pull/7";
    fn member(number: u64, head: &str, base: &str) -> Value {
        json!({"url":format!("https://example.org/o/r/pull/{number}"),"number":number,"title":head,"state":"OPEN","is_draft":false,"head_ref":head,"base_ref":base})
    }

    #[test]
    fn branch_stack_orders_ancestors_and_preserves_incomplete_or_cyclic_reads() {
        let current = member(7, "feature", "base");
        let parent = member(6, "base", "main");
        let mut branch = json!({"object":"session.github.pr_stack","pr_url":URL,"members":[current,parent],"truncated":true});
        let result = branch_stack(branch.clone(), URL).unwrap();
        assert_eq!(
            result.members.iter().map(|m| m.number).collect::<Vec<_>>(),
            [6, 7]
        );
        assert!(result.partial && !result.native);
        branch["members"][1]["url"] = "https://example.org/other/r/pull/6".into();
        assert!(branch_stack(branch.clone(), URL).is_err());
        branch["members"][1] = member(6, "base", "feature");
        branch["truncated"] = false.into();
        assert!(branch_stack(branch, URL).unwrap().partial);
    }

    #[test]
    fn native_stack_keeps_provider_order_and_reports_hidden_entries() {
        let mut wire = json!({"object":"pull_request_native_stack","supported":true,"viewer":"viewer","native_stack":{"stack":{"size":3,"entries":{"hasNextPage":false,"nodes":[{"position":3,"pullRequest":member(7,"feature","main")},{"position":1,"pullRequest":member(10,"first","main")},{"position":2,"pullRequest":null}]}}}});
        let stack = native_stack(&wire, URL).unwrap().unwrap();
        assert_eq!(
            stack.members.iter().map(|m| m.number).collect::<Vec<_>>(),
            [10, 7]
        );
        assert!(stack.native && stack.partial);
        let nodes = &mut wire["native_stack"]["stack"]["entries"]["nodes"];
        nodes.as_array_mut().unwrap().remove(2);
        nodes[0]["pullRequest"]["head_sha"] = "a".repeat(40).into();
        nodes[0]["pullRequest"]["head_repository"] = "o/r".into();
        wire["native_stack"]["stack"]["size"] = 2.into();
        let gap = native_stack(&wire, URL).unwrap().unwrap();
        assert!(gap.partial);
        assert_eq!(gap.members[1].head_sha, Some("a".repeat(40)));
        assert_eq!(gap.members[1].head_repository.as_deref(), Some("o/r"));
        assert_eq!(gap.members[0].head_sha, None);
        wire["native_stack"]["stack"]["entries"]["nodes"][0]["position"] = 1.into();
        assert!(native_stack(&wire, URL).is_err());
        wire["native_stack"]["stack"] = Value::Null;
        assert_eq!(native_stack(&wire, URL).unwrap(), None);
        assert_eq!(
            native_stack(
                &json!({"object":"pull_request_native_stack","supported":false}),
                URL
            )
            .unwrap(),
            None
        );
    }
}
