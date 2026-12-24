public import Foundation
public import Observation
public import OmnigentPlatform
public import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What a workspace folder holds, by name.
nonisolated public struct WorkspaceFolderListing: Hashable, Sendable {
  /// The names of its files.
  public var files: Set<String>
  /// The names of its subfolders.
  public var folders: Set<String>

  /// The host reached the end of the listing.
  public var isComplete: Bool

  /// A listing.
  /// - Parameters:
  ///   - files: The names of its files.
  ///   - folders: The names of its subfolders.
  ///   - isComplete: Whether the listing reached the final page.
  public init(files: Set<String>, folders: Set<String> = [], isComplete: Bool = true) {
    self.files = files
    self.folders = folders
    self.isComplete = isComplete
  }
}

/// Turns workspace file paths in a session's messages into links that open the file in the app,
/// as the web's chat does; an explicit link to a folder shows it in the Files tree. A path links
/// only once a listing of its parent shows it, and each folder is listed once. Absolute and `~/`
/// paths can also link outside the workspace when its owner may browse the host. The host supplies the listing, the image
/// reads and opening.
@MainActor
@Observable
public final class WorkspaceFileLinks {
  /// What a folder listing found.
  private enum Listing {
    case loading
    case entries(WorkspaceFolderListing)
    /// The listing failed; its paths stay plain text (``failures`` keeps why).
    case failed(ContinuousClock.Instant)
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
  struct Scope: Equatable {
    let root: String?
    let home: String?
    let host: Bool
  }
  var scope: Scope { Scope(root: root(), home: home(), host: canBrowseHost()) }

  @ObservationIgnored private let listFolder:
    @MainActor (String) async throws -> WorkspaceFolderListing
  @ObservationIgnored private let readImage: (@MainActor (String) async throws -> Data)?
  @ObservationIgnored private let readFamilyImage: (@MainActor (String) async throws -> Data)?
  /// Reads recordings for the chat's players; `nil` shows a recording link as its title.
  @ObservationIgnored let videoSource: (any WorkspaceDataSource)?
  /// Saves a recording where the person picks; `nil` hides the players' Download.
  @ObservationIgnored let downloadVideo: ((String) -> Void)?
  @ObservationIgnored private let openFile: @MainActor (WorkspaceFileTarget) -> Void
  @ObservationIgnored private var images = BoundedCache<String, Data>(limit: 32)
  private var listings: [String: Listing] = [:]
  /// Folder listings that failed, by folder, for diagnostics.
  public private(set) var failures: [String: String] = [:]

  /// Links over one session workspace.
  /// - Parameters:
  ///   - root: The workspace's absolute root once known, to recognize absolute paths inside it.
  ///   - home: The home directory once known, to expand `~/`.
  ///   - loadLocations: Loads a missing workspace or home directory when a citation needs it.
  ///   - canBrowseHost: Whether the current session owner may open paths outside the workspace.
  ///   - report: Explains a confirmed unavailable link when the person activates it.
  ///   - listFolder: The entries of a workspace-relative or authorized host-absolute folder.
  ///   - readImage: An image file's bytes; `nil` shows workspace images as their alt text.
  ///   - readFamilyImage: A host-absolute image from a server-authorized worker workspace.
  ///   - videoSource: Reads recordings for the chat's players; `nil` shows them as their title.
  ///   - downloadVideo: Saves a recording; `nil` hides the players' Download.
  ///   - open: Opens a file in the app.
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

  /// The workspace-relative path of a cited recording, when it is inside the workspace.
  func videoPath(_ cited: String) -> String? {
    WorkspacePaths.resolve(cited, root: root(), home: home())
  }

  /// The file a cited path opens, or the folder an explicit link shows (as on the web), when
  /// its parent's listing shows it.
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

