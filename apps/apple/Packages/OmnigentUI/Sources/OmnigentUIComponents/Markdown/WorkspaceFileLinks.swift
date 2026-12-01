public import Foundation
public import Observation
public import OmnigentWorkspaceUI
public import SwiftUI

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

/// A path a message cites, as found in the markdown.
nonisolated struct CitedPath: Hashable, Sendable {
  var text: String
  var explicit: Bool
}

extension EnvironmentValues {
  /// The session's workspace file links; `nil` leaves paths as plain text.
  @Entry public var workspaceFileLinks: WorkspaceFileLinks?

  /// Reads images as the displayed conversation, even if its parent hosts the Files panel.
  @Entry public var workspaceImageLinks: WorkspaceFileLinks?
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
      linked[run.range].underlineStyle = .single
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
  func openURLAction(fallback: OpenURLAction) -> OpenURLAction {
    OpenURLAction { [weak self] url in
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
        return .handled
      }
      guard let target = WorkspaceFileTarget(url: url) else {
        fallback(url)
        return .handled
      }
      self?.open(target)
      return .handled
    }
  }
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
