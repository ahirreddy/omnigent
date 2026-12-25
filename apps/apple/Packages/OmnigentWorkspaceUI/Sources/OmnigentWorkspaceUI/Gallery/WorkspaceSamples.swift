import Foundation
public import OmnigentCoreFFI

/// Sample workspace content for previews, the gallery, and tests.
public enum WorkspaceSamples {
  /// Sample environment root path.
  public static let root = "/workspace/fixture"
  private static let modified = Date(timeIntervalSince1970: 1_793_502_799)

  private static func dir(_ path: String) -> WorkspaceEntry {
    WorkspaceEntry(path: path, kind: .directory, modifiedAt: modified)
  }

  private static func file(_ path: String, _ size: UInt64) -> WorkspaceEntry {
    WorkspaceEntry(path: path, kind: .file, size: size, modifiedAt: modified)
  }

  /// Directory listings by workspace-relative path.
  public static let directories: [String: [WorkspaceEntry]] = [
    "": [
      dir(".git"), dir("assets"), dir("docs"), dir("src"),
      file(".gitignore", 16), file("build.log", 512), file("README.md", 151),
    ],
    ".git": [],
    "assets": [file("assets/logo.png", 165)],
    "docs": [file("docs/caf\u{e9} notes.md", 73)],
    "src": [
      dir("src/util"), file("src/generated.rs", 1_900_000), file("src/lib.rs", 1_204),
      file("src/main.rs", 129), file("src/new_file.rs", 38),
    ],
    "src/util": [file("src/util/mod.rs", 64)],
  ]

  /// Sample `src/main.rs` source text.
  public static let mainText = """
    fn main() {
        // Fixture needle: entry point.
        println!("fixture needle says hi");
    }

    // Modified during fixture recording.

    """

  /// Sample `src/main.rs` workspace file.
  public static let mainFile = WorkspaceFile(
    path: "src/main.rs", byteCount: 129,
    preview: .text(TextPreview(text: mainText, lineCount: 6, language: .rust)))

  /// Sample `src/lib.rs` source text.
  public static let libText = """
    //! Fixture library: a few helpers the agent edited.

    use std::collections::BTreeMap;

    /// A greeting for `name`.
    pub fn greet(name: &str) -> String {
        format!("Hello, {name}! The fixture needle is here.")
    }

    /// Counts words, case-insensitively.
    pub fn word_counts(text: &str) -> BTreeMap<String, usize> {
        let mut counts = BTreeMap::new();
        for word in text.split_whitespace() {
            *counts.entry(word.to_lowercase()).or_insert(0) += 1;
        }
        counts
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn greets_by_name() {
            assert_eq!(greet("Ada"), "Hello, Ada! The fixture needle is here.");
        }
    }

    """

  /// Sample `src/lib.rs` workspace file.
  public static let libFile = WorkspaceFile(
    path: "src/lib.rs", byteCount: 1_204,
    preview: .text(TextPreview(text: libText, lineCount: 28, language: .rust)))

  /// Sample `README.md` workspace file.
  public static let readmeFile = WorkspaceFile(
    path: "README.md", byteCount: 151,
    preview: .text(
      TextPreview(
        text: """
          # Fixture workspace

          A small repository recorded for the native client's tests.

          > The fixture needle appears in several files.

          """, lineCount: 5, language: .markdown)))

  /// Base64-encoded 8x8 sample PNG.
  public static let logoBase64 =
    "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAbElEQVR4nA3JQQEAMAgDMZSgpEqqhOepQAlKqmjLN1VFFypcTLHF"
    + "FSmqmm7UuJlmm2vSP0QLCYsRK05EP0wbGZsxa87EP4YeNHiYYYcbMj+WXrR4mWWXW7I/jj50+JhjjztyP0IHBYcJGy4kPLAsVIEx"
    + "yOP/AAAAAElFTkSuQmCC"

  /// Sample PNG workspace file.
  public static let logoFile = WorkspaceFile(
    path: "assets/logo.png", byteCount: 165,
    preview: .image(format: .png, data: Data(base64Encoded: logoBase64) ?? Data()))

  /// Sample clipped generated source file.
  public static let generatedFile = WorkspaceFile(
    path: "src/generated.rs", byteCount: 1_900_000,
    preview: .text(
      TextPreview(
        text: (1...400).map { "pub const VALUE_\($0): u32 = \($0 * 7);\n" }.joined(),
        lineCount: 400, language: .rust, clipped: true)))

