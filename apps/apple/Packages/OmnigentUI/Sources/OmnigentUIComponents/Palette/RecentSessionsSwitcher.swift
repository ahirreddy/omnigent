import Foundation
public import OmnigentPlatform
import QuartzCore

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Session entry offered by the recent-sessions switcher.
nonisolated public struct RecentSessionRow: Hashable, Sendable, Identifiable {
  /// Session identifier.
  public var id: String
  /// Display title.
  public var title: String
  /// Agent label.
  public var agent: String

  /// Creates a recent-session row.
  public init(id: String, title: String, agent: String) {
    self.id = id
    self.title = title
    self.agent = agent
  }
}

/// Selection state for the Control-Tab recent-sessions switcher.
nonisolated public struct RecentSessionsSwitcherState: Hashable, Sendable {
  /// Recently active sessions, newest first.
  public var rows: [RecentSessionRow]
  /// Currently highlighted row index.
  public var selected: Int

  /// Default number of rows offered by the Control-Tab switcher.
  public static let limit = 5
  /// Maximum number of session visits persisted per account.
  public static let historyLimit = 50

  /// Initializes the switcher with selection stepped from `active` by `offset`, or `nil` if empty.
  public init?(rows: [RecentSessionRow], active: String?, offset: Int) {
    guard !rows.isEmpty else { return nil }
    self.rows = rows
    if let index = rows.firstIndex(where: { $0.id == active }) {
      selected = Self.wrapped(index + offset, count: rows.count)
    } else {
      selected = offset < 0 ? rows.count - 1 : 0
    }
  }

  /// Moves the selection by `offset`, wrapping at the ends.
  public mutating func step(by offset: Int) {
    guard !rows.isEmpty else { return }
    selected = Self.wrapped(selected + offset, count: rows.count)
  }

  /// Drops unavailable sessions while preserving order and advancing selection in `direction`.
  public mutating func keepAvailable(direction: Int, _ available: (String) -> Bool) {
    guard !rows.isEmpty else { return }
    var index = rows.indices.contains(selected) ? selected : 0
    var next: String?
    for _ in rows.indices {
      if available(rows[index].id) {
        next = rows[index].id
        break
      }
      index = Self.wrapped(index + direction, count: rows.count)
    }
    rows.removeAll { !available($0.id) }
    selected = rows.firstIndex { $0.id == next } ?? 0
  }

  /// Identifier of the currently selected session.
  public var selectedID: String? { rows.indices.contains(selected) ? rows[selected].id : nil }

  private static func wrapped(_ index: Int, count: Int) -> Int { ((index % count) + count) % count }
}

/// Handler opening or stepping the window's recent-sessions switcher.
public struct RecentSessionsAction {
  /// Opens the switcher or moves selection (`1` down, `-1` up).
  public let step: @MainActor (Int) -> Void
  /// Whether QuickPick should offer opening the session picker.
  public var canChoose: @MainActor () -> Bool = { false }
  /// Opens the picker until confirmed or dismissed.
  public var choose: (@MainActor () -> Void)?
  /// Whether direct sidebar stepping is available.
  public var canStepSidebar: @MainActor () -> Bool = { false }
  /// Steps directly through displayed sidebar sessions.
  public var stepSidebar: (@MainActor (Int) -> Void)?

  /// Creates the recent-sessions action.
  public init(_ step: @escaping @MainActor (Int) -> Void) { self.step = step }

  func open(holdingDirection: Int?) {
    if let direction = holdingDirection { step(direction) } else { choose?() }
  }
}

extension NativeViewContext {
  /// Switches from the current window's palette to its recent sessions.
  public var paletteRecentSessions: RecentSessionsAction? {
    get { self[PaletteRecentSessionsOption.self] }
    set { self[PaletteRecentSessionsOption.self] = newValue }
  }
  private enum PaletteRecentSessionsOption: NativeContextKey {
    static let defaultValue: RecentSessionsAction? = nil
  }

  /// Key window's recent-sessions switcher action.
  public var recentSessions: RecentSessionsAction? {
    get { self[RecentSessionsOption.self] }
    set { self[RecentSessionsOption.self] = newValue }
  }
  private enum RecentSessionsOption: NativeContextKey {
    static let defaultValue: RecentSessionsAction? = nil
  }
}

/// Floating recent-sessions switcher panel.
public struct RecentSessionsSwitcherView {
  let state: RecentSessionsSwitcherState
  let select: @MainActor (Int) -> Void
  let commit: @MainActor () -> Void

