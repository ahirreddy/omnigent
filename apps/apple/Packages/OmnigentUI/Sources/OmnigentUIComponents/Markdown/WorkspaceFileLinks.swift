public import Foundation
public import Observation
public import OmnigentPlatform
public import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Snapshot of file and subfolder names within a workspace folder.
nonisolated public struct WorkspaceFolderListing: Hashable, Sendable {
  /// Names of files in the folder.
  public var files: Set<String>
  /// Names of subfolders in the folder.
  public var folders: Set<String>
  /// Whether the host returned the complete listing.
  public var isComplete: Bool

  /// Creates a workspace folder listing snapshot.
  public init(files: Set<String>, folders: Set<String> = [], isComplete: Bool = true) {
    self.files = files
    self.folders = folders
    self.isComplete = isComplete
  }
}

/// Resolves cited workspace paths in messages into verified links, images, and recordings.
@MainActor
@Observable
public final class WorkspaceFileLinks {
  private enum Listing {
    case loading
    case entries(WorkspaceFolderListing)
    case failed(ContinuousClock.Instant)
  }

  struct Scope: Equatable {
    let root: String?
    let home: String?
    let host: Bool
  }

  @ObservationIgnored private let root: @MainActor () -> String?
  @ObservationIgnored private let home: @MainActor () -> String?
  @ObservationIgnored private let loadLocations: (@MainActor () async -> Void)?
  @ObservationIgnored private var locationRequest: Task<Void, Never>?
  @ObservationIgnored private var lastLocationRequest: ContinuousClock.Instant?
  @ObservationIgnored private let canBrowseHost: @MainActor () -> Bool
  @ObservationIgnored private let report: (@MainActor (String) -> Void)?
  private var listingScope: Scope?
  @ObservationIgnored private var listingGeneration = 0
  var scope: Scope { Scope(root: root(), home: home(), host: canBrowseHost()) }

  @ObservationIgnored private let listFolder:
    @MainActor (String) async throws -> WorkspaceFolderListing
  @ObservationIgnored private let readImage: (@MainActor (String) async throws -> Data)?
  @ObservationIgnored private let readFamilyImage: (@MainActor (String) async throws -> Data)?
  @ObservationIgnored let videoSource: (any WorkspaceDataSource)?
  @ObservationIgnored let downloadVideo: ((String) -> Void)?
  @ObservationIgnored private let openFile: @MainActor (WorkspaceFileTarget) -> Void
  @ObservationIgnored private var images = BoundedCache<String, Data>(limit: 32)
  private var listings: [String: Listing] = [:]
  /// Diagnostic errors for folders that failed to list.
  public private(set) var failures: [String: String] = [:]

  /// Creates link and media resolvers for one session workspace.
  public init(
    root: @escaping @MainActor () -> String?, home: @escaping @MainActor () -> String?,
    loadLocations: (@MainActor () async -> Void)? = nil,
    canBrowseHost: @escaping @MainActor () -> Bool = { false },
    report: (@MainActor (String) -> Void)? = nil,
    listFolder: @escaping @MainActor (String) async throws -> WorkspaceFolderListing,
    readImage: (@MainActor (String) async throws -> Data)? = nil,
    readFamilyImage: (@MainActor (String) async throws -> Data)? = nil,
    videoSource: (any WorkspaceDataSource)? = nil,
    downloadVideo: ((String) -> Void)? = nil,
    open: @escaping @MainActor (WorkspaceFileTarget) -> Void
  ) {
    self.root = root
    self.home = home
    self.loadLocations = loadLocations
    self.canBrowseHost = canBrowseHost
    self.report = report
    self.listFolder = listFolder
    self.readImage = readImage
    self.readFamilyImage = readFamilyImage
    self.videoSource = videoSource
    self.downloadVideo = downloadVideo
    openFile = open
  }

  func videoPath(_ cited: String) -> String? {
    WorkspacePaths.resolve(cited, root: root(), home: home())
  }

  func target(for cited: String, explicit: Bool) -> WorkspaceFileTarget? {
    guard listingScope == scope, let target = candidate(cited, explicit: explicit),
      case .entries(let listing)? = listings[Self.folder(of: target.path)]
    else { return nil }
    let name = Self.name(of: target.path)
    if listing.files.contains(name) { return target }
    guard explicit, listing.folders.contains(name) else { return nil }
    return WorkspaceFileTarget(path: target.path, isFolder: true)
  }