  /// Lists the folders of `cited` paths not listed yet.
  /// - Parameter cited: Paths as messages cite them, with whether each was an explicit link.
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
        // The message scrolled away; the next view that cites the folder lists it again.
        if listingGeneration == generation { listings[folder] = nil }
        return
      } catch {
        // A path whose folder cannot be listed stays plain text, as on the web.
        guard scope == checking && listingGeneration == generation else { return }
        listings[folder] = .failed(.now)
        failures[folder] = String(describing: error)
      }
    }
  }

  /// Opens `target` in the app.
  func open(_ target: WorkspaceFileTarget) {
    guard
      !target.path.hasPrefix("/")
        || (canBrowseHost() && candidate(target.path, explicit: true) != nil)
    else { return }
    openFile(target)
  }

  /// The full path to put on the clipboard for this citation, or the written path if unresolved.
  func copyPath(for citation: String) -> String {
    WorkspacePaths.copyPath(citation, root: root(), home: home())
  }

  /// Whether workspace images can be shown.
  var readsImages: Bool { readImage != nil }

  /// Distinguishes the same citation before and after the workspace root becomes known.
  func imageKey(_ cited: String) -> String {
    if cited.prefix(5).lowercased() == "data:" { return cited }
    return (root() ?? "") + "\u{0}" + cited
  }

  private func imagePath(_ cited: String, allowHost: Bool) -> String? {
    var citation = cited[...]
    while citation.hasPrefix("./") { citation = citation.dropFirst(2) }
    return WorkspacePaths.resolve(
      String(citation), root: root(), home: home(), allowHost: allowHost)
  }

  /// A file operand from a tool. The viewer reads it on demand within the session's file scope.
  func toolFileTarget(_ path: String) -> WorkspaceFileTarget? {
    guard path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
    return WorkspacePaths.resolve(path, root: root(), home: home(), allowHost: canBrowseHost())
      .map { WorkspaceFileTarget(path: $0) }
  }

  /// The viewer may open an unpreviewable raster path on an explicit click.
  func imageTarget(_ cited: String) -> WorkspaceFileTarget? {
    guard readsImages, root() != nil, let path = imagePath(cited, allowHost: canBrowseHost()) else {
      return nil
    }
    switch URL(filePath: path).pathExtension.lowercased() {
    case "png", "jpg", "jpeg", "gif", "webp", "avif", "bmp": return WorkspaceFileTarget(path: path)
    default: return nil
    }
  }

  /// An image's bytes, read once per path and workspace.
  func image(at cited: String) async throws -> Data {
    guard let path = imagePath(cited, allowHost: readFamilyImage != nil),
      let read = path.hasPrefix("/") ? readFamilyImage : readImage
    else {
      throw WorkspaceImageError.notInWorkspace
    }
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
}

extension NativeViewContext {
  /// The session's workspace file links; `nil` leaves paths as plain text.
  public var workspaceFileLinks: WorkspaceFileLinks? {
    get { self[WorkspaceFileLinksOption.self] }
    set { self[WorkspaceFileLinksOption.self] = newValue }
  }

  private enum WorkspaceFileLinksOption: NativeContextKey {
    static let defaultValue: WorkspaceFileLinks? = nil
  }

  /// Reads images as the displayed conversation, even if its parent hosts the Files panel.
  public var workspaceImageLinks: WorkspaceFileLinks? {
    get { self[WorkspaceImageLinksOption.self] }
    set { self[WorkspaceImageLinksOption.self] = newValue }
  }

  private enum WorkspaceImageLinksOption: NativeContextKey {
    static let defaultValue: WorkspaceFileLinks? = nil
  }
}

extension WorkspaceFileLinks {
  /// `text` with each cited path that exists linked to open it.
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

  /// The interactive destination, including feedback for an explicit link the host proved missing.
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

  /// Routes in-app file links to ``open(_:)`` and every other link to `fallback`.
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
      return
    }
  }
}

