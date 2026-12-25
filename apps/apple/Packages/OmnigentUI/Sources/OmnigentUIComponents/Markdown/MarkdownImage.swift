public import Foundation
import ImageIO
import OmnigentPlatform
import OmnigentWorkspaceUI
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

nonisolated enum MarkdownImageSource: Hashable {
  case workspace(String)
  case data(mimeType: String, base64: Substring)
  static let maxDataBytes = 10 * 1024 * 1024
  private static let rasterTypes: Set<String> = [
    "image/png", "image/jpeg", "image/jpg", "image/gif", "image/webp",
  ]
  init?(_ source: String) {
    if source.prefix(5).lowercased() == "data:" {
      guard let comma = source.firstIndex(of: ","),
        case let header = source[source.index(source.startIndex, offsetBy: 5)..<comma].lowercased(),
        header.hasSuffix(";base64"), Self.rasterTypes.contains(String(header.dropLast(7)))
      else { return nil }
      self = .data(
        mimeType: String(header.dropLast(7)), base64: source[source.index(after: comma)...])
      return
    }
    guard let path = WorkspacePaths.linkedPath(source) else { return nil }
    self = .workspace(path)
  }
  var suggestedName: String? { if case .workspace(let path) = self { path } else { nil } }
  @MainActor static func failureTarget(
    _ source: String, viewer: WorkspaceFileLinks?, reader: WorkspaceFileLinks?
  ) -> WorkspaceFileTarget? {
    guard let viewer, viewer === reader, let path = Self(source)?.suggestedName,
      WorkspacePaths.isFileDestination(source)
    else { return nil }
    return viewer.imageTarget(path)
  }
  @MainActor static func read(_ source: String, using links: WorkspaceFileLinks?) async throws
    -> Data
  {
    switch Self(source) {
    case .data(_, let base64): return try await Self.decode(base64)
    case .workspace(let path):
      guard let links, links.readsImages else { throw MarkdownImageError.unavailable }
      return try await links.image(at: path)
    case nil: throw MarkdownImageError.undecodable
    }
  }
  @concurrent static func decode(_ base64: Substring) async throws -> Data {
    try Task.checkCancellation()
    guard base64.utf8.count <= ((maxDataBytes + 2) / 3) * 4 else {
      throw MarkdownImageError.tooLarge
    }
    guard let data = Data(base64Encoded: String(base64), options: .ignoreUnknownCharacters) else {
      throw MarkdownImageError.undecodable
    }
    guard data.count <= maxDataBytes else { throw MarkdownImageError.tooLarge }
    return data
  }
}

