//! Host-only pull request state changes and read-only stack navigation.

use std::collections::{HashMap, HashSet};

use serde::Deserialize;
use serde_json::{Value, json};
use url::Url;

use super::SessionError;
use super::pull_request_detail::{github_resource, pr_query};
use super::pull_requests::PullRequestStatus;
use super::requests::malformed_detail;
use super::workspace_pull_requests::method_missing;

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "PullRequestLifecycleChange"))]
    pub enum Change { Close, Reopen, MakeDraft, MarkReady }
}
client_records! {
    [Clone, PartialEq, Eq] uniffi("PullRequestStackMember") pub struct Member {
        url: String, number: u64, title: String, status: PullRequestStatus,
        head: Option<String>, head_sha: Option<String>, head_repository: Option<String>, base: Option<String>,
    }
    [Clone, PartialEq, Eq] uniffi("PullRequestStack") pub struct Stack { members: Vec<Member>, partial: bool, native: bool }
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
#[derive(Deserialize)]
struct Branches {
    pr_url: String,
    members: Vec<WireMember>,
    truncated: bool,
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
impl_fns! {
    Change {
        fn request(self, url: &str) -> (&'static str, Value) => match self {
            Self::Close => ("state", json!({"pr_url": url, "state": "closed"})),
            Self::Reopen => ("state", json!({"pr_url": url, "state": "open"})),
            Self::MakeDraft => ("draft", json!({"pr_url": url, "draft": true})),
            Self::MarkReady => ("draft", json!({"pr_url": url, "draft": false})),
        };
    }
    WireMember {
        fn member(self, root: &Url) -> Result<Member, SessionError> => {
            let url = Url::parse(&self.url).map_err(|_| malformed())?;
            let parent = url.join(".").map_err(|_| malformed())?;
            let number = url.path_segments().and_then(Iterator::last).and_then(|id| id.parse().ok());
            if parent != *root || number != Some(self.number) || self.number == 0 || url.query().is_some() || url.fragment().is_some() {
                return Err(malformed());
            }
            Ok(Member {
                url: self.url, number: self.number, title: self.title,
                status: PullRequestStatus::of(Some(&self.state), self.is_draft), head: self.head_ref,
                head_sha: self.head_sha.filter(|s| s.len() == 40 && s.bytes().all(|b| b.is_ascii_hexdigit())),
                head_repository: self.head_repository, base: self.base_ref,
            })
        };
    }
}
fns! {
    fn malformed() -> SessionError => malformed_detail("The host returned an unreadable pull request stack.");
    fn repository(url: &str) -> Result<Url, SessionError> => {
        let root = Url::parse(url).map_err(|_| malformed())?.join(".").map_err(|_| malformed())?;
        if !matches!(root.scheme(), "http" | "https") || root.host().is_none() || !root.username().is_empty() || root.password().is_some() {
            return Err(malformed());
        }
        Ok(root)
    };
    fn branch_stack(value: Value, url: &str) -> Result<Stack, SessionError> => {
        if value.get("object").and_then(Value::as_str) != Some("session.github.pr_stack") { return Err(malformed()); }
        let raw: Branches = serde_json::from_value(value).map_err(|_| malformed())?;
        if raw.pr_url != url { return Err(malformed()); }
        let root = repository(url)?;
        let mut members = raw.members.into_iter().map(|e| e.member(&root)).collect::<Result<Vec<_>, _>>()?;
        let ids: HashSet<_> = members.iter().map(|m| m.number).collect();
        if ids.len() != members.len() || !members.iter().any(|m| m.url == url) { return Err(malformed()); }
        let mut head_counts: HashMap<String, usize> = HashMap::new();
        for head in members.iter().filter_map(|m| m.head.as_ref()) { *head_counts.entry(head.clone()).or_default() += 1; }
        let mut ordered = Vec::with_capacity(members.len());
        while !members.is_empty() {
            let Some(index) = members.iter().position(|m| m.base.as_ref().is_none_or(|b| !head_counts.contains_key(b))) else {
                ordered.append(&mut members);
                return Ok(Stack { members: ordered, partial: true, native: false });
            };
            let member = members.remove(index);
            if let Some(head) = &member.head && let Some(count) = head_counts.get_mut(head) {
                *count -= 1;
                if *count == 0 { head_counts.remove(head); }
            }
            ordered.push(member);
        }
        Ok(Stack { members: ordered, partial: raw.truncated, native: false })
    };
    fn native_stack(value: &Value, url: &str) -> Result<Option<Stack>, SessionError> => {
        if value["object"] != "pull_request_native_stack" { return Err(malformed()); }
        if !value["supported"].as_bool().ok_or_else(malformed)? { return Ok(None); }
        let stack = value.pointer("/native_stack/stack").ok_or_else(malformed)?;
        if stack.is_null() { return Ok(None); }
        let root = repository(url)?;
        let size = stack["size"].as_u64().ok_or_else(malformed)?;
        let mut entries: NativeEntries = serde_json::from_value(stack["entries"].clone()).map_err(|_| malformed())?;
        entries.nodes.sort_by_key(|n| n.position);
        if entries.nodes.windows(2).any(|p| matches!(p, [a, b] if a.position == b.position)) { return Err(malformed()); }
        let gaps = entries.nodes.windows(2).any(|p| matches!(p, [a, b] if b.position.checked_sub(a.position) != Some(1)));
        let members = entries.nodes.into_iter().filter_map(|n| n.pull_request).map(|n| n.member(&root)).collect::<Result<Vec<_>, _>>()?;
        let numbers: HashSet<_> = members.iter().map(|m| m.number).collect();
        if numbers.len() != members.len() { return Err(malformed()); }
        let partial = gaps || entries.has_next_page || usize::try_from(size) != Ok(members.len()) || !members.iter().any(|m| m.url == url);
        Ok(Some(Stack { members, partial, native: true }))
    };
}
client_methods! {
    pub async fn change_pull_request_lifecycle(&self, session: &str, url: &str, change: Change) -> () => {
        let (operation, request) = change.request(url);
        self.write_pull_request_resource(&github_resource(session, &format!("lifecycle/{operation}"))?, &request).await.map(|_| ())
    };
    pub async fn pull_request_stack(&self, session: &str, url: &str, native: bool) -> Option<Stack> => {
        let (resource, method) = if native { ("native-stack", "GetPullRequestNativeStack") } else { ("stack", "GetPullRequestStack") };
        let value = self.read_host_pull_request_resource(&github_resource(session, resource)?, &[], &pr_query(Some(url))).await?
            .ok_or_else(|| method_missing(method))?;
        if native { native_stack(&value, url) } else { branch_stack(value, url).map(Some) }
    };
}

#[cfg(test)]
mod tests {
    use super::{branch_stack, native_stack};
    use crate::client::test_support::prelude::*;
    const URL: &str = "https://example.org/o/r/pull/7";
    fn member(n: u64, head: &str, base: &str) -> Value {
        json!({"url": format!("https://example.org/o/r/pull/{n}"), "number": n, "title": head, "state": "OPEN", "is_draft": false, "head_ref": head, "base_ref": base})
    }
    #[test]
    fn branch_and_native_stacks_validate_order_and_partiality() {
        let nums = |s: &super::Stack| s.members.iter().map(|m| m.number).collect::<Vec<_>>();
        let mut branch = json!({"object":"session.github.pr_stack","pr_url":URL,"members":[member(7,"f","b"),member(6,"b","m")],"truncated":true});
        let res = branch_stack(branch.clone(), URL).unwrap();
        branch["members"][1]["url"] = "https://example.org/other/r/pull/6".into();
        let bad_url = branch_stack(branch.clone(), URL);
        (branch["members"][1], branch["truncated"]) = (member(6, "b", "f"), false.into());
        let cyc = branch_stack(branch, URL).unwrap();
        let mut wire = json!({"object":"pull_request_native_stack","supported":true,"viewer":"v","native_stack":{"stack":{"size":3,"entries":{"hasNextPage":false,"nodes":[{"position":3,"pullRequest":member(7,"f","m")},{"position":1,"pullRequest":member(10,"a","m")},{"position":2,"pullRequest":null}]}}}});
        let stack = native_stack(&wire, URL).unwrap().unwrap();
        wire["native_stack"]["stack"]["entries"]["nodes"][0]["position"] = 1.into();
        asserts! { res.partial && !res.native && bad_url.is_err() && cyc.partial; stack.native && stack.partial && native_stack(&wire, URL).is_err(); }
        eqs! { (nums(&res), nums(&stack), native_stack(&json!({"object":"pull_request_native_stack","supported":false}), URL).unwrap()) => (vec![6, 7], vec![10, 7], None); }
    }
}
