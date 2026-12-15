import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class VideoHeader: WorkspaceSurface {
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
    link.invoke = nil
    switch recording {
    case .workspace(let video):
      if let opener = video.openFile {
        link.rename(recording.title)
        link.invoke = opener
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
    if let file {
      recordingMenu.show(
        "Download recording: \(title)", symbol: "arrow.down.to.line", iconOnly: true,
        help: "Download recording")
      recordingMenu.isEnabled = context.isEnabled
      recordingMenu.commands = {
        [
          WorkspaceCommand(title: "Download video") { save(path) },
          WorkspaceCommand(title: "Download annotations (.vtt)") { save(file) },
        ]
      }
      return recordingMenu
    }
    download.isEnabled = context.isEnabled
    download.rename("Download video: \(title)")
    download.invoke = { save(path) }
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
