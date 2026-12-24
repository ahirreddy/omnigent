//! Validated paths for workspace resources and explicit owner-directed host browsing.
//!
//! Every path the workspace API sends is a [`WorkspacePath`]. Parsing normalizes the input the
//! way the runner does (`os.path.normpath` in `environment_filesystem._validate_path`) and then
//! rejects what the server would refuse, before any request:
//!
//! - an absolute path (a leading `/`). Only the explicit host-browsing constructor accepts it;
//! - any `..` segment, wherever it appears. The server's route layer rejects these even when they
//!   would resolve inside the root (`_runner_path_segment`), so `a/../b` is refused too;
//! - NUL and other control characters, which no workspace file name the server serves contains;
//! - paths longer than [`MAX_PATH_BYTES`].
//!
//! `.` segments, empty segments (`a//b`) and a trailing slash are dropped. The empty path is the
//! environment root.

use std::fmt;

/// The longest path accepted, in UTF-8 bytes.
pub const MAX_PATH_BYTES: usize = 4096;

/// Why a path cannot be sent.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum PathError {
    /// The path starts with `/`.
    #[error("Use a path inside the workspace, not an absolute path.")]
    Absolute,
    /// An owner-directed browse location was relative.
    #[error("Choose an absolute host path.")]
    HostExpected,
    /// The path has a `..` segment.
    #[error("Paths cannot contain `..`.")]
    Traversal,
    /// The path contains NUL or another control character.
    #[error("The path contains a control character.")]
    ControlCharacter,
    /// The path is longer than [`MAX_PATH_BYTES`].
    #[error("The path is too long.")]
    TooLong,
    /// The root was given where a file or directory below it is required.
    #[error("Choose a file inside the workspace.")]
    Root,
}

/// A normalized workspace-relative path, or an explicitly selected host path with a leading slash.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
pub struct WorkspacePath(String);

#[cfg(feature = "uniffi")]
uniffi::custom_newtype!(WorkspacePath, String);

impl WorkspacePath {
    /// The environment root.
    #[must_use]
    pub const fn root() -> Self {
        Self(String::new())
    }

    /// An absolute filesystem location selected by the viewer. The session server verifies owner access and reach.
    ///
    /// # Errors
    /// Returns [`PathError`] for a relative location, traversal or malformed path.
    pub fn host(raw: &str) -> Result<Self, PathError> {
        let relative = raw.strip_prefix('/').ok_or(PathError::HostExpected)?;
        if raw.len() > MAX_PATH_BYTES {
            return Err(PathError::TooLong);
        }
        let path = Self::parse(relative)?;
        Ok(Self(format!("/{path}")))
    }

    /// Whether this path explicitly addresses the session host.
    #[must_use]
    pub fn is_host(&self) -> bool {
        self.as_str().starts_with('/')
    }

    /// Parses and normalizes `raw`.
    ///
    /// # Errors
    ///
    /// See [`PathError`].
    pub fn parse(raw: &str) -> Result<Self, PathError> {
        if raw.len() > MAX_PATH_BYTES {
            return Err(PathError::TooLong);
        }
        if raw.chars().any(char::is_control) {
            return Err(PathError::ControlCharacter);
        }
        if raw.starts_with('/') {
            return Err(PathError::Absolute);
        }
        let mut segments = Vec::new();
        for segment in raw.split('/') {
            match segment {
                "" | "." => {}
                ".." => return Err(PathError::Traversal),
                other => segments.push(other),
            }
        }
        Ok(Self(segments.join("/")))
    }

    /// Parses `raw` and requires a path below the root.
    ///
    /// # Errors
    ///
    /// See [`WorkspacePath::parse`]; [`PathError::Root`] for the root itself.
    pub fn parse_file(raw: &str) -> Result<Self, PathError> {
        let path = Self::parse(raw)?;
        if path.is_root() {
            return Err(PathError::Root);
        }
        Ok(path)
    }

