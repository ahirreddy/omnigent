import AVFoundation
import AVKit
public import Foundation
import Observation
import OmnigentPlatform
import UniformTypeIdentifiers
import os

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
/// Byte range returned when streaming a workspace video inline in chat.
nonisolated public struct ChatVideoChunk: Hashable, Sendable {
  /// Raw bytes read from `offset`.
  public var data: Data
  /// Byte offset of `data` within the file.
  public var offset: UInt64
  /// Total byte length of the video file when known.
  public var totalLength: UInt64?
  /// MIME content type reported by the server.
  public var videoType: String?
  /// Creates a streamed video chunk.
  public init(data: Data, offset: UInt64, totalLength: UInt64? = nil, videoType: String? = nil) {
    (self.data, self.offset, self.totalLength, self.videoType) = (data, offset, totalLength, videoType)
  }
}
@Observable final class ChatVideoPlayback {
  enum Phase: Equatable { case idle, loading, ready, failed }
  private(set) var phase = Phase.idle
  private(set) var player: AVPlayer?
  @ObservationIgnored private var loader: ChatVideoLoader?
  @ObservationIgnored private var status: NSKeyValueObservation?
  func play(_ read: @escaping ChatVideoLoader.Read) {
    startIfIdle {
      let (loader, asset) = (ChatVideoLoader(read: read), AVURLAsset(url: ChatVideoLoader.assetURL()))
      asset.resourceLoader.setDelegate(loader, queue: loader.queue)
      self.loader = loader
      return AVPlayerItem(asset: asset)
    }
  }
  func play(url: URL) { startIfIdle { AVPlayerItem(url: url) } }
  private func startIfIdle(_ makeItem: () -> AVPlayerItem) {
    guard phase == .idle else { return }
    phase = .loading
    let item = makeItem()
    let (player, identity) = (AVPlayer(playerItem: item), ObjectIdentifier(item))
    status = item.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] item, _ in
      let (ready, failed) = (item.status == .readyToPlay, item.status == .failed)
      Task { @MainActor [weak self] in
        guard let self, let current = player.currentItem, ObjectIdentifier(current) == identity else { return }
        if failed, phase != .idle {
          phase = .failed
          player.pause()
        } else if phase == .loading, ready {
          phase = .ready
          player.play()
        }
      }
    }
    self.player = player
  }
  func stop() {
    player?.pause()
    status?.invalidate()
    loader?.cancelAll()
    (status, loader, player, phase) = (nil, nil, nil, .idle)
  }
}
nonisolated final class ChatVideoLoader: NSObject, AVAssetResourceLoaderDelegate, Sendable {
  typealias Read = @MainActor @Sendable (UInt64, UInt64) async throws -> ChatVideoChunk
  enum Failure: Error, Equatable { case unsupportedType, unknownLength, misplacedBytes }
  struct Plan {
    let start: UInt64
    let end: UInt64?
    func length(from offset: UInt64) -> UInt64 {
      end.map { offset >= $0 ? 0 : min(ChatVideoLoader.chunkLength, $0 - offset) } ?? ChatVideoLoader.chunkLength
    }
  }
  static let scheme = "omnigent-workspace-video"
  static let chunkLength: UInt64 = 2 * 1024 * 1024
  let queue = DispatchQueue(label: "omnigent.workspace.video-loader")
  private let read: Read
  private let requests = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Task<Void, Never>]())
  init(read: @escaping Read) { self.read = read }
  static func assetURL() -> URL { URL(string: "\(scheme)://video/\(UUID().uuidString)") ?? URL(filePath: "/") }
  func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
    let (request, key, read) = (LoadingRequest(loadingRequest), ObjectIdentifier(loadingRequest), read)
    requests.withLock {
      $0[key] = Task { [self] in
        await Self.serve(request, read: read)
        self.requests.withLock { _ = $0.removeValue(forKey: key) }
      }
    }
    return true
  }
  func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
    requests.withLock { $0.removeValue(forKey: ObjectIdentifier(loadingRequest)) }?.cancel()
  }
  func cancelAll() {
    let tasks = requests.withLock {
      defer { $0.removeAll() }
      return Array($0.values)
    }
    for task in tasks { task.cancel() }
  }
  private static func serve(_ wrapped: LoadingRequest, read: Read) async {
    let request = wrapped.request
    do {
      let plan = Plan(request)
      var (offset, described) = (plan.start, request.contentInformationRequest == nil)
      while true {
        try Task.checkCancellation()
        let length = plan.length(from: offset)
        if length == 0 { break }
        let chunk = try await read(offset, length)
        if !described, let information = request.contentInformationRequest {
          guard let type = chunk.videoType, let uniform = UTType(mimeType: type) else { throw Failure.unsupportedType }
          guard let total = chunk.totalLength, let totalLen = Int64(exactly: total) else { throw Failure.unknownLength }
          (information.contentType, information.contentLength, information.isByteRangeAccessSupported) = (uniform.identifier, totalLen, true)
          described = true
        }
        guard let dataRequest = request.dataRequest else { break }
        guard chunk.offset <= offset, let skip = Int(exactly: offset - chunk.offset), skip <= chunk.data.count else { throw Failure.misplacedBytes }
        let start = chunk.data.startIndex + skip
        let bytes = chunk.data.subdata(in: start..<(start + min(chunk.data.count - skip, Int(clamping: length))))
        if bytes.isEmpty { break }
        dataRequest.respond(with: bytes)
        offset += UInt64(bytes.count)
        if chunk.totalLength.map({ offset >= $0 }) == true || UInt64(bytes.count) < length { break }
      }
      request.finishLoading()
    } catch is CancellationError {} catch { request.finishLoading(with: error) }
  }
}
nonisolated extension ChatVideoLoader.Plan {
  init(_ request: AVAssetResourceLoadingRequest) {
    guard let data = request.dataRequest else {
      self.init(start: 0, end: 1)
      return
    }
    let start = UInt64(clamping: data.requestedOffset)
    self.init(start: start, end: data.requestsAllDataToEndOfResource ? nil : start + UInt64(clamping: data.requestedLength))
  }
}
nonisolated private final class LoadingRequest: @unchecked Sendable {
  let request: AVAssetResourceLoadingRequest
  init(_ request: AVAssetResourceLoadingRequest) { self.request = request }
}
enum ChatVideoKind {
  case workspace(
    path: String, title: String?, read: WorkspaceFileLinks.VideoReader,
    download: (@MainActor (String) -> Void)?, openFile: (@MainActor () -> Void)?)
  case remote(url: URL, title: String)
  var title: String {
    switch self {
    case .workspace(let path, let title, _, _, _): title?.nilIfEmpty ?? WorkspacePaths.name(of: path)
    case .remote(_, let title): title
    }
  }
  var identifier: String { if case .workspace = self { "workspace.video" } else { "remote.video" } }
}
struct ChatVideoCard {
  let kind: ChatVideoKind
  func makeView(in ctx: TabCtx) -> NativeView { ChatVideoCardView(kind, in: ctx) }
}
private final class ChatVideoCardView: NativeLayoutView {
  private static let (maxWidth, headerHeight, stageHeight): (CGFloat, CGFloat, CGFloat) = (320, 44, 200)
  private let playback = ChatVideoPlayback()
  private let (header, stage, phase) = (NativeSlot(), ChatVideoStage(frame: .zero), NativeObservation())
  private var (kind, ctx): (ChatVideoKind, TabCtx)
  init(_ kind: ChatVideoKind, in ctx: TabCtx) {
    (self.kind, self.ctx) = (kind, ctx)
    super.init(frame: .zero)
    identify(kind.identifier)
    setSurface(background: ThemeColor.surface.resolve(in: ctx), border: ThemeColor.border.resolve(in: ctx), borderWidth: 1, cornerRadius: 12)
    backingLayer?.masksToBounds = true
    (stage.play, stage.retry) = ({ [weak self] in self?.play() }, { [weak self] in self?.playback.stop() })
    addSubviews([header, stage])
    attachmentDidChange = { [weak self] attached in if !attached { self?.stop() } }
    phase.bind({ [playback] in playback.phase }) { [weak self] _ in
      guard let self else { return }
      stage.show(self.kind, playback: playback, in: self.ctx)
    }
    buildHeader()
    stage.show(kind, playback: playback, in: ctx)
  }
  private func stop() {
    playback.stop()
    stage.clear()
  }
  private func play() {
    switch kind {
    case .workspace(let path, _, let read, _, _): playback.play { try await read(path, $0, $1) }
    case .remote(let url, _): playback.play(url: url)
    }
  }
  private func buildHeader() {
    let icon = contentIcon("video", size: 15)
    let titleView: NativeView
    var trailing: [NativeView?] = []
    switch kind {
    case .workspace(let path, _, _, let download, let openFile):
      if let openFile {
        let link = ctx.button(kind.title, help: kind.title, action: openFile)
        link.styleCaptionLink(font: ctx.font(.callout))
        titleView = link
      } else {
        let label = contentLabel(kind.title, font: ctx.font(.callout), lines: 1)
        label.lineBreakMode = .byTruncatingMiddle
        label.setToolTip(kind.title)
        titleView = label
      }
      if let download {
        trailing.append(ctx.button("Download video: \(kind.title)", symbol: "arrow.down.to.line", iconOnly: true, id: "workspace.video.download") { download(path) })
      }
    case .remote(let url, _):
      let label = contentLabel(kind.title, font: ctx.font(.callout), lines: 1)
      label.lineBreakMode = .byTruncatingMiddle
      label.setToolTip(url.absoluteString)
      titleView = label
      trailing.append(ctx.button("Open in Browser", symbol: "safari", iconOnly: true, id: "remote.video.open") { [openURL = ctx.openURL] in openURL(url) })
    }
    header.content = NativeStack.iconRow(icon, titleView, trailing: trailing, spacing: Space.small, insets: .init(horizontal: Space.medium, vertical: Space.small), alignment: .center)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: min(Self.maxWidth, limit.width ?? Self.maxWidth), height: Self.headerHeight + Self.stageHeight)
  }
  override func arrange(in rect: CGRect) {
    let width = min(Self.maxWidth, rect.width)
    let offset = floor((rect.width - width) / 2)
    header.place(x: offset, y: 0, width: width, height: Self.headerHeight)
    stage.place(x: offset, y: Self.headerHeight, width: width, height: Self.stageHeight)
  }
}
private final class ChatVideoStage: NativeLayoutView {
  private let (overlay, loading) = (NativeSlot(), LoadingCaptionView(title: "Loading video\u{2026}"))
  private var phase = ChatVideoPlayback.Phase.idle
  var (play, retry): ((() -> Void)?, (() -> Void)?) = (nil, nil)
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([overlay, loading])
    loading.isHidden = true
  }
  func show(_ kind: ChatVideoKind, playback: ChatVideoPlayback, in ctx: TabCtx) {
    phase = playback.phase
    let playing = phase == .loading || phase == .ready
    if playing, let player = playback.player {
      install(player)
      playerView?.identify("\(kind.identifier).player", label: kind.title)
    } else {
      clear()
    }
    setSurface(background: playing ? .black : nil)
    loading.setSurface(background: ThemeColor.surface.resolve(in: ctx), cornerRadius: 15)
    loading.isHidden = phase != .loading
    loading.identify("\(kind.identifier).loading")
    switch phase {
    case .idle:
      let title = if case .workspace = kind { "Play recording" } else { "Play video" }
      let btn = ContentAction(title, symbol: "play.fill", in: ctx) { [weak self] in self?.play?() }
      btn.identify("\(kind.identifier).play", label: "Play video: \(kind.title)")
      overlay.content = centered([btn])
    case .failed:
      let msg: String
      let buttons: [NativeView]
      let retryBtn = ContentAction("Retry", in: ctx) { [weak self] in self?.retry?() }
      switch kind {
      case .workspace(let path, _, _, let download, _):
        msg = "This video couldn't be played. Download the file to open it in another app."
        let dl = download.map { save in ContentAction("Download", in: ctx) { save(path) } }
        buttons = dl.map { [$0, retryBtn] } ?? [retryBtn]
      case .remote(let url, _):
        msg = "This video couldn't be played here."
        buttons = [ContentAction("Open in Browser", in: ctx) { [openURL = ctx.openURL] in openURL(url) }]
      }
      let label = ctx.muted(msg, style: .callout)
      label.identify("\(kind.identifier).failure")
      overlay.content = centered([contentIcon("video.slash", size: 22), label, hRow(Space.small, buttons)])
    case .loading, .ready:
      overlay.content = nil
    }
    requestLayout()
  }
  private func centered(_ views: [NativeView]) -> NativeView {
    let stack = vCol(Space.small, insets: .medium, alignment: .center)
    stack.appendSpace()
    for view in views { stack.append(view) }
    stack.appendSpace()
    return stack
  }
  #if os(macOS)
    private var playerView: AVPlayerView?
    private func install(_ player: AVPlayer) {
      let view = ensure(&playerView) {
        let created = AVPlayerView(frame: .zero)
        (created.controlsStyle, created.showsFullScreenToggleButton) = (.inline, true)
        return created
      }
      if view.player !== player { view.player = player }
    }
    func clear() {
      playerView?.player = nil
      playerView?.removeFromSuperview()
      playerView = nil
    }
  #else
    private var controller: AVPlayerViewController?
    private var playerView: UIView? { controller?.view }
    private func install(_ player: AVPlayer) {
      let owner = controller ?? AVPlayerViewController()
      controller = owner
      if owner.player !== player { owner.player = player }
      if owner.view.superview !== self {
        containingController?.addChild(owner)
        addSubview(owner.view)
        owner.didMove(toParent: containingController)
      }
    }
    func clear() {
      guard let controller else { return }
      controller.player = nil
      controller.willMove(toParent: nil)
      controller.view.removeFromSuperview()
      controller.removeFromParent()
      self.controller = nil
    }
  #endif
  override func arrange(in rect: CGRect) {
    playerView?.place(in: rect)
    overlay.place(in: rect)
    if !loading.isHidden {
      loading.place(x: (rect.width - 200) / 2, y: (rect.height - 44) / 2, width: min(200, rect.width), height: 44)
    }
  }
}