  private func prepareLocations(for cited: [CitedPath]) async {
    guard let loadLocations else { return }
    let known = scope
    let needed = cited.contains { citation in
      let homePath = citation.text.hasPrefix("~/")
      return (known.root?.hasPrefix("/") != true && (homePath || citation.text.hasPrefix("/")))
        || (homePath && known.home == nil)
    }
    guard needed else { return }
    if let locationRequest {
      await locationRequest.value
      return
    }
    if let lastLocationRequest, lastLocationRequest.duration(to: .now) < .seconds(5) { return }
    lastLocationRequest = .now
    let request = Task { await loadLocations() }
    locationRequest = request
    await request.value
    locationRequest = nil
  }

  private func needsListing(_ folder: String) -> Bool {
    switch listings[folder] {
    case nil: true
    case .failed(let time): time.duration(to: .now) >= .seconds(5)
    default: false
    }
  }

  func check(_ cited: [CitedPath]) async {
    await prepareLocations(for: cited)
    guard !Task.isCancelled else { return }
    let checking = scope
    if listingScope != checking {
      listingGeneration += 1
      listingScope = checking
      listings.removeAll()
      failures.removeAll()
    }
    let generation = listingGeneration
    let folders = Set(
      cited.compactMap { candidate($0.text, explicit: $0.explicit) }.map {
        Self.folder(of: $0.path)
      })
    for folder in folders.sorted() where needsListing(folder) {
      guard scope == checking && listingGeneration == generation else { return }
      listings[folder] = .loading
      do {
        let page = try await listFolder(folder)
        guard scope == checking && listingGeneration == generation else { return }
        listings[folder] = .entries(page)
        failures[folder] = nil
      } catch is CancellationError {
        if listingGeneration == generation { listings[folder] = nil }
        return
      } catch {
        guard scope == checking && listingGeneration == generation else { return }
        listings[folder] = .failed(.now)
        failures[folder] = String(describing: error)
      }
    }
  }

  func open(_ target: WorkspaceFileTarget) {
    guard
      !target.path.hasPrefix("/")
        || (canBrowseHost() && candidate(target.path, explicit: true) != nil)
    else { return }
    openFile(target)
  }

  func copyPath(for citation: String) -> String {
    WorkspacePaths.copyPath(citation, root: root(), home: home())
  }

  var readsImages: Bool { readImage != nil }

  func imageKey(_ cited: String) -> String {
    cited.prefix(5).lowercased() == "data:" ? cited : (root() ?? "") + "\u{0}" + cited
  }

  private func imagePath(_ cited: String, allowHost: Bool) -> String? {
    var citation = cited[...]
    while citation.hasPrefix("./") { citation = citation.dropFirst(2) }
    return WorkspacePaths.resolve(
      String(citation), root: root(), home: home(), allowHost: allowHost)
  }

  func toolFileTarget(_ path: String) -> WorkspaceFileTarget? {
    guard path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
    return WorkspacePaths.resolve(path, root: root(), home: home(), allowHost: canBrowseHost())
      .map { WorkspaceFileTarget(path: $0) }
  }

  func imageTarget(_ cited: String) -> WorkspaceFileTarget? {
    guard readsImages, root() != nil, let path = imagePath(cited, allowHost: canBrowseHost()) else {
      return nil
    }
    switch URL(filePath: path).pathExtension.lowercased() {
    case "png", "jpg", "jpeg", "gif", "webp", "avif", "bmp": return WorkspaceFileTarget(path: path)
    default: return nil
    }
  }

  func image(at cited: String) async throws -> Data {
    guard let path = imagePath(cited, allowHost: readFamilyImage != nil),
      let read = path.hasPrefix("/") ? readFamilyImage : readImage
    else { throw WorkspaceImageError.notInWorkspace }
    let key = imageKey(path)
    if let cached = images.cached(key) { return cached }
    let data = try await read(path)
    return images.value(for: key) { data }
  }

  private func candidate(_ cited: String, explicit: Bool) -> WorkspaceFileTarget? {
    WorkspacePaths.target(
      cited, explicit: explicit, root: root(), home: home(), allowHost: canBrowseHost())
  }

