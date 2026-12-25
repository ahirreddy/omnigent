public import Foundation
public import Observation
public import OmnigentPlatform
public import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
private typealias Target = WorkspaceFileTarget
private typealias Paths = WorkspacePaths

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
    (self.files, self.folders, self.isComplete) = (files, folders, isComplete)
  }
}
/// Resolves cited workspace paths in messages into verified links, images, and recordings.
@MainActor
@Observable
public final class WorkspaceFileLinks {
  private enum FolderState {
    case loading
    case entries(WorkspaceFolderListing)
    case failed(ContinuousClock.Instant)
  }
  struct Scope: Equatable {
    let root, home: String?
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
  @ObservationIgnored private let openFile: @MainActor (Target) -> Void
  @ObservationIgnored private var images = BoundedCache<String, Data>(limit: 32)
  private var listings: [String: FolderState] = [:]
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
    videoSource: (any WorkspaceDataSource)? = nil, downloadVideo: ((String) -> Void)? = nil,
    open: @escaping @MainActor (WorkspaceFileTarget) -> Void
  ) {
    (self.root, self.home, self.loadLocations) = (root, home, loadLocations)
    (self.canBrowseHost, self.report, self.listFolder) = (canBrowseHost, report, listFolder)
    (self.readImage, self.readFamilyImage) = (readImage, readFamilyImage)
    (self.videoSource, self.downloadVideo, openFile) = (videoSource, downloadVideo, open)
  }
  func videoPath(_ cited: String) -> String? { Paths.resolve(cited, root: root(), home: home()) }
  func target(for cited: String, explicit: Bool) -> WorkspaceFileTarget? {
    guard listingScope == scope, let target = candidate(cited, explicit: explicit),
      case .entries(let listing) = listings[Self.folder(of: target.path)]
    else { return nil }
    let name = Self.name(of: target.path)
    if listing.files.contains(name) { return target }
    return explicit && listing.folders.contains(name)
      ? Target(path: target.path, isFolder: true) : nil
  }
  private func prepareLocations(for cited: [CitedPath]) async {
    guard let loadLocations else { return }
    let known = scope
    guard
      cited.contains(where: {
        let homePath = $0.text.hasPrefix("~/")
        return (known.root?.hasPrefix("/") != true && (homePath || $0.text.hasPrefix("/")))
          || (homePath && known.home == nil)
      })
    else { return }
    if let locationRequest {
      await locationRequest.value
      return
    }
    if let lastLocationRequest, lastLocationRequest.duration(to: .now) < .seconds(5) { return }
    lastLocationRequest = .now
    let req = Task { await loadLocations() }
    locationRequest = req
    await req.value
    locationRequest = nil
  }
  func check(_ cited: [CitedPath]) async {
    await prepareLocations(for: cited)
    guard !Task.isCancelled else { return }
    let checking = scope
    if listingScope != checking {
      (listingGeneration, listingScope) = (listingGeneration + 1, checking)
      (listings, failures) = ([:], [:])
    }
    let gen = listingGeneration
    let folders = Set(
      cited.compactMap { candidate($0.text, explicit: $0.explicit) }.map {
        Self.folder(of: $0.path)
      })
    for folder in folders.sorted() {
      switch listings[folder] {
      case .loading, .entries: continue
      case .failed(let time) where time.duration(to: .now) < .seconds(5): continue
      case .failed, nil: break
      }
      guard scope == checking && listingGeneration == gen else { return }
      listings[folder] = .loading
      do {
        let page = try await listFolder(folder)
        guard scope == checking && listingGeneration == gen else { return }
        (listings[folder], failures[folder]) = (.entries(page), nil)
      } catch is CancellationError {
        if listingGeneration == gen { listings[folder] = nil }
        return
      } catch {
        guard scope == checking && listingGeneration == gen else { return }
        (listings[folder], failures[folder]) = (.failed(.now), String(describing: error))
      }
    }
  }
  func open(_ target: WorkspaceFileTarget) {
    let ok =
      !target.path.hasPrefix("/")
      || (canBrowseHost() && candidate(target.path, explicit: true) != nil)
    if ok { openFile(target) }
  }
  func copyPath(for citation: String) -> String {
    Paths.copyPath(citation, root: root(), home: home())
  }
  var readsImages: Bool { readImage != nil }
  func imageKey(_ cited: String) -> String {
    cited.prefix(5).lowercased() == "data:" ? cited : (root() ?? "") + "\u{0}" + cited
  }
  private func imagePath(_ cited: String, allowHost: Bool) -> String? {
    var citation = cited[...]
    while citation.hasPrefix("./") { citation = citation.dropFirst(2) }
    return Paths.resolve(String(citation), root: root(), home: home(), allowHost: allowHost)
  }
  func toolFileTarget(_ path: String) -> WorkspaceFileTarget? {
    guard path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
    return Paths.resolve(path, root: root(), home: home(), allowHost: canBrowseHost()).map {
      Target(path: $0)
    }
  }
  func imageTarget(_ cited: String) -> WorkspaceFileTarget? {
    guard readsImages, root() != nil, let path = imagePath(cited, allowHost: canBrowseHost()),
      ["png", "jpg", "jpeg", "gif", "webp", "avif", "bmp"]
        .contains(URL(filePath: path).pathExtension.lowercased())
    else { return nil }
    return Target(path: path)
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
  private func candidate(_ cited: String, explicit: Bool) -> Target? {
    Paths.target(cited, explicit: explicit, root: root(), home: home(), allowHost: canBrowseHost())
  }
  private static func folder(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "" }
    return slash == path.startIndex ? "/" : String(path[..<slash])
  }
  private static func name(of path: String) -> String {
    path.lastIndex(of: "/").map { String(path[path.index(after: $0)...]) } ?? path
  }
  func linking(_ text: AStr) -> AStr {
    var linked = text
    for run in text.runs {
      guard let cited = run[WorkspacePathAttribute.self],
        let url = link(
          for: .init(text: cited, explicit: run[WorkspacePathIsExplicitAttribute.self] ?? false))
      else { continue }
      (linked[run.range].link, linked[run.range].underlineStyle) = (url, .single)
    }
    return linked
  }
  func link(for cited: CitedPath) -> URL? {
    if let found = target(for: cited.text, explicit: cited.explicit) { return found.url }
    guard cited.explicit, report != nil, unavailableMessage(for: cited.text) != nil else {
      return nil
    }
    var parts = URLComponents()
    (parts.scheme, parts.path) = ("omnigent-file-unavailable", "explain")
    parts.queryItems = [.init(name: "path", value: cited.text)]
    return parts.url
  }
  private func unavailableMessage(for cited: String) -> String? {
    let path = Paths.citation(cited).path
    if let target = candidate(cited, explicit: true) {
      let name = Self.name(of: target.path)
      guard scope == listingScope,
        case .entries(let res) = listings[Self.folder(of: target.path)], res.isComplete,
        !res.files.contains(name), !res.folders.contains(name)
      else { return nil }
      return "File or folder not found — " + target.path
    }
    if path.hasPrefix("/") || path.hasPrefix("~") {
      guard root()?.hasPrefix("/") == true, !path.hasPrefix("~") || home() != nil else {
        return nil
      }
      let hostHit = Paths.target(cited, explicit: true, root: root(), home: home(), allowHost: true)
      if !canBrowseHost(), hostHit != nil { return nil }
    }
    return "This file reference does not resolve — " + path
  }
  func openURLAction(fallback: @escaping @MainActor (URL) -> Void) -> @MainActor (URL) -> Void {
    { [weak self] url in
      if url.scheme == "omnigent-file-unavailable" {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        if let cited = items?.first(where: { $0.name == "path" })?.value {
          if let target = self?.target(for: cited, explicit: true) {
            self?.open(target)
          } else if let msg = self?.unavailableMessage(for: cited) {
            self?.report?(msg)
          }
        }
        return
      }
      if let target = Target(url: url) { self?.open(target) } else { fallback(url) }
    }
  }
}
extension NativeViewContext {
  /// Session workspace file links, or `nil` to leave cited paths as plain text.
  public var workspaceFileLinks: WorkspaceFileLinks? {
    get { self[TypeKey<WorkspaceFileLinks>.self] }
    set { self[TypeKey<WorkspaceFileLinks>.self] = newValue }
  }
  /// Workspace link resolver used when reading inline images.
  public var workspaceImageLinks: WorkspaceFileLinks? {
    get { self[ImageLinksKey.self] }
    set { self[ImageLinksKey.self] = newValue }
  }
  private enum ImageLinksKey: NativeContextKey {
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
    (self.path, self.line, self.column, self.isFolder) = (path, line, column, isFolder)
  }
  static let scheme = "omnigent-file"
  var url: URL? {
    var (parts, items) = (URLComponents(), [URLQueryItem(name: "path", value: path)])
    if let line { items.append(.init(name: "line", value: String(line))) }
    if let column { items.append(.init(name: "column", value: String(column))) }
    if isFolder { items.append(.init(name: "folder", value: "1")) }
    (parts.scheme, parts.path, parts.queryItems) = (Self.scheme, "open", items)
    return parts.url
  }
  init?(url: URL) {
    guard url.scheme == Self.scheme,
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
      let path = items.first(where: { $0.name == "path" })?.value, !path.isEmpty
    else { return nil }
    func int(_ name: String) -> Int? { items.first { $0.name == name }?.value.flatMap(Int.init) }
    (self.path, line, column) = (path, int("line"), int("column"))
    isFolder = items.contains { $0.name == "folder" && $0.value == "1" }
  }
}
nonisolated enum WorkspacePaths {
  struct Citation: Hashable {
    var path: String
    var line, column: Int?
  }
  static func citation(_ text: String) -> Citation {
    func positive(_ digits: Substring) -> Int? { Int(digits).flatMap { $0 > 0 ? $0 : nil } }
    func make(_ lower: String.Index, _ line: Substring, _ col: Substring?) -> Citation {
      .init(path: String(text[..<lower]), line: positive(line), column: col.flatMap(positive))
    }
    if let hit = text.firstMatch(of: /:(\d+)(?::(\d+)|-(\d+))?$/) {
      return make(hit.range.lowerBound, hit.output.1, hit.output.2)
    }
    if let hit = text.firstMatch(of: /#[Ll](\d+)(?:[Cc](\d+))?(?:-[Ll]?(\d+)(?:[Cc]\d+)?)?$/) {
      return make(hit.range.lowerBound, hit.output.1, hit.output.2)
    }
    return .init(path: text, line: nil, column: nil)
  }
  static func looksLikeRelativePath(_ text: String) -> Bool {
    guard !text.isEmpty, !text.hasPrefix("/"), !text.contains("://"), !text.contains("?"),
      !text.contains("#"), let slash = text.firstIndex(of: "/"), slash > text.startIndex,
      !text[..<slash].contains(where: \.isWhitespace)
    else { return false }
    return isCanonical(text)
  }
  static func resolve(
    _ text: String, root: String?, home: String?, allowHost: Bool = false
  ) -> String? {
    guard !text.isEmpty, !text.contains("://"), !text.contains("?"), !text.contains("#"),
      !text.contains("\\"), text.firstMatch(of: /^[A-Za-z]:/) == nil
    else { return nil }
    var path = text
    if let home, path == "~" || path.hasPrefix("~/") {
      path = trimmingSlashes(home) + path.dropFirst()
    }
    guard path.hasPrefix("/") else { return path.hasPrefix("~") || !isCanonical(path) ? nil : path }
    guard let root, root.hasPrefix("/") else { return nil }
    let prefix = trimmingSlashes(root) + "/"
    guard path.hasPrefix(prefix) else {
      return allowHost && path != root && isCanonical(String(path.dropFirst())) ? path : nil
    }
    let rel = String(path.dropFirst(prefix.count))
    return isCanonical(rel) ? rel : nil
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
    let absPath = cited.path.hasPrefix("/") || cited.path.hasPrefix("~")
    guard explicit || absPath || looksLikeRelativePath(cited.path),
      let path = resolve(cited.path, root: root, home: home, allowHost: allowHost)
    else { return nil }
    return Target(path: path, line: cited.line, column: cited.column)
  }
  static func mayCite(_ code: String) -> Bool {
    let path = citation(code).path
    return looksLikeRelativePath(path)
      || ((path.hasPrefix("/") || path.hasPrefix("~/")) && !path.contains(where: \.isWhitespace))
  }
  static func linkedPath(_ dest: String?) -> String? {
    guard let dest, !dest.isEmpty else { return nil }
    if dest.lowercased().hasPrefix("file://") {
      guard let url = URL(string: dest), url.host()?.isEmpty ?? true else { return nil }
      return url.path(percentEncoded: false) + (url.fragment.map { "#" + $0 } ?? "")
    }
    return isFileDestination(dest) ? dest.removingPercentEncoding ?? dest : nil
  }
  static func isFileDestination(_ dest: String) -> Bool {
    guard !dest.isEmpty, !dest.hasPrefix("#"), !dest.hasPrefix("//") else { return false }
    if let scheme = dest.firstMatch(of: /^[A-Za-z][A-Za-z0-9+.-]*:/) {
      return dest[scheme.range.upperBound...].firstMatch(of: /^\d+(?::\d+|-\d+)?$/) != nil
    }
    return true
  }
  private static func isCanonical(_ rel: String) -> Bool {
    rel.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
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
  static func citedPaths(in blocks: [Self]) -> [CitedPath] {
    var (seen, res) = (Set<CitedPath>(), [] as [CitedPath])
    visitInlineText(in: blocks) { text in
      for run in text.runs {
        guard let cited = run[WorkspacePathAttribute.self] else { continue }
        let path = CitedPath(
          text: cited, explicit: run[WorkspacePathIsExplicitAttribute.self] ?? false)
        if seen.insert(path).inserted { res.append(path) }
      }
    }
    return res
  }
  static func visitInlineText(in blocks: [Self], _ visit: (AStr) -> Void) {
    for blk in blocks {
      switch blk {
      case .paragraph(let text), .heading(_, let text): visit(text)
      case .quote(let inner): visitInlineText(in: inner, visit)
      case .list(_, _, let items): for item in items { visitInlineText(in: item.blocks, visit) }
      case .table(let tbl): for cell in tbl.header + tbl.rows.joined() { visit(cell) }
      case .code, .rule, .html, .image, .math, .videos: break
      }
    }
  }
}
/// Parses and caches large workspace Markdown previews off the main actor.
public actor WorkspaceMarkdownPreviews {
  private static let shared = WorkspaceMarkdownPreviews()
  private let (entryLimit, byteLimit): (Int, Int)
  private let parse: @Sendable (String) -> [MDBlock]
  private var entries: [(source: Data, preview: WorkspaceMarkdownPreview)] = []
  private var retainedBytes = 0
  init(
    entryLimit: Int = 4, byteLimit: Int = 4 * 1024 * 1024,
    parse: @escaping @Sendable (String) -> [MDBlock] = MarkdownParser.parse
  ) { (self.entryLimit, self.byteLimit, self.parse) = (entryLimit, byteLimit, parse) }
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
    let preview = WorkspaceMarkdownPreview(groups: groups.map(\.heading)) { grp, ctx in
      let item = groups[grp.id]
      return MarkdownBlocksView(blocks: item.blocks, precedingBlock: item.previous).makeView(
        in: ctx)
    }
    if entryLimit > 0, bytes.count <= byteLimit {
      while entries.count >= entryLimit || retainedBytes > byteLimit - bytes.count {
        retainedBytes -= entries.removeFirst().source.count
      }
      entries.append((bytes, preview))
      retainedBytes += bytes.count
    }
    return preview
  }
  nonisolated struct BlockGroup {
    let heading: WorkspaceMarkdownPreview.Group
    let blocks: [MDBlock]
    let previous: MDBlock?
  }
  nonisolated static func groups(_ blocks: [MDBlock]) -> [BlockGroup] {
    var (res, start) = ([] as [BlockGroup], blocks.startIndex)
    while start < blocks.endIndex {
      var end = start + 1
      while end < blocks.endIndex, end - start < 32 {
        if case .heading = blocks[end] { break }
        end += 1
      }
      let heading: WorkspaceMarkdownPreview.Group =
        if case .heading(let lvl, let txt) = blocks[start] {
          .init(id: res.count, title: String(txt.characters), level: lvl)
        } else { .init(id: res.count) }
      res.append(
        .init(
          heading: heading, blocks: Array(blocks[start..<end]),
          previous: start > 0 ? blocks[start - 1] : nil))
      start = end
    }
    return res
  }
}
