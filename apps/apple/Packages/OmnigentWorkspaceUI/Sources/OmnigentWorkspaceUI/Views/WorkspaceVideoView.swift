import AVKit
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A workspace video as the web's `VideoPlayer` card shows it: its name and Download, then Play
/// recording, which streams the file into the system player; a recording with a chapters file
/// lists its chapters beside the player (below it when narrow), each seeking to its start.
public struct WorkspaceVideoView: WorkspaceScreen {
  let path: String
  let name: String?
  let source: any WorkspaceDataSource
  let download: ((String) -> Void)?
  let compact: Bool
  let openFile: (() -> Void)?

  /// What a video that would not play says, as on the web.
  static let failureMessage =
    "This video couldn't be played. Download the file to open it in another app."
  /// Wider than this and the chapters sit beside the player.
  static let wideWidth: CGFloat = 640
  /// The chat card's stage: 16:10 at its 320-point width, as on the web.
  static let compactStageHeight: CGFloat = 200

  /// A player card.
  /// - Parameters:
  ///   - path: The environment-relative video.
  ///   - source: Reads it.
  ///   - download: Saves a file where the person picks; `nil` hides Download.
  ///   - compact: The small card the chat embeds.
  ///   - title: The card's name, as a chat link labels it; `nil` names the file.
  ///   - openFile: Opens the video in the file viewer, from its name; `nil` keeps the name plain.
  public init(
    path: String, source: any WorkspaceDataSource, download: ((String) -> Void)?,
    compact: Bool = false, title: String? = nil, openFile: (() -> Void)? = nil
  ) {
    self.path = path
    name = title.flatMap { $0.isEmpty ? nil : $0 }
    self.source = source
    self.download = download
    self.compact = compact
    self.openFile = openFile
  }

  /// Creates the native workspace video player.
  public func makeView() -> NativeView {
    let card = VideoCard(frame: .zero)
    update(card)
    return card
  }

  /// Updates an existing workspace video player in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let card = view as? VideoCard else { return }
    card.bind(context) { [weak card] in card?.show(.workspace(self)) }
  }
}

nonisolated enum WorkspaceVideoTime {
  /// `m:ss`, the whole seconds of `seconds`.
  static func clock(_ seconds: Double) -> String {
    let whole = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
    let remainder = whole % 60
    return "\(whole / 60):\(remainder < 10 ? "0" : "")\(remainder)"
  }
}

// MARK: - Remote Video

/// A direct link to a video file on the web as the web's compact `VideoPlayer` shows it: its
/// title and Open in Browser, then Play video. Nothing is fetched before Play; a video that
/// won't play offers the browser instead.
public struct RemoteVideoView: WorkspaceScreen {
  let url: URL
  let title: String

  /// What a remote video that would not play says.
  static let failureMessage = "This video couldn't be played here."

  /// A player card.
  /// - Parameters:
  ///   - url: The video file.
  ///   - title: The link's text.
  public init(url: URL, title: String) {
    self.url = url
    self.title = title
  }

  /// Creates the native remote video player.
  public func makeView() -> NativeView {
    let card = VideoCard(frame: .zero)
    update(card)
    return card
  }

  /// Updates an existing remote video player in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let card = view as? VideoCard else { return }
    card.bind(context) { [weak card] in card?.show(.remote(self)) }
  }
}

// MARK: - Video Card

enum VideoRecording {
  case workspace(WorkspaceVideoView)
  case remote(RemoteVideoView)

  var title: String {
    switch self {
    case .workspace(let video): video.name ?? WorkspacePaths.name(of: video.path)
    case .remote(let video): video.title
    }
  }

  var identifier: String {
    if case .workspace = self { return "workspace.video" }
    return "remote.video"
  }

  var compact: Bool {
    if case .workspace(let video) = self { return video.compact }
    return true
  }

  func matches(_ previous: Self?) -> Bool {
    switch (self, previous) {
    case (.workspace(let video), .workspace(let other)):
      video.source === other.source && video.path == other.path
    case (.remote(let video), .remote(let other)): video.url == other.url
    default: false
    }
  }
}

