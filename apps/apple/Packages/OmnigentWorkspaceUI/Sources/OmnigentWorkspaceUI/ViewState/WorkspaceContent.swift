public import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

/// Syntax-highlighting hint detected from the filename.
public typealias SyntaxLanguage = OmnigentCoreFFI.SyntaxLanguage
/// Line terminators found in a text file.
public typealias LineEnding = OmnigentCoreFFI.LineEnding
/// Raster image formats recognized by magic number.
public typealias ImageFormat = OmnigentCoreFFI.ImageFormat
/// Why a file is not previewed.
public typealias BinaryReason = OmnigentCoreFFI.BinaryReason
/// Text preview payload for the viewer.
public typealias TextPreview = OmnigentCoreFFI.TextPreview
/// Supported 3D model format.
public typealias ModelFormat = OmnigentCoreFFI.ModelFormat
/// Half-open offset range.
public typealias TextRange = OmnigentCoreFFI.TextRange
/// One matching content search line.
public typealias ContentMatch = OmnigentCoreFFI.ContentMatch
/// Matches grouped for one file.
public typealias ContentSearchFile = OmnigentCoreFFI.ContentSearchFile
/// Finished content search result.
public typealias ContentSearchResult = OmnigentCoreFFI.ContentSearchResult
/// Inputs for a workspace content search.
public typealias ContentSearchQuery = OmnigentCoreFFI.ContentSearchQuery
/// Filesystem entry kind.
public typealias WorkspaceEntryKind = OmnigentCoreFFI.WorkspaceEntryKind
/// One filesystem entry in a workspace directory listing.
public typealias WorkspaceEntry = OmnigentCoreFFI.WorkspaceEntry
/// One page of a directory listing.
public typealias DirectoryPage = OmnigentCoreFFI.WorkspaceDirectoryPage
/// Change status of a file in the session.
public typealias ChangeStatus = OmnigentCoreFFI.WorkspaceChangeStatus
/// One changed file entry.
public typealias ChangedFile = OmnigentCoreFFI.WorkspaceChangedFile
/// Summary counts for changed files.
public typealias ChangeTotals = OmnigentCoreFFI.WorkspaceChangeTotals
/// Changed files listing for a session.
public typealias ChangesList = OmnigentCoreFFI.WorkspaceChanges
nonisolated extension SyntaxLanguage {
  /// Backward-compatible alias for ``SyntaxLanguage/cSharp``.
  public static var csharp: Self { .cSharp }
  /// Backward-compatible alias for ``SyntaxLanguage/javaScript``.
  public static var javascript: Self { .javaScript }
  /// Backward-compatible alias for ``SyntaxLanguage/typeScript``.
  public static var typescript: Self { .typeScript }
  private static let metadata: [(language: Self, raw: String, display: String)] = [
    (.bash, "bash", "Shell"), (.c, "c", "C"), (.cpp, "cpp", "C++"), (.cSharp, "csharp", "C#"),
    (.css, "css", "CSS"), (.dockerfile, "dockerfile", "Dockerfile"), (.go, "go", "Go"),
    (.html, "html", "HTML"), (.java, "java", "Java"), (.javaScript, "javascript", "JavaScript"),
    (.json, "json", "JSON"), (.kotlin, "kotlin", "Kotlin"), (.makefile, "makefile", "Makefile"),
    (.markdown, "markdown", "Markdown"), (.objectiveC, "objectiveC", "Objective-C"),
    (.php, "php", "PHP"), (.python, "python", "Python"), (.ruby, "ruby", "Ruby"),
    (.rust, "rust", "Rust"), (.scala, "scala", "Scala"), (.sql, "sql", "SQL"),
    (.swift, "swift", "Swift"), (.toml, "toml", "TOML"), (.typeScript, "typescript", "TypeScript"),
    (.xml, "xml", "XML"), (.yaml, "yaml", "YAML")]
  /// Canonical lowercase name used by Markdown fence lookup.
  public var rawValue: String { Self.metadata.first { $0.language == self }?.raw ?? "" }
  /// Looks up a language from its canonical name.
  public init?(rawValue: String) {
    guard let match = Self.metadata.first(where: { $0.raw == rawValue }) else { return nil }
    self = match.language
  }
  /// Display name shown in the viewer header.
  public var displayName: String { Self.metadata.first { $0.language == self }?.display ?? "" }
}
nonisolated extension LineEnding {
  /// Backward-compatible alias for ``LineEnding/crLf``.
  public static var crlf: Self { .crLf }
  /// Display label shown in the viewer header.
  public var rawValue: String { self == .lf ? "LF" : self == .crLf ? "CRLF" : "Mixed" }
}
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
nonisolated extension BinaryReason {
  /// User-facing explanation for binary fallback views.
  public var explanation: String {
    switch self {
    case .notText: "This file is not text."
    case .nulBytes: "This file looks binary."
    case .truncatedImage: "This image is larger than the server's preview limit."
    }
  }
}
nonisolated extension TextPreview {
  /// Creates a preview without an explicit byte-order-mark flag.
  public init(text: String, lineCount: UInt64, lineEnding: LineEnding = .lf,
    language: SyntaxLanguage? = nil, skipHighlighting: Bool = false, clipped: Bool = false,
    serverTruncated: Bool = false) {
    self.init(text: text, lineCount: lineCount, lineEnding: lineEnding, hasBom: false,
      language: language, skipHighlighting: skipHighlighting, clipped: clipped,
      serverTruncated: serverTruncated)
  }
}
/// Decoded file preview variant shown by the viewer.
nonisolated public enum FilePreview: Hashable, Sendable {
  /// Text content.
  case text(TextPreview)
  /// Complete raster image.
  case image(format: ImageFormat, data: Data)
  /// PDF payload and truncation flag.
  case pdf(data: Data, truncated: Bool)
  /// 3D model payload and truncation flag.
  case model(format: ModelFormat, data: Data, truncated: Bool)
  /// Excel workbook or Parquet spreadsheet preview.
  case spreadsheet(format: SpreadsheetFormat, preview: SpreadsheetPreview)
  /// Streamed video preview.
  case video
  /// Non-previewable binary fallback.
  case binary(reason: BinaryReason)
}
/// File metadata and decoded preview read for the viewer.
nonisolated public struct WorkspaceFile: Hashable, Sendable, Identifiable {
  /// Environment-relative path.
  public var path: String
  /// Bytes returned by the server.
  public var byteCount: UInt64
  /// Decoded preview payload.
  public var preview: FilePreview
  /// Parsed CSV or TSV table preview, if available.
  public var dataTable: DataTablePreview?
  /// Stable identifier matching ``path``.
  public var id: String { path }
  /// Creates a workspace file value.
  public init(
    path: String, byteCount: UInt64, preview: FilePreview, dataTable: DataTablePreview? = nil) {
    (self.path, self.byteCount, self.preview, self.dataTable) = (path, byteCount, preview, dataTable)
  }
}
nonisolated extension TextRange {
  /// Creates a range from `Int` offsets; negative bounds produce an invalid inverted range.
  public init(start: Int, end: Int) {
    if start < 0 || end < 0 { self.init(start: .max, end: 0) } else {
      self.init(start: UInt64(start), end: UInt64(end))
    }
  }
  /// Resolves UTF-16 offsets into `String` indices in `text`.
  public func utf16Range(in text: String) -> Range<String.Index>? {
    indexRange(in: text.utf16, of: text)
  }
  /// Resolves UTF-8 offsets into `String` indices in `text`.
  public func utf8Range(in text: String) -> Range<String.Index>? {
    indexRange(in: text.utf8, of: text)
  }
  private func indexRange<View: Collection>(in view: View, of text: String) -> Range<String.Index>?
  where View.Index == String.Index {
    guard start <= end, end <= UInt64(view.count),
      let lowerOffset = Int(exactly: start), let upperOffset = Int(exactly: end) else { return nil }
    let lower = view.index(view.startIndex, offsetBy: lowerOffset)
    let upper = view.index(view.startIndex, offsetBy: upperOffset)
    guard let low = lower.samePosition(in: text), let high = upper.samePosition(in: text) else {
      return nil
    }
    return low..<high
  }
}
nonisolated extension ContentMatch: @retroactive Identifiable {
  /// Stable identifier combining path, line, and column.
  public var id: String { "\(path):\(line):\(column)" }
}
nonisolated extension ContentMatch {
  /// Match range within `text` in UTF-16 code units.
  public var match: TextRange { get { matchUtf16 } set { matchUtf16 = newValue } }
  /// Creates a match with a UTF-16 offset range.
  public init(path: String, line: UInt64, column: UInt64, text: String, match: TextRange) {
    self.init(
      path: path, line: line, column: column, text: text, matchUtf16: match, matchUtf8: match)
  }
}
nonisolated extension ContentSearchFile: @retroactive Identifiable {
  /// Stable identifier matching ``path``.
  public var id: String { path }
}
nonisolated extension ContentSearchResult {
  /// Creates a result with `warning: nil`.
  public init(files: [ContentSearchFile], truncated: Bool = false) {
    self.init(files: files, truncated: truncated, warning: nil)
  }
  /// Creates a result with `truncated: false`.
  public init(files: [ContentSearchFile], warning: String?) {
    self.init(files: files, truncated: false, warning: warning)
  }
  /// Total match count across all files.
  public var matchCount: Int { files.reduce(into: 0) { $0 += $1.matches.count } }
}
nonisolated extension ContentSearchQuery {
  /// Creates an empty query.
  public init() { self.init(query: "") }
  /// Whether the query contains non-whitespace text.
  public var isSubmittable: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
  /// Whether any include or exclude filter is configured.
  public var hasFilters: Bool { !include.isEmpty || !exclude.isEmpty }
}
nonisolated extension WorkspaceEntryKind {
  /// Whether the entry can be expanded in a tree.
  public var isDirectory: Bool { self == .directory }
}
nonisolated extension WorkspaceEntry: @retroactive Identifiable {
  /// Stable identifier matching ``path``.
  public var id: String { path }
}
nonisolated extension WorkspaceEntry {
  /// Creates an entry deriving `name` from `path` when omitted.
  public init(path: String, name: String? = nil, kind: WorkspaceEntryKind, size: UInt64? = nil,
    modifiedAt: Date? = nil) {
    self.init(path: path, name: name ?? WorkspacePaths.name(of: path), kind: kind, size: size,
      modifiedAt: modifiedAt.map { Int64($0.timeIntervalSince1970) })
  }
}
nonisolated extension DirectoryPage {
  /// Creates a final directory page with no next cursor.
  public init(directory: String, entries: [WorkspaceEntry]) {
    self.init(directory: directory, entries: entries, nextCursor: nil)
  }
}
/// Matches from a file-name search.
nonisolated public struct PathSearchResult: Hashable, Sendable {
  /// Matching workspace entries.
  public var entries: [WorkspaceEntry]
  /// Whether results were truncated before covering the entire tree.
  public var truncated: Bool
  /// Creates a path search result.
  public init(entries: [WorkspaceEntry], truncated: Bool = false) {
    (self.entries, self.truncated) = (entries, truncated)
  }
}
nonisolated extension ChangeStatus {
  /// One-letter status badge.
  public var badge: String {
    switch self {
    case .created: "A"
    case .modified: "M"
    case .deleted: "D"
    case .unknown: "?"
    }
  }
  /// Spoken and tooltip label for the status.
  public var label: String {
    switch self {
    case .created: "Added"
    case .modified: "Modified"
    case .deleted: "Deleted"
    case .unknown(let raw): raw.isEmpty ? "Changed" : raw.capitalized
    }
  }
}
nonisolated extension ChangedFile: @retroactive Identifiable {
  /// Stable identifier matching ``path``.
  public var id: String { path }
}
nonisolated extension ChangedFile {
  /// Creates a changed file with optional counts and timestamp.
  public init(
    path: String, status: ChangeStatus, linesAdded: UInt64? = nil, linesRemoved: UInt64? = nil,
    modifiedAt: Date? = nil) {
    self.init(path: path, status: status, size: nil,
      modifiedAt: modifiedAt.map { Int64($0.timeIntervalSince1970) },
      linesAdded: linesAdded, linesRemoved: linesRemoved)
  }
}
nonisolated extension ChangeTotals {
  /// Creates totals with zero defaults for omitted counts.
  public init(created: UInt64? = nil, modified: UInt64? = nil, deleted: UInt64? = nil,
    linesAdded: UInt64? = nil, linesRemoved: UInt64? = nil) {
    self.init(created: created ?? 0, modified: modified ?? 0, deleted: deleted ?? 0,
      linesAdded: linesAdded ?? 0, linesRemoved: linesRemoved ?? 0)
  }
  /// Total number of changed files.
  public var files: UInt64 { created + modified + deleted }
}
nonisolated extension ChangesList {
  /// Creates a complete list with `hasMore: false`.
  public init(files: [ChangedFile], totals: ChangeTotals) {
    self.init(files: files, totals: totals, hasMore: false)
  }
}
/// Path display helpers.
nonisolated public enum WorkspacePaths {
  /// Start of a workspace `@path` mention at the end of `draft`.
  public static func mentionStart(in draft: String) -> String.Index? {
    guard draft.utf8.lastIndex(of: UInt8(ascii: "@")) != nil,
      let sign = draft.lastIndex(where: { $0 == "@" || $0.isWhitespace }), draft[sign] == "@",
      sign == draft.startIndex || draft[draft.index(before: sign)].isWhitespace else { return nil }
    return sign
  }
  /// Last path component of `path`.
  public static func name(of path: String) -> String {
    path.split(separator: "/").last.map(String.init) ?? ""
  }
  /// Parent directory portion of `path`.
  public static func directory(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "" }
    return slash == path.startIndex ? "/" : String(path[..<slash])
  }
}
nonisolated struct MarkdownOutline: Equatable {
  struct Section: Equatable, Identifiable {
    let id: Int
    let title: String?
    let level: Int
    let text: String
  }
  struct Heading: Equatable {
    let title: String
    let level: Int
  }
  let sections: [Section]
  var headings: [Section] { sections.filter { $0.title != nil } }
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
      } else if trimmed.range(of: #"^\[[^\]]+\]:\s*\S"#, options: .regularExpression) != nil {
        references.append(line)
      }
    }
    let suffix = references.isEmpty ? "" : "\n\n" + references.joined(separator: "\n")
    var sections: [Section] = []
    let bounds = starts.map(\.line) + [lines.count]
    if let first = starts.first?.line, first > 0 {
      sections.append(Section(
          id: 0, title: nil, level: 0, text: lines[0..<first].joined(separator: "\n") + suffix))
    } else if starts.isEmpty {
      sections.append(Section(id: 0, title: nil, level: 0, text: markdown))
    }
    for (offset, start) in starts.enumerated() {
      sections.append(Section(
          id: sections.count, title: start.heading.title, level: start.heading.level,
          text: lines[start.line..<bounds[offset + 1]].joined(separator: "\n") + suffix))
    }
    self.sections = sections
  }
  static func heading(_ line: Substring) -> Heading? {
    let marks = line.prefix { $0 == "#" }.count
    guard (1...6).contains(marks) else { return nil }
    let rest = line.dropFirst(marks)
    guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
    var title = rest.trimmingCharacters(in: .whitespaces)
    if let closing = title.range(of: #"\s#+$"#, options: .regularExpression) {
      title.removeSubrange(closing)
    } else if title.allSatisfy({ $0 == "#" }) { title = "" }
    let plain = plainText(title)
    return plain.isEmpty ? nil : Heading(title: plain, level: marks)
  }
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
}
/// Parsed Markdown preview divided into independently rendered groups.
nonisolated public struct WorkspaceMarkdownPreview: Sendable {
  /// One independently rendered group whose id also serves as its scroll target.
  nonisolated public struct Group: Identifiable, Sendable {
    /// Group index.
    public let id: Int
    /// Heading title when this group begins a heading.
    public let title: String?
    /// Markdown heading level, or zero for continuations.
    public let level: Int
    /// Creates a preview group.
    public init(id: Int, title: String? = nil, level: Int = 0) {
      (self.id, self.title, self.level) = (id, title, level)
    }
  }
  let groups: [Group]
  let headings: [Group]
  /// Renders one visible group.
  public let render: @MainActor @Sendable (Group, NativeViewContext) -> NativeView
  /// Creates a preview from its groups and native renderer.
  public init(
    groups: [Group], render: @escaping @MainActor @Sendable (Group, NativeViewContext) -> NativeView
  ) {
    (self.groups, self.headings, self.render) = (groups, groups.filter { $0.title != nil }, render)
  }
}
/// Renders Markdown for file previews and rich editing using the host's Markdown view.
public struct WorkspaceMarkdownRenderer: Equatable {
  let id: String
  let preparePreview: (@Sendable (String) async -> WorkspaceMarkdownPreview?)?
  /// Renders formatted Markdown with Find matches highlighted.
  public let renderMatches: (@MainActor (String, String, NativeViewContext) -> NativeView)?
  /// Renders Markdown source.
  public let render: @MainActor (String, NativeViewContext) -> NativeView
  /// Creates a Markdown renderer.
  public init(
    id: String, preparePreview: (@Sendable (String) async -> WorkspaceMarkdownPreview?)? = nil,
    renderMatches: (@MainActor (String, String, NativeViewContext) -> NativeView)? = nil,
    render: @escaping @MainActor (String, NativeViewContext) -> NativeView) {
    (self.id, self.preparePreview, self.renderMatches, self.render) = (
      id, preparePreview, renderMatches, render)
  }
  /// Compares renderers by identity.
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