  /// Sample binary file.
  public static let binaryFile = WorkspaceFile(
    path: "build.log", byteCount: 512, preview: .binary(reason: .nulBytes))

  /// Sample files keyed by path.
  public static let files: [String: WorkspaceFile] = Dictionary(
    uniqueKeysWithValues: [mainFile, libFile, readmeFile, logoFile, generatedFile, binaryFile].map {
      ($0.path, $0)
    })

  private static func searchFile(_ path: String, _ rows: [(UInt64, UInt64, String, Int, Int)])
    -> ContentSearchFile
  {
    ContentSearchFile(
      path: path,
      matches: rows.map {
        ContentMatch(
          path: path, line: $0.0, column: $0.1, text: $0.2, match: TextRange(start: $0.3, end: $0.4)
        )
      })
  }

  /// Sample grouped content search result for `"fixture needle"`.
  public static let searchResult = ContentSearchResult(files: [
    searchFile(
      "README.md",
      [
        (3, 1, "Fixture Needle: a small repository recorded for tests.", 0, 14),
        (5, 7, "> The fixture needle appears in several files.", 6, 20),
      ]),
    searchFile(
      "docs/caf\u{e9} notes.md",
      [
        (2, 10, "Caf\u{e9} au fixture needle, with notes.", 8, 22),
        (4, 4, "\u{1F600} fixture needle again.", 3, 17),
      ]),
    searchFile(
      "src/lib.rs", [(7, 33, "    format!(\"Hello, {name}! The fixture needle is here.\")", 32, 46)]
    ),
    searchFile(
      "src/main.rs",
      [
        (2, 8, "    // Fixture needle: entry point.", 7, 21),
        (3, 15, "    println!(\"fixture needle says hi\");", 14, 28),
      ]),
  ])

  /// Sample changed-files list.
  public static let changes = ChangesList(
    files: [
      ChangedFile(path: "src/new_file.rs", status: .created, linesAdded: 2),
      ChangedFile(path: "src/main.rs", status: .modified, linesAdded: 2, linesRemoved: 0),
      ChangedFile(path: "src/lib.rs", status: .modified, linesAdded: 6, linesRemoved: 4),
      ChangedFile(path: "src/util/mod.rs", status: .deleted, linesAdded: 0, linesRemoved: 3),
    ],
    totals: ChangeTotals(created: 1, modified: 2, deleted: 1, linesAdded: 10, linesRemoved: 7))

  /// Sample diff for `src/main.rs`.
  public static let mainDiff = SampleDiffs.diff(
    path: "src/main.rs",
    hunks: [
      SampleDiffs.Hunk(
        old: 2, new: 2,
        lines: [
          .context("    // Fixture needle: entry point."),
          .context("    println!(\"fixture needle says hi\");"), .context("}"), .added(""),
          .added("// Modified during fixture recording."),
        ])
    ])

  /// Multi-hunk sample diff for `src/lib.rs`.
  public static let libDiff = SampleDiffs.diff(
    path: "src/lib.rs",
    hunks: [
      SampleDiffs.Hunk(
        old: 1, new: 1,
        lines: [
          .removed("//! Fixture library."),
          .added("//! Fixture library: a few helpers the agent edited."), .context(""),
          .context("use std::collections::BTreeMap;"),
        ]),
      SampleDiffs.Hunk(
        old: 6, new: 6, section: "pub fn greet(name: &str) -> String {",
        lines: [
          .context("pub fn greet(name: &str) -> String {"),
          .removed("    format!(\"Hello, {}!\", name)"),
          .added("    format!(\"Hello, {name}! The fixture needle is here.\")"), .context("}"),
        ]),
      SampleDiffs.Hunk(
        old: 10, new: 10,
        lines: [
          .removed("/// Counts words."), .added("/// Counts words, case-insensitively."),
          .context("pub fn word_counts(text: &str) -> BTreeMap<String, usize> {"),
          .context("    let mut counts = BTreeMap::new();"),
          .context("    for word in text.split_whitespace() {"),
          .removed("        *counts.entry(word.to_owned()).or_insert(0) += 1;"),
          .added("        *counts.entry(word.to_lowercase()).or_insert(0) += 1;"),
          .added("    }"), .added("    counts"), .context("}"),
        ]),
    ])