  private static func folder(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "" }
    return slash == path.startIndex ? "/" : String(path[..<slash])
  }

  private static func name(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return path }
    return String(path[path.index(after: slash)...])
  }

  func linking(_ text: AttributedString) -> AttributedString {
    var linked = text
    for run in text.runs {
      guard let cited = run[WorkspacePathAttribute.self],
        let url = link(
          for: CitedPath(text: cited, explicit: run[WorkspacePathIsExplicitAttribute.self] ?? false)
        )
      else { continue }
      linked[run.range].link = url
      linked[run.range].underlineStyle = NSUnderlineStyle.single
    }
    return linked
  }

  func link(for cited: CitedPath) -> URL? {
    if let found = target(for: cited.text, explicit: cited.explicit) { return found.url }
    guard cited.explicit, report != nil, unavailableMessage(for: cited.text) != nil else {
      return nil
    }
    var components = URLComponents()
    components.scheme = "omnigent-file-unavailable"
    components.path = "explain"
    components.queryItems = [URLQueryItem(name: "path", value: cited.text)]
    return components.url
  }

  private func unavailableMessage(for cited: String) -> String? {
    let path = WorkspacePaths.citation(cited).path
    if let target = candidate(cited, explicit: true) {
      guard scope == listingScope,
        case .entries(let result)? = listings[Self.folder(of: target.path)],
        result.isComplete, !result.files.contains(Self.name(of: target.path)),
        !result.folders.contains(Self.name(of: target.path))
      else { return nil }
      return "File or folder not found — " + target.path
    }
    if path.hasPrefix("/") || path.hasPrefix("~") {
      guard root()?.hasPrefix("/") == true, !path.hasPrefix("~") || home() != nil else {
        return nil
      }
      if !canBrowseHost(),
        WorkspacePaths.target(cited, explicit: true, root: root(), home: home(), allowHost: true)
          != nil
      {
        return nil
      }
    }
    return "This file reference does not resolve — " + path
  }

  func openURLAction(fallback: @escaping @MainActor (URL) -> Void) -> @MainActor (URL) -> Void {
    { [weak self] url in
      if url.scheme == "omnigent-file-unavailable" {
        if let cited = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(
          where: { $0.name == "path" })?.value
        {
          if let target = self?.target(for: cited, explicit: true) {
            self?.open(target)
          } else if let message = self?.unavailableMessage(for: cited) {
            self?.report?(message)
          }
        }
        return
      }
      guard let target = WorkspaceFileTarget(url: url) else {
        fallback(url)
        return
      }
      self?.open(target)
    }
  }
}

extension NativeViewContext {
  /// Session workspace file links, or `nil` to leave cited paths as plain text.
  public var workspaceFileLinks: WorkspaceFileLinks? {
    get { self[WorkspaceFileLinksOption.self] }
    set { self[WorkspaceFileLinksOption.self] = newValue }
  }
  private enum WorkspaceFileLinksOption: NativeContextKey {
    static let defaultValue: WorkspaceFileLinks? = nil
  }

  /// Workspace link resolver used when reading inline images.
  public var workspaceImageLinks: WorkspaceFileLinks? {
    get { self[WorkspaceImageLinksOption.self] }
    set { self[WorkspaceImageLinksOption.self] = newValue }
  }
  private enum WorkspaceImageLinksOption: NativeContextKey {
    static let defaultValue: WorkspaceFileLinks? = nil
  }
}

/// Workspace file or folder target with optional 1-based line and column.
nonisolated public struct WorkspaceFileTarget: Hashable, Sendable {
  /// Workspace-relative or verified host-absolute path.
  public var path: String
  /// Optional 1-based line number.
  public var line: Int?
  /// Optional 1-based column number.
  public var column: Int?
  /// Whether the target refers to a folder rather than a file.
  public var isFolder: Bool

  /// Creates a workspace file or folder link target.
  public init(path: String, line: Int? = nil, column: Int? = nil, isFolder: Bool = false) {
    self.path = path
    self.line = line
    self.column = column
    self.isFolder = isFolder
  }

  static let scheme = "omnigent-file"

  var url: URL? {
    var components = URLComponents()
    components.scheme = Self.scheme
    components.path = "open"
    components.queryItems =
      [URLQueryItem(name: "path", value: path)]
      + [line.map { URLQueryItem(name: "line", value: String($0)) }].compactMap(\.self)
      + [column.map { URLQueryItem(name: "column", value: String($0)) }].compactMap(\.self)
      + (isFolder ? [URLQueryItem(name: "folder", value: "1")] : [])
    return components.url
  }

  init?(url: URL) {
    guard url.scheme == Self.scheme,
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
      let path = items.first(where: { $0.name == "path" })?.value, !path.isEmpty
    else { return nil }
    self.path = path
    line = items.first(where: { $0.name == "line" })?.value.flatMap(Int.init)
    column = items.first(where: { $0.name == "column" })?.value.flatMap(Int.init)
    isFolder = items.contains { $0.name == "folder" && $0.value == "1" }
  }
}

