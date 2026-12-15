import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class PatchCounts: WorkspaceSurface {
  private let plus = WorkspaceLabel(style: .caption, lines: 1)
  private let minus = WorkspaceLabel(style: .caption, lines: 1)

  init() {
    super.init(frame: .zero)
    plus.textColor = .systemGreen
    minus.textColor = .systemRed
    #if os(macOS)
      plus.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
      minus.font = plus.font
    #endif
    addSubview(plus)
    addSubview(minus)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(added: UInt64?, removed: UInt64?) {
    plus.value = added.map { "+\($0)" } ?? ""
    minus.value = removed.map { "-\($0)" } ?? ""
    requestLayout()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = plus.intrinsicContentSize.width + minus.intrinsicContentSize.width
    return CGSize(
      width: width + 4,
      height: max(plus.intrinsicContentSize.height, minus.intrinsicContentSize.height))
  }

  override func placeContents() {
    let first = min(bounds.width, plus.intrinsicContentSize.width)
    plus.place(x: 0, y: 0, width: first, height: bounds.height)
    minus.place(x: first + 4, y: 0, width: bounds.width - first - 4, height: bounds.height)
  }
}

final class StackedFileHeader: WorkspaceSurface {
  private let chevron = WorkspaceSymbol()
  private let icon = WorkspaceSymbol()
  private let name = WorkspaceLabel(style: .heading, lines: 1)
  private let path = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private let stats = PatchCounts()
  private let button = WorkspaceButton("", iconOnly: true)
  private var accessory: NativeView?
  private var currentPath: String?
  #if os(macOS)
    private let divider = NSBox()
  #else
    private let divider = UIView()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    path.lineBreakMode = .byTruncatingHead
    #if os(macOS)
      wantsLayer = true
      divider.boxType = .separator
      button.isTransparent = true
      button.setAccessibilityHelp("Shows or hides this file's changes")
    #else
      backgroundColor = .secondarySystemBackground
      divider.backgroundColor = .separator
      button.accessibilityHint = "Shows or hides this file's changes"
    #endif
    for child in [chevron, icon, name, path, stats, divider, button] as [NativeView] {
      addSubview(child)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ file: StackedDiffFile, model: StackedDiffPage, context: NativeViewContext) {
    use(context)
    let collapsed = model.content.collapsed.contains(file.path)
    chevron.show(symbol: collapsed ? "chevron.forward" : "chevron.down")
    icon.show(symbol: Self.symbol(file.kind))
    #if os(macOS)
      icon.contentTintColor = Self.color(file.kind)
      layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    #else
      icon.tintColor = Self.color(file.kind)
    #endif
    name.value = WorkspacePaths.name(of: file.path)
    path.value = Self.subtitle(file)
    stats.show(added: file.added, removed: file.removed)
    stats.isHidden = file.added == nil && file.removed == nil
    button.rename("\(file.path), \(collapsed ? "collapsed" : "expanded")")
    button.isEnabled = context.isEnabled
    #if os(macOS)
      button.toolTip = file.renamedFrom.map { "\($0) \u{2192} \(file.path)" } ?? file.path
    #endif
    let toggle = model.actions.toggle
    button.invoke = { toggle?(file.path) }
    let slot = model.content.annotations.headers[file.path]
    let next = slot?(file.path == currentPath ? accessory : nil)
    currentPath = file.path
    if next !== accessory {
      accessory?.removeFromSuperview()
      accessory = next
      if let next { addSubview(next) }
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let height = accessory?.contentSizeThatFits(width: width * 0.5).height ?? 0
    #if os(macOS)
      let minimum: CGFloat = 28
    #else
      let minimum: CGFloat = 44
    #endif
    return CGSize(
      width: width, height: max(minimum, height + 4, name.intrinsicContentSize.height + 12))
  }

  override func placeContents() {
    let width = bounds.width
    let height = bounds.height
    let span = accessory?.contentSizeThatFits(width: width * 0.5).width ?? 0
    if let accessory {
      position(accessory, leading: width - 10 - span, top: 2, width: span, height: height - 4)
    }
    let end = width - 10 - (span > 0 ? span + 6 : 0)
    position(chevron, leading: 10, top: (height - 12) / 2, width: 12, height: 12)
    position(icon, leading: 28, top: (height - 15) / 2, width: 15, height: 15)
    let counts = stats.isHidden ? 0 : min(stats.intrinsicContentSize.width, max(0, end - 90))
    position(stats, leading: end - counts, top: 0, width: counts, height: height)
    let remainder = max(0, end - counts - 57)
    let title = min(name.intrinsicContentSize.width, remainder)
    position(name, leading: 49, top: 0, width: title, height: height)
    position(path, leading: 55 + title, top: 0, width: remainder - title - 6, height: height)
    divider.place(x: 0, y: height - 1, width: width, height: 1)
    position(button, leading: 0, top: 0, width: end, height: height)
  }

  private static func subtitle(_ file: StackedDiffFile) -> String {
    if let previous = file.renamedFrom { return "\(previous) \u{2192} \(file.path)" }
    switch file.kind {
    case .added: return "new file"
    case .deleted: return "deleted"
    case .renamed, .modified: return WorkspacePaths.directory(of: file.path)
    }
  }

  /// A file glyph carrying the change, as the web's status icons.
  static func symbol(_ kind: ChangedFileKind) -> String {
    switch kind {
    case .added: "doc.badge.plus"
    case .modified: "doc.badge.ellipsis"
    case .deleted: "doc.badge.minus"
    case .renamed: "arrow.right.doc.on.clipboard"
    }
  }

  /// The glyph's color: green added, amber modified, red deleted, blue renamed.
  static func color(_ kind: ChangedFileKind) -> NativeColor {
    switch kind {
    case .added: .systemGreen
    case .modified: .systemOrange
    case .deleted: .systemRed
    case .renamed: .systemBlue
    }
  }
}