  /// Sample diff for an added file.
  public static let addedDiff = SampleDiffs.diff(
    path: "src/new_file.rs", change: .added,
    hunks: [
      SampleDiffs.Hunk(
        old: 0, new: 1,
        lines: [.added("// New during fixture recording."), .added("pub fn x() {}")])
    ])

  /// Sample diff for a deleted file.
  public static let deletedDiff = SampleDiffs.diff(
    path: "src/util/mod.rs", change: .deleted,
    hunks: [
      SampleDiffs.Hunk(
        old: 1, new: 0,
        lines: [.removed("pub mod util {"), .removed("    pub fn noop() {}"), .removed("}")])
    ])

  /// Sample too-large diff placeholder.
  public static let tooLargeDiff = FileDiff(
    oldPath: "src/generated.rs", newPath: "src/generated.rs", change: .modified, hunks: [],
    splitRows: [], added: 0, removed: 0, tooLarge: true)

  /// Sample diffs keyed by path.
  public static let diffs: [String: FileDiff] = Dictionary(
    uniqueKeysWithValues: [mainDiff, libDiff, addedDiff, deletedDiff].map { ($0.path, $0) })

  /// Returns a content search model pre-populated with `"fixture needle"` results.
  public static func searchedModel() -> ContentSearchModel {
    let model = ContentSearchModel(source: SampleWorkspaceDataSource())
    model.query.query = "fixture needle"
    model.restore(searchResult)
    return model
  }
}

enum SampleDiffs {
  enum Line {
    case context(String)
    case added(String)
    case removed(String)
  }

  struct Hunk {
    var old: UInt64
    var new: UInt64
    var section = ""
    var lines: [Line]
  }

  static func diff(path: String, change: FileChangeKind = .modified, hunks: [Hunk]) -> FileDiff {
    var built: [DiffHunk] = []
    var rows: [SplitRow] = []
    var added: UInt64 = 0
    var removed: UInt64 = 0
    for (index, hunk) in hunks.enumerated() {
      var (old, new) = (max(hunk.old, 1), max(hunk.new, 1))
      let lines: [DiffLine] = hunk.lines.map { line in
        switch line {
        case .context(let text):
          defer {
            old += 1
            new += 1
          }
          return DiffLine(kind: .context, oldNumber: old, newNumber: new, text: text)
        case .added(let text):
          defer {
            new += 1
            added += 1
          }
          return DiffLine(kind: .added, oldNumber: nil, newNumber: new, text: text)
        case .removed(let text):
          defer {
            old += 1
            removed += 1
          }
          return DiffLine(kind: .removed, oldNumber: old, newNumber: nil, text: text)
        }
      }
      let title = header(hunk, lines: lines)
      built.append(DiffHunk(header: title, lines: lines))
      rows.append(.hunk(index: UInt64(index), header: title))
      rows += pair(lines)
    }
    return FileDiff(
      oldPath: change == .added ? nil : path, newPath: change == .deleted ? nil : path,
      change: change, hunks: built, splitRows: rows, added: added, removed: removed)
  }

  private static func header(_ hunk: Hunk, lines: [DiffLine]) -> String {
    let range = { (start: UInt64, count: Int) in count == 1 ? "\(start)" : "\(start),\(count)" }
    let oldCount = lines.count { $0.kind != .added }
    let newCount = lines.count { $0.kind != .removed }
    return
      "@@ -\(range(hunk.old, oldCount)) +\(range(hunk.new, newCount)) @@"
      + (hunk.section.isEmpty ? "" : " \(hunk.section)")
  }

  private static func pair(_ lines: [DiffLine]) -> [SplitRow] {
    var rows: [SplitRow] = []
    var removed: [DiffLine] = []
    var added: [DiffLine] = []
    func flush() {
      for index in 0..<max(removed.count, added.count) {
        let left = index < removed.count ? removed[index] : nil
        let right = index < added.count ? added[index] : nil
        let spans = left.flatMap { left in right.map { changedSpans(left.text, $0.text) } }
        rows.append(
          .line(
            left: left.map { cell($0, number: $0.oldNumber, changed: spans?.0) },
            right: right.map { cell($0, number: $0.newNumber, changed: spans?.1) }))
      }
      removed = []
      added = []
    }
    for line in lines {
      switch line.kind {
      case .removed:
        if !added.isEmpty { flush() }
        removed.append(line)
      case .added: added.append(line)
      case .context:
        flush()
        rows.append(
          .line(
            left: cell(line, number: line.oldNumber, changed: nil),
            right: cell(line, number: line.newNumber, changed: nil)))
      }
    }
    flush()
    return rows
  }

