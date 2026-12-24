public import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

// MARK: - Text, Preview & Search Content

/// A syntax-highlighting hint (`workspace::SyntaxLanguage`), detected by the core from the file
/// name.
public typealias SyntaxLanguage = OmnigentCoreFFI.SyntaxLanguage

nonisolated extension SyntaxLanguage {
  /// Backward-compatible alias for ``SyntaxLanguage/cSharp``.
  public static var csharp: Self { .cSharp }
  /// Backward-compatible alias for ``SyntaxLanguage/javaScript``.
  public static var javascript: Self { .javaScript }
  /// Backward-compatible alias for ``SyntaxLanguage/typeScript``.
  public static var typescript: Self { .typeScript }

  /// Canonical lowercase name used by Markdown fence lookup.
  public var rawValue: String {
    switch self {
    case .bash: "bash"
    case .c: "c"
    case .cpp: "cpp"
    case .cSharp: "csharp"
    case .css: "css"
    case .dockerfile: "dockerfile"
    case .go: "go"
    case .html: "html"
    case .java: "java"
    case .javaScript: "javascript"
    case .json: "json"
    case .kotlin: "kotlin"
    case .makefile: "makefile"
    case .markdown: "markdown"
    case .objectiveC: "objectiveC"
    case .php: "php"
    case .python: "python"
    case .ruby: "ruby"
    case .rust: "rust"
    case .scala: "scala"
    case .sql: "sql"
    case .swift: "swift"
    case .toml: "toml"
    case .typeScript: "typescript"
    case .xml: "xml"
    case .yaml: "yaml"
    }
  }

  /// Looks up a language from its canonical name.
  public init?(rawValue: String) {
    switch rawValue {
    case "bash": self = .bash
    case "c": self = .c
    case "cpp": self = .cpp
    case "csharp": self = .cSharp
    case "css": self = .css
    case "dockerfile": self = .dockerfile
    case "go": self = .go
    case "html": self = .html
    case "java": self = .java
    case "javascript": self = .javaScript
    case "json": self = .json
    case "kotlin": self = .kotlin
    case "makefile": self = .makefile
    case "markdown": self = .markdown
    case "objectiveC": self = .objectiveC
    case "php": self = .php
    case "python": self = .python
    case "ruby": self = .ruby
    case "rust": self = .rust
    case "scala": self = .scala
    case "sql": self = .sql
    case "swift": self = .swift
    case "toml": self = .toml
    case "typescript": self = .typeScript
    case "xml": self = .xml
    case "yaml": self = .yaml
    default: return nil
    }
  }

  /// The name shown in the viewer's header.
  public var displayName: String {
    switch self {
    case .bash: "Shell"
    case .c: "C"
    case .cpp: "C++"
    case .cSharp: "C#"
    case .css: "CSS"
    case .dockerfile: "Dockerfile"
    case .go: "Go"
    case .html: "HTML"
    case .java: "Java"
    case .javaScript: "JavaScript"
    case .json: "JSON"
    case .kotlin: "Kotlin"
    case .makefile: "Makefile"
    case .markdown: "Markdown"
    case .objectiveC: "Objective-C"
    case .php: "PHP"
    case .python: "Python"
    case .ruby: "Ruby"
    case .rust: "Rust"
    case .scala: "Scala"
    case .sql: "SQL"
    case .swift: "Swift"
    case .toml: "TOML"
    case .typeScript: "TypeScript"
    case .xml: "XML"
    case .yaml: "YAML"
    }
  }
}

/// Line terminators found in a text file (`workspace::LineEnding`).
public typealias LineEnding = OmnigentCoreFFI.LineEnding

nonisolated extension LineEnding {
  /// Backward-compatible alias for ``LineEnding/crLf``.
  public static var crlf: Self { .crLf }

  /// Display label shown in the viewer header.
  public var rawValue: String {
    switch self {
    case .lf: "LF"
    case .crLf: "CRLF"
    case .mixed: "Mixed"
    }
  }
}