/// A workspace file a message cites, with the position it names (`src/app.ts:12:5`), or a
/// folder an explicit link names.
nonisolated public struct WorkspaceFileTarget: Hashable, Sendable {
  /// Workspace-relative path, or an owner's verified host-absolute location.
  public var path: String
  /// 1-based line, when cited.
  public var line: Int?
  /// 1-based column, when cited.
  public var column: Int?
  /// The path is a folder, to show in the Files tree.
  public var isFolder: Bool

  /// A target.
  /// - Parameters:
  ///   - path: Workspace-relative or host-absolute location.
  ///   - line: 1-based line.
  ///   - column: 1-based column.
  ///   - isFolder: The path is a folder.
  public init(path: String, line: Int? = nil, column: Int? = nil, isFolder: Bool = false) {
    self.path = path
    self.line = line
    self.column = column
    self.isFolder = isFolder
  }

  static let scheme = "omnigent-file"

  /// The in-app link a markdown span carries to open this file.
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

  /// The target an in-app file link names, or `nil` for any other URL.
  init?(url: URL) {
    guard url.scheme == Self.scheme,
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
      let path = items.first(where: { $0.name == "path" })?.value, !path.isEmpty
    else { return nil }
    self.path = path
    line = items.first(where: { $0.name == "line" })?.value.flatMap { Int($0) }
    column = items.first(where: { $0.name == "column" })?.value.flatMap { Int($0) }
    isFolder = items.contains { $0.name == "folder" && $0.value == "1" }
  }
}

