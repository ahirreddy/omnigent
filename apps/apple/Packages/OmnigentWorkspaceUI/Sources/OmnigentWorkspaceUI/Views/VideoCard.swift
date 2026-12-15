import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