extension WorkspaceVideoView {
  var reader: WorkspaceVideoLoader.Read {
    { [source, path] offset, length throws(WorkspaceFailure) in
      try await source.readVideo(path, offset: offset, length: length)
    }
  }
}

/// Retains playback through resizing and updates. Only the chapters follow playhead changes.
final class VideoCard: WorkspaceSurface {
  private let playback = WorkspaceVideoPlayback()
  private var recording: VideoRecording?
  private var chapters = VideoChapters.none
  private var loading: Task<Void, Never>?
  private var showsActions = true
  private var visible = false
  private let header = VideoHeader(frame: .zero)
  private let stage = VideoStage(frame: .zero)
  private let list = VideoChapterList(frame: .zero)
  private let phase = NativeObservation()

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      wantsLayer = true
      layer?.cornerRadius = 12
      layer?.borderWidth = 1
      layer?.masksToBounds = true
    #else
      layer.cornerRadius = 12
      layer.borderWidth = 1
      clipsToBounds = true
      backgroundColor = .secondarySystemBackground
    #endif
    addSubview(header)
    addSubview(stage)
    header.toggle = { [weak self] in
      guard let self else { return }
      showsActions.toggle()
      updateCard()
    }
    stage.play = { [weak self] in self?.play() }
    stage.retry = { [weak self] in self?.playback.stop() }
    list.seek = { [weak self] time in
      guard let self, case .workspace(let video) = recording else { return }
      playback.seek(to: time, read: video.reader)
    }
    phase.bind { [playback] in
      playback.phase
    } update: { [weak self] _ in
      self?.updateStage()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  isolated deinit { loading?.cancel() }

  func show(_ next: VideoRecording) {
    if !next.matches(recording) {
      stop()
      chapters = .none
      showsActions = true
    }
    recording = next
    identify(next.identifier)
    #if os(macOS)
      layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
      layer?.borderColor = NSColor.separatorColor.cgColor
    #else
      layer.borderColor = UIColor.separator.cgColor
    #endif
    loadChapters()
    updateCard()
  }

  override func attached(_ visible: Bool) {
    self.visible = visible
    if visible {
      loadChapters()
    } else {
      stop()
    }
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
      let chapters = await video.source.videoChapters(video.path)
      guard !Task.isCancelled, let self else { return }
      self.chapters = chapters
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

  private func updateStage() {
    guard let recording else { return }
    stage.show(recording, playback: playback, context: context)
  }

  private func updateCard() {
    guard let recording else { return }
    header.show(recording, chapters: chapters, expanded: showsActions, context: context)
    updateStage()
    display(list, when: showsChapters)
    list.show(showsChapters ? chapters.chapters : [], playback: playback, context: context)
    invalidateMeasurement()
  }

  private var showsChapters: Bool {
    recording?.compact == false && !chapters.chapters.isEmpty && showsActions
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(width: limit.width, place: false)
  }

  override func placeContents() { _ = measure(width: bounds.width, place: true) }

  private func measure(width proposed: CGFloat?, place: Bool) -> CGSize {
    let compact = recording?.compact == true
    let maximum: CGFloat = compact ? 320 : 1024
    let width = min(maximum, proposed ?? maximum)
    let headerHeight = header.preferredSize(in: .init(width: width)).height
    let wide = width >= WorkspaceVideoView.wideWidth
    let beside = wide && showsChapters
    let stageWidth = max(0, width - (beside ? 288 : 0))
    let stageHeight = compact ? WorkspaceVideoView.compactStageHeight : ceil(stageWidth * 9 / 16)
    let below = headerHeight + stageHeight
    let listHeight =
      showsChapters && !wide
      ? min(288, list.preferredSize(in: .init(width: width)).height) : 0
    if place {
      let offset = floor((bounds.width - width) / 2)
      position(header, leading: offset, top: 0, width: width, height: headerHeight)
      position(stage, leading: offset, top: headerHeight, width: stageWidth, height: stageHeight)
      if showsChapters {
        position(
          list, leading: offset + (beside ? stageWidth : 0),
          top: beside ? headerHeight : below, width: beside ? 288 : width,
          height: beside ? stageHeight : listHeight)
      }
    }
    return CGSize(width: width, height: below + listHeight)
  }
}

// MARK: - Video Header

private final class VideoHeader: WorkspaceSurface {
  private let icon = WorkspaceSymbol()
  private let label = WorkspaceLabel(style: .small, lines: 1)
  private let link = WorkspaceButton("")
  private let open = WorkspaceButton(
    "Open in Browser", symbol: "safari", id: "remote.video.open", iconOnly: true)
  private let download = WorkspaceButton(
    "Download video", symbol: "arrow.down.to.line",
    id: "workspace.video.download", iconOnly: true)
  private let recordingMenu = WorkspaceMenuButton()
  private let actions = WorkspaceButton("", id: "workspace.video.actions-toggle", iconOnly: true)
  private let controls = WorkspaceControlRow(frame: .zero)
  private var openFile: (() -> Void)?
  private var saveFile: ((String) -> Void)?
  var toggle: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    icon.show(symbol: "video")
    label.lineBreakMode = .byTruncatingMiddle
    recordingMenu.identify("workspace.video.download")
    actions.invoke = { [weak self] in self?.toggle?() }
    #if os(macOS)
      link.isBordered = false
      link.contentTintColor = .linkColor
      link.alignment = .left
      link.cell?.lineBreakMode = .byTruncatingMiddle
    #else
      link.contentHorizontalAlignment = .leading
    #endif
    addSubview(icon)
    addSubview(controls)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    _ recording: VideoRecording, chapters: VideoChapters, expanded: Bool,
    context: NativeViewContext
  ) {
    use(context)
    controls.use(context)
    label.value = recording.title
    #if os(macOS)
      label.toolTip = recording.title
    #endif
    var items: [NativeView] = []
    openFile = nil
    saveFile = nil
    link.invoke = nil
    switch recording {
    case .workspace(let video):
      if let opener = video.openFile {
        openFile = opener
        link.rename(recording.title)
        link.invoke = { [weak self] in self?.openFile?() }
        link.isEnabled = context.isEnabled
      }
      if let save = video.download {
        items.append(
          saveControl(video.path, title: recording.title, file: chapters.file, save: save))
      }
      if !video.compact && !chapters.chapters.isEmpty {
        actions.rename(expanded ? "Hide recording actions" : "Show recording actions")
        actions.setSymbol(expanded ? "sidebar.right" : "sidebar.squares.right")
        actions.isEnabled = context.isEnabled
        items.append(actions)
      }
    case .remote(let video):
      #if os(macOS)
        label.toolTip = video.url.absoluteString
      #endif
      open.invoke = { context.openURL(video.url) }
      open.isEnabled = context.isEnabled
      items.append(open)
    }
    display(label, when: link.invoke == nil)
    display(link, when: link.invoke != nil)
    controls.show(items)
  }

  private func saveControl(
    _ path: String, title: String, file: String?, save: @escaping (String) -> Void
  )
    -> NativeView
  {
    saveFile = save
    if let file {
      recordingMenu.show(
        "Download recording: \(title)", symbol: "arrow.down.to.line", iconOnly: true,
        help: "Download recording")
      recordingMenu.isEnabled = context.isEnabled
      recordingMenu.commands = { [weak self] in
        [
          WorkspaceCommand(title: "Download video") { self?.saveFile?(path) },
          WorkspaceCommand(title: "Download annotations (.vtt)") { self?.saveFile?(file) },
        ]
      }
      return recordingMenu
    }
    download.isEnabled = context.isEnabled
    download.rename("Download video: \(title)")
    download.invoke = { [weak self] in self?.saveFile?(path) }
    return download
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let controlsWidth = max(1, width - 54)
    return CGSize(
      width: width,
      height: max(44, label.intrinsicContentSize.height + 8, controls.height(for: controlsWidth)))
  }

  override func placeContents() {
    let width = min(max(0, bounds.width - 54), controls.preferredWidth)
    position(icon, leading: 12, top: floor((bounds.height - 18) / 2), width: 18, height: 18)
    let name: NativeView = link.invoke == nil ? label : link
    let height = name.intrinsicContentSize.height
    position(
      name, leading: 38, top: floor((bounds.height - height) / 2),
      width: bounds.width - width - 58, height: height)
    let controlsHeight = controls.height(for: width)
    position(
      controls, leading: bounds.width - width - 12,
      top: floor((bounds.height - controlsHeight) / 2),
      width: width, height: controlsHeight)
  }
}

// MARK: - Video Stage

private final class VideoStage: WorkspaceSurface {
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
  private var downloadAction: (() -> Void)?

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
      downloadAction = video.download.map { save in { save(video.path) } }
      alternative.invoke = { [weak self] in self?.downloadAction?() }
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

// MARK: - Chapter List

private final class VideoChapterList: WorkspaceSurface {
  private let stack = NativeStack(.vertical, spacing: 2, insets: ContentInsets(8))
  private lazy var pane = NativeScrollPane(content: stack)
  private var chapters: [VideoChapter] = []
  private var rows: [VideoChapterButton] = []
  private let observation = NativeObservation()
  var seek: ((Double) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(pane)
    identify(nil, label: "Recording actions")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    _ chapters: [VideoChapter], playback: WorkspaceVideoPlayback, context: NativeViewContext
  ) {
    use(context)
    pane.use(context)
    if self.chapters != chapters {
      self.chapters = chapters
      stack.reset()
      rows = chapters.map { chapter in
        let row = VideoChapterButton(chapter) { [weak self] in self?.seek?(chapter.time) }
        stack.append(row)
        return row
      }
    }
    for row in rows { row.use(context) }
    observation.cancel()
    guard !rows.isEmpty else { return }
    observation.bind {
      let time = playback.time
      return ChapterStatus(
        selected: chapters.lastIndex { $0.time <= time && time < $0.end },
        duration: playback.duration, failed: playback.phase == .failed)
    } update: { [weak self] status in
      guard let self else { return }
      for (index, button) in rows.enumerated() {
        let possible = status.duration.map { chapters[index].time < $0 } ?? true
        button.show(
          current: index == status.selected,
          enabled: context.isEnabled && !status.failed && possible)
      }
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    pane.preferredSize(in: limit)
  }
  override func placeContents() { pane.place(in: bounds) }

  private struct ChapterStatus: Equatable {
    let selected: Int?
    let duration: Double?
    let failed: Bool
  }
}

private final class VideoChapterButton: WorkspaceSurface {
  private let icon = WorkspaceSymbol()
  private let title = WorkspaceLabel(style: .small)
  private let time = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private let button = WorkspaceButton("", id: "workspace.video.chapter", iconOnly: true)

