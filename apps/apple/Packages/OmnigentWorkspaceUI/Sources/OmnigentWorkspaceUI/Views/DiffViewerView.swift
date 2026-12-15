public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// How the diff is laid out.
nonisolated public enum DiffLayoutMode: String, Hashable, Sendable, CaseIterable, Identifiable {
  /// Side by side when the view is wide enough, unified otherwise.
  case automatic
  /// One column with removals above additions.
  case unified
  /// Old and new side by side.
  case split

  /// The width from which `automatic` shows side by side.
  public static let splitMinimumWidth: CGFloat = 860

  /// The layout used at `width`.
  /// - Parameter width: The available width.
  /// - Returns: `.unified` or `.split`.
  public func resolved(width: CGFloat) -> Self {
    switch self {
    case .automatic: width >= Self.splitMinimumWidth ? .split : .unified
    case .unified, .split: self
    }
  }

  /// The picker title.
  public var title: String {
    switch self {
    case .automatic: "Automatic"
    case .unified: "Unified"
    case .split: "Side by Side"
    }
  }

  /// The raw value.
  public var id: String { rawValue }
}

/// Which hunk is current, for previous and next navigation.
nonisolated public struct HunkNavigator: Hashable, Sendable {
  /// The number of hunks.
  public let total: Int
  /// The current hunk; `nil` before the first move.
  public private(set) var current: Int?

  /// A navigator over `total` hunks.
  /// - Parameter total: The number of hunks.
  public init(total: Int) {
    self.total = total
  }

  /// Moves to the next hunk, stopping at the last.
  /// - Returns: The new current hunk, or `nil` when there are none.
  @discardableResult
  public mutating func next() -> Int? {
    guard total > 0 else { return nil }
    current = current.map { min($0 + 1, total - 1) } ?? 0
    return current
  }

  /// Moves to the previous hunk, stopping at the first.
  /// - Returns: The new current hunk, or `nil` when there are none.
  @discardableResult
  public mutating func previous() -> Int? {
    guard total > 0 else { return nil }
    current = current.map { max($0 - 1, 0) } ?? 0
    return current
  }

  mutating func resize(to total: Int) {
    let previous = current
    self = Self(total: total)
    if let previous, total > 0 { current = min(previous, total - 1) }
  }

  /// "Change 2 of 5".
  public var label: String {
    guard total > 0 else { return "No changes" }
    guard let current else { return total == 1 ? "1 change" : "\(total) changes" }
    return "Change \(current + 1) of \(total)"
  }
}

/// A changed file's diff, unified or side by side (automatically side by side on wide
/// windows), with previous and next change navigation (Option-Command-Up and Down, or `p` and
/// `n`). Binary, identical, approximate and too-large diffs say so instead of rendering.
public struct DiffViewerView: WorkspaceScreen {
  fileprivate let diff: FileDiff
  fileprivate let source: any WorkspaceDataSource
  fileprivate let actions: WorkspaceActions
  fileprivate let mode: DiffLayoutMode

  /// A diff viewer.
  /// - Parameters:
  ///   - diff: The diff, computed by the core.
  ///   - mode: The initial layout.
  ///   - source: Used for absolute paths.
  ///   - actions: Host hooks.
  public init(
    diff: FileDiff, mode: DiffLayoutMode = .automatic, source: any WorkspaceDataSource,
    actions: WorkspaceActions = .none
  ) {
    self.diff = diff
    self.source = source
    self.actions = actions
    self.mode = mode
  }

  /// Creates the native diff viewer.
  public func makeView() -> NativeView {
    let view = DiffPane(frame: .zero)
    update(view)
    return view
  }

  /// Updates an existing diff viewer in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? DiffPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }

  fileprivate var subtitle: String {
    switch diff.change {
    case .renamed, .copied:
      "\(diff.oldPath ?? "") \u{2192} \(diff.newPath ?? "")"
    case .added: "\(diff.path), new file"
    case .deleted: "\(diff.path), deleted"
    case .modified: diff.path
    }
  }

  fileprivate var changeSymbol: String {
    switch diff.change {
    case .added: "doc.badge.plus"
    case .deleted: "trash"
    case .renamed, .copied: "arrow.right.doc.on.clipboard"
    case .modified: "doc.badge.ellipsis"
    }
  }

}

struct FileDiffBody {
  let diff: FileDiff
  let split: Bool
  let width: CGFloat
  let current: Int?
  let navigation: Int
}

struct DiffHeader {
  let symbol: String
  let name: String
  let path: String
  let added: UInt64
  let removed: UInt64
  let navigator: HunkNavigator
  let mode: DiffLayoutMode
  let choose: (DiffLayoutMode) -> Void
  let move: (Bool) -> Void
  let fileMenu: () -> PathMenu
}

