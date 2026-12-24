import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One session the recent-sessions switcher offers.
nonisolated public struct RecentSessionRow: Hashable, Sendable, Identifiable {
  /// The session.
  public var id: String
  /// Its title.
  public var title: String
  /// Its agent: "Claude Code", "Codex".
  public var agent: String

  /// Creates a row.
  public init(id: String, title: String, agent: String) {
    self.id = id
    self.title = title
    self.agent = agent
  }
}

/// The switcher Control-Tab holds open (web `RecentSessionsSwitcher`): the most recently active
/// sessions, one selected; releasing Control opens it.
nonisolated public struct RecentSessionsSwitcherState: Hashable, Sendable {
  /// The sessions, most recently active first.
  public var rows: [RecentSessionRow]
  /// The selected row.
  public var selected: Int

  /// The number of recently active sessions offered by the standard Control-Tab switcher.
  public static let limit = 5

  /// The maximum number of visits persisted per account.
  public static let historyLimit = 50

  /// The switcher as Control-Tab (`offset` 1) or Control-Shift-Tab (`-1`) opens it: the row after
  /// the open session, or before it, wrapping; the first, or the last, when the open session
  /// isn't listed. `nil` with no rows.
  /// - Parameters:
  ///   - rows: The sessions.
  ///   - active: The open session.
  ///   - offset: The direction.
  public init?(rows: [RecentSessionRow], active: String?, offset: Int) {
    guard !rows.isEmpty else { return nil }
    self.rows = rows
    if let index = rows.firstIndex(where: { $0.id == active }) {
      selected = Self.wrapped(index + offset, count: rows.count)
    } else {
      selected = offset < 0 ? rows.count - 1 : 0
    }
  }

  /// Moves the selection by `offset`, wrapping.
  public mutating func step(by offset: Int) {
    guard !rows.isEmpty else { return }
    selected = Self.wrapped(selected + offset, count: rows.count)
  }

  /// Preserves the frozen order while removing sessions that became unreachable.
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

  /// The selected session.
  public var selectedID: String? { rows.indices.contains(selected) ? rows[selected].id : nil }

  private static func wrapped(_ index: Int, count: Int) -> Int {
    ((index % count) + count) % count
  }
}

/// What Control-Tab does in the key window: opens the recent-sessions switcher, or moves its
/// selection by the given offset.
public struct RecentSessionsAction {
  /// Opens the switcher or moves its selection: `1` down, `-1` up.
  public let step: @MainActor (Int) -> Void

  /// Offers the picker's actions from QuickPick when other sessions are reachable.
  public var canChoose: @MainActor () -> Bool = { false }
  /// Opens the picker until the user clicks or presses Return.
  public var choose: (@MainActor () -> Void)?
  /// Offers stepping directly through the sidebar's current rows.
  public var canStepSidebar: @MainActor () -> Bool = { false }
  /// Advances through the displayed order without opening the switcher.
  public var stepSidebar: (@MainActor (Int) -> Void)?

  func open(holdingDirection: Int?) {
    if let direction = holdingDirection { step(direction) } else { choose?() }
  }

  /// Creates the action.
  /// - Parameter step: Opens the switcher or moves its selection.
  public init(_ step: @escaping @MainActor (Int) -> Void) {
    self.step = step
  }
}

extension NativeViewContext {
  /// Switches from the current window’s palette to its recent sessions.
  public var paletteRecentSessions: RecentSessionsAction? {
    get { self[PaletteRecentSessionsOption.self] }
    set { self[PaletteRecentSessionsOption.self] = newValue }
  }

  private enum PaletteRecentSessionsOption: NativeContextKey {
    static let defaultValue: RecentSessionsAction? = nil
  }
}

extension NativeViewContext {
  /// The key window's recent-sessions switcher (the Mac's Control-Tab).
  public var recentSessions: RecentSessionsAction? {
    get { self[RecentSessionsOption.self] }
    set { self[RecentSessionsOption.self] = newValue }
  }