nonisolated enum WorkspacePaths {
  struct Citation: Hashable {
    var path: String
    var line: Int?
    var column: Int?
  }

  static func citation(_ text: String) -> Citation {
    if let match = text.firstMatch(of: /:(\d+)(?::(\d+)|-(\d+))?$/) {
      return Citation(
        path: String(text[..<match.range.lowerBound]), line: positive(match.output.1),
        column: match.output.2.flatMap(positive))
    }
    if let match = text.firstMatch(of: /#[Ll](\d+)(?:[Cc](\d+))?(?:-[Ll]?(\d+)(?:[Cc]\d+)?)?$/) {
      return Citation(
        path: String(text[..<match.range.lowerBound]), line: positive(match.output.1),
        column: match.output.2.flatMap(positive))
    }
    return Citation(path: text, line: nil, column: nil)
  }

  private static func positive(_ digits: Substring) -> Int? {
    Int(digits).flatMap { $0 > 0 ? $0 : nil }
  }

  static func looksLikeRelativePath(_ text: String) -> Bool {
    guard !text.isEmpty, !text.hasPrefix("/"), !text.contains("://"), !text.contains("?"),
      !text.contains("#"), let slash = text.firstIndex(of: "/"), slash > text.startIndex,
      !text[..<slash].contains(where: \.isWhitespace)
    else { return false }
    return isCanonical(text)
  }

  static func resolve(_ text: String, root: String?, home: String?, allowHost: Bool = false)
    -> String?
  {
    if text.isEmpty || text.contains("://") || text.contains("?") || text.contains("#")
      || text.contains("\\") || text.firstMatch(of: /^[A-Za-z]:/) != nil
    {
      return nil
    }
    var path = text
    if let home, path == "~" || path.hasPrefix("~/") {
      path = trimmingSlashes(home) + path.dropFirst()
    }
    guard path.hasPrefix("/") else { return path.hasPrefix("~") || !isCanonical(path) ? nil : path }
    guard let root, root.hasPrefix("/") else { return nil }
    let prefix = trimmingSlashes(root) + "/"
    guard path.hasPrefix(prefix) else {
      guard allowHost, path != root, isCanonical(String(path.dropFirst())) else { return nil }
      return path
    }
    let relative = String(path.dropFirst(prefix.count))
    return isCanonical(relative) ? relative : nil
  }

  static func copyPath(_ text: String, root: String?, home: String?) -> String {
    let cited = citation(text).path
    guard let path = resolve(cited, root: root, home: home, allowHost: true) else { return cited }
    guard !path.hasPrefix("/"), let root, root.hasPrefix("/") else { return path }
    return trimmingSlashes(root) + "/" + path
  }

  static func target(
    _ text: String, explicit: Bool, root: String?, home: String?, allowHost: Bool = false
  ) -> WorkspaceFileTarget? {
    var cited = citation(text)
    if explicit, cited.path.count > 1, cited.path.hasSuffix("/") { cited.path.removeLast() }
    let isAbsolute = cited.path.hasPrefix("/") || cited.path.hasPrefix("~")
    guard explicit || isAbsolute || looksLikeRelativePath(cited.path),
      let path = resolve(cited.path, root: root, home: home, allowHost: allowHost)
    else { return nil }
    return WorkspaceFileTarget(path: path, line: cited.line, column: cited.column)
  }

  static func mayCite(_ code: String) -> Bool {
    let path = citation(code).path
    return looksLikeRelativePath(path)
      || ((path.hasPrefix("/") || path.hasPrefix("~/")) && !path.contains(where: \.isWhitespace))
  }

  static func linkedPath(_ destination: String?) -> String? {
    guard let destination, !destination.isEmpty else { return nil }
    if destination.lowercased().hasPrefix("file://") {
      guard let url = URL(string: destination), url.host()?.isEmpty ?? true else { return nil }
      return url.path(percentEncoded: false) + (url.fragment.map { "#" + $0 } ?? "")
    }
    guard isFileDestination(destination) else { return nil }
    return destination.removingPercentEncoding ?? destination
  }

  static func isFileDestination(_ destination: String) -> Bool {
    if destination.hasPrefix("#") || destination.hasPrefix("//") { return false }
    if let scheme = destination.firstMatch(of: /^[A-Za-z][A-Za-z0-9+.-]*:/),
      destination[scheme.range.upperBound...].firstMatch(of: /^\d+(?::\d+|-\d+)?$/) == nil
    {
      return false
    }
    return !destination.isEmpty
  }

  private static func isCanonical(_ relative: String) -> Bool {
    relative.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
      !$0.isEmpty && $0 != "." && $0 != ".."
    }
  }

  private static func trimmingSlashes(_ path: String) -> String {
    var path = path
    while path.hasSuffix("/") { path.removeLast() }
    return path
  }
}

nonisolated enum WorkspacePathAttribute: AttributedStringKey {
  typealias Value = String
  static let name = "omnigent.workspacePath"
}

