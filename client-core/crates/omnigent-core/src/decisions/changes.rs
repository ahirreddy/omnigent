//! The files an edit approval would change, read from the gated tool call, and the tool input formatted for display.

use serde::Deserialize;
use serde_json::{Map, Value};

use super::partial_json::{self, Json};
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs};

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Deserialize)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "EditKind"))] #[serde(rename_all = "lowercase")] pub enum FileChangeKind { Create, Modify, Delete, Write }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash, Deserialize)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "EditedFile"))] pub struct FileChange { pub path: String, pub kind: Option<FileChangeKind>, pub lines_added: Option<u32>, pub lines_removed: Option<u32> }
}

pub_consts! {
    const CODEX_APPLY_PATCH_PHASE: &str = "codex_apply_patch_approval";
    const OMNIGENT_TOOL_PREFIX: &str = "mcp__omnigent__";
    const EDIT_PAIR_TOOLS: [&str; 4] = ["Edit", "MultiEdit", "sys_os_edit", "edit"];
    const WRITE_TOOLS: [&str; 3] = ["Write", "sys_os_write", "write"];
    const PATH_KEYS: [&str; 3] = ["file_path", "path", "filePath"];
    const MAX_LINE_DIFF_CELLS: usize = 250_000;
}

enum Pair<'a> {
    Change(&'a str, &'a str),
    Unchanged,
    Cut,
}

