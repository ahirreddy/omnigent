//! Query validation for path and content search, and content-search results with match ranges.

use serde_json::Value;

use super::error::{ServerFailure, WorkspaceError};
use super::path::WorkspacePath;
use crate::client::json::{as_object, opt_array, opt_bool, opt_str, opt_u64, req_str};
use crate::macros::{build, fmt, lut, methods, pub_consts, pub_structs};

pub_consts! {
    pub const MAX_SEARCH_LIMIT: u32 = 500 => "Most results either search returns.";
    pub const MAX_QUERY_CHARS: usize = 4096 => "Longest query or filter list accepted, in characters.";
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct PathSearchQuery { pub query: String, pub under: WorkspacePath, pub include: Vec<String>, pub exclude: Vec<String>, pub limit: u32 }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ContentSearchQuery { pub query: String, pub case_sensitive: bool, pub regex: bool, pub include: Vec<String>, pub exclude: Vec<String>, pub limit: u32 }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct TextRange { pub start: u64, pub end: u64 }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ContentMatch { pub path: WorkspacePath, pub line: u64, pub column: u64, pub text: String, pub match_utf16: TextRange, pub match_utf8: TextRange }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ContentSearchFile { pub path: WorkspacePath, pub matches: Vec<ContentMatch> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ContentSearchResult { pub matches: Vec<ContentMatch>, pub truncated: bool, pub warning: Option<String> }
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

impl ContentSearchQuery {
    methods! {
        #[must_use] pub fn new(query: impl Into<String>) -> Self => "Literal case-insensitive search with default limit." {
            build! { Self { query: query.into(), case_sensitive: false, regex: false, include: Vec::new(), exclude: Vec::new(), limit: MAX_SEARCH_LIMIT } }
        }
        pub(super) fn validate(&self) -> Result<(), WorkspaceError> {
            validate_query(&self.query)?;
            validate_limit(self.limit)?;
            for globs in [&self.include, &self.exclude] {
                if globs.iter().flat_map(|g| split_globs(g)).any(|p| p.starts_with('!')) {
                    return Err(invalid("Use the Include and Exclude fields instead of ! prefixes."));
                }
                joined_globs(globs)?;
            }
            Ok(())
        }
    }
}

impl ContentSearchResult {
    methods! {
        #[must_use] pub fn files(&self) -> Vec<ContentSearchFile> => "Matches grouped by file." {
            let mut files: Vec<ContentSearchFile> = Vec::new();
            for found in &self.matches {
                lut! { files.last_mut();
                    Some(file) if file.path == found.path => file.matches.push(found.clone());
                    _ => files.push(build! { ContentSearchFile { path: found.path.clone(), matches: vec![found.clone()] } });
                }
            }
            files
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
    /// Converts UTF-16 offsets into `text` to UTF-8 byte offsets.
    /// # Errors
    /// When an offset is past the end or splits a surrogate pair.
    pub fn utf16_to_utf8(text: &str, range: TextRange) -> Result<TextRange, String> {
        if range.start > range.end { return Err(fmt! { "range {}..{} is reversed", range.start, range.end }); }
        let (mut start, mut end, mut units) = (None, None, 0_u64);
        for (index, ch) in text.char_indices() {
            let byte = u64::try_from(index).map_err(|e| e.to_string())?;
            if units == range.start { start.get_or_insert(byte); }
            if units == range.end { end.get_or_insert(byte); }
            units += u64::try_from(ch.len_utf16()).map_err(|e| e.to_string())?;
        }
        let len = u64::try_from(text.len()).map_err(|e| e.to_string())?;
        if units == range.start { start.get_or_insert(len); }
        if units == range.end { end.get_or_insert(len); }
        lut! { (start, end);
            (Some(start), Some(end)) => Ok(build! { TextRange { start, end } });
            _ => Err(fmt! { "range {}..{} does not fall on character boundaries of a {units}-unit line", range.start, range.end });
        }
    }
    fn content_match(value: &Value) -> Result<ContentMatch, String> {
        let obj = as_object(value, "match")?;
        let raw_path = req_str(obj, "path")?;
        let path = WorkspacePath::parse(&raw_path).map_err(|e| fmt! { "unsafe path {raw_path:?} from the server: {e}" })?;
        let text = req_str(obj, "text")?;
        let req = |k: &str| opt_u64(obj, k)?.ok_or_else(|| fmt! { "`{k}` is missing" });
        let match_utf16 = build! { TextRange { start: req("match_start")?, end: req("match_end")? } };
        let match_utf8 = utf16_to_utf8(&text, match_utf16)?;
        Ok(build! { ContentMatch { path, line: req("line")?, column: opt_u64(obj, "column")?.unwrap_or(1), text, match_utf16, match_utf8 } })
    }
    pub(super) fn content_search(value: &Value) -> Result<ContentSearchResult, WorkspaceError> {
        let context = "content search";
        let obj = as_object(value, context).map_err(|e| WorkspaceError::malformed(context, e))?;
        if obj.contains_key("error") {
            let message = ServerFailure::from_value(value).message.unwrap_or_else(|| "Content search could not run in this workspace.".to_owned());
            return Err(WorkspaceError::SearchFailed { message });
        }
        (|| -> Result<ContentSearchResult, String> {
            let mut matches = opt_array(obj, "matches")?.ok_or("`matches` is missing")?.iter().map(content_match).collect::<Result<Vec<_>, _>>()?;
            matches.sort_by(|l, r| (&l.path, l.line, l.column).cmp(&(&r.path, r.line, r.column)));
            Ok(build! { ContentSearchResult { matches, truncated: opt_bool(obj, "truncated")?.unwrap_or(false), warning: opt_str(obj, "warning")?.filter(|w| !w.trim().is_empty()) } })
        })().map_err(|e| WorkspaceError::malformed(context, e))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, chk, eqs};
    #[test]
    fn utf16_globs_validation_and_errors() {
        let mut q = ContentSearchQuery::new("needle");
        assert_eq!(q.validate(), Ok(()));
        q.limit = 501;
        assert!(q.validate().is_err());
        (q.limit, q.exclude) = (10, vec!["!src/**".into()]);
        let mut p = PathSearchQuery::new("main");
        p.include = vec!["a\nb".into()];
        eqs! {
            utf16_to_utf8("😀 fixture needle again.", TextRange { start: 11, end: 17 }).unwrap() => TextRange { start: 13, end: 19 };
            split_globs("*.{js,ts}, src/**,,") => ["*.{js,ts}", "src/**"];
            joined_globs(&["  src/** ".into(), String::new(), "*.md".into()]).unwrap() => "src/**,*.md";
        }
        asserts! {
            utf16_to_utf8("😀", TextRange { start: 1, end: 2 }).is_err();
            utf16_to_utf8("abc", TextRange { start: 2, end: 1 }).is_err();
            joined_globs(&["a".repeat(4097)]).is_err();
            ContentSearchQuery::new("  ").validate().is_err();
            ContentSearchQuery::new("a\nb").validate().is_err();
            q.validate().is_err(); p.validate().is_err();
        }
        chk! { content_search(&serde_json::json!({"error": "bad"})) => Err(WorkspaceError::SearchFailed { .. }); }
    }
}