    /// The normalized display path. Only a host location starts with a slash.
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }

    /// Whether this is the environment root.
    #[must_use]
    pub const fn is_root(&self) -> bool {
        matches!(self.0.as_bytes(), [] | [b'/'])
    }

    /// The segments, outermost first. The root has none.
    pub fn segments(&self) -> impl Iterator<Item = &str> {
        self.0.split('/').filter(|segment| !segment.is_empty())
    }

    /// The number of segments.
    #[must_use]
    pub fn depth(&self) -> usize {
        self.segments().count()
    }

    /// The last segment; empty for the root.
    #[must_use]
    pub fn name(&self) -> &str {
        self.0.rsplit('/').next().unwrap_or_default()
    }

    /// The extension of [`WorkspacePath::name`], without the dot. A leading dot (`.gitignore`)
    /// is part of the name, not an extension.
    #[must_use]
    pub fn extension(&self) -> Option<&str> {
        let name = self.name();
        let (stem, extension) = name.rsplit_once('.')?;
        (!stem.is_empty() && !extension.is_empty()).then_some(extension)
    }

    /// The containing directory; `None` for the root.
    #[must_use]
    pub fn parent(&self) -> Option<Self> {
        if self.is_root() {
            return None;
        }
        Some(
            self.0
                .rsplit_once('/')
                .map_or_else(Self::root, |(parent, _)| {
                    Self(if parent.is_empty() {
                        "/".into()
                    } else {
                        parent.to_owned()
                    })
                }),
        )
    }

    /// Every ancestor from the root down to the parent, outermost first.
    #[must_use]
    pub fn ancestors(&self) -> Vec<Self> {
        let mut ancestors = Vec::new();
        let mut current = self.parent();
        while let Some(path) = current {
            current = path.parent();
            ancestors.push(path);
        }
        ancestors.reverse();
        ancestors
    }

    /// `relative` resolved under this path.
    ///
    /// # Errors
    ///
    /// See [`WorkspacePath::parse`]; the joined path is checked as a whole.
    pub fn join(&self, relative: &str) -> Result<Self, PathError> {
        if relative.starts_with('/') {
            return Err(PathError::Absolute);
        }
        if self.is_host() {
            return Self::host(&format!("{}/{relative}", self.0.trim_end_matches('/')));
        }
        if self.is_root() {
            return Self::parse(relative);
        }
        Self::parse(&format!("{}/{relative}", self.0))
    }

    /// Whether `ancestor` is this path or contains it. Every path is under the root.
    #[must_use]
    pub fn is_within(&self, ancestor: &Self) -> bool {
        self.strip_ancestor(ancestor).is_some()
    }

    /// This path relative to `ancestor`, when it is within it.
    #[must_use]
    pub fn strip_ancestor(&self, ancestor: &Self) -> Option<&str> {
        if self.is_host() != ancestor.is_host() {
            return None;
        }
        if ancestor.is_root() {
            return Some(self.as_str().trim_start_matches('/'));
        }
        if self.0 == ancestor.0 {
            return Some("");
        }
        self.0
            .strip_prefix(ancestor.as_str())
            .and_then(|rest| rest.strip_prefix('/'))
    }
}

impl fmt::Display for WorkspacePath {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.0)
    }
}

/// The absolute location of `path` on the environment's own filesystem.
///
/// For "Reveal in Finder" or "Copy absolute path". `root` is the environment root the server reports (for example
/// `metadata.root`); it is only meaningful on the machine that runs the environment.
#[must_use]
pub fn absolute_location(root: &str, path: &WorkspacePath) -> String {
    if path.is_host() {
        return path.to_string();
    }
    let root = root.trim_end_matches('/');
    if path.is_root() {
        return if root.is_empty() {
            "/".to_owned()
        } else {
            root.to_owned()
        };
    }
    format!("{root}/{path}")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalization_security_and_navigation() {
        use PathError as E;
        let wp = |s: &str| WorkspacePath::parse(s).unwrap();
        for (raw, exp) in [
            ("./", ""),
            ("./src//main.rs", "src/main.rs"),
            ("src/./util/mod.rs", "src/util/mod.rs"),
            ("a\\b", "a\\b"),
            (".gitignore", ".gitignore"),
            ("....", "...."),
        ] {
            assert_eq!(wp(raw).as_str(), exp);
        }
        let long = "a".repeat(MAX_PATH_BYTES + 1);
        for (raw, err) in [
            ("..", E::Traversal),
            ("a/../b", E::Traversal),
            ("/etc/passwd", E::Absolute),
            ("//share", E::Absolute),
            ("a\0b", E::ControlCharacter),
            ("\u{7f}", E::ControlCharacter),
            (&long, E::TooLong),
        ] {
            assert_eq!(WorkspacePath::parse(raw), Err(err), "{raw:?}");
        }
        assert_eq!(WorkspacePath::parse_file("./"), Err(E::Root));

        let path = wp("src/util/mod.rs");
        assert_eq!(
            (path.name(), path.extension(), path.depth()),
            ("mod.rs", Some("rs"), 3)
        );
        assert_eq!(path.parent().unwrap().as_str(), "src/util");
        let ancestors = path.ancestors();
        let anc: Vec<_> = ancestors.iter().map(WorkspacePath::as_str).collect();
        assert_eq!(anc, ["", "src", "src/util"]);
        assert_eq!(wp(".gitignore").extension(), None);
        assert_eq!(wp("a.tar.gz").extension(), Some("gz"));

        let (src, sib) = (wp("src"), wp("srcx/a"));
        assert_eq!(src.join("lib.rs").unwrap().as_str(), "src/lib.rs");
        assert_eq!(src.join("../x"), Err(E::Traversal));
        assert!(path.is_within(&src) && !sib.is_within(&src));
        assert_eq!(path.strip_ancestor(&src), Some("util/mod.rs"));
        assert_eq!(
            (path.strip_ancestor(&path), sib.strip_ancestor(&src)),
            (Some(""), None)
        );
        assert_eq!(absolute_location("/ws/", &path), "/ws/src/util/mod.rs");
        assert_eq!(absolute_location("/", &WorkspacePath::root()), "/");
    }
}