  static let heading: LocalizedStringResource = "Recent Sessions"
  static let help: LocalizedStringResource =
    "Press Tab to cycle · Release Control to switch · Esc to cancel"

  /// Creates the switcher panel.
  public init(
    state: RecentSessionsSwitcherState, select: @escaping @MainActor (Int) -> Void,
    commit: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.select = select
    self.commit = commit
  }

  /// Builds the native switcher view for a window.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let panel = RecentSessionsPanel(frame: .zero)
    panel.show(self, in: context)
    return panel
  }

  /// Updates selection without losing list position or keyboard focus.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RecentSessionsPanel)?.show(self, in: context)
  }

  var listHeight: CGFloat { min(CGFloat(state.rows.count) * RecentSessionsListView.rowStep, 250) }
}

final class RecentSessionsListView: NativeSlot {
  let list: NativeListView<Int, String>
  private var source: RecentSessionsSwitcherView?
  private var rowsByID: [String: (index: Int, row: RecentSessionRow)] = [:]

  override init(frame: CGRect) {
    list = NativeListView(style: .plain, scrolls: true, rowHeight: Self.initialRowHeight)
    super.init(frame: frame)
    content = list
    list.selectionMode = .none
    list.highlightStyle = .none
    list.allowsInnerControlFocus = true
    configurePlatform()
  }

  func update(_ next: RecentSessionsSwitcherView) {
    let previous = source?.state
    let state = next.state
    source = next
    rowsByID = Dictionary(
      state.rows.enumerated().map { ($0.element.id, ($0.offset, $0.element)) },
      uniquingKeysWith: { first, _ in first })
    list.apply(rows: state.rows.map(\.id))
    if previous?.rows.count != state.rows.count { invalidateMeasurement() }
    if previous?.selected != state.selected || previous?.selectedID != state.selectedID,
      let id = state.selectedID
    {
      list.reveal(id, position: .nearest)
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 480, height: source?.listHeight ?? 0)
  }

  #if os(macOS)
    static let rowStep: CGFloat = 34
    private static let initialRowHeight: NativeListRowHeight<String> = .fixed(
      RecentSessionButton.rowHeight)

    private func configurePlatform() {
      list.intercellSpacing = CGSize(width: 0, height: Theme.Spacing.tiny)
      list.tableView.setAccessibilityLabel("Recent Sessions")
      list.reuseID = { _ in "recent-session" }
      list.makeRow = { [weak self] _ in
        let button = RecentSessionButton()
        button.choose = { [weak self, weak button] commit in
          guard let self, let id = button?.session?.id, let entry = rowsByID[id], let source
          else { return }
          source.select(entry.index)
          if commit { source.commit() }
        }
        return button
      }
      list.configureRow = { [weak self] view, id, _ in
        guard let self, let button = view as? RecentSessionButton, let entry = rowsByID[id],
          let source
        else { return }
        button.update(entry.row, selected: entry.index == source.state.selected)
      }
    }
  #else
    static let rowStep: CGFloat = 44
    private static let initialRowHeight: NativeListRowHeight<String> = .automatic(estimated: 44)

    private func configurePlatform() {
      setContentHuggingPriority(.defaultLow, for: .vertical)
      setContentCompressionResistancePriority(.defaultLow, for: .vertical)
      list.showsSeparators = false
      list.activationPolicy = .singleClick
      list.reuseID = { _ in "session" }
      list.makeUIKitCell = { _, key in UITableViewCell(style: .default, reuseIdentifier: key) }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let entry = rowsByID[id], let source else { return }
        let selected = source.state.selected == entry.index
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = "recent-session-\(entry.row.id)"
        cell.accessibilityTraits = selected ? [.button, .selected] : .button
        var configuration = UIListContentConfiguration.valueCell()
        configuration.text = entry.row.title
        configuration.secondaryText = entry.row.agent
        configuration.textProperties.color = selected ? .white : .label
        configuration.secondaryTextProperties.color = selected ? .white : .secondaryLabel
        cell.contentConfiguration = configuration
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = selected ? tintColor : .clear
        background.cornerRadius = 6
        cell.backgroundConfiguration = background
      }
      list.onActivate = { [weak self] id, _ in
        guard let self, let entry = rowsByID[id], let source else { return }
        source.select(entry.index)
        source.commit()
      }
      list.tableView.addGestureRecognizer(
        UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      guard gesture.state == .changed || gesture.state == .began,
        let path = list.tableView.indexPathForRow(at: gesture.location(in: list.tableView)),
        let source, source.state.selected != path.row
      else { return }
      source.select(path.row)
    }
  #endif
}

