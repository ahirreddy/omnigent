//! Query validation for workspace path search and glob splitting.

use super::error::WorkspaceError;
use super::path::WorkspacePath;
use crate::macros::{build, lut, methods, pub_consts, pub_structs};

pub_consts! {
    pub const MAX_SEARCH_LIMIT: u32 = 500 => "Most results path search returns.";
    pub const MAX_QUERY_CHARS: usize = 4096 => "Longest query or filter list accepted, in characters.";
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct PathSearchQuery { pub query: String, pub under: WorkspacePath, pub include: Vec<String>, pub exclude: Vec<String>, pub limit: u32 }
}

impl PathSearchQuery {
    methods! {
        #[must_use] pub fn new(query: impl Into<String>) -> Self => "Whole-environment path search with default limit." {
            build! { Self { query: query.into(), under: WorkspacePath::root(), include: Vec::new(), exclude: Vec::new(), limit: MAX_SEARCH_LIMIT } }
        }
        pub(super) fn validate(&self) -> Result<(), WorkspaceError> {
            validate_query(&self.query)?;
            validate_limit(self.limit)?;
            joined_globs(&self.include)?;
            joined_globs(&self.exclude)?;
            Ok(())
        }
    }
}

methods! {
    fn invalid(reason: &str) -> WorkspaceError { WorkspaceError::InvalidQuery { reason: reason.to_owned() } }
    fn validate_query(query: &str) -> Result<(), WorkspaceError> {
        if query.trim().is_empty() { return Err(invalid("Enter something to search for.")); }
        if query.chars().count() > MAX_QUERY_CHARS { return Err(invalid("Search queries are limited to 4,096 characters.")); }
        if query.contains(['\0', '\r', '\n']) { return Err(invalid("Search for a single line of text.")); }
        Ok(())
    }
    fn validate_limit(limit: u32) -> Result<(), WorkspaceError> {
        if (1..=MAX_SEARCH_LIMIT).contains(&limit) { Ok(()) } else { Err(invalid("Request between 1 and 500 search results.")) }
    }
    pub(super) fn joined_globs(globs: &[String]) -> Result<String, WorkspaceError> {
        let joined: String = globs.iter().map(|g| g.trim()).filter(|g| !g.is_empty()).collect::<Vec<_>>().join(",");
        if joined.contains(['\0', '\r', '\n']) { return Err(invalid("File filters must be single-line glob patterns.")); }
        if joined.chars().count() > MAX_QUERY_CHARS { return Err(invalid("File filters are limited to 4,096 characters.")); }
        Ok(joined)
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export(name = "split_workspace_globs"))] pub fn split_globs(raw: &str) -> Vec<String> => "Splits comma-separated globs on top-level commas." {
        let (mut patterns, mut current, mut depth) = (Vec::new(), String::new(), 0_u32);
        for c in raw.chars() {
            lut! { c;
                '{' => { depth += 1; current.push(c); };
                '}' => { depth = depth.saturating_sub(1); current.push(c); };
                ',' if depth == 0 => patterns.push(std::mem::take(&mut current));
                _ => current.push(c);
            }
        }
        patterns.push(current);
        patterns.into_iter().map(|p| p.trim().to_owned()).filter(|p| !p.is_empty()).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, eqs};

    #[test]
    fn globs_and_path_search_validation() {
        let mut p = PathSearchQuery::new("main");
        assert_eq!(p.validate(), Ok(()));
        p.limit = 501;
        assert!(p.validate().is_err());
        (p.limit, p.include) = (10, vec!["a\nb".into()]);
        eqs! {
            split_globs("*.{js,ts}, src/**,,") => ["*.{js,ts}", "src/**"];
            joined_globs(&["  src/** ".into(), String::new(), "*.md".into()]).unwrap() => "src/**,*.md";
        }
        asserts! {
            joined_globs(&["a".repeat(4097)]).is_err();
            PathSearchQuery::new("  ").validate().is_err();
            PathSearchQuery::new("a\nb").validate().is_err();
            p.validate().is_err();
        }
    }
}