  init(_ chapter: VideoChapter, seek: @escaping @MainActor () -> Void) {
    super.init(frame: .zero)
    icon.show(symbol: "play")
    title.value = chapter.title
    time.value = WorkspaceVideoTime.clock(chapter.time)
    button.rename("\(chapter.title), \(time.value)")
    button.invoke = seek
    #if os(macOS)
      wantsLayer = true
      layer?.cornerRadius = 6
      button.isTransparent = true
      title.setAccessibilityElement(false)
      time.setAccessibilityElement(false)
    #else
      layer.cornerRadius = 6
      title.isAccessibilityElement = false
      time.isAccessibilityElement = false
    #endif
    for child in [icon, title, time, button] as [NativeView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(current: Bool, enabled: Bool) {
    button.isEnabled = enabled
    #if os(macOS)
      layer?.backgroundColor =
        current ? NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor : nil
      button.setAccessibilityValue(current ? "Current" : "")
      alphaValue = enabled ? 1 : 0.5
    #else
      backgroundColor = current ? tintColor.withAlphaComponent(0.15) : .clear
      button.accessibilityValue = current ? "Current" : ""
      alpha = enabled ? 1 : 0.5
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let height = title.height(for: max(1, width - 48 - time.intrinsicContentSize.width))
    return CGSize(width: width, height: max(40, height + 16))
  }

  override func placeContents() {
    let clock = time.intrinsicContentSize
    position(icon, leading: 8, top: 8, width: 16, height: 16)
    position(
      title, leading: 32, top: 8, width: bounds.width - 48 - clock.width, height: bounds.height - 16
    )
    position(
      time, leading: bounds.width - 8 - clock.width, top: 8, width: clock.width,
      height: clock.height)
    button.place(in: bounds)
  }
}
