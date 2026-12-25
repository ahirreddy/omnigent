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
private typealias Src = MarkdownImageSource
private typealias ImgErr = MarkdownImageError
private typealias Links = WorkspaceFileLinks

nonisolated enum MarkdownImageSource: Hashable {
  case workspace(String)
  case data(mimeType: String, base64: Substring)
  static let maxDataBytes = 10 * 1024 * 1024
  private static let rasterTypes: Set<String> = [
    "image/png", "image/jpeg", "image/jpg", "image/gif", "image/webp",
  ]
  init?(_ source: String) {
    if source.prefix(5).lowercased() == "data:" {
      guard let comma = source.firstIndex(of: ",") else { return nil }
      let hdr = source[source.index(source.startIndex, offsetBy: 5)..<comma].lowercased()
      let mime = String(hdr.dropLast(7))
      guard hdr.hasSuffix(";base64"), Self.rasterTypes.contains(mime) else { return nil }
      self = .data(mimeType: mime, base64: source[source.index(after: comma)...])
    } else if let path = WorkspacePaths.linkedPath(source) {
      self = .workspace(path)
    } else {
      return nil
    }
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
  @MainActor static func read(_ source: String, using links: WorkspaceFileLinks?) async throws -> Data {
    switch Self(source) {
    case .data(_, let base64): return try await Self.decode(base64)
    case .workspace(let path):
      guard let links, links.readsImages else { throw ImgErr.unavailable }
      return try await links.image(at: path)
    case nil: throw ImgErr.undecodable
    }
  }
  @concurrent static func decode(_ base64: Substring) async throws -> Data {
    try Task.checkCancellation()
    if base64.utf8.count > ((maxDataBytes + 2) / 3) * 4 { throw ImgErr.tooLarge }
    guard let data = Data(base64Encoded: String(base64), options: .ignoreUnknownCharacters) else {
      throw ImgErr.undecodable
    }
    if data.count > maxDataBytes { throw ImgErr.tooLarge }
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
    self == .notInWorkspace
      ? "The image is not a file in this session's workspace."
      : "The file is not an image this app can show."
  }
}
nonisolated enum MarkdownImageError: LocalizedError, CaseIterable {
  case tooLarge, undecodable, unavailable
  var errorDescription: String? {
    pick(
      "The image is larger than 10 MB.", "The image data could not be decoded.",
      "Workspace images are not available here.")
  }
}
struct MarkdownImageView {
  let source, alt: String
  var failure: String?
  func makeView(in ctx: TabCtx, reusing prev: NativeView? = nil) -> NativeView {
    if let failure { return unavailable(failure, in: ctx) }
    if let att = PullRequestMarkdownAttachment(source) {
      return PullRequestMarkdownImage(attachment: att, alt: alt).makeView(in: ctx)
    }
    let links = ctx.workspaceImageLinks
    return LoadedImageView(
      id: links?.imageKey(source) ?? source, alt: alt, suggestedName: Src(source)?.suggestedName,
      load: { try await Src.read(source, using: links) }, unavailable: { unavailable($0, in: ctx) }
    ).makeView(in: ctx, reusing: prev)
  }
  private func unavailable(_ reason: String, in ctx: TabCtx) -> NativeView {
    let viewer = ctx.workspaceFileLinks
    let target = Src.failureTarget(source, viewer: viewer, reader: ctx.workspaceImageLinks)
    let (msg, desc): (NativeView, String)
    if let target, let viewer {
      let name = URL(filePath: target.path).lastPathComponent
      msg = ContentAction(name, symbol: "photo", in: ctx) { viewer.open(target) }
        .named("chat-image-open-file")
      desc = "Open \(target.path)"
    } else {
      let title = alt.nilIfEmpty ?? "Image"
      msg = ctx.muted(title)
      desc = "\(title), not shown: \(reason)"
    }
    msg.a11y(label: desc, help: reason)
    msg.setToolTip(reason)
    return NativeStack.spread(msg, insets: .edges(Gap.medium, Gap.small))
      .card(.card(tint: .hover), radius: Theme.Radius.small, in: ctx)
  }
}
struct LoadedImageView {
  let id, alt: String
  var suggestedName: String?
  var isCurrent: (@MainActor () -> Bool)?
  let load: @MainActor () async throws -> Data
  let unavailable: @MainActor (String) -> NativeView
  func makeView(in ctx: TabCtx, reusing prev: NativeView? = nil) -> NativeView {
    (prev as? ImageSlot ?? ImageSlot(frame: .zero)).tabWith { $0.show(self, in: ctx) }
  }
}
private final class ImageSlot: NativeSlot {
  private typealias SourceKey = (
    String, String?, ObjectIdentifier?, Links.Scope?, ObjectIdentifier?
  )
  #if os(macOS)
    private typealias Photo = MacChatPhoto
  #else
    private typealias Photo = MobileChatPhoto
  #endif
  private var (source, request) = (nil as SourceKey?, nil as Task<Void, Never>?)
  private var (image, photo) = (nil as LoadedImageView?, nil as Photo?)
  private var (failure, context) = (nil as String?, TabCtx())
  isolated deinit {
    request?.cancel()
    #if os(macOS)
      (content as? MacChatImageView)?.show(nil, title: "", enabled: false)
    #else
      (content as? MobileMarkdownImagePreview.Row)?.show(nil, image: nil, title: "", enabled: false)
    #endif
  }
  override func preferredSize(in limit: CtrlLimit) -> CGSize {
    photo == nil && failure == nil
      ? ChatImageZoom.placeholderSize(width: limit.width ?? 160) : super.preferredSize(in: limit)
  }
  func show(_ image: LoadedImageView, in ctx: TabCtx) {
    (self.image, context) = (image, ctx)
    let key: SourceKey = (
      image.id, image.suggestedName, ctx.workspaceImageLinks.map(ObjectIdentifier.init),
      ctx.workspaceImageLinks?.scope, ctx.attachmentPreviews.map(ObjectIdentifier.init)
    )
    if source.map({ $0 == key }) == true {
      refresh()
      return
    }
    request?.cancel()
    (source, photo, failure) = (key, nil, nil)
    refresh()
    request = Task { [weak self] in
      @MainActor func check() throws {
        try Task.checkCancellation()
        if image.isCurrent?() == false { throw CancellationError() }
      }
      do {
        let data = try await image.load()
        try check()
        #if os(macOS)
          let preview = try await MacChatPhoto.preview(from: data)
          try check()
          self?.photo = MacChatPhoto(data: data, image: preview, suggestedName: image.suggestedName)
        #else
          let loaded = try MobileChatPhoto(
            data: data, suggestedName: image.suggestedName, scale: ctx.displayScale)
          self?.photo = loaded
          self?.refresh()
          try await loaded.preparePreview()
          try Task.checkCancellation()
        #endif
        self?.refresh()
      } catch {
        guard !Task.isCancelled else { return }
        let stale = error is CancellationError
        guard !stale || image.isCurrent?() == false else { return }
        self?.failure = stale ? "" : error.localizedDescription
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
      let view = content as? MacChatImageView ?? MacChatImageView(frame: .zero)
      (view.rightToLeft, view.allowsPhotoAction) = (context.isRightToLeft, image.isCurrent)
      view.show(photo, title: image.alt, enabled: context.isEnabled)
      content = view
    #else
      let view =
        content as? MobileMarkdownImagePreview.Row ?? MobileMarkdownImagePreview.Row(frame: .zero)
      view.applyLayoutDirection(context.isRightToLeft)
      view.overrideUserInterfaceStyle = context.isDark ? .dark : .light
      view.backgroundColor = photo == nil ? context.tint(.hover) : .clear
      view.show(photo, image: photo?.preview, title: image.alt, enabled: context.isEnabled)
      content = view
    #endif
    invalidateMeasurement()
  }
}
nonisolated enum ChatImageZoom {
  static let (minimum, maximum) = (CGFloat(0.25), CGFloat(8))
  static func clamped(_ val: CGFloat) -> CGFloat { min(max(val, minimum), maximum) }
  static func stepped(_ scale: CGFloat, zoomIn: Bool) -> CGFloat {
    clamped(zoomIn ? scale * 1.5 : scale / 1.5)
  }
  static func placeholderSize(width: CGFloat) -> CGSize { cgSize(min(max(width, 0), 160), 120) }
  static func inlineSize(_ natural: CGSize, width: CGFloat, reserved: CGFloat) -> CGSize {
    let img = fitted(natural, in: cgSize(min(max(width - reserved, 0), 560), 256))
    return cgSize(min(width, max(28, ceil(img.width)) + reserved), max(28, ceil(img.height)))
  }
  static func fitted(_ size: CGSize, in bounds: CGSize) -> CGSize {
    guard size.width > 0, size.height > 0 else { return bounds }
    let ratio = min(bounds.width / size.width, bounds.height / size.height, 1)
    return cgSize(size.width * ratio, size.height * ratio)
  }
}
@MainActor final class ScopedImageCache {
  static let shared = ScopedImageCache()
  struct Page: Hashable {
    let scope: [String]
    let generation = UUID()
  }
  private typealias Key = KeyPair<Page, String>
  private typealias Pending = (
    read: @MainActor () async throws -> Data, waiters: [UUID: CheckedContinuation<Data, any Error>]
  )
  private let (maxImages, maxBytes): (Int, Int)
  private var holders: [[String]: (page: Page, count: Int)] = [:]
  private var (kept, keptBytes) = ([] as [(key: Key, data: Data)], 0)
  private var (queue, pending) = ([] as [Key], [:] as [Key: Pending])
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
      guard $0.key.first == page else { return false }
      keptBytes -= $0.data.count
      return true
    }
    queue.removeAll { $0.first == page }
    for key in pending.keys.filter({ $0.first == page }) {
      running[key]?.cancel()
      for waiter in pending.removeValue(forKey: key)?.waiters.values ?? [:].values {
        waiter.resume(throwing: CancellationError())
      }
    }
  }
  func forget(_ address: String, on page: Page) {
    let key = Key(first: page, second: address)
    if let idx = kept.firstIndex(where: { $0.key == key }) {
      keptBytes -= kept.remove(at: idx).data.count
    }
  }
  func image(
    _ address: String, on page: Page, read: @escaping @MainActor () async throws -> Data
  ) async throws -> Data {
    try Task.checkCancellation()
    guard holders[page.scope]?.page == page else { throw CancellationError() }
    let key = Key(first: page, second: address)
    if let idx = kept.firstIndex(where: { $0.key == key }) {
      let hit = kept.remove(at: idx)
      kept.append(hit)
      return hit.data
    }
    let id = UUID()
    let data: Data = try await withTaskCancellationHandler(
      operation: {
        try await withCheckedThrowingContinuation { waiter in
          if pending[key] != nil {
            pending[key]?.waiters[id] = waiter
          } else {
            pending[key] = (read, [id: waiter])
            queue.append(key)
            startReads()
          }
        }
      },
      onCancel: {
        Task { @MainActor in
          guard let waiter = self.pending[key]?.waiters.removeValue(forKey: id) else { return }
          waiter.resume(throwing: CancellationError())
          if self.pending[key]?.waiters.isEmpty == true, self.running[key] == nil {
            self.pending.removeValue(forKey: key)
            self.queue.removeAll { $0 == key }
          }
        }
      })
    try Task.checkCancellation()
    guard holders[page.scope]?.page == page else { throw CancellationError() }
    return data
  }
  private func startReads() {
    while running.count < 2, !queue.isEmpty {
      let key = queue.removeFirst()
      guard let read = pending[key]?.read else { continue }
      running[key] = Task {
        let result: Result<Data, any Error>
        do { result = .success(try await read()) } catch { result = .failure(error) }
        running.removeValue(forKey: key)
        if let req = pending.removeValue(forKey: key) {
          if case .success(let bytes) = result, bytes.count <= maxBytes, maxImages > 0 {
            kept.append((key, bytes))
            keptBytes += bytes.count
            while kept.count > maxImages || keptBytes > maxBytes {
              keptBytes -= kept.removeFirst().data.count
            }
          }
          for waiter in req.waiters.values { waiter.resume(with: result) }
        }
        startReads()
      }
    }
  }
}
nonisolated struct ChatImageExport {
  let data: Data
  let type: UTType
  let filename: String
  init?(data: Data, suggestedName: String?) {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
      let id = CGImageSourceGetType(src), let type = UTType(id as String),
      type.conforms(to: .image), !type.conforms(to: .svg), let ext = type.preferredFilenameExtension
    else { return nil }
    (self.data, self.type) = (data, type)
    let leaf = (suggestedName ?? "").replacing("\\", with: "/").split(separator: "/").last ?? ""
    let clean = leaf.components(separatedBy: .controlCharacters).joined().replacing(":", with: "-")
      .trimmed
    let stem = clean.isEmpty || clean == "." || clean == ".." ? "image" : String(clean.prefix(180))
    let cur = URL(fileURLWithPath: stem).pathExtension.lowercased()
    filename = !cur.isEmpty && UTType(filenameExtension: cur) == type ? stem : "\(stem).\(ext)"
  }
}
nonisolated struct ChatImageThumbnail: Sendable {
  let pixels: CGImage
  let natural: CGSize
  static func source(_ data: Data) -> (image: CGImageSource, natural: CGSize)? {
    guard !Task.isCancelled, let src = CGImageSourceCreateWithData(data as CFData, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
      let wid = props[kCGImagePropertyPixelWidth] as? CGFloat,
      let hgt = props[kCGImagePropertyPixelHeight] as? CGFloat, wid > 0, hgt > 0
    else { return nil }
    let rot = (5...8).contains(props[kCGImagePropertyOrientation] as? Int ?? 1)
    return (src, cgSize(rot ? hgt : wid, rot ? wid : hgt))
  }
  @concurrent static func decode(_ data: Data, displayScale: CGFloat = 2) async -> Self? {
    guard let (image, natural) = source(data), !Task.isCancelled else { return nil }
    let fit = ChatImageZoom.fitted(natural, in: cgSize(560, 256))
    let maxPx = min(
      max(natural.width, natural.height), max(1, displayScale) * max(fit.width, fit.height))
    let opts: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max(1, ceil(maxPx)),
    ]
    return CGImageSourceCreateThumbnailAtIndex(image, 0, opts as CFDictionary).map {
      Self(pixels: $0, natural: natural)
    }
  }
}
nonisolated enum MarkdownVideoSource: Hashable, Sendable {
  case workspace(String)
  case remote(URL)
  static let extensions: Set<String> = ["mp4", "webm", "mov", "m4v", "ogv"]
  init?(_ dest: String) {
    if let url = MarkdownParser.safeURL(dest.hasPrefix("//") ? "https:" + dest : dest) {
      guard url.scheme?.lowercased() != "mailto", Self.isVideoName(url.path()) else { return nil }
      self = .remote(url)
    } else if let path = WorkspacePaths.linkedPath(dest), Self.isVideoName(path) {
      self = .workspace(path)
    } else {
      return nil
    }
  }
  static func isVideoName(_ path: String) -> Bool {
    let clean = path.prefix { $0 != "?" && $0 != "#" }
    guard let file = clean.split(separator: "/", omittingEmptySubsequences: false).last,
      let dot = file.lastIndex(of: "."), dot != file.startIndex
    else { return false }
    return extensions.contains(file[file.index(after: dot)...].lowercased())
  }
}
nonisolated extension MarkdownBlock {
  func mediaLabel(namingSource: Bool) -> String {
    switch self {
    case .image(let src, let alt):
      let name = alt.isEmpty && namingSource ? src : alt
      return name.isEmpty ? "[Image]" : "[Image: \(name)]"
    case .videos(let vids): return vids.map { "[Video: \($0.title)]" }.joined(separator: " ")
    default: return "[Media]"
    }
  }
}
struct MarkdownVideoRow {
  let videos: [MarkdownVideoLink]
  func makeView(in ctx: TabCtx) -> NativeView {
    VideoStrip(frame: .zero).tabWith { $0.observe(videos, in: ctx) }
  }
  static func playable(_ videos: [MarkdownVideoLink], with links: WorkspaceFileLinks?) -> [MarkdownVideoLink] {
    var seen: Set<MarkdownVideoSource> = []
    return videos.compactMap { vid in
      var src = vid.source
      if case .workspace(let cited) = src {
        guard let links, links.videoSource != nil,
          let target = links.target(for: cited, explicit: true), !target.isFolder,
          links.videoPath(cited) != nil
        else { return nil }
        src = .workspace(target.path)
      }
      return seen.insert(src).inserted ? MarkdownVideoLink(src, title: vid.title) : nil
    }
  }
}
private final class VideoStrip: NativeSlot {
  private let observation = NativeObservation()
  private var row: VideoPlayers?
  func observe(_ videos: [MarkdownVideoLink], in ctx: TabCtx) {
    identify("markdown.videos")
    let links = ctx.workspaceFileLinks
    observation.bind(
      { MarkdownVideoRow.playable(videos, with: links) },
      update: { [weak self] resolved in
        guard let self else { return }
        let players: [NativeView] = resolved.compactMap { vid in
          switch vid.source {
          case .remote(let url):
            return RemoteVideoView(url: url, title: vid.title.nilIfEmpty ?? "Video recording")
              .makeView(in: ctx)
          case .workspace(let path):
            guard let links, let src = links.videoSource else { return nil }
            return WorkspaceVideoView(
              path: path, source: src, download: links.downloadVideo, compact: true,
              title: vid.title
            ) { links.open(WorkspaceFileTarget(path: path)) }.makeView(in: ctx)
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
  override func preferredSize(in limit: CtrlLimit) -> CGSize {
    let size = row?.playerSize(for: limit.width) ?? .zero
    return cgSize(limit.width ?? size.width, size.height)
  }
}
private final class VideoPlayers: NativeLayoutView {
  private let players: [NativeView]
  private let viewport: () -> CGFloat?
  private let spacing = Gap.medium
  init(players: [NativeView], viewport: @escaping () -> CGFloat?) {
    (self.players, self.viewport) = (players, viewport)
    super.init(frame: .zero)
    addSubviews(players)
  }
  func playerSize(for available: CGFloat?) -> CGSize {
    let wid = min(320, max(1, available ?? 320))
    return cgSize(wid, players.map { $0.contentSizeThatFits(width: wid).height }.max() ?? 0)
  }
  override func preferredSize(in limit: CtrlLimit) -> CGSize {
    let (size, cnt) = (playerSize(for: viewport()), CGFloat(players.count))
    return cgSize(size.width * cnt + spacing * (cnt - 1), size.height)
  }
  override func arrange(in rect: CGRect) {
    let wid = min(320, max(1, viewport() ?? rect.width))
    for (idx, player) in players.enumerated() {
      player.place(x: CGFloat(idx) * (wid + spacing), y: 0, width: wid, height: rect.height)
    }
  }
}
