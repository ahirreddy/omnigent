import AVKit
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class VideoStage: WorkspaceSurface {
  private let start = WorkspaceButton("Play video", symbol: "play.fill")
  private let loading = LoadingCaptionView(title: "Loading video\u{2026}")
  private let message = WorkspaceLabel(style: .small, secondary: true)
  private let options = WorkspaceControlRow(frame: .zero)
  private let retryButton = WorkspaceButton("Retry")
  private let alternative = WorkspaceButton("Download")
  private let icon = WorkspaceSymbol()
  private var phase = WorkspaceVideoPlayback.Phase.idle
  #if os(macOS)
    private var playerView: AVPlayerView?
  #else
    private var controller: AVPlayerViewController?
    private var playerView: UIView? { controller?.view }
  #endif
  var play: (() -> Void)?
  var retry: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    start.invoke = { [weak self] in self?.play?() }
    retryButton.invoke = { [weak self] in self?.retry?() }
    icon.show(symbol: "video.slash")
    message.align(.center)
    #if os(macOS)
      start.controlSize = .large
      wantsLayer = true
      loading.wantsLayer = true
      loading.layer?.cornerRadius = 15
    #else
      loading.layer.cornerRadius = 15
      loading.backgroundColor = .secondarySystemBackground
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    _ recording: VideoRecording, playback: WorkspaceVideoPlayback, context: NativeViewContext
  ) {
    use(context)
    phase = playback.phase
    let playing = phase == .loading || phase == .ready
    if playing, let player = playback.player {
      install(player)
      playerView?.identify("\(recording.identifier).player", label: recording.title)
    } else {
      clear()
    }
    #if os(macOS)
      layer?.backgroundColor = playing ? NSColor.black.cgColor : nil
      loading.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    #else
      backgroundColor = playing ? .black : .clear
    #endif
    display(loading, when: phase == .loading)
    loading.identify("\(recording.identifier).loading")
    display(start, when: phase == .idle)
    if case .workspace = recording {
      start.rename("Play recording")
    } else {
      start.rename("Play video")
    }
    start.identify("\(recording.identifier).play", label: "Play video: \(recording.title)")
    start.isEnabled = context.isEnabled
    for child in [message, icon, options] as [NativeView] { display(child, when: phase == .failed) }
    if phase == .failed { failure(recording) }
  }

  private func failure(_ recording: VideoRecording) {
    message.identify("\(recording.identifier).failure")
    options.use(context)
    alternative.isEnabled = context.isEnabled
    retryButton.isEnabled = context.isEnabled
    switch recording {
    case .workspace(let video):
      message.value = WorkspaceVideoView.failureMessage
      alternative.rename("Download")
      alternative.invoke = { video.download?(video.path) }
      options.show(video.download == nil ? [retryButton] : [alternative, retryButton])
    case .remote(let video):
      message.value = RemoteVideoView.failureMessage
      alternative.rename("Open in Browser")
      alternative.invoke = { [weak self] in self?.context.openURL(video.url) }
      options.show([alternative])
    }
  }

  private func install(_ player: AVPlayer) {
    #if os(macOS)
      let view = playerView ?? AVPlayerView(frame: .zero)
      if playerView == nil {
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        addSubview(view)
        playerView = view
      }
      if view.player !== player { view.player = player }
    #else
      let owner = controller ?? AVPlayerViewController()
      controller = owner
      if owner.player !== player { owner.player = player }
      attach(owner)
    #endif
  }

  func clear() {
    #if os(macOS)
      playerView?.player = nil
      playerView?.removeFromSuperview()
      playerView = nil
    #else
      if let controller {
        controller.player = nil
        detach(controller)
        self.controller = nil
      }
    #endif
  }

  override func placeContents() {
    switch phase {
    case .idle:
      let size = start.intrinsicContentSize
      center(start, width: size.width, height: max(36, size.height))
    case .loading, .ready:
      playerView?.place(in: bounds)
      if phase == .loading { center(loading, width: 200, height: 44) }
    case .failed:
      let width = max(1, bounds.width - 24)
      let height = message.height(for: width)
      let actionsWidth = min(width, options.preferredWidth)
      let actionsHeight = options.height(for: actionsWidth)
      let offset = max(0, floor((bounds.height - 48 - height - actionsHeight) / 2))
      icon.place(x: bounds.midX - 12, y: offset, width: 24, height: 24)
      message.place(x: 12, y: offset + 36, width: width, height: height)
      options.place(
        x: (bounds.width - actionsWidth) / 2, y: offset + 48 + height,
        width: actionsWidth, height: actionsHeight)
    }
  }

  private func center(_ view: NativeView, width: CGFloat, height: CGFloat) {
    let size = min(width, bounds.width)
    view.place(
      x: (bounds.width - size) / 2, y: (bounds.height - height) / 2, width: size, height: height)
  }
}