methods! {
    pub(super) fn file_changes(phase: Option<&str>, preview: Option<&str>, extra: &Map<String, Value>) -> Vec<FileChange> {
        if let Some(files) = extra.get("file_changes").and_then(summarized_files) { return files; }
        if let Some(files) = extra.get("file_edit").and_then(legacy_edit_files) { return files; }
        let Some(preview) = preview.map(str::trim).filter(|p| !p.is_empty()) else { return Vec::new(); };
        if phase == Some(CODEX_APPLY_PATCH_PHASE) {
            return partial_json::parse(preview).map(|p| codex_patch_changes(&p, extra.get("files"))).unwrap_or_default();
        }
        tool_call(preview, extra).map_or_else(Vec::new, |(name, input)| tool_changes(&name, &input))
    }
    fn summarized_files(value: &Value) -> Option<Vec<FileChange>> {
        let rows = value.as_array()?;
        if rows.len() > 128 { return None; }
        rows.iter().map(|row| {
            let path = row.get("path")?.as_str()?;
            if path.trim().is_empty() || path.contains('\0') || path.chars().take(2049).count() > 2048 { return None; }
            FileChange::deserialize(row).ok()
        }).collect()
    }
    fn legacy_edit_files(value: &Value) -> Option<Vec<FileChange>> {
        let tool = value.get("tool_name")?.as_str()?;
        if !matches!(tool, "Edit" | "MultiEdit" | "Write" | "NotebookEdit") { return None; }
        let files = tool_changes(tool, &Json::from_object(value.get("tool_input")?.as_object()?));
        (!files.is_empty()).then_some(files)
    }
    fn tool_changes(name: &str, input: &Json) -> Vec<FileChange> {
        lut! { name.strip_prefix(OMNIGENT_TOOL_PREFIX).unwrap_or(name);
            t if EDIT_PAIR_TOOLS.contains(&t) => edit_change(input).into_iter().collect();
            t if WRITE_TOOLS.contains(&t) => write_change(input).into_iter().collect();
            "NotebookEdit" => notebook_change(input).into_iter().collect();
            "apply_patch" => input.get("changes").map(patch_changes).unwrap_or_default();
            _ => Vec::new();
        }
    }
    fn tool_call(preview: &str, extra: &Map<String, Value>) -> Option<(String, Json)> {
        let stamped = extra.get("tool_name").and_then(Value::as_str).filter(|n| !n.is_empty());
        let (name, input) = if preview.starts_with('{') {
            let env = partial_json::parse(preview).ok()?;
            let name = env.text(&["name"])?.to_owned();
            let input = match env.get("arguments")? { Json::String(a) => partial_json::parse(a).ok()?, a => a.clone() };
            (name, input)
        } else {
            let (name, body) = preview.split_once('(')?;
            if !is_tool_name(name) { return None; }
            (name.to_owned(), partial_json::parse(body.strip_suffix(')').unwrap_or(body)).ok()?)
        };
        matches!(input, Json::Object(..)).then(|| (stamped.map_or(name, str::to_owned), input))
    }
    fn is_tool_name(name: &str) -> bool {
        name.chars().next().is_some_and(|c| c.is_ascii_alphabetic() || c == '_')
            && name.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '.' | '-'))
    }
    fn path_of(input: &Json, keys: &[&str]) -> Option<String> { input.text(keys).filter(|p| !p.is_empty()).map(str::to_owned) }
    fn edit_change(input: &Json) -> Option<FileChange> {
        let path = path_of(input, &PATH_KEYS)?;
        let mut budget = MAX_LINE_DIFF_CELLS;
        let counts = match input.get("edits") {
            Some(Json::Array(edits, cut)) => {
                let (mut totals, mut known) = ((0_usize, 0_usize), !cut);
                for edit in edits {
                    match pair(edit) {
                        Pair::Change(old, new) => { let (a, r) = pair_counts(old, new, &mut budget); totals = (totals.0 + a, totals.1 + r); }
                        Pair::Unchanged => {}
                        Pair::Cut => known = false,
                    }
                }
                known.then_some(totals)
            }
            _ => lut! { pair(input); Pair::Change(old, new) => Some(pair_counts(old, new, &mut budget)); Pair::Unchanged => Some((0, 0)); Pair::Cut => None; },
        };
        Some(build! { FileChange { path, kind: Some(FileChangeKind::Modify), lines_added: counts.map(|(a, _)| clamp(a)), lines_removed: counts.map(|(_, r)| clamp(r)) } })
    }
    fn pair(value: &Json) -> Pair<'_> {
        let (old, new) = (value.text(&["old_string", "oldText", "oldString"]), value.text(&["new_string", "newText", "newString"]));
        lut! { (old, new);
            (Some(o), Some(n)) if o != n => Pair::Change(o, n);
            (Some(_), Some(_)) => Pair::Unchanged;
            _ if value.is_cut() => Pair::Cut;
            _ => Pair::Unchanged;
        }
    }
    fn write_change(input: &Json) -> Option<FileChange> {
        Some(build! { FileChange { path: path_of(input, &PATH_KEYS)?, kind: Some(FileChangeKind::Write), lines_added: input.text(&["content"]).map(|c| clamp(split_lines(c).len())), lines_removed: None } })
    }
    fn notebook_change(input: &Json) -> Option<FileChange> {
        let path = path_of(input, &["notebook_path"])?;
        let mode = lut! { input.text(&["edit_mode"]); Some(m) => Some(m); None if input.is_cut() => None; None => Some("replace"); };
        let src = input.text(&["new_source"]).map(|s| clamp(split_lines(s).len()));
        let (lines_added, lines_removed) = lut! { mode; Some("insert") => (src, Some(0)); Some("delete") => (Some(0), None); Some("replace") => (src, None); _ => (None, None); };
        Some(build! { FileChange { path, kind: Some(FileChangeKind::Modify), lines_added, lines_removed } })
    }
    fn patch_changes(changes: &Json) -> Vec<FileChange> {
        let Json::Array(changes, false) = changes else { return Vec::new(); };
        let mut files = Vec::new();
        for change in changes {
            let Some(path) = path_of(change, &["path"]) else { continue; };
            let (kind, moved) = match change.get("kind") {
                Some(Json::String(k)) => (Some(k.as_str()), false),
                Some(k @ Json::Object(..)) => (k.text(&["type"]), k.text(&["move_path", "movePath"]).is_some_and(|t| !t.is_empty() && t != path)),
                _ => (None, false),
            };
            let Some(file) = counted_change(path, kind, change.text(&["diff"]), !change.is_cut()) else { continue; };
            if file.kind == Some(FileChangeKind::Modify) && file.lines_added == Some(0) && file.lines_removed == Some(0) && !moved { continue; }
            files.push(file);
        }
        files
    }
    fn codex_patch_changes(params: &Json, files: Option<&Value>) -> Vec<FileChange> {
        let entries = params.get("fileChanges");
        let listed: Option<Vec<String>> = files.and_then(Value::as_array).map(|fs| fs.iter().filter_map(Value::as_str).filter(|p| !p.is_empty()).map(str::to_owned).collect());
        let paths = match (listed, entries) {
            (Some(paths), _) if !paths.is_empty() => paths,
            (_, Some(Json::Object(members, false))) => members.iter().map(|(p, _)| p.clone()).collect(),
            _ => return Vec::new(),
        };
        paths.into_iter().map(|path| {
            let (kind, body, whole) = entries.and_then(|e| e.get(&path)).map_or((None, None, false), legacy_change);
            counted_change(path.clone(), kind, body, whole).unwrap_or(build! { FileChange { path, kind: None, lines_added: None, lines_removed: None } })
        }).collect()
    }
    fn legacy_change(change: &Json) -> (Option<&str>, Option<&str>, bool) {
        if let Some(kind) = change.text(&["type"]) { return (Some(kind), change.text(&["content", "unified_diff"]), !change.is_cut()); }
        for kind in ["add", "delete", "update"] {
            if let Some(inner) = change.get(kind) { return (Some(kind), inner.text(&["content", "unified_diff"]), !inner.is_cut()); }
        }
        (None, None, !change.is_cut())
    }
    fn counted_change(path: String, kind: Option<&str>, body: Option<&str>, whole: bool) -> Option<FileChange> {
        let body = body.filter(|_| whole);
        let (kind, counts) = lut! { kind;
            Some("add") => (FileChangeKind::Create, body.map(|b| (split_lines(b).len(), 0)));
            Some("delete") => (FileChangeKind::Delete, body.map(|b| (0, split_lines(b).len())));
            Some("update") => (FileChangeKind::Modify, body.map(unified_counts));
            _ => return None;
        };
        Some(build! { FileChange { path, kind: Some(kind), lines_added: counts.map(|(a, _)| clamp(a)), lines_removed: counts.map(|(_, r)| clamp(r)) } })
    }
    fn unified_counts(diff: &str) -> (usize, usize) {
        let lines = split_lines(diff);
        let start = lines.iter().position(|l| l.starts_with("@@")).unwrap_or_else(|| {
            choose! { lines.first().is_some_and(|l| l.starts_with("--- ")) && lines.get(1).is_some_and(|l| l.starts_with("+++ ")) => 2; 0 }
        });
        let body = lines.get(start..).unwrap_or_default();
        let count = |p: char| body.iter().filter(|l| l.starts_with(p)).count();
        (count('+'), count('-'))
    }
    fn split_lines(text: &str) -> Vec<&str> {
        if text.is_empty() { return Vec::new(); }
        let mut lines: Vec<&str> = text.split('\n').collect();
        if lines.last() == Some(&"") { lines.pop(); }
        lines
    }
    fn pair_counts(old: &str, new: &str, budget: &mut usize) -> (usize, usize) {
        let (mut old_lines, mut new_lines) = (split_lines(old), split_lines(new));
        if old_lines == new_lines { if old.ends_with('\n') { old_lines.push(""); } else { new_lines.push(""); } }
        let prefix = old_lines.iter().zip(&new_lines).take_while(|(o, n)| o == n).count();
        let suffix = old_lines.iter().skip(prefix).rev().zip(new_lines.iter().skip(prefix).rev()).take_while(|(o, n)| o == n).count();
        let old_mid = old_lines.get(prefix..old_lines.len().saturating_sub(suffix)).unwrap_or_default();
        let new_mid = new_lines.get(prefix..new_lines.len().saturating_sub(suffix)).unwrap_or_default();
        let cells = old_mid.len().saturating_mul(new_mid.len());
        if cells > *budget { return (new_mid.len(), old_mid.len()); }
        *budget -= cells;
        let common = common_lines(old_mid, new_mid);
        (new_mid.len() - common, old_mid.len() - common)
    }
    fn common_lines(old: &[&str], new: &[&str]) -> usize {
        let mut row = vec![0_usize; new.len()];
        for old_line in old {
            let (mut diagonal, mut left) = (0, 0);
            for (cell, new_line) in row.iter_mut().zip(new) {
                let above = *cell;
                *cell = choose! { old_line == new_line => diagonal + 1; above.max(left) };
                diagonal = above;
                left = *cell;
            }
        }
        row.last().copied().unwrap_or(0)
    }
    fn clamp(count: usize) -> u32 { u32::try_from(count).unwrap_or(u32::MAX) }
    pub(super) fn format_preview(raw: &str) -> Option<String> {
        let trimmed = raw.trim();
        if trimmed.is_empty() { return None; }
        if trimmed.starts_with('{') || trimmed.starts_with('[') { return Some(reindent(trimmed)); }
        if let Some((name, body)) = trimmed.split_once('(') && is_tool_name(name) && (body.starts_with('{') || body.starts_with('[')) {
            let (body, close) = body.strip_suffix(')').map_or((body, ""), |b| (b, ")"));
            return Some(format!("{name}({}{close}", reindent(body)));
        }
        Some(raw.to_owned())
    }
    fn reindent(text: &str) -> String {
        const INDENT: &str = "  ";
        const MAX_INDENT_LEVELS: usize = 64;
        let (mut out, mut depth, mut in_string, mut escaped) = (String::with_capacity(text.len() * 2), 0_usize, false, false);
        let mut chars = text.chars().peekable();
        let newline = |out: &mut String, depth: usize| { out.push('\n'); for _ in 0..depth.min(MAX_INDENT_LEVELS) { out.push_str(INDENT); } };
        while let Some(c) = chars.next() {
            if in_string {
                out.push(c);
                (escaped, in_string) = choose! { escaped => (false, true); (c == '\\', c != '"') };
                continue;
            }
            match c {
                '"' => { in_string = true; out.push(c); }
                '{' | '[' => {
                    let closer = choose! { c == '{' => '}'; ']' };
                    if chars.peek() == Some(&closer) { chars.next(); out.push(c); out.push(closer); continue; }
                    depth += 1; out.push(c); newline(&mut out, depth);
                    while chars.peek() == Some(&' ') { chars.next(); }
                }
                '}' | ']' => { depth = depth.saturating_sub(1); newline(&mut out, depth); out.push(c); }
                ',' => { out.push(','); newline(&mut out, depth); while chars.peek() == Some(&' ') { chars.next(); } }
                _ => out.push(c),
            }
        }
        out
    }
}