  private static func cell(_ line: DiffLine, number: UInt64?, changed: TextRange?) -> SplitCell {
    SplitCell(kind: line.kind, number: number ?? 0, text: line.text, changed: changed)
  }

  private static func changedSpans(_ old: String, _ new: String) -> (TextRange, TextRange) {
    let (oldBytes, newBytes) = (Array(old.utf8), Array(new.utf8))
    let limit = min(oldBytes.count, newBytes.count)
    var prefix = 0
    while prefix < limit, oldBytes[prefix] == newBytes[prefix] { prefix += 1 }
    var suffix = 0
    while suffix < limit - prefix,
      oldBytes[oldBytes.count - 1 - suffix] == newBytes[newBytes.count - 1 - suffix]
    {
      suffix += 1
    }
    return (
      TextRange(start: prefix, end: oldBytes.count - suffix),
      TextRange(start: prefix, end: newBytes.count - suffix)
    )
  }
}

// swiftlint:disable async_without_await

/// In-memory `WorkspaceDataSource` backed by `WorkspaceSamples`.
public final class SampleWorkspaceDataSource: WorkspaceDataSource {
  /// Maximum entries returned per directory page.
  public var pageSize: Int
  /// Injected failures keyed by path or operation marker.
  public var failures: [String: WorkspaceFailure]
  /// Injected failure returned for content searches.
  public var searchFailure: WorkspaceFailure?
  /// Recorded request log entries.
  public private(set) var requests: [String] = []
  /// Saved file overrides keyed by path.
  public var savedTexts: [String: String] = [:]
  /// Stored review comments in creation order.
  public var comments: [SampleComment] = []
  private var nextCommentID = 0

  /// Creates an in-memory sample data source.
  public init(pageSize: Int = 1_000, failures: [String: WorkspaceFailure] = [:]) {
    self.pageSize = max(pageSize, 1)
    self.failures = failures
  }

  /// Lists a page of sample directory entries.
  public func listDirectory(_ path: String, after cursor: String?) async throws(WorkspaceFailure)
    -> DirectoryPage
  {
    requests.append("list \(path)\(cursor.map { " after \($0)" } ?? "")")
    if let failure = failures[path] { throw failure }
    guard let entries = WorkspaceSamples.directories[path] else {
      throw WorkspaceFailure(.notFound, message: "Path '\(path)' not found")
    }
    let start =
      cursor.flatMap { value in entries.firstIndex { $0.path == value } }.map { $0 + 1 } ?? 0
    let end = min(start + pageSize, entries.count)
    let page = Array(entries[start..<end])
    return DirectoryPage(
      directory: path, entries: page, nextCursor: end < entries.count ? page.last?.path : nil)
  }