final class RecentSessionsPanel: NativeLayoutView {
  private static let radius: CGFloat = 12
  private let heading = NativeLabel(
    String(localized: RecentSessionsSwitcherView.heading),
    font: .preferredFont(forTextStyle: .headline))
  private let help = NativeLabel(
    String(localized: RecentSessionsSwitcherView.help),
    font: .preferredFont(forTextStyle: .caption1), secondary: true)
  private let list = RecentSessionsListView(frame: .zero)
  private let surface: NativeBlurSurface
  private var rowCount = 0

  override init(frame: CGRect) {
    heading.isHeading = true
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium),
      views: [heading, list, help])
    surface = NativeBlurSurface(style: .popover, cornerRadius: Self.radius, content: stack)
    super.init(frame: frame)
    configureAccessibility(id: "recent-sessions-switcher", role: .group, isElement: true)
    surface.configureAccessibility(isElement: false)
    clipsToBounds = false
    setLayerShadow(opacity: 0.2, radius: 20, offset: CGSize(width: 0, height: 8))
    setAccessibleElements([heading, list, help])
    addSubview(surface)
    onAppearanceChange { [weak self] in self?.applyBorder() }
    applyBorder()
  }

  func show(_ source: RecentSessionsSwitcherView, in context: NativeViewContext) {
    let alignment: NSTextAlignment = context.isRightToLeft ? .right : .left
    heading.align(alignment)
    help.align(alignment)
    list.update(source)
    if rowCount != source.state.rows.count {
      rowCount = source.state.rows.count
      invalidateMeasurement()
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    surface.preferredSize(
      in: .init(width: max(0, min(limit.width ?? 480, 480)), height: limit.height))
  }

  override func arrange(in rect: CGRect) {
    surface.place(in: rect)
    setLayerShadow(
      opacity: 0.2, radius: 20, offset: CGSize(width: 0, height: 8),
      path: unsafe CGPath(
        roundedRect: rect, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil))
  }

  private func applyBorder() {
    surface.effectView.setSurface(border: .separator, borderWidth: 1, cornerRadius: Self.radius)
  }
}

#if os(macOS)
  final class RecentSessionButton: MacPressButton {
    var choose: ((_ commit: Bool) -> Void)?
    private(set) var session: RecentSessionRow?
    private var selected = false
    private var nameWidth: CGFloat = 0
    private var agentWidth: CGFloat = 0
    private var name = NSAttributedString(string: "")
    private var agent = NSAttributedString(string: "")
    private static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private static let textHeight = ceil("M".size(withAttributes: [.font: font]).height)
    static let rowHeight = textHeight + 2 * Theme.Spacing.extraSmall
    private static let paragraph: NSParagraphStyle = {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byTruncatingTail
      return style
    }()

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      target = self
      action = #selector(activate)
      onHover { [weak self] inside in if inside { self?.choose?(false) } }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func update(_ row: RecentSessionRow, selected: Bool) {
      let changed = session != row
      guard changed || self.selected != selected else { return }
      if changed {
        if session?.id != row.id { cancelPress() }
        session = row
        setAccessibilityIdentifier("recent-session-\(row.id)")
        setAccessibilityLabel("\(row.title), \(row.agent)")
      }
      self.selected = selected
      name = Self.text(row.title, color: selected ? .white : .labelColor)
      agent = Self.text(
        row.agent, color: selected ? .white.withAlphaComponent(0.85) : .secondaryLabelColor)
      if changed {
        nameWidth = ceil(name.size().width)
        agentWidth = ceil(agent.size().width)
      }
      setAccessibilitySelected(selected)
      needsDisplay = true
    }

    private static func text(_ string: String, color: NSColor) -> NSAttributedString {
      NSAttributedString(
        string: string,
        attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    override func draw(_ dirtyRect: NSRect) {
      if selected {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
      }
      let content = bounds.insetBy(dx: Theme.Spacing.small, dy: 0)
      let width = min(agentWidth, max(0, content.width * 0.5))
      let visibleNameWidth = min(nameWidth, max(0, content.width - width - Theme.Spacing.medium))
      let leftToRight = userInterfaceLayoutDirection == .leftToRight
      let height = Self.textHeight
      let textOriginY = (bounds.height - height) * 0.5
      name.draw(
        in: NSRect(
          x: leftToRight ? content.minX : content.maxX - visibleNameWidth, y: textOriginY,
          width: visibleNameWidth, height: height))
      agent.draw(
        in: NSRect(
          x: leftToRight ? content.maxX - width : content.minX, y: textOriginY, width: width,
          height: height))
    }

    @objc private func activate() { choose?(true) }
  }
#endif