/// Recognizes workspace file paths in agent markdown, as the web's chat renderer does
/// (`splitWorkspaceFileCitation`, `looksLikeWorkspaceFilePath`, `resolveChatFilePath`).
nonisolated enum WorkspacePaths {
  /// A cited path and the position after it.
  struct Citation: Hashable {
    var path: String
    var line: Int?
    var column: Int?
  }

  /// Splits a trailing `:12`, `:12:5`, `:12-18` or `#L12C5` position off `text`.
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

  /// Whether inline code reads as a relative file path worth checking: a parent segment, no
  /// whitespace before the first slash (that is a command), no URL, query, fragment or
  /// traversal.
  static func looksLikeRelativePath(_ text: String) -> Bool {
    guard !text.isEmpty, !text.hasPrefix("/"), !text.contains("://"), !text.contains("?"),
      !text.contains("#"), let slash = text.firstIndex(of: "/"), slash > text.startIndex,
      !text[..<slash].contains(where: \.isWhitespace)
    else { return false }
    return isCanonical(text)
  }

  /// `text` as a workspace-relative path: a relative path as is, an absolute or `~` path under
  /// `root` without the root. `nil` for URLs, Windows paths, traversal, the root itself and
  /// anything outside it unless the caller can resolve host paths.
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
    guard path.hasPrefix("/") else {
      return path.hasPrefix("~") || !isCanonical(path) ? nil : path
    }
    guard let root, root.hasPrefix("/") else { return nil }
    let prefix = trimmingSlashes(root) + "/"
    guard path.hasPrefix(prefix) else {
      guard allowHost, path != root, isCanonical(String(path.dropFirst())) else { return nil }
      return path
    }
    let relative = String(path.dropFirst(prefix.count))
    return isCanonical(relative) ? relative : nil
  }

  /// A copy names the location without opening it or checking that it exists.
  static func copyPath(_ text: String, root: String?, home: String?) -> String {
    let cited = citation(text).path
    guard let path = resolve(cited, root: root, home: home, allowHost: true) else { return cited }
    guard !path.hasPrefix("/"), let root, root.hasPrefix("/") else { return path }
    return trimmingSlashes(root) + "/" + path
  }

  /// The target `text` cites when it can name a workspace file: inline code must look like a
  /// path; an explicit link may be any relative or absolute path.
  static func target(
    _ text: String, explicit: Bool, root: String?, home: String?, allowHost: Bool = false
  )
    -> WorkspaceFileTarget?
  {
    var cited = citation(text)
    // A link may name a folder with a trailing slash (`[src](src/)`).
    if explicit, cited.path.count > 1, cited.path.hasSuffix("/") { cited.path.removeLast() }
    let isAbsolute = cited.path.hasPrefix("/") || cited.path.hasPrefix("~")
    guard explicit || isAbsolute || looksLikeRelativePath(cited.path),
      let path = resolve(cited.path, root: root, home: home, allowHost: allowHost)
    else { return nil }
    return WorkspaceFileTarget(path: path, line: cited.line, column: cited.column)
  }

  /// Whether inline code may name a file: path-shaped relative text, or an absolute or `~/`
  /// path (checked against the workspace root later).
  static func mayCite(_ code: String) -> Bool {
    let path = citation(code).path
    return looksLikeRelativePath(path)
      || ((path.hasPrefix("/") || path.hasPrefix("~/")) && !path.contains(where: \.isWhitespace))
  }

  /// The path a link destination names: a file path (percent-decoded) or a `file://` URL's
  /// path, with any position kept. `nil` for URLs and anchors.
  static func linkedPath(_ destination: String?) -> String? {
    guard let destination, !destination.isEmpty else { return nil }
    if destination.lowercased().hasPrefix("file://") {
      guard let url = URL(string: destination), url.host()?.isEmpty ?? true else {
        return nil
      }
      let position = url.fragment.map { "#" + $0 } ?? ""
      return url.path(percentEncoded: false) + position
    }
    guard isFileDestination(destination) else { return nil }
    return destination.removingPercentEncoding ?? destination
  }

  /// Whether a link destination is a file path rather than a URL or an in-page anchor.
  static func isFileDestination(_ destination: String) -> Bool {
    if destination.hasPrefix("#") || destination.hasPrefix("//") { return false }
    // `name:` is a URL scheme unless it is a position (`notes.md:12`).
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

/// The workspace path a markdown span cites, before anyone checked that it exists.
nonisolated enum WorkspacePathAttribute: AttributedStringKey {
  typealias Value = String
  static let name = "omnigent.workspacePath"
}

/// Whether the cited path came from an explicit markdown link (any path) or inline code (only
/// path-shaped text).
nonisolated enum WorkspacePathIsExplicitAttribute: AttributedStringKey {
  typealias Value = Bool
  static let name = "omnigent.workspacePathIsExplicit"
}

/// A path a message cites, as found in the markdown.
nonisolated struct CitedPath: Hashable, Sendable {
  var text: String
  var explicit: Bool
}

nonisolated extension MarkdownBlock {
  /// Every path the blocks cite, in order, without repeats.
  static func citedPaths(in blocks: [MarkdownBlock]) -> [CitedPath] {
    var seen = Set<CitedPath>()
    var result: [CitedPath] = []
    func add(_ text: AttributedString) {
      for run in text.runs {
        guard let cited = run[WorkspacePathAttribute.self] else { continue }
        let path = CitedPath(
          text: cited, explicit: run[WorkspacePathIsExplicitAttribute.self] ?? false)
        if seen.insert(path).inserted { result.append(path) }
      }
    }
    visitInlineText(in: blocks, add)
    return result
  }

  /// Visits all rendered inline text in document order, including nested containers and tables.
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

/// Prepares large workspace previews away from the UI thread. Cached groups contain only
/// parsed source; images, links and actions resolve in the currently mounted workspace.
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

  /// The prepared document shared by reopened file previews.
  /// - Parameter source: The exact file contents.
  /// - Returns: Preview groups in reading order, or nil when cancelled.
  nonisolated public static func cachedPreview(_ source: String) async -> WorkspaceMarkdownPreview?
  {
    await shared.prepare(source)
  }

  /// Parses a document once and retains recently opened previews within both size bounds.
  /// - Parameter source: The exact file contents.
  /// - Returns: Preview groups in reading order, or nil when the caller left during preparation.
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
      return MarkdownBlocksView(blocks: item.blocks, precedingBlock: item.previous)
        .makeView(in: context)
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

  /// Split only between parsed top-level blocks. A heading starts its own scroll target.
  nonisolated static func groups(_ blocks: [MarkdownBlock]) -> [BlockGroup] {
    var result: [BlockGroup] = []
    var start = blocks.startIndex
    while start < blocks.endIndex {
      var end = start + 1
      while end < blocks.endIndex, end - start < 32 {
        if case .heading = blocks[end] { break }
        end += 1
      }
      let heading: WorkspaceMarkdownPreview.Group
      if case .heading(let level, let text) = blocks[start] {
        heading = .init(id: result.count, title: String(text.characters), level: level)
      } else {
        heading = .init(id: result.count)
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