/// Raster image formats the core recognizes by magic number (`workspace::ImageFormat`).
public typealias ImageFormat = OmnigentCoreFFI.ImageFormat

nonisolated extension ImageFormat {
  /// Display label shown in the viewer header and failure copy.
  public var rawValue: String {
    switch self {
    case .png: "PNG"
    case .jpeg: "JPEG"
    case .gif: "GIF"
    case .webp: "WebP"
    case .bmp: "BMP"
    case .tiff: "TIFF"
    case .heic: "HEIC"
    case .ico: "ICO"
    }
  }
}

/// Why a file is not previewed (`workspace::BinaryReason`).
public typealias BinaryReason = OmnigentCoreFFI.BinaryReason

nonisolated extension BinaryReason {
  /// What the viewer says.
  public var explanation: String {
    switch self {
    case .notText: "This file is not text."
    case .nulBytes: "This file looks binary."
    case .truncatedImage: "This image is larger than the server's preview limit."
    }
  }
}

/// Text ready for the viewer (`workspace::TextPreview`).
public typealias TextPreview = OmnigentCoreFFI.TextPreview

nonisolated extension TextPreview {
  /// A preview without an explicit byte-order-mark flag.
  public init(
    text: String, lineCount: UInt64, lineEnding: LineEnding = .lf,
    language: SyntaxLanguage? = nil, skipHighlighting: Bool = false, clipped: Bool = false,
    serverTruncated: Bool = false
  ) {
    self.init(
      text: text, lineCount: lineCount, lineEnding: lineEnding, hasBom: false,
      language: language, skipHighlighting: skipHighlighting, clipped: clipped,
      serverTruncated: serverTruncated)
  }
}

/// A 3D model format the viewer reads (`workspace::ModelFormat`).
public typealias ModelFormat = OmnigentCoreFFI.ModelFormat

/// What the viewer shows for a file (`workspace::FilePreview`).
nonisolated public enum FilePreview: Hashable, Sendable {
  /// Text.
  case text(TextPreview)
  /// A complete image.
  case image(format: ImageFormat, data: Data)
  /// A PDF as the server returned it; `truncated` when it is cut and cannot open.
  case pdf(data: Data, truncated: Bool)
  /// A 3D model as the server returned it; `truncated` when it is cut and cannot open.
  case model(format: ModelFormat, data: Data, truncated: Bool)
  /// An Excel workbook or Parquet file, read into tables (it has no text to show).
  case spreadsheet(format: SpreadsheetFormat, preview: SpreadsheetPreview)
  /// A video, streamed once asked to play.
  case video
  /// None of these.
  case binary(reason: BinaryReason)
}

/// A file read for the viewer (`workspace::FileContent` plus its preview).
nonisolated public struct WorkspaceFile: Hashable, Sendable, Identifiable {
  /// Environment-relative path.
  public var path: String
  /// Bytes the server returned.
  public var byteCount: UInt64
  /// What to show.
  public var preview: FilePreview
  /// A `.csv` or `.tsv` file's table, whatever its encoding; `nil` when it has no rows.
  public var dataTable: DataTablePreview?

  /// The path.
  public var id: String { path }

  /// A file.
  public init(
    path: String, byteCount: UInt64, preview: FilePreview, dataTable: DataTablePreview? = nil
  ) {
    self.path = path
    self.byteCount = byteCount
    self.preview = preview
    self.dataTable = dataTable
  }
}

/// A half-open offset range (`workspace::TextRange`).
public typealias TextRange = OmnigentCoreFFI.TextRange

