import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  import UIKit
#endif

/// Forward table commands only while its grid or a field within it owns keyboard focus.
@MainActor
public struct DataTableFindActions {
  /// Opens the Find field.
  public let show: () -> Void
  /// Selects the next matching cell.
  public let next: () -> Void
  /// Selects the previous matching cell.
  public let previous: () -> Void

  #if os(macOS)
    /// The Find actions of the table that owns the window's first responder.
    public static func active(in window: NSWindow?) -> Self? {
      var responder = window?.firstResponder
      if let editor = responder as? NSTextView, editor.isFieldEditor,
        let owner = editor.delegate as? NSResponder
      {
        responder = owner
      }
      while let current = responder {
        if let pane = current as? DataTablePane { return pane.findActions }
        unsafe responder = current.nextResponder
      }
      return nil
    }
  #endif
}

enum DataTableFindHighlight {
  case none, match, current

  init(_ find: DataTableFind, row: Int, column: Int) {
    if find.currentMatch == .init(row: row, column: column) {
      self = .current
    } else {
      self = find.isMatch(row: row, column: column) ? .match : .none
    }
  }

  var fill: NativeColor {
    #if os(macOS)
      let color = NSColor.findHighlightColor
    #else
      let color = UIColor.systemYellow
    #endif
    switch self {
    case .none: return .clear
    case .match: return color.withAlphaComponent(0.3)
    case .current: return color
    }
  }
}

/// The preview and the Markdown editor share one field, match status and navigation strip.
final class WorkspaceFindBar: WorkspaceSurface {
  let field: WorkspaceInput
  private let status = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private let controls = WorkspaceControlRow(frame: .zero)
  private let previous: WorkspaceButton
  private let following: WorkspaceButton
  private let done: WorkspaceButton
  private let search = WorkspaceButton("Find in Table", symbol: "magnifyingglass", iconOnly: true)
  private let showsIcon: Bool
  var close: (() -> Void)?
  var step: ((Bool) -> Void)?

  init(_ placeholder: String, prefix: String, showsIcon: Bool = false) {
    self.showsIcon = showsIcon
    field = WorkspaceInput(placeholder, id: "\(prefix)-field", acceptsShiftReturn: true)
    previous = WorkspaceButton(
      "Previous Match", symbol: "chevron.up", id: "\(prefix)-previous", iconOnly: true)
    following = WorkspaceButton(
      "Next Match", symbol: "chevron.down", id: "\(prefix)-next", iconOnly: true)
    done = WorkspaceButton("Done", id: "\(prefix)-done")
    super.init(frame: .zero)
    addSubview(field)
    addSubview(controls)
    if showsIcon { addSubview(search) }
    status.identify("\(prefix)-status")
    previous.invoke = { [weak self] in self?.step?(false) }
    following.invoke = { [weak self] in self?.step?(true) }
    done.invoke = { [weak self] in self?.close?() }
    search.invoke = { [weak self] in self?.field.focus() }
    field.submitted = { [weak self] in self?.step?(true) }
    field.shiftSubmitted = { [weak self] in self?.step?(false) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  #if os(macOS)
    func shortcuts() {
      previous.keyEquivalent = "g"
      previous.keyEquivalentModifierMask = [.command, .shift]
      following.keyEquivalent = "g"
      following.keyEquivalentModifierMask = .command
      done.keyEquivalent = "\u{1B}"
      done.keyEquivalentModifierMask = []
    }
  #endif

  func show(_ summary: String?, hasMatches: Bool, context: NativeViewContext) {
    use(context)
    status.value = summary ?? ""
    field.isEnabled = context.isEnabled
    previous.isEnabled = hasMatches && context.isEnabled
    following.isEnabled = previous.isEnabled
    done.isEnabled = context.isEnabled
    search.isEnabled = context.isEnabled
    field.escaped = close
    controls.use(context)
    var items: [NativeView] = [previous, following]
    if summary != nil { items.insert(status, at: 0) }
    if close != nil { items.append(done) }
    controls.show(items)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(limit.width ?? bounds.width, place: false)
  }

  override func placeContents() { _ = measure(bounds.width, place: true) }

  private func measure(_ width: CGFloat, place: Bool) -> CGSize {
    let inner = max(0, width - 20)
    let wraps = inner < controls.preferredWidth + 100
    let trailing = min(inner, controls.preferredWidth)
    let rowHeight = controls.height(for: trailing)
    let icon = showsIcon ? max(24, search.intrinsicContentSize.width) : 0
    let height = max(24, field.intrinsicContentSize.height)
    let full = wraps ? height + 4 + rowHeight : max(height, rowHeight)
    if place {
      let top = wraps ? 0 : floor((full - height) / 2)
      let available = wraps ? inner : inner - trailing - 6
      if showsIcon { position(search, leading: 10, top: top, width: icon, height: height) }
      position(field, leading: 10 + icon, top: top, width: available - icon, height: height)
      position(
        controls, leading: width - 10 - trailing,
        top: wraps ? height + 4 : floor((full - rowHeight) / 2),
        width: trailing, height: rowHeight)
    }
    return CGSize(width: width, height: full + 6)
  }
}
