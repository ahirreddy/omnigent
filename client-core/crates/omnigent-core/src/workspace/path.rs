//! Validated paths for workspace resources and explicit owner-directed host browsing.

use crate::macros::{choose, fmt, lut, methods, pub_consts, pub_enums};
use std::fmt;

pub_consts! {
    pub const MAX_PATH_BYTES: usize = 4096 => "The longest path accepted, in UTF-8 bytes.";
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum PathError {
        #[error("Use a path inside the workspace, not an absolute path.")] Absolute,
        #[error("Choose an absolute host path.")] HostExpected,
        #[error("Paths cannot contain `..`.")] Traversal,
        #[error("The path contains a control character.")] ControlCharacter,
        #[error("The path is too long.")] TooLong,
        #[error("Choose a file inside the workspace.")] Root,
    }
}

/// A normalized workspace-relative path, or an explicitly selected host path with a leading slash.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
pub struct WorkspacePath(String);

#[cfg(feature = "uniffi")]
uniffi::custom_newtype!(WorkspacePath, String);

impl WorkspacePath {
    methods! {
        #[must_use] pub const fn root() -> Self => "The environment root." { Self(String::new()) }
        /// An absolute filesystem location selected by the viewer.
        /// # Errors
        /// [`PathError`] for a relative, traversal, or malformed path.
        pub fn host(raw: &str) -> Result<Self, PathError> {
            let relative = raw.strip_prefix('/').ok_or(PathError::HostExpected)?;
            if raw.len() > MAX_PATH_BYTES { return Err(PathError::TooLong); }
            Ok(Self(fmt! { "/{}", Self::parse(relative)? }))
        }
        #[must_use] pub fn is_host(&self) -> bool => "Whether this path addresses the session host." { self.as_str().starts_with('/') }
        /// Parses and normalizes `raw`.
        /// # Errors
        /// See [`PathError`].
        pub fn parse(raw: &str) -> Result<Self, PathError> {
            if raw.len() > MAX_PATH_BYTES { return Err(PathError::TooLong); }
            if raw.chars().any(char::is_control) { return Err(PathError::ControlCharacter); }
            if raw.starts_with('/') { return Err(PathError::Absolute); }
            let mut segs = Vec::new();
            for s in raw.split('/') {
                lut! { s; "" | "." => {}; ".." => return Err(PathError::Traversal); other => segs.push(other); }
            }
            Ok(Self(segs.join("/")))
        }
        /// Parses `raw` and requires a path below the root.
        /// # Errors
        /// See [`WorkspacePath::parse`]; [`PathError::Root`] for the root itself.
        pub fn parse_file(raw: &str) -> Result<Self, PathError> {
            let path = Self::parse(raw)?;
            choose! { path.is_root() => Err(PathError::Root); Ok(path) }
        }
        #[must_use] pub fn as_str(&self) -> &str => "Normalized display path." { &self.0 }
        #[must_use] pub const fn is_root(&self) -> bool => "Whether this is the environment root." { matches!(self.0.as_bytes(), [] | [b'/']) }
        pub fn segments(&self) -> impl Iterator<Item = &str> => "Segments, outermost first." { self.0.split('/').filter(|s| !s.is_empty()) }
        #[must_use] pub fn depth(&self) -> usize => "Number of segments." { self.segments().count() }
        #[must_use] pub fn name(&self) -> &str => "Last segment; empty for root." { self.0.rsplit('/').next().unwrap_or_default() }
        #[must_use] pub fn extension(&self) -> Option<&str> => "Extension of [`Self::name`], without the dot." {
            let (stem, ext) = self.name().rsplit_once('.')?;
            (!stem.is_empty() && !ext.is_empty()).then_some(ext)
        }
        #[must_use] pub fn parent(&self) -> Option<Self> => "Containing directory; `None` for root." {
            if self.is_root() { return None; }
            Some(self.0.rsplit_once('/').map_or_else(Self::root, |(p, _)| Self(choose! { p.is_empty() => "/".into(); p.to_owned() })))
        }
        #[must_use] pub fn ancestors(&self) -> Vec<Self> => "Ancestors from root down to parent." {
            let (mut out, mut cur) = (Vec::new(), self.parent());
            while let Some(p) = cur { cur = p.parent(); out.push(p); }
            out.reverse();
            out
        }
        /// `relative` resolved under this path.
        /// # Errors
        /// See [`WorkspacePath::parse`].
        pub fn join(&self, relative: &str) -> Result<Self, PathError> {
            if relative.starts_with('/') { return Err(PathError::Absolute); }
            if self.is_host() { return Self::host(&fmt! { "{}/{relative}", self.0.trim_end_matches('/') }); }
            if self.is_root() { return Self::parse(relative); }
            Self::parse(&fmt! { "{}/{relative}", self.0 })
        }
        #[must_use] pub fn is_within(&self, ancestor: &Self) -> bool => "Whether `ancestor` is or contains `self`." { self.strip_ancestor(ancestor).is_some() }
        #[must_use] pub fn strip_ancestor(&self, ancestor: &Self) -> Option<&str> => "This path relative to `ancestor`." {
            if self.is_host() != ancestor.is_host() { return None; }
            if ancestor.is_root() { return Some(self.as_str().trim_start_matches('/')); }
            if self.0 == ancestor.0 { return Some(""); }
            self.0.strip_prefix(ancestor.as_str()).and_then(|r| r.strip_prefix('/'))
        }
    }
}

