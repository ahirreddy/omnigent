import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class VideoChapterList: WorkspaceSurface {
  private let stack = NativeStack(.vertical, spacing: 2, insets: ContentInsets(8))
  private lazy var pane = WorkspaceScroll(stack)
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

  init(_ chapter: VideoChapter, seek: @escaping () -> Void) {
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
