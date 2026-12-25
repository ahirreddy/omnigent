import AVKit
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Workspace video player card with streaming playback, download actions, and chapters.
public struct WorkspaceVideoView: WorkspaceScreen {
  static let failureMessage = "This video couldn't be played. Download the file to open it in another app."
  static let wideWidth: CGFloat = 640, compactStageHeight: CGFloat = 200
  let path: String, name: String?, source: any WorkspaceDataSource
  let download: ((String) -> Void)?, compact: Bool, openFile: (() -> Void)?
  /// Creates a workspace video player card.
  public init(path: String, source: any WorkspaceDataSource, download: ((String) -> Void)?, compact: Bool = false, title: String? = nil, openFile: (() -> Void)? = nil) {
    (self.path, self.source, self.download, self.compact, self.openFile, name) = (path, source, download, compact, openFile, title.flatMap { $0.isEmpty ? nil : $0 })
  }
  /// Creates the native workspace video player.
  public func makeView() -> NativeView { makeBoundView(VideoCard(frame: .zero)) }
  /// Updates an existing workspace video player in place.
  public func update(_ view: NativeView, context: NativeViewContext?) { updateBoundView(view, as: VideoCard.self, context: context) { $0.show(.workspace(self)) } }
  var reader: WorkspaceVideoLoader.Read { { [source, path] offset, length throws(WorkspaceFailure) in try await source.readVideo(path, offset: offset, length: length) } }
}
/// Compact remote video player card that streams on demand or opens in the browser.
public struct RemoteVideoView: WorkspaceScreen {
  static let failureMessage = "This video couldn't be played here."
  let url: URL, title: String
  /// Creates a remote video player card.
  public init(url: URL, title: String) { (self.url, self.title) = (url, title) }
  /// Creates the native remote video player.
  public func makeView() -> NativeView { makeBoundView(VideoCard(frame: .zero)) }
  /// Updates an existing remote video player in place.
  public func update(_ view: NativeView, context: NativeViewContext?) { updateBoundView(view, as: VideoCard.self, context: context) { $0.show(.remote(self)) } }
}
enum VideoRecording {
  case workspace(WorkspaceVideoView), remote(RemoteVideoView)
  var title: String {
    switch self {
    case .workspace(let video): video.name ?? WorkspacePaths.name(of: video.path)
    case .remote(let video): video.title
    }
  }
  var identifier: String { if case .workspace = self { "workspace.video" } else { "remote.video" } }
  var compact: Bool { if case .workspace(let video) = self { video.compact } else { true } }
  func matches(_ previous: Self?) -> Bool {
    switch (self, previous) {
    case (.workspace(let video), .workspace(let other)): video.source === other.source && video.path == other.path
    case (.remote(let video), .remote(let other)): video.url == other.url
    default: false
    }
  }
}
final class VideoCard: WorkspaceMeasuredSurface {
  private struct ChapterStatus: Equatable { let selected: Int?, duration: Double?, failed: Bool }
  private let playback = WorkspaceVideoPlayback(), icon = WorkspaceSymbol(), label = WorkspaceLabel(style: .small, lines: 1)
  private let link = WorkspaceButton(""), open = WorkspaceButton("Open in Browser", symbol: "safari", id: "remote.video.open", iconOnly: true)
  private let download = WorkspaceButton("Download video", symbol: "arrow.down.to.line", id: "workspace.video.download", iconOnly: true)
  private let recordingMenu = WorkspaceMenuButton(), actions = WorkspaceButton("", id: "workspace.video.actions-toggle", iconOnly: true)
  private let controls = WorkspaceControlRow(frame: .zero), stage = VideoStage(frame: .zero)
  private let chapterStack = NativeStack(.vertical, spacing: 2, insets: ContentInsets(8))
  private let phase = NativeObservation(), chapterObservation = NativeObservation()
  private lazy var chapterPane = NativeScrollPane(content: chapterStack)
  private var recording: VideoRecording?, chapters = VideoChapters.none, shownChapters: [VideoChapter] = []
  private var chapterRows: [VideoChapterButton] = [], loading: Task<Void, Never>?, showsActions = true, visible = false
  private var showsChapters: Bool { recording?.compact == false && !chapters.chapters.isEmpty && showsActions }
  override init(frame: CGRect) {
    super.init(frame: frame)
    setSurface(background: .surfaceFill, border: .separator, borderWidth: 1, cornerRadius: 12)
    enableClipping()
    icon.show(symbol: "video")
    label.lineBreakMode = .byTruncatingMiddle
    recordingMenu.identify("workspace.video.download")
    chapterPane.identify(nil, label: "Recording actions")
    link.buttonRole = .link
    link.styleLeadingText(truncateMiddle: true)
    actions.invoke = { [weak self] in
      self?.showsActions.toggle()
      self?.updateCard()
    }
    (stage.play, stage.retry) = ({ [weak self] in self?.play() }, { [weak self] in self?.playback.stop() })
    addSubviews([icon, controls, stage])
    phase.bind { [playback] in playback.phase } update: { [weak self] _ in self?.updateStage() }
  }
  isolated deinit { loading?.cancel() }
  func show(_ next: VideoRecording) {
    if !next.matches(recording) {
      stop()
      (chapters, showsActions) = (.none, true)
    }
    recording = next
    identify(next.identifier)
    setSurface(background: .surfaceFill, border: .separator, borderWidth: 1, cornerRadius: 12)
    loadChapters()
    updateCard()
  }
  override func attached(_ visible: Bool) {
    self.visible = visible
    if visible { loadChapters() } else { stop() }
  }
  private func stop() {
    loading?.cancel()
    loading = nil
    playback.stop()
    stage.clear()
  }
  private func loadChapters() {
    guard visible, loading == nil, case .workspace(let video) = recording else { return }
    loading = Task { [weak self] in
      let loaded = await video.source.videoChapters(video.path)
      guard !Task.isCancelled, let self else { return }
      chapters = loaded
      updateCard()
    }
  }
  private func play() {
    switch recording {
    case .workspace(let video): playback.play(video.reader)
    case .remote(let video): playback.play(url: video.url)
    case nil: break
    }
  }
  private func updateStage() { if let recording { stage.show(recording, playback: playback, context: context) } }
  private func updateCard() {
    guard let recording else { return }
    updateHeader(recording)
    updateStage()
    display(chapterPane, when: showsChapters)
    updateChapters(showsChapters ? chapters.chapters : [])
    invalidateMeasurement()
  }
  private func updateHeader(_ recording: VideoRecording) {
    controls.use(context)
    label.value = recording.title
    label.setToolTip(recording.title)
    var items: [NativeView] = []
    link.invoke = nil
    switch recording {
    case .workspace(let video):
      if let opener = video.openFile {
        link.isEnabled = context.isEnabled
        link.invoke = { opener() }
        link.rename(recording.title)
      }
      if let save = video.download {
        if let file = chapters.file {
          recordingMenu.show("Download recording: \(recording.title)", symbol: "arrow.down.to.line", iconOnly: true, help: "Download recording")
          recordingMenu.isEnabled = context.isEnabled
          recordingMenu.commands = {
            [WorkspaceCommand(title: "Download video") { save(video.path) }, WorkspaceCommand(title: "Download annotations (.vtt)") { save(file) }]
          }
          items.append(recordingMenu)
        } else {
          download.isEnabled = context.isEnabled
          download.invoke = { save(video.path) }
          download.rename("Download video: \(recording.title)")
          items.append(download)
        }
      }
      if !video.compact && !chapters.chapters.isEmpty {
        actions.setLabel(showsActions ? "Hide recording actions" : "Show recording actions", symbol: showsActions ? "sidebar.right" : "sidebar.squares.right")
        actions.isEnabled = context.isEnabled
        items.append(actions)
      }
    case .remote(let video):
      label.setToolTip(video.url.absoluteString)
      open.isEnabled = context.isEnabled
      open.invoke = { [openURL = context.openURL] in openURL(video.url) }
      items.append(open)
    }
    display(label, when: link.invoke == nil)
    display(link, when: link.invoke != nil)
    controls.show(items)
  }
  private func updateChapters(_ list: [VideoChapter]) {
    chapterPane.use(context)
    if shownChapters != list {
      shownChapters = list
      chapterStack.reset()
      chapterRows = list.map { chapter in
        let row = VideoChapterButton(chapter) { [weak self] in if let self, case .workspace(let video) = recording { playback.seek(to: chapter.time, read: video.reader) } }
        chapterStack.append(row)
        return row
      }
    }
    for row in chapterRows { row.use(context) }
    chapterObservation.cancel()
    guard !chapterRows.isEmpty else { return }
    chapterObservation.bind { [playback] in
      let time = playback.time
      return ChapterStatus(selected: list.lastIndex { $0.time <= time && time < $0.end }, duration: playback.duration, failed: playback.phase == .failed)
    } update: { [weak self] status in
      guard let self else { return }
      for (index, button) in chapterRows.enumerated() {
        button.show(current: index == status.selected, enabled: context.isEnabled && !status.failed && (status.duration.map { list[index].time < $0 } ?? true))
      }
    }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let maximum: CGFloat = recording?.compact == true ? 320 : 1024
    return measure(min(maximum, limit.width ?? maximum), place: false)
  }
  override func measure(_ proposed: CGFloat, place: Bool) -> CGSize {
    let compact = recording?.compact == true, width = min(compact ? 320 : 1024, proposed)
    let controlsWidth = min(max(0, width - 54), controls.preferredWidth), controlsHeight = controls.height(for: controlsWidth)
    let headerHeight = max(44, label.intrinsicContentSize.height + 8, controls.height(for: max(1, width - 54)))
    let wide = width >= WorkspaceVideoView.wideWidth, beside = wide && showsChapters, stageWidth = max(0, width - (beside ? 288 : 0))
    let stageHeight = compact ? WorkspaceVideoView.compactStageHeight : ceil(stageWidth * 9 / 16), below = headerHeight + stageHeight
    let listHeight = showsChapters && !wide ? min(288, chapterPane.preferredSize(in: .init(width: width)).height) : 0
    if place {
      let offset = floor((bounds.width - width) / 2), name: NativeView = link.invoke == nil ? label : link, nameHeight = name.intrinsicContentSize.height
      position(icon, leading: offset + 12, top: floor((headerHeight - 18) / 2), width: 18, height: 18)
      position(name, leading: offset + 38, top: floor((headerHeight - nameHeight) / 2), width: width - controlsWidth - 58, height: nameHeight)
      position(controls, leading: offset + width - controlsWidth - 12, top: floor((headerHeight - controlsHeight) / 2), width: controlsWidth, height: controlsHeight)
      position(stage, leading: offset, top: headerHeight, width: stageWidth, height: stageHeight)
      if showsChapters { position(chapterPane, leading: offset + (beside ? stageWidth : 0), top: beside ? headerHeight : below, width: beside ? 288 : width, height: beside ? stageHeight : listHeight) }
    }
    return CGSize(width: width, height: below + listHeight)
  }
}
private final class VideoStage: WorkspaceSurface {
  private let start = WorkspaceButton("Play video", symbol: "play.fill"), loading = LoadingCaptionView(title: "Loading video\u{2026}")
  private let message = WorkspaceLabel(style: .small, secondary: true), options = WorkspaceControlRow(frame: .zero)
  private let retryButton = WorkspaceButton("Retry"), alternative = WorkspaceButton("Download"), icon = WorkspaceSymbol()
  private var phase = WorkspaceVideoPlayback.Phase.idle
  var play: (() -> Void)?, retry: (() -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    start.invoke = { [weak self] in self?.play?() }
    retryButton.invoke = { [weak self] in self?.retry?() }
    icon.show(symbol: "video.slash")
    message.align(.center)
    loading.setSurface(background: .surfaceFill, cornerRadius: 15)
    #if os(macOS)
      start.controlSize = .large
    #endif
  }
  func show(_ recording: VideoRecording, playback: WorkspaceVideoPlayback, context: NativeViewContext) {
    use(context)
    phase = playback.phase
    let playing = phase == .loading || phase == .ready
    if playing, let player = playback.player {
      install(player)
      playerView?.identify("\(recording.identifier).player", label: recording.title)
    } else { clear() }
    setSurface(background: playing ? .black : nil)
    loading.setSurface(background: .surfaceFill, cornerRadius: 15)
    display(loading, when: phase == .loading)
    loading.identify("\(recording.identifier).loading")
    display(start, when: phase == .idle)
    if case .workspace = recording { start.rename("Play recording") } else { start.rename("Play video") }
    start.identify("\(recording.identifier).play", label: "Play video: \(recording.title)")
    start.isEnabled = context.isEnabled
    display([message, icon, options], when: phase == .failed)
    if phase == .failed { failure(recording) }
  }
  private func failure(_ recording: VideoRecording) {
    message.identify("\(recording.identifier).failure")
    options.use(context)
    setEnabled([alternative, retryButton])
    switch recording {
    case .workspace(let video):
      message.value = WorkspaceVideoView.failureMessage
      if let save = video.download { alternative.invoke = { save(video.path) } } else { alternative.invoke = nil }
      alternative.rename("Download")
      options.show(video.download == nil ? [retryButton] : [alternative, retryButton])
    case .remote(let video):
      message.value = RemoteVideoView.failureMessage
      alternative.invoke = { [weak self] in self?.context.openURL(video.url) }
      alternative.rename("Open in Browser")
      options.show([alternative])
    }
  }
  #if os(macOS)
    private var playerView: AVPlayerView?
    private func install(_ player: AVPlayer) {
      let view = reuseChild(\.playerView) {
        let created = AVPlayerView(frame: .zero)
        (created.controlsStyle, created.showsFullScreenToggleButton) = (.inline, true)
        return created
      }
      if view.player !== player { view.player = player }
    }
    func clear() {
      playerView?.player = nil
      installChild(\.playerView, nil)
    }
  #else
    private var controller: AVPlayerViewController?
    private var playerView: UIView? { controller?.view }
    private func install(_ player: AVPlayer) {
      let owner = controller ?? AVPlayerViewController()
      controller = owner
      if owner.player !== player { owner.player = player }
      attachChildController(owner)
    }
    func clear() {
      guard let controller else { return }
      controller.player = nil
      detachChildController(controller)
      self.controller = nil
    }
  #endif
  override func placeContents() {
    switch phase {
    case .idle:
      let size = start.intrinsicContentSize
      center(start, width: size.width, height: max(36, size.height))
    case .loading, .ready:
      playerView?.place(in: bounds)
      if phase == .loading { center(loading, width: 200, height: 44) }
    case .failed:
      let width = max(1, bounds.width - 24), (height, actionsWidth) = (message.height(for: width), min(width, options.preferredWidth))
      let actionsHeight = options.height(for: actionsWidth), offset = max(0, floor((bounds.height - 48 - height - actionsHeight) / 2))
      icon.place(x: bounds.midX - 12, y: offset, width: 24, height: 24)
      message.place(x: 12, y: offset + 36, width: width, height: height)
      options.place(x: (bounds.width - actionsWidth) / 2, y: offset + 48 + height, width: actionsWidth, height: actionsHeight)
    }
  }
  private func center(_ view: NativeView, width: CGFloat, height: CGFloat) {
    let size = min(width, bounds.width)
    view.place(x: (bounds.width - size) / 2, y: (bounds.height - height) / 2, width: size, height: height)
  }
}
private final class VideoChapterButton: WorkspaceMeasuredSurface {
  private let icon = WorkspaceSymbol(), title = WorkspaceLabel(style: .small)
  private let time = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private let button = WorkspaceButton("", id: "workspace.video.chapter", iconOnly: true)
  init(_ chapter: VideoChapter, seek: @escaping @MainActor () -> Void) {
    super.init(frame: .zero)
    icon.show(symbol: "play")
    let whole = chapter.time.isFinite ? max(0, Int(chapter.time.rounded(.down))) : 0
    (title.value, time.value) = (chapter.title, "\(whole / 60):\(whole % 60 < 10 ? "0" : "")\(whole % 60)")
    button.invoke = { seek() }
    button.rename("\(chapter.title), \(time.value)")
    setSurface(cornerRadius: 6)
    hideAccessibility([title, time])
    button.makeTransparent()
    addSubviews([icon, title, time, button])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  func show(current: Bool, enabled: Bool) {
    button.isEnabled = enabled
    setSurface(background: current ? NativeColor.controlAccent.withAlphaComponent(0.15) : nil, cornerRadius: 6)
    button.configureAccessibility(value: current ? "Current" : "")
    setOpacity(enabled ? 1 : 0.5)
  }
  override func measure(_ width: CGFloat, place: Bool) -> CGSize {
    let clock = time.intrinsicContentSize, height = max(40, title.height(for: max(1, width - 48 - clock.width)) + 16)
    if place {
      position(icon, leading: 8, top: 8, width: 16, height: 16)
      position(title, leading: 32, top: 8, width: width - 48 - clock.width, height: bounds.height - 16)
      position(time, leading: width - 8 - clock.width, top: 8, width: clock.width, height: clock.height)
      button.place(in: bounds)
    }
    return CGSize(width: width, height: height)
  }
}