nonisolated extension TextRange {
  /// A range from `Int` offsets; negative bounds produce an invalid inverted range.
  public init(start: Int, end: Int) {
    if start < 0 || end < 0 {
      self.init(start: .max, end: 0)
    } else {
      self.init(start: UInt64(start), end: UInt64(end))
    }
  }

  /// The `String` indices of this range read as UTF-16 offsets into `text`, when it fits.
  public func utf16Range(in text: String) -> Range<String.Index>? {
    let view = text.utf16
    guard start <= end, end <= UInt64(view.count),
      let lowerOffset = Int(exactly: start), let upperOffset = Int(exactly: end)
    else { return nil }
    let lower = view.index(view.startIndex, offsetBy: lowerOffset)
    let upper = view.index(view.startIndex, offsetBy: upperOffset)
    guard let low = lower.samePosition(in: text), let high = upper.samePosition(in: text) else {
      return nil
    }
    return low..<high
  }

  /// The `String` indices of this range read as UTF-8 offsets into `text`, when it fits.
  public func utf8Range(in text: String) -> Range<String.Index>? {
    let view = text.utf8
    guard start <= end, end <= UInt64(view.count),
      let lowerOffset = Int(exactly: start), let upperOffset = Int(exactly: end)
    else { return nil }
    let lower = view.index(view.startIndex, offsetBy: lowerOffset)
    let upper = view.index(view.startIndex, offsetBy: upperOffset)
    guard let low = lower.samePosition(in: text), let high = upper.samePosition(in: text) else {
      return nil
    }
    return low..<high
  }
}

/// One matching line (`workspace::ContentMatch`).
public typealias ContentMatch = OmnigentCoreFFI.ContentMatch

nonisolated extension ContentMatch: @retroactive Identifiable {
  /// Path, line and column.
  public var id: String { "\(path):\(line):\(column)" }
}

nonisolated extension ContentMatch {
  /// The match within `text`, in UTF-16 code units.
  public var match: TextRange {
    get { matchUtf16 }
    set { matchUtf16 = newValue }
  }

  /// A match with a UTF-16 offset range.
  public init(path: String, line: UInt64, column: UInt64, text: String, match: TextRange) {
    self.init(
      path: path, line: line, column: column, text: text, matchUtf16: match, matchUtf8: match)
  }
}

/// Matches in one file (`workspace::ContentSearchFile`).
public typealias ContentSearchFile = OmnigentCoreFFI.ContentSearchFile

nonisolated extension ContentSearchFile: @retroactive Identifiable {
  /// The path.
  public var id: String { path }
}

/// A finished content search (`workspace::ContentSearchResult`).
public typealias ContentSearchResult = OmnigentCoreFFI.ContentSearchResult

nonisolated extension ContentSearchResult {
  /// A result with default `warning: nil`.
  public init(files: [ContentSearchFile], truncated: Bool = false) {
    self.init(files: files, truncated: truncated, warning: nil)
  }

  /// A result with default `truncated: false`.
  public init(files: [ContentSearchFile], warning: String?) {
    self.init(files: files, truncated: false, warning: warning)
  }

  /// All matches.
  public var matchCount: Int { files.reduce(into: 0) { $0 += $1.matches.count } }
}

/// The inputs of a content search (`workspace::ContentSearchQuery`).
public typealias ContentSearchQuery = OmnigentCoreFFI.ContentSearchQuery

nonisolated extension ContentSearchQuery {
  /// An empty query.
  public init() {
    self.init(query: "")
  }

  /// Whether there is something to search for.
  public var isSubmittable: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

  /// Whether a file filter is set.
  public var hasFilters: Bool { !include.isEmpty || !exclude.isEmpty }
}

// MARK: - Directory Entries & Changes

// View-state aliases of `omnigent_core::workspace` records. The Rust core decodes, validates
// and orders everything; extensions here add UI convenience properties and sample constructors.

/// What a filesystem entry is (`workspace::EntryKind`).
public typealias WorkspaceEntryKind = OmnigentCoreFFI.WorkspaceEntryKind

nonisolated extension WorkspaceEntryKind {
  /// Whether the entry can be expanded in a tree.
  public var isDirectory: Bool { self == .directory }
}

/// One file or directory (`workspace::WorkspaceEntry`).
public typealias WorkspaceEntry = OmnigentCoreFFI.WorkspaceEntry

nonisolated extension WorkspaceEntry: @retroactive Identifiable {
  /// The path, which is unique within an environment.
  public var id: String { path }
}