/// Errors reported when a workspace image cannot be displayed.
nonisolated public enum WorkspaceImageError: LocalizedError {
  /// The source is outside the session workspace.
  case notInWorkspace
  /// The file is not a supported image format.
  case notAnImage
  /// Localized placeholder text describing the failure.
  public var errorDescription: String? {
    switch self {
    case .notInWorkspace: "The image is not a file in this session's workspace."
    case .notAnImage: "The file is not an image this app can show."
    }
  }
}
nonisolated enum MarkdownImageError: LocalizedError {
  case tooLarge, undecodable, unavailable
  var errorDescription: String? {
    switch self {
    case .tooLarge: "The image is larger than 10 MB."
    case .undecodable: "The image data could not be decoded."
    case .unavailable: "Workspace images are not available here."
    }
  }
}
struct MarkdownImageView {
  let source: String
  let alt: String
  var failure: String?
  func makeView(in context: NativeViewContext, reusing previous: NativeView? = nil) -> NativeView {
    if let failure { return unavailable(failure, in: context) }
    if let attachment = PullRequestMarkdownAttachment(source) {
      return PullRequestMarkdownImage(attachment: attachment, alt: alt).makeView(in: context)
    }
    let links = context.workspaceImageLinks
    return LoadedImageView(
      id: links?.imageKey(source) ?? source, alt: alt,
      suggestedName: MarkdownImageSource(source)?.suggestedName,
      load: { try await MarkdownImageSource.read(source, using: links) },
      unavailable: { unavailable($0, in: context) }
    ).makeView(in: context, reusing: previous)
  }
  private func unavailable(_ reason: String, in context: NativeViewContext) -> NativeView {
    let viewer = context.workspaceFileLinks
    let surface = NativeStack(
      .horizontal,
      insets: ContentInsets(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    surface.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: Theme.Radius.small)
    let description: String
    let message: NativeView
    if let target = MarkdownImageSource.failureTarget(
      source, viewer: viewer, reader: context.workspaceImageLinks), let viewer
    {
      message = ContentAction(
        URL(filePath: target.path).lastPathComponent, symbol: "photo", in: context
      ) { viewer.open(target) }
      message.identify("chat-image-open-file")
      description = "Open \(target.path)"
    } else {
      let title = alt.isEmpty ? "Image" : alt
      message = contentLabel(title, font: context.font(.callout), color: .secondaryText)
      description = "\(title), not shown: \(reason)"
    }
    message.configureAccessibility(label: description, help: reason)
    message.setToolTip(reason)
    surface.append(message, share: 1)
    return surface
  }
}
struct LoadedImageView {
  let id: String
  let alt: String
  var suggestedName: String?
  var isCurrent: (@MainActor () -> Bool)?
  let load: @MainActor () async throws -> Data
  let unavailable: @MainActor (String) -> NativeView
  func makeView(in context: NativeViewContext, reusing previous: NativeView? = nil) -> NativeView {
    let slot = previous as? ImageSlot ?? ImageSlot(frame: .zero)
    slot.show(self, in: context)
    return slot
  }
}
private final class ImageSlot: NativeSlot {
  private struct Source: Equatable {
    let id: String
    let suggestedName: String?
    let reader: ObjectIdentifier?
    let scope: WorkspaceFileLinks.Scope?
    let attachments: ObjectIdentifier?
  }
  private var source: Source?
  private var request: Task<Void, Never>?
  private var image: LoadedImageView?
  private var context = NativeViewContext()
  private var photo: Photo?
  private var failure: String?
  isolated deinit { request?.cancel() }
  #if os(macOS)
    private typealias Photo = MacChatPhoto
  #else
    private typealias Photo = MobileChatPhoto
  #endif
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    photo == nil && failure == nil
      ? ChatImageZoom.placeholderSize(width: limit.width ?? 160) : super.preferredSize(in: limit)
  }
  func show(_ image: LoadedImageView, in context: NativeViewContext) {
    (self.image, self.context) = (image, context)
    let key = Source(
      id: image.id, suggestedName: image.suggestedName,
      reader: context.workspaceImageLinks.map(ObjectIdentifier.init),
      scope: context.workspaceImageLinks?.scope,
      attachments: context.attachmentPreviews.map(ObjectIdentifier.init))
    guard source != key else {
      refresh()
      return
    }
    request?.cancel()
    (source, photo, failure) = (key, nil, nil)
    refresh()
    request = Task { [weak self] in
      do {
        let data = try await image.load()
        try Task.checkCancellation()
        if image.isCurrent?() == false { throw CancellationError() }
        #if os(macOS)
          let preview = try await MacChatPhoto.preview(from: data)
          try Task.checkCancellation()
          if image.isCurrent?() == false { throw CancellationError() }
          self?.photo = MacChatPhoto(data: data, image: preview, suggestedName: image.suggestedName)
        #else
          let loaded = try MobileChatPhoto(
            data: data, suggestedName: image.suggestedName, scale: context.displayScale)
          self?.photo = loaded
          self?.refresh()
          try await loaded.preparePreview()
          try Task.checkCancellation()
        #endif
        self?.refresh()
      } catch is CancellationError {
        guard !Task.isCancelled, image.isCurrent?() == false else { return }
        self?.failure = ""
        self?.refresh()
      } catch {
        guard !Task.isCancelled else { return }
        self?.failure = error.localizedDescription
        self?.refresh()
      }
    }
  }
  private func refresh() {
    guard let image else { return }
    if let failure {
      content = image.unavailable(failure)
      return
    }
    #if os(macOS)
      guard let photo else {
        content = LoadingCaptionView(title: "Loading image \(image.alt)")
        return
      }
      install(
        MacMarkdownImagePreview(photo: photo, title: image.alt, allowsAction: image.isCurrent))
    #else
      install(MobileMarkdownImagePreview(photo: photo, title: image.alt, image: photo?.preview))
    #endif
  }
  private func install<Preview: NativeControlConfiguration>(_ preview: Preview) {
    if let current = content as? BoundControl<Preview> {
      current.apply(preview, in: context)
      invalidateMeasurement()
    } else {
      content = preview.makeView(in: context)
    }
  }
}
nonisolated enum ChatImageZoom {
  static let minimum: CGFloat = 0.25
  static let maximum: CGFloat = 8
  static func clamped(_ value: CGFloat) -> CGFloat { min(max(value, minimum), maximum) }
  static func stepped(_ scale: CGFloat, zoomIn: Bool) -> CGFloat {
    clamped(zoomIn ? scale * 1.5 : scale / 1.5)
  }
  static func placeholderSize(width: CGFloat) -> CGSize {
    CGSize(width: min(max(width, 0), 160), height: 120)
  }
  static func inlineSize(_ natural: CGSize, width: CGFloat, reserved: CGFloat) -> CGSize {
    let image = fitted(natural, in: CGSize(width: min(max(width - reserved, 0), 560), height: 256))
    return CGSize(
      width: min(width, max(28, ceil(image.width)) + reserved), height: max(28, ceil(image.height)))
  }
  static func fitted(_ size: CGSize, in bounds: CGSize) -> CGSize {
    guard size.width > 0, size.height > 0 else { return bounds }
    let ratio = min(bounds.width / size.width, bounds.height / size.height, 1)
    return CGSize(width: size.width * ratio, height: size.height * ratio)
  }
}
@MainActor
final class ScopedImageCache {
  static let shared = ScopedImageCache()
  struct Page: Hashable {
    let scope: [String]
    let generation = UUID()
  }
  private struct Key: Hashable {
    let page: Page
    let address: String
  }
  private struct Pending {
    let read: @MainActor () async throws -> Data
    var waiters: [UUID: CheckedContinuation<Data, any Error>]
  }
  private let maxImages: Int
  private let maxBytes: Int
  private var holders: [[String]: (page: Page, count: Int)] = [:]
  private var kept: [(key: Key, data: Data)] = []
  private var keptBytes = 0
  private var queue: [Key] = []
  private var pending: [Key: Pending] = [:]
  private var running: [Key: Task<Void, Never>] = [:]
  init(maxImages: Int = 50, maxBytes: Int = 64 * 1_024 * 1_024) {
    (self.maxImages, self.maxBytes) = (maxImages, maxBytes)
  }
  func retain(_ scope: [String]) -> Page {
    let holder = holders[scope]
    let page = holder?.page ?? Page(scope: scope)
    holders[scope] = (page, (holder?.count ?? 0) + 1)
    return page
  }
  func release(_ page: Page) {
    guard let holder = holders[page.scope], holder.page == page else { return }
    if holder.count > 1 {
      holders[page.scope] = (page, holder.count - 1)
      return
    }
    holders.removeValue(forKey: page.scope)
    kept.removeAll {
      guard $0.key.page == page else { return false }
      keptBytes -= $0.data.count
      return true
    }
    queue.removeAll { $0.page == page }
    for key in pending.keys.filter({ $0.page == page }) {
      running[key]?.cancel()
      if let request = pending.removeValue(forKey: key) {
        for waiter in request.waiters.values { waiter.resume(throwing: CancellationError()) }
      }
    }
  }
  func forget(_ address: String, on page: Page) {
    let key = Key(page: page, address: address)
    if let index = kept.firstIndex(where: { $0.key == key }) {
      keptBytes -= kept.remove(at: index).data.count
    }
  }
  func image(_ address: String, on page: Page, read: @escaping @MainActor () async throws -> Data)
    async throws -> Data
  {
    try Task.checkCancellation()
    guard holders[page.scope]?.page == page else { throw CancellationError() }
    let key = Key(page: page, address: address)
    if let index = kept.firstIndex(where: { $0.key == key }) {
      let hit = kept.remove(at: index)
      kept.append(hit)
      return hit.data
    }
    let id = UUID()
    let data: Data = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { waiter in
        if pending[key] != nil {
          pending[key]?.waiters[id] = waiter
        } else {
          pending[key] = Pending(read: read, waiters: [id: waiter])
          queue.append(key)
          startReads()
        }
      }
    } onCancel: {
      Task { @MainActor in self.cancelWaiter(id, for: key) }
    }
    try Task.checkCancellation()
    guard holders[page.scope]?.page == page else { throw CancellationError() }
    return data
  }
  private func cancelWaiter(_ id: UUID, for key: Key) {
    guard let waiter = pending[key]?.waiters.removeValue(forKey: id) else { return }
    waiter.resume(throwing: CancellationError())
    if pending[key]?.waiters.isEmpty == true, running[key] == nil {
      pending.removeValue(forKey: key)
      queue.removeAll { $0 == key }
    }
  }
  private func startReads() {
    while running.count < 2, !queue.isEmpty {
      let key = queue.removeFirst()
      guard let read = pending[key]?.read else { continue }
      running[key] = Task {
        do { finish(key, result: .success(try await read())) } catch {
          finish(key, result: .failure(error))
        }
      }
    }
  }
  private func finish(_ key: Key, result: Result<Data, any Error>) {
    running.removeValue(forKey: key)
    if let request = pending.removeValue(forKey: key) {
      if case .success(let bytes) = result, bytes.count <= maxBytes, maxImages > 0 {
        kept.append((key, bytes))
        keptBytes += bytes.count
        while kept.count > maxImages || keptBytes > maxBytes {
          keptBytes -= kept.removeFirst().data.count
        }
      }
      for waiter in request.waiters.values { waiter.resume(with: result) }
    }
    startReads()
  }
}
nonisolated struct ChatImageExport {
  let data: Data
  let type: UTType
  let filename: String
  init?(data: Data, suggestedName: String?) {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
      type.conforms(to: .image), !type.conforms(to: .svg), let ext = type.preferredFilenameExtension
    else { return nil }
    (self.data, self.type) = (data, type)
    let leaf =
      (suggestedName ?? "").replacingOccurrences(of: "\\", with: "/")
      .split(separator: "/").last.map(String.init) ?? ""
    let clean = leaf.components(separatedBy: .controlCharacters).joined()
      .replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
    let stem = clean.isEmpty || clean == "." || clean == ".." ? "image" : String(clean.prefix(180))
    let existing = URL(fileURLWithPath: stem).pathExtension.lowercased()
    filename =
      !existing.isEmpty && UTType(filenameExtension: existing) == type ? stem : "\(stem).\(ext)"
  }
}
nonisolated struct ChatImageThumbnail: Sendable {
  let pixels: CGImage
  let natural: CGSize
  @concurrent static func decode(_ data: Data, displayScale: CGFloat = 2) async -> Self? {
    Source(data)?.thumbnail(displayScale: displayScale)
  }
  nonisolated struct Source {
    private let image: CGImageSource
    let natural: CGSize
    init?(_ data: Data) {
      guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil),
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
        let height = properties[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0
      else { return nil }
      let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
      (natural, image) = (
        rotated ? CGSize(width: height, height: width) : CGSize(width: width, height: height),
        source
      )
    }
    func thumbnail(displayScale: CGFloat) -> ChatImageThumbnail? {
      guard !Task.isCancelled else { return nil }
      let fitted = ChatImageZoom.fitted(natural, in: CGSize(width: 560, height: 256))
      let maxPixels = min(
        max(natural.width, natural.height), max(1, displayScale) * max(fitted.width, fitted.height))
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max(1, ceil(maxPixels)),
      ]
      return CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary).map {
        ChatImageThumbnail(pixels: $0, natural: natural)
      }
    }
  }
}
nonisolated enum MarkdownVideoSource: Hashable, Sendable {
  case workspace(String)
  case remote(URL)
  static let extensions: Set<String> = ["mp4", "webm", "mov", "m4v", "ogv"]
  init?(_ destination: String) {
    let address = destination.hasPrefix("//") ? "https:" + destination : destination
    if let url = MarkdownParser.safeURL(address) {
      guard url.scheme?.lowercased() != "mailto", Self.isVideoName(url.path()) else { return nil }
      self = .remote(url)
      return
    }
    guard let path = WorkspacePaths.linkedPath(destination), Self.isVideoName(path) else {
      return nil
    }
    self = .workspace(path)
  }
  static func isVideoName(_ path: String) -> Bool {
    let path = path.prefix { $0 != "?" && $0 != "#" }
    guard let file = path.split(separator: "/", omittingEmptySubsequences: false).last,
      let dot = file.lastIndex(of: "."), dot != file.startIndex
    else { return false }
    return extensions.contains(file[file.index(after: dot)...].lowercased())
  }
}
nonisolated extension MarkdownBlock {
  func mediaLabel(namingSource: Bool) -> String {
    switch self {
    case .image(let source, let alt):
      let name = alt.isEmpty && namingSource ? source : alt
      return name.isEmpty ? "[Image]" : "[Image: \(name)]"
    case .videos(let videos): return videos.map { "[Video: \($0.title)]" }.joined(separator: " ")
    default: return "[Media]"
    }
  }
}
struct MarkdownVideoRow {
  let videos: [MarkdownVideoLink]
  func makeView(in context: NativeViewContext) -> NativeView {
    let view = VideoStrip(frame: .zero)
    view.observe(videos, in: context)
    return view
  }
  static func playable(_ videos: [MarkdownVideoLink], with links: WorkspaceFileLinks?)
    -> [MarkdownVideoLink]
  {
    var seen: Set<MarkdownVideoSource> = []
    return videos.compactMap { video in
      var source = video.source
      if case .workspace(let cited) = source {
        guard let links, links.videoSource != nil,
          let target = links.target(for: cited, explicit: true), !target.isFolder,
          links.videoPath(cited) != nil
        else { return nil }
        source = .workspace(target.path)
      }
      return seen.insert(source).inserted ? MarkdownVideoLink(source, title: video.title) : nil
    }
  }
}
private final class VideoStrip: NativeSlot {
  private let observation = NativeObservation()
  private var row: VideoPlayers?
  func observe(_ videos: [MarkdownVideoLink], in context: NativeViewContext) {
    identify("markdown.videos")
    let links = context.workspaceFileLinks
    observation.bind(
      { MarkdownVideoRow.playable(videos, with: links) },
      update: { [weak self] resolved in
        guard let self else { return }
        let players: [NativeView] = resolved.compactMap { video in
          switch video.source {
          case .remote(let url):
            return RemoteVideoView(
              url: url, title: video.title.isEmpty ? "Video recording" : video.title
            ).makeView(in: context)
          case .workspace(let path):
            guard let links, let source = links.videoSource else { return nil }
            return WorkspaceVideoView(
              path: path, source: source, download: links.downloadVideo, compact: true,
              title: video.title
            ) { links.open(WorkspaceFileTarget(path: path)) }.makeView(in: context)
          }
        }
        guard !players.isEmpty else {
          (row, content) = (nil, nil)
          return
        }
        let next = VideoPlayers(players: players) { [weak self] in self?.bounds.width }
        (row, content) = (next, NativeScrollPane(content: next, axis: .horizontal))
      })
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = row?.playerSize(for: limit.width) ?? .zero
    return CGSize(width: limit.width ?? size.width, height: size.height)
  }
}
private final class VideoPlayers: NativeLayoutView {
  private let players: [NativeView]
  private let viewport: () -> CGFloat?
  private let spacing = Theme.Spacing.medium
  init(players: [NativeView], viewport: @escaping () -> CGFloat?) {
    (self.players, self.viewport) = (players, viewport)
    super.init(frame: .zero)
    for player in players { addSubview(player) }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func playerSize(for available: CGFloat?) -> CGSize {
    let width = min(320, max(1, available ?? 320))
    return CGSize(
      width: width, height: players.map { $0.contentSizeThatFits(width: width).height }.max() ?? 0)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = playerSize(for: viewport())
    return CGSize(
      width: size.width * CGFloat(players.count) + spacing * CGFloat(players.count - 1),
      height: size.height)
  }
  override func arrange(in rect: CGRect) {
    let width = min(320, max(1, viewport() ?? rect.width))
    for (index, player) in players.enumerated() {
      player.place(x: CGFloat(index) * (width + spacing), y: 0, width: width, height: rect.height)
    }
  }
}