  /// Reads a sample or previously saved file.
  public func readFile(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFile {
    requests.append("read \(path)")
    if let failure = failures[path] { throw failure }
    if let saved = savedTexts[path] {
      return WorkspaceFile(
        path: path, byteCount: UInt64(saved.utf8.count),
        preview: .text(TextPreview(text: saved, lineCount: UInt64(saved.count { $0 == "\n" }))))
    }
    if let file = WorkspaceSamples.files[path] { return file }
    let text = "// \(path)\n"
    return WorkspaceFile(
      path: path, byteCount: UInt64(text.utf8.count),
      preview: .text(TextPreview(text: text, lineCount: 1)))
  }

  /// Searches sample file paths matching `query`.
  public func searchPaths(_ query: String, under folder: String, include: String, exclude: String)
    async throws(WorkspaceFailure) -> PathSearchResult
  {
    requests.append("search-paths \(query)")
    let needle = query.lowercased()
    let excluded = exclude.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    let entries = WorkspaceSamples.directories.values.joined().filter { entry in
      (folder.isEmpty || entry.path.hasPrefix(folder + "/")) && !entry.kind.isDirectory
        && entry.path.lowercased().contains(needle)
        && !excluded.contains { !$0.isEmpty && entry.path.hasPrefix($0) }
    }
    return PathSearchResult(entries: entries.sorted { $0.path < $1.path })
  }

  /// Searches sample content for `"fixture needle"`.
  public func searchContent(_ query: ContentSearchQuery) async throws(WorkspaceFailure)
    -> ContentSearchResult
  {
    requests.append("search-content \(query.query)")
    if let searchFailure { throw searchFailure }
    return query.query.lowercased().contains("fixture needle")
      ? WorkspaceSamples.searchResult : ContentSearchResult(files: [])
  }

  /// Returns sample changed files.
  public func changes() async throws(WorkspaceFailure) -> ChangesList {
    requests.append("changes")
    if let failure = failures["#changes"] { throw failure }
    return WorkspaceSamples.changes
  }

  /// Returns the sample diff for `path`.
  public func diff(_ path: String) async throws(WorkspaceFailure) -> FileDiff {
    requests.append("diff \(path)")
    if let failure = failures[path] { throw failure }
    guard let diff = WorkspaceSamples.diffs[path] else {
      throw WorkspaceFailure(.notChanged, message: "This file has no changes in this session.")
    }
    return diff
  }

  /// Saves text in memory, checking `base` for conflicts.
  public func save(_ path: String, text: String, base: String?) async throws(WorkspaceFailure)
    -> FileSaveResult
  {
    requests.append("save \(path)")
    if let failure = failures["#save"] { throw failure }
    let current: String? =
      if case .text(let preview) = try await readFile(path).preview { preview.text } else { nil }
    if let base, current != base, current != text { return .conflict(latest: current) }
    savedTexts[path] = text
    return .saved
  }

  /// Returns stored comments for `path`.
  public func comments(on path: String, text: String) async throws(WorkspaceFailure)
    -> [FileCommentLine]
  {
    comments.filter { $0.path == path }.map(\.comment)
      .sorted { ($0.line ?? .max, $0.id) < ($1.line ?? .max, $1.id) }
  }

  /// Adds an in-memory review comment on `span`.
  public func addComment(_ body: String, on span: FileTextSpan) async throws(WorkspaceFailure) {
    requests.append("comment \(span.reference)")
    if let failure = failures["#comment"] { throw failure }
    nextCommentID += 1
    var comment = FileCommentLine(
      id: "c\(nextCommentID)", line: span.firstLine, body: body, anchor: span.text)
    if span.start < span.end { comment.sourceRange = span.start..<span.end }
    comments.append(SampleComment(comment: comment, path: span.path))
  }

  // swiftlint:disable discouraged_optional_boolean
  /// Updates an in-memory review comment.
  public func updateComment(_ id: String, body: String?, open: Bool?)
    async throws(WorkspaceFailure)
  {
    requests.append("update-comment \(id)")
    if let failure = failures["#comment"] { throw failure }
    guard let index = comments.firstIndex(where: { $0.comment.id == id }) else {
      throw WorkspaceFailure(.notFound, message: "Comment not found")
    }
    if let body { comments[index].comment.body = body }
    if let open { comments[index].comment.isOpen = open }
  }
  // swiftlint:enable discouraged_optional_boolean

  /// Deletes an in-memory review comment.
  public func deleteComment(_ id: String) async throws(WorkspaceFailure) {
    requests.append("delete-comment \(id)")
    if let failure = failures["#comment"] { throw failure }
    comments.removeAll { $0.comment.id == id }
  }

  /// Marks matching in-memory comments as sent.
  public func sendCommentsToAgent(_ ids: [String]) async throws(WorkspaceFailure) {
    requests.append("send-comments \(ids.joined(separator: ","))")
    if let failure = failures["#send"] { throw failure }
    for index in comments.indices where ids.contains(comments[index].comment.id) {
      comments[index].comment.isOpen = false
    }
  }

  /// Resolves `path` beneath `WorkspaceSamples.root`.
  public func absoluteLocation(of path: String) -> String? {
    path.isEmpty ? WorkspaceSamples.root : "\(WorkspaceSamples.root)/\(path)"
  }
}

/// Review comment paired with its workspace path in `SampleWorkspaceDataSource`.
public struct SampleComment: Hashable, Sendable {
  /// Review comment entry.
  public var comment: FileCommentLine
  /// Workspace-relative file path.
  public var path: String

  /// Creates a sample comment record.
  public init(comment: FileCommentLine, path: String) {
    self.comment = comment
    self.path = path
  }
}

// swiftlint:enable async_without_await