nonisolated extension WorkspaceEntry {
  /// An entry deriving its base name from `path` when omitted and storing `modifiedAt` as Unix seconds.
  public init(
    path: String, name: String? = nil, kind: WorkspaceEntryKind, size: UInt64? = nil,
    modifiedAt: Date? = nil
  ) {
    self.init(
      path: path, name: name ?? WorkspacePaths.name(of: path), kind: kind, size: size,
      modifiedAt: modifiedAt.map { Int64($0.timeIntervalSince1970) })
  }
}

/// One page of a directory listing (`workspace::DirectoryPage`).
public typealias DirectoryPage = OmnigentCoreFFI.WorkspaceDirectoryPage

nonisolated extension DirectoryPage {
  /// A final page with no next cursor.
  public init(directory: String, entries: [WorkspaceEntry]) {
    self.init(directory: directory, entries: entries, nextCursor: nil)
  }
}

/// Matches from a file-name search (`workspace::PathSearchResult`).
nonisolated public struct PathSearchResult: Hashable, Sendable {
  /// Matches, environment-relative.
  public var entries: [WorkspaceEntry]
  /// The server stopped before covering the tree, so a missing file may exist.
  public var truncated: Bool

  /// A result.
  public init(entries: [WorkspaceEntry], truncated: Bool = false) {
    self.entries = entries
    self.truncated = truncated
  }
}

/// How a file changed this session (`workspace::ChangeStatus`).
public typealias ChangeStatus = OmnigentCoreFFI.WorkspaceChangeStatus

nonisolated extension ChangeStatus {
  /// The one-letter badge.
  public var badge: String {
    switch self {
    case .created: "A"
    case .modified: "M"
    case .deleted: "D"
    case .unknown: "?"
    }
  }

  /// The spoken and tooltip name.
  public var label: String {
    switch self {
    case .created: "Added"
    case .modified: "Modified"
    case .deleted: "Deleted"
    case .unknown(let raw): raw.isEmpty ? "Changed" : raw.capitalized
    }
  }
}

/// One changed file (`workspace::ChangedFileEntry`).
public typealias ChangedFile = OmnigentCoreFFI.WorkspaceChangedFile

nonisolated extension ChangedFile: @retroactive Identifiable {
  /// The path.
  public var id: String { path }
}

nonisolated extension ChangedFile {
  /// A changed file with optional counts and `Date` timestamp.
  public init(
    path: String, status: ChangeStatus, linesAdded: UInt64? = nil, linesRemoved: UInt64? = nil,
    modifiedAt: Date? = nil
  ) {
    self.init(
      path: path, status: status, size: nil,
      modifiedAt: modifiedAt.map { Int64($0.timeIntervalSince1970) },
      linesAdded: linesAdded, linesRemoved: linesRemoved)
  }
}

/// Summary counts for the changed files (`workspace::ChangeTotals`).
public typealias ChangeTotals = OmnigentCoreFFI.WorkspaceChangeTotals

nonisolated extension ChangeTotals {
  /// Totals with zero defaults for omitted counts.
  public init(
    created: UInt64? = nil, modified: UInt64? = nil, deleted: UInt64? = nil,
    linesAdded: UInt64? = nil, linesRemoved: UInt64? = nil
  ) {
    self.init(
      created: created ?? 0, modified: modified ?? 0, deleted: deleted ?? 0,
      linesAdded: linesAdded ?? 0, linesRemoved: linesRemoved ?? 0)
  }

  /// All files.
  public var files: UInt64 { created + modified + deleted }
}

/// The session's changed files (`workspace::ChangesList`).
public typealias ChangesList = OmnigentCoreFFI.WorkspaceChanges

nonisolated extension ChangesList {
  /// A complete list with `hasMore: false`.
  public init(files: [ChangedFile], totals: ChangeTotals) {
    self.init(files: files, totals: totals, hasMore: false)
  }
}