private final class DiffPane: WorkspaceSurface {
  #if os(macOS)
    private let header = MacDiffHeaderView()
    private let divider = NSBox()
    private let rows = MacFileDiffScroll()
  #else
    private let header = MobileDiffHeaderView(frame: .zero)
    private let divider = UIView()
    private let rows = MobileFileDiffCollection()
  #endif
  private let notice = WorkspaceNotice(frame: .zero)
  private let status = WorkspaceStatus(frame: .zero)
  private var diff: FileDiff?
  private var mode: DiffLayoutMode = .automatic
  private var navigator = HunkNavigator(total: 0)
  private var navigation = 0
  private var renderedWidth: CGFloat = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      divider.boxType = .separator
      rows.navigate = { [weak self] event in self?.navigate(event) ?? false }
    #else
      divider.backgroundColor = .separator
      let focus = UITapGestureRecognizer(target: self, action: #selector(focusPane))
      focus.cancelsTouchesInView = false
      addGestureRecognizer(focus)
    #endif
    addSubview(header)
    addSubview(divider)
    identify("workspace.diff")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ next: DiffViewerView) {
    let diff = next.diff
    if self.diff?.path != diff.path {
      mode = next.mode
      navigator = HunkNavigator(total: diff.hunks.count)
    } else if navigator.total != diff.hunks.count {
      navigator.resize(to: diff.hunks.count)
    }
    self.diff = diff
    header.show(
      DiffHeader(
        symbol: next.changeSymbol, name: WorkspacePaths.name(of: diff.path), path: next.subtitle,
        added: diff.added, removed: diff.removed, navigator: navigator, mode: mode,
        choose: { [weak self] in self?.choose($0) },
        move: { [weak self] in self?.move(forward: $0) },
        fileMenu: { PathMenu(path: diff.path, source: next.source, actions: next.actions) }),
      direction: context.layoutDirection)
    display(notice, when: diff.approximate)
    if diff.approximate {
      notice.show(
        "This change is too large to align line by line; it is shown as a replacement.",
        symbol: "wand.and.rays")
    }
    let unavailable = placeholder(diff)
    display(rows, when: !unavailable)
    display(status, when: unavailable)
    // Typography changes invalidate the document even while its viewport is stationary.
    _ = CodeTypography.shared.nativeFont(size: 12)
    renderedWidth = 0
  }

  private func placeholder(_ diff: FileDiff) -> Bool {
    if diff.binary {
      status.show("Binary File", symbol: "doc.zipper", detail: "Binary files have no line diff.")
    } else if diff.tooLarge {
      status.show(
        "Diff Too Large", symbol: "rectangle.stack.badge.minus",
        detail: "This change is too large to show. Open the file to review it.")
    } else if diff.isIdentical {
      status.show(
        "No Differences", symbol: "equal.circle",
        detail: "The file matches its state at the start of the session.")
    } else {
      return false
    }
    return true
  }

  private func choose(_ layout: DiffLayoutMode) {
    guard mode != layout else { return }
    mode = layout
    refresh()
  }

  private func move(forward: Bool) {
    let target = forward ? navigator.next() : navigator.previous()
    guard target != nil else { return }
    navigation &+= 1
    refresh()
  }

  override func placeContents() {
    guard let diff else { return }
    let width = bounds.width
    let height = header.arrange(width: width, place: false)
    header.place(x: 0, y: 0, width: width, height: height)
    divider.place(x: 0, y: height, width: width, height: 1)
    var top = height + 1
    if diff.approximate {
      notice.place(x: 0, y: top, width: width, height: notice.height(for: width))
      top = notice.frame.maxY
    }
    let remaining = bounds.height - top
    guard !diff.binary, !diff.tooLarge, !diff.isIdentical else {
      status.place(x: 0, y: top, width: width, height: remaining)
      return
    }
    rows.place(x: 0, y: top, width: width, height: remaining)
    guard width > 0, renderedWidth != width else { return }
    renderedWidth = width
    let body = FileDiffBody(
      diff: diff, split: mode.resolved(width: width) == .split, width: width,
      current: navigator.current, navigation: navigation)
    let animated = WorkspaceTheme.animates && !context.accessibilityReduceMotion
    #if os(macOS)
      rows.show(body, scheme: context.colorScheme, rightToLeft: rtl, animateNavigation: animated)
    #else
      rows.show(body, scheme: context.colorScheme, rtl: rtl, animated: animated)
    #endif
  }

  #if os(macOS)
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) { unsafe window?.makeFirstResponder(self) }

    override func keyDown(with event: NSEvent) {
      if !navigate(event) { super.keyDown(with: event) }
    }

    private func navigate(_ event: NSEvent) -> Bool {
      guard event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
      else { return false }
      switch event.charactersIgnoringModifiers {
      case "n", "j": move(forward: true)
      case "p", "k": move(forward: false)
      default: return false
      }
      return true
    }
  #else
    override var canBecomeFirstResponder: Bool { true }

    @objc private func focusPane() { becomeFirstResponder() }

    override var keyCommands: [UIKeyCommand] {
      guard navigator.total > 0 else { return [] }
      let keys = ["n", "j", "p", "k", UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow]
      return keys.map {
        UIKeyCommand(
          input: $0,
          modifierFlags: $0 == UIKeyCommand.inputUpArrow || $0 == UIKeyCommand.inputDownArrow
            ? [.command, .alternate] : [],
          action: #selector(navigate(_:)))
      }
    }

    @objc private func navigate(_ key: UIKeyCommand) {
      move(
        forward: key.input == "n" || key.input == "j" || key.input == UIKeyCommand.inputDownArrow)
    }
  #endif
}