  private enum RecentSessionsOption: NativeContextKey {
    static let defaultValue: RecentSessionsAction? = nil
  }
}

/// The recent-sessions switcher's panel: a heading, the sessions with their agents, and how to
/// use it, drawn as a floating Mac panel near the top of the window.
public struct RecentSessionsSwitcherView {
  let state: RecentSessionsSwitcherState
  let select: @MainActor (Int) -> Void
  let commit: @MainActor () -> Void

  /// Creates the panel.
  /// - Parameters:
  ///   - state: The sessions and the selection.
  ///   - select: Selects a row, as hovering does.
  ///   - commit: Opens the selected session, as a click does.
  public init(
    state: RecentSessionsSwitcherState, select: @escaping @MainActor (Int) -> Void,
    commit: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.select = select
    self.commit = commit
  }

  static let heading: LocalizedStringResource = "Recent Sessions"
  static let help: LocalizedStringResource =
    "Press Tab to cycle · Release Control to switch · Esc to cancel"

  /// Builds the native switcher for a window.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    #if os(macOS)
      return MacRecentSessionsPanel(source: self).makeView(in: context)
    #else
      return MobileRecentSessionsPanel(self)
    #endif
  }

  /// Updates selection without losing list position or keyboard focus.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    #if os(macOS)
      (view as? BoundControl<MacRecentSessionsPanel>)?.apply(
        MacRecentSessionsPanel(source: self), in: context)
    #else
      (view as? MobileRecentSessionsPanel)?.display(self)
    #endif
  }

  var listHeight: CGFloat { min(CGFloat(state.rows.count) * 34, 250) }
}

// MARK: - MacRecentSessionsList

/// Cross-platform recent-sessions list backed by ``NativeListView``.
final class RecentSessionsListView: NativeSlot {
  let list: NativeListView<Int, String>
  private var source: RecentSessionsSwitcherView?
  private var rowsByID: [String: (index: Int, row: RecentSessionRow)] = [:]

  override init(frame: CGRect) {
    #if os(macOS)
      list = NativeListView(
        style: .plain, scrolls: true, rowHeight: .fixed(RecentSessionButton.rowHeight))
    #else
      list = NativeListView(style: .plain, scrolls: true, rowHeight: .automatic(estimated: 44))
    #endif
    super.init(frame: frame)
    content = list
    list.selectionMode = .none
    list.highlightStyle = .none
    list.allowsInnerControlFocus = true
    configurePlatform()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func configurePlatform() {
    #if os(macOS)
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
    #else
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
    #endif
  }

  func update(_ next: RecentSessionsSwitcherView) {
    let previous = source?.state
    let state = next.state
    source = next
    rowsByID = Dictionary(
      state.rows.enumerated().map { ($0.element.id, ($0.offset, $0.element)) },
      uniquingKeysWith: { first, _ in first })
    list.apply(rows: state.rows.map(\.id))
    if previous?.selected != state.selected || previous?.selectedID != state.selectedID,
      let id = state.selectedID
    {
      list.reveal(id, position: .nearest)
    }
  }

  #if os(iOS)
    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      guard gesture.state == .changed || gesture.state == .began,
        let path = list.tableView.indexPathForRow(at: gesture.location(in: list.tableView)),
        let source, source.state.selected != path.row
      else { return }
      source.select(path.row)
    }
  #endif
}

#if os(macOS)
  typealias RecentSessionsScrollView = RecentSessionsListView
#endif

// MARK: - MacRecentSessionsPanel