impl fmt::Display for WorkspacePath {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.0)
    }
}

methods! {
    #[must_use] pub fn absolute_location(root: &str, path: &WorkspacePath) -> String => "Absolute location of `path` on the environment's filesystem." {
        if path.is_host() { return path.to_string(); }
        let root = root.trim_end_matches('/');
        if path.is_root() { return choose! { root.is_empty() => "/".to_owned(); root.to_owned() }; }
        fmt! { "{root}/{path}" }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{eqs, for_cases};

    #[test]
    fn normalization_security_and_navigation() {
        use PathError as E;
        let wp = |s: &str| WorkspacePath::parse(s).unwrap();
        for_cases! { (raw, exp) in { ("./", ""); ("./src//main.rs", "src/main.rs"); ("src/./util/mod.rs", "src/util/mod.rs"); ("a\\b", "a\\b"); (".gitignore", ".gitignore"); ("....", "...."); } {
            assert_eq!(wp(raw).as_str(), exp);
        }}
        let long = "a".repeat(MAX_PATH_BYTES + 1);
        for_cases! { (raw, err) in { ("..", E::Traversal); ("a/../b", E::Traversal); ("/etc/passwd", E::Absolute); ("//share", E::Absolute); ("a\0b", E::ControlCharacter); ("\u{7f}", E::ControlCharacter); (&long, E::TooLong); } {
            assert_eq!(WorkspacePath::parse(raw), Err(err), "{raw:?}");
        }}
        let (path, src, sib) = (wp("src/util/mod.rs"), wp("src"), wp("srcx/a"));
        let ancestors = path.ancestors();
        eqs! {
            WorkspacePath::parse_file("./") => Err(E::Root);
            (path.name(), path.extension(), path.depth()) => ("mod.rs", Some("rs"), 3);
            path.parent().unwrap().as_str() => "src/util";
            ancestors.iter().map(WorkspacePath::as_str).collect::<Vec<_>>() => ["", "src", "src/util"];
            (wp(".gitignore").extension(), wp("a.tar.gz").extension()) => (None, Some("gz"));
            src.join("lib.rs").unwrap().as_str() => "src/lib.rs"; src.join("../x") => Err(E::Traversal);
            (path.is_within(&src), sib.is_within(&src)) => (true, false);
            (path.strip_ancestor(&src), path.strip_ancestor(&path), sib.strip_ancestor(&src)) => (Some("util/mod.rs"), Some(""), None);
            (absolute_location("/ws/", &path).as_str(), absolute_location("/", &WorkspacePath::root()).as_str()) => ("/ws/src/util/mod.rs", "/");
        }
    }
}