nonisolated enum WorkspacePathIsExplicitAttribute: AttributedStringKey {
  typealias Value = Bool
  static let name = "omnigent.workspacePathIsExplicit"
}

nonisolated struct CitedPath: Hashable, Sendable {
  var text: String
  var explicit: Bool
}

nonisolated extension MarkdownBlock {
  static func citedPaths(in blocks: [MarkdownBlock]) -> [CitedPath] {
    var seen = Set<CitedPath>()
    var result: [CitedPath] = []
    visitInlineText(in: blocks) { text in
      for run in text.runs {
        guard let cited = run[WorkspacePathAttribute.self] else { continue }
        let path = CitedPath(
          text: cited, explicit: run[WorkspacePathIsExplicitAttribute.self] ?? false)
        if seen.insert(path).inserted { result.append(path) }
      }
    }
    return result
  }

  static func visitInlineText(in blocks: [MarkdownBlock], _ visit: (AttributedString) -> Void) {
    for block in blocks {
      switch block {
      case .paragraph(let text), .heading(_, let text): visit(text)
      case .quote(let inner): visitInlineText(in: inner, visit)
      case .list(_, _, let items): for item in items { visitInlineText(in: item.blocks, visit) }
      case .table(let table):
        for cell in table.header { visit(cell) }
        for row in table.rows { for cell in row { visit(cell) } }
      case .code, .rule, .html, .image, .math, .videos: break
      }
    }
  }
}

/// Parses and caches large workspace Markdown previews off the main actor.
public actor WorkspaceMarkdownPreviews {
  private static let shared = WorkspaceMarkdownPreviews()
  private let entryLimit: Int
  private let byteLimit: Int
  private let parse: @Sendable (String) -> [MarkdownBlock]
  private struct Entry {
    let source: Data
    let preview: WorkspaceMarkdownPreview
  }
  private var entries: [Entry] = []
  private var retainedBytes = 0

  init(
    entryLimit: Int = 4, byteLimit: Int = 4 * 1024 * 1024,
    parse: @escaping @Sendable (String) -> [MarkdownBlock] = MarkdownParser.parse
  ) {
    self.entryLimit = entryLimit
    self.byteLimit = byteLimit
    self.parse = parse
  }

  /// Returns cached preview groups for `source`, or `nil` when cancelled.
  nonisolated public static func cachedPreview(_ source: String) async -> WorkspaceMarkdownPreview?
  {
    await shared.prepare(source)
  }

  func prepare(_ source: String) -> WorkspaceMarkdownPreview? {
    guard !Task.isCancelled else { return nil }
    let bytes = Data(source.utf8)
    if let hit = entries.firstIndex(where: { $0.source == bytes }) {
      let entry = entries.remove(at: hit)
      entries.append(entry)
      return entry.preview
    }
    let blocks = parse(source)
    guard !Task.isCancelled else { return nil }
    let groups = Self.groups(blocks)
    let preview = WorkspaceMarkdownPreview(groups: groups.map(\.heading)) { group, context in
      let item = groups[group.id]
      return MarkdownBlocksView(blocks: item.blocks, precedingBlock: item.previous).makeView(
        in: context)
    }
    if entryLimit > 0, bytes.count <= byteLimit {
      while entries.count >= entryLimit || retainedBytes > byteLimit - bytes.count {
        retainedBytes -= entries.removeFirst().source.count
      }
      entries.append(Entry(source: bytes, preview: preview))
      retainedBytes += bytes.count
    }
    return preview
  }

  nonisolated struct BlockGroup {
    let heading: WorkspaceMarkdownPreview.Group
    let blocks: [MarkdownBlock]
    let previous: MarkdownBlock?
    let paths: [CitedPath]
  }

  nonisolated static func groups(_ blocks: [MarkdownBlock]) -> [BlockGroup] {
    var result: [BlockGroup] = []
    var start = blocks.startIndex
    while start < blocks.endIndex {
      var end = start + 1
      while end < blocks.endIndex, end - start < 32 {
        if case .heading = blocks[end] { break }
        end += 1
      }
      let heading: WorkspaceMarkdownPreview.Group =
        if case .heading(let level, let text) = blocks[start] {
          .init(id: result.count, title: String(text.characters), level: level)
        } else {
          .init(id: result.count)
        }
      let group = Array(blocks[start..<end])
      result.append(
        BlockGroup(
          heading: heading, blocks: group, previous: start > 0 ? blocks[start - 1] : nil,
          paths: MarkdownBlock.citedPaths(in: group)))
      start = end
    }
    return result
  }
}