#if os(macOS)

  struct MacRecentSessionsPanel: NativeControlConfiguration {
    let source: RecentSessionsSwitcherView

    typealias Coordinator = Void
    typealias Control = RecentSessionsPanel
    func makeControl(context: Context) -> RecentSessionsPanel { RecentSessionsPanel() }

    func refresh(_ panel: RecentSessionsPanel, context: Context) {
      panel.show(source, direction: context.environment.layoutDirection)
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: RecentSessionsPanel, context: Context
    )
      -> CGSize?
    {
      let width = max(0, min(proposal.width ?? 480, 480))
      return CGSize(width: width, height: nsView.height(for: width, listHeight: source.listHeight))
    }
  }

  final class RecentSessionsPanel: NSView {
    private let material = NSVisualEffectView()
    private let heading = NSTextField(
      wrappingLabelWithString: String(localized: RecentSessionsSwitcherView.heading))
    private let help = NSTextField(
      wrappingLabelWithString: String(localized: RecentSessionsSwitcherView.help))
    private let list = RecentSessionsScrollView()
    private var listHeight: CGFloat = 0
    private static let inset = Theme.Spacing.medium
    private static let gap = Theme.Spacing.small
    private static let radius: CGFloat = 12

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = false
      wantsLayer = true
      layer?.shadowColor = NSColor.black.cgColor
      layer?.shadowOpacity = 0.2
      layer?.shadowRadius = 20
      layer?.shadowOffset = CGSize(width: 0, height: 8)
      material.material = .popover
      material.blendingMode = .withinWindow
      material.wantsLayer = true
      material.layer?.cornerCurve = .continuous
      material.layer?.cornerRadius = Self.radius
      material.layer?.masksToBounds = true
      material.layer?.borderWidth = 1
      updateBorderColor()
      heading.font = .preferredFont(forTextStyle: .headline)
      heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
      help.font = .preferredFont(forTextStyle: .caption1)
      help.textColor = .secondaryLabelColor
      material.setAccessibilityElement(false)
      for view in [material, heading, list, help] { addSubview(view) }
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityIdentifier("recent-sessions-switcher")
      setAccessibilityChildren([heading, list, help])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateBorderColor()
    }

    private func updateBorderColor() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        material.layer?.borderColor = NSColor.separatorColor.cgColor
      }
    }

    func show(_ source: RecentSessionsSwitcherView, direction: InterfaceDirection) {
      let alignment: NSTextAlignment = direction == .rightToLeft ? .right : .left
      if heading.alignment != alignment {
        heading.alignment = alignment
        help.alignment = alignment
      }
      if listHeight != source.listHeight {
        listHeight = source.listHeight
        needsLayout = true
      }
      list.update(source)
    }

    private func labelHeight(_ field: NSTextField, width: CGFloat) -> CGFloat {
      let available = max(1, width - 2 * Self.inset)
      let box = NSRect(x: 0, y: 0, width: available, height: .greatestFiniteMagnitude)
      return ceil(field.cell?.cellSize(forBounds: box).height ?? field.intrinsicContentSize.height)
    }

    func height(for width: CGFloat, listHeight: CGFloat) -> CGFloat {
      labelHeight(heading, width: width) + listHeight + labelHeight(help, width: width)
        + 2 * (Self.inset + Self.gap)
    }

    override func layout() {
      super.layout()
      if material.frame != bounds {
        material.frame = bounds
        layer?.shadowPath = unsafe CGPath(
          roundedRect: bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
      }
      let width = max(0, bounds.width - 2 * Self.inset)
      var top = Self.inset
      for (view, height) in [
        (heading as NSView, labelHeight(heading, width: bounds.width)),
        (list as NSView, listHeight), (help as NSView, labelHeight(help, width: bounds.width)),
      ] {
        let rect = NSRect(x: Self.inset, y: top, width: width, height: height)
        if view.frame != rect { view.frame = rect }
        top += height + Self.gap
      }
    }
  }
#endif

// MARK: - RecentSessionButton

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

    private static let textHeight = ceil(
      "M".size(withAttributes: [.font: font]).height)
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
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
          owner: self, userInfo: nil))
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

    override func mouseEntered(with event: NSEvent) {
      super.mouseEntered(with: event)
      choose?(false)
    }
    @objc private func activate() { choose?(true) }
  }
#endif