/// Path text helpers for display only. Validation and normalization belong to the core.
nonisolated public enum WorkspacePaths {
  /// The start of a workspace `@path` being typed at the end of a composer draft.
  public static func mentionStart(in draft: String) -> String.Index? {
    // A UTF-8 scan skips allocating or walking graphemes in plain text and pasted single words.
    guard draft.utf8.lastIndex(of: UInt8(ascii: "@")) != nil,
      let sign = draft.lastIndex(where: { $0 == "@" || $0.isWhitespace }), draft[sign] == "@",
      sign == draft.startIndex || draft[draft.index(before: sign)].isWhitespace
    else { return nil }
    return sign
  }

  /// The last segment of `path`.
  public static func name(of path: String) -> String {
    path.split(separator: "/").last.map(String.init) ?? ""
  }

  /// The directory part of `path`.
  public static func directory(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "" }
    return slash == path.startIndex ? "/" : String(path[..<slash])
  }
}

// MARK: - Markdown Outline & Preview Renderer

/// A Markdown file cut at its headings, for the preview's table of contents (the web's
/// `MarkdownTableOfContents`): each section renders on its own, so a heading can be scrolled to.
nonisolated struct MarkdownOutline: Equatable {
  /// One heading and the text it starts.
  struct Section: Equatable, Identifiable {
    /// Its place in the file.
    let id: Int
    /// The heading as it reads, without its marks; `nil` for the text before the first one.
    let title: String?
    /// 1 for `#`, up to 6.
    let level: Int
    /// The heading line and what follows it, up to the next heading.
    let text: String
  }

  let sections: [Section]

  /// The headings, for the contents list.
  var headings: [Section] { sections.filter { $0.title != nil } }

  /// `markdown` cut before each ATX heading outside code fences. Link reference definitions
  /// go with every section, so links that use them still resolve.
  init(_ markdown: String) {
    let lines = markdown.components(separatedBy: "\n")
    var fence: Substring?
    var starts: [(line: Int, heading: Heading)] = []
    var references: [String] = []
    for (index, line) in lines.enumerated() {
      let trimmed = line.drop { $0 == " " }
      if let open = fence {
        if trimmed.hasPrefix(open) { fence = nil }
        continue
      }
      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
        fence = trimmed.prefix(3)
        continue
      }
      guard line.prefix(while: { $0 == " " }).count < 4 else { continue }
      if let heading = Self.heading(trimmed) {
        starts.append((index, heading))
      } else if Self.isReference(trimmed) {
        references.append(line)
      }
    }
    let suffix = references.isEmpty ? "" : "\n\n" + references.joined(separator: "\n")
    var sections: [Section] = []
    let bounds = starts.map(\.line) + [lines.count]
    if let first = starts.first?.line, first > 0 {
      sections.append(
        Section(
          id: 0, title: nil, level: 0, text: lines[0..<first].joined(separator: "\n") + suffix))
    } else if starts.isEmpty {
      sections.append(Section(id: 0, title: nil, level: 0, text: markdown))
    }
    for (offset, start) in starts.enumerated() {
      let end = bounds[offset + 1]
      sections.append(
        Section(
          id: sections.count, title: start.heading.title, level: start.heading.level,
          text: lines[start.line..<end].joined(separator: "\n") + suffix))
    }
    self.sections = sections
  }

  /// A heading's text and level.
  struct Heading: Equatable {
    let title: String
    let level: Int
  }

  /// A heading line's text and level: `## Title ##` reads "Title" at 2.
  static func heading(_ line: Substring) -> Heading? {
    let marks = line.prefix { $0 == "#" }.count
    guard (1...6).contains(marks) else { return nil }
    let rest = line.dropFirst(marks)
    guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
    var title = rest.trimmingCharacters(in: .whitespaces)
    // A closing run of `#` after a space is not part of the title.
    if let closing = title.range(of: #"\s#+$"#, options: .regularExpression) {
      title.removeSubrange(closing)
    } else if title.allSatisfy({ $0 == "#" }) {
      title = ""
    }
    let plain = plainText(title)
    return plain.isEmpty ? nil : Heading(title: plain, level: marks)
  }

  /// Inline Markdown as it reads: links by their text, without emphasis or code marks.
  static func plainText(_ text: String) -> String {
    var plain = text.replacingOccurrences(
      of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
    plain = plain.replacingOccurrences(
      of: #"\[([^\]]*)\]\[[^\]]*\]"#, with: "$1", options: .regularExpression)
    for mark in ["**", "__", "`", "*", "~~"] {
      plain = plain.replacingOccurrences(of: mark, with: "")
    }
    return plain.trimmingCharacters(in: .whitespaces)
  }

  private static func isReference(_ line: Substring) -> Bool {
    line.range(of: #"^\[[^\]]+\]:\s*\S"#, options: .regularExpression) != nil
  }
}

/// A parsed file preview. Sections start at headings or at a group of offscreen blocks.
nonisolated public struct WorkspaceMarkdownPreview: Sendable {
  /// One independently drawn group. Its identifier is also the heading's scroll target.
  nonisolated public struct Group: Identifiable, Sendable {
    /// The group's position.
    public let id: Int
    /// The group's heading, when it starts one.
    public let title: String?
    /// Markdown heading level, or zero for a continuation.
    public let level: Int

    /// Creates a group.
    /// - Parameters:
    ///   - id: The group's position.
    ///   - title: Its heading, if any.
    ///   - level: Its heading level.
    public init(id: Int, title: String? = nil, level: Int = 0) {
      self.id = id
      self.title = title
      self.level = level
    }
  }

  let groups: [Group]
  let headings: [Group]
  /// Renders one visible group.
  public let render: @MainActor @Sendable (Group, NativeViewContext) -> NativeView

  /// Creates the preview from its groups and their native renderer.
  /// - Parameters:
  ///   - groups: Groups in file order.
  ///   - render: Renders a visible group using its current view environment.
  public init(
    groups: [Group], render: @escaping @MainActor @Sendable (Group, NativeViewContext) -> NativeView
  ) {
    self.groups = groups
    headings = groups.filter { $0.title != nil }
    self.render = render
  }
}

/// Renders Markdown for the file viewer's preview with the host's Markdown view. Renderers with
/// the same `id` are equal, so the environment does not invalidate on every update.
public struct WorkspaceMarkdownRenderer: Equatable {
  let id: String
  let preparePreview: (@Sendable (String) async -> WorkspaceMarkdownPreview?)?
  /// Renders the formatted text with Find matches highlighted.
  public let renderMatches: (@MainActor (String, String, NativeViewContext) -> NativeView)?
  /// Renders the Markdown source.
  public let render: @MainActor (String, NativeViewContext) -> NativeView

  /// A renderer.
  /// - Parameters:
  ///   - id: Names the renderer; equal ids are the same renderer.
  ///   - preparePreview: Prepares large previews off the UI thread, in independently drawn groups.
  ///   - renderMatches: Renders Markdown with every visible occurrence of a Find query marked.
  ///   - render: Renders Markdown text.
  public init(
    id: String, preparePreview: (@Sendable (String) async -> WorkspaceMarkdownPreview?)? = nil,
    renderMatches: (@MainActor (String, String, NativeViewContext) -> NativeView)? = nil,
    render: @escaping @MainActor (String, NativeViewContext) -> NativeView
  ) {
    self.preparePreview = preparePreview
    self.renderMatches = renderMatches
    self.id = id
    self.render = render
  }

  /// Renderers with the same id are equal.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

private enum MarkdownRendererKey: NativeContextKey {
  static var defaultValue: WorkspaceMarkdownRenderer? { nil }
}

extension NativeViewContext {
  /// Optional native renderer for Markdown blocks and file previews.
  public var workspaceMarkdownRenderer: WorkspaceMarkdownRenderer? {
    get { self[MarkdownRendererKey.self] }
    set { self[MarkdownRendererKey.self] = newValue }
  }
}
