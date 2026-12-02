#if os(macOS)
  import AppKit
  import SwiftUI

  final class MacSidebarProjectCell: NSTableCellView {
    private static let newLabel = "New session in project"
    private let name = NSTextField(labelWithString: "")
    private let icons = MacSidebarProjectIcons()
    private(set) var activity: MacSidebarSessionActivity?
    private let disclosure = NSButton()
    private var create: NSButton?
    private var actions: NSButton?
    private struct Binding: Equatable {
      let closed: MacSidebarProjectRow.Closed
      let revision: Int
      let fontSize: CGFloat
    }

    private var binding: Binding?
    private var pendingActions: (() -> MacSidebarProjectSource)?
    private var source: MacSidebarProjectSource?
    private var actionSource: MacSidebarProjectSource? { pendingActions?() ?? source }
    private var environment = EnvironmentValues()
    private var openBoard: () -> Void = {}
    private var tracking: NSTrackingArea?
    private var hovered = false
    private var targeted = false
    private var marker: SidebarMarker?
    private var observation = MacSidebarProjectActivity()
    private let pager = MacSidebarProjectSource.Pager()

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
      NSSize(
        width: NSView.noIntrinsicMetric,
        height: max(Theme.Control.sidebarRow, name.intrinsicContentSize.height + 4))
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      name.lineBreakMode = .byTruncatingTail
      name.setAccessibilityElement(false)
      addSubview(name)
      addSubview(icons.folder)
      configure(disclosure, symbol: "rectangle.expand.vertical", action: #selector(toggle))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func show(
      _ source: MacSidebarProjectSource, environment: EnvironmentValues,
      fontSize: CGFloat, openBoard: @escaping () -> Void
    ) {
      binding = nil
      pendingActions = nil
      let previous = self.source
      self.source = source
      self.environment = environment
      self.openBoard = openBoard
      if source.project.id != previous?.project.id {
        observation.end(previous?.project.id, in: self)
        marker = nil
        targeted = false
      }
      if previous?.project.isPlaceholder != source.project.isPlaceholder {
        updateDragTypes(placeholder: source.project.isPlaceholder)
      }
      if name.stringValue != source.project.name { name.stringValue = source.project.name }
      let font = NSFont.systemFont(
        ofSize: fontSize, weight: environment.legibilityWeight == .bold ? .semibold : .regular)
      if font != name.font {
        name.font = font
        invalidateIntrinsicContentSize()
      }
      icons.show(source.project, font: font, environment: environment, in: self)
      let expanded = source.expanded
      if previous?.expanded != expanded {
        disclosure.image = NSImage(
          systemSymbolName: expanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical",
          accessibilityDescription: nil)
        let label = expanded ? "Collapse project" : "Expand project"
        disclosure.toolTip = label
        disclosure.setAccessibilityLabel(label)
        disclosure.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
      }
      if previous?.project.id != source.project.id || previous?.project.name != source.project.name
      {
        setProjectLabels(source.project)
      }
      updateAccessibility(source)
      refreshAccessories()
      if unsafe window != nil {
        observeMarker()
        pager.update(source)
      }
    }

    private func updateDragTypes(placeholder: Bool) {
      if placeholder { unregisterDraggedTypes() } else { registerForDraggedTypes([.string]) }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil {
        observation.end(source?.project.id, in: self)
        pager.update(nil)
        if hovered {
          hovered = false
          refreshAccessories()
        }
      } else {
        observeMarker()
        pager.update(source)
      }
    }

    /// Read live hidden sessions outside the enclosing SwiftUI table update.
    private func observeMarker() {
      observation.show(source?.marker, projectID: source?.project.id, in: self) { [weak self] in
        self?.setMarker($0)
      }
    }

    private func setMarker(_ value: SidebarMarker?) {
      guard marker != value else { return }
      marker = value
      refreshAccessories()
    }

    private var canCreate: Bool {
      source?.project.isPlaceholder == false && source?.menu.actions.newSessionInProject != nil
    }

    private lazy var newAction = NSAccessibilityCustomAction(name: Self.newLabel) { [weak self] in
      guard let self, canCreate, environment.isEnabled else { return false }
      newSession()
      return true
    }

    @objc private func newSession() {
      guard let source = actionSource, canCreate else { return }
      source.menu.actions.newSessionInProject?(source.project)
    }

    @objc private func toggle() { actionSource?.toggle() }

    override func accessibilityPerformPress() -> Bool {
      guard let source, environment.isEnabled else { return false }
      if source.opensBoard { openBoard() } else { toggle() }
      return true
    }

    override func menu(for event: NSEvent) -> NSMenu? { projectMenu() }

    private func projectMenu() -> NSMenu? {
      guard let source = actionSource, !source.project.isPlaceholder else { return nil }
      return NSHostingMenu(rootView: source.menu.items.environment(\.self, environment))
    }

    @objc private func showMenu() {
      guard let actions else { return }
      projectMenu()?.popUp(positioning: nil, at: NSPoint(x: 0, y: actions.bounds.maxY), in: actions)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard tracking == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited],
        owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
      guard !hovered else { return }
      hovered = true
      refreshAccessories()
    }
    override func mouseExited(with event: NSEvent) {
      guard hovered else { return }
      hovered = false
      refreshAccessories()
    }

    override func layout() {
      super.layout()
      observation.startIfNeeded(source?.project.id, in: self)
      placeControls()
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      drawBackground()
    }

    func dragWriter() -> NSPasteboardItem? {
      guard let source, !source.project.isPlaceholder else { return nil }
      let item = NSPasteboardItem()
      item.setString(SidebarDragItem.project(source.project.id).payload, forType: .string)
      return item
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      guard dragItem(sender) != nil else { return [] }
      let mask = sender.draggingSourceOperationMask
      let operation: NSDragOperation = mask.contains(.move) ? .move : mask.intersection(.copy)
      targeted = !operation.isEmpty
      needsDisplay = true
      return operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
      targeted = false
      needsDisplay = true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      targeted = false
      needsDisplay = true
      guard let item = dragItem(sender) else { return false }
      return actionSource?.drop(item) == true
    }
  }

  extension MacSidebarProjectCell {
    static func reusing(in table: NSTableView) -> MacSidebarProjectCell {
      let id = NSUserInterfaceItemIdentifier("sidebar-project-folder")
      let cell =
        table.makeView(withIdentifier: id, owner: nil) as? MacSidebarProjectCell
        ?? MacSidebarProjectCell()
      cell.identifier = id
      if let table = table as? MacSidebarListView { cell.observation = table.projectActivity }
      return cell
    }

    func bind(
      _ row: MacSidebarProjectRow, revision: Int, environment: EnvironmentValues, fontSize: CGFloat,
      openBoard: @escaping (String) -> Void
    ) {
      let next = row.closed.map { Binding(closed: $0, revision: revision, fontSize: fontSize) }
      if let next, next == binding {
        self.environment = environment
        self.openBoard = { openBoard(next.closed.id) }
        pendingActions = row.source
        return
      }
      let current = row.source()
      let id = current.project.id
      show(current, environment: environment, fontSize: fontSize) { openBoard(id) }
      binding = next
    }

    private func dragItem(_ sender: any NSDraggingInfo) -> SidebarDragItem? {
      guard source?.project.isPlaceholder == false else { return nil }
      return sender.draggingPasteboard.string(forType: .string).flatMap(
        SidebarDragItem.init(payload:))
    }

    private func configure(_ button: NSButton, symbol: String, action: Selector) {
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      button.title = ""
      button.setAccessibilityElement(true)
      button.isBordered = false
      button.imagePosition = .imageOnly
      button.contentTintColor = .secondaryLabelColor
      button.isEnabled = environment.isEnabled
      button.target = self
      button.action = action
      addSubview(button)
    }

    private func prepareHoverButtons(_ project: SessionProject) {
      if canCreate, create == nil {
        let button = NSButton()
        configure(button, symbol: "plus.bubble", action: #selector(newSession))
        button.setAccessibilityIdentifier("project-new-session")
        button.setAccessibilityLabel("New session in \(project.name)")
        button.toolTip = Self.newLabel
        create = button
      }
      if actions == nil {
        let button = NSButton()
        configure(button, symbol: "ellipsis", action: #selector(showMenu))
        button.toolTip = "Project actions"
        button.setAccessibilityLabel("Project actions")
        actions = button
      }
    }

    private func setProjectLabels(_ project: SessionProject) {
      disclosure.setAccessibilityIdentifier("sidebar-project-toggle-\(project.id)")
      create?.setAccessibilityLabel("New session in \(project.name)")
      setAccessibilityLabel(project.name)
      setAccessibilityIdentifier("sidebar-project-\(project.id)")
    }

    private func updateAccessibility(_ source: MacSidebarProjectSource) {
      for button in [disclosure, create, actions].compactMap({ $0 }) {
        button.isEnabled = environment.isEnabled
      }
      setAccessibilityEnabled(environment.isEnabled)
      setAccessibilitySelected(source.opensBoard && source.pages.isBoardShown)
      setAccessibilityCustomActions(canCreate ? [newAction] : nil)
    }

    fileprivate func placeControls() {
      let inset = 2 * Theme.Spacing.medium
      let rtl = environment.layoutDirection == .rightToLeft
      func slot(_ leading: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? bounds.width - leading - width : leading, y: floor((bounds.height - height) / 2),
          width: width, height: height)
      }
      let mark = SessionFamilyMetrics.markWidth
      let leading = inset + mark + Theme.Spacing.small
      let height = ceil(name.intrinsicContentSize.height)
      icons.folder.frame = slot(inset, mark, mark)
      icons.emoji?.frame = slot(inset, mark, height)
      var trailing = bounds.width - inset
      for view in ([disclosure, actions, create, activity] as [NSView?]).compactMap({ $0 })
      where !view.isHidden {
        let size =
          view === activity
          ? (activity?.idealSize ?? .zero)
          : CGSize(width: mark, height: max(mark, Theme.Control.sidebarRow))
        trailing -= size.width
        view.frame = slot(trailing, size.width, size.height)
        trailing -= Theme.Spacing.tiny
      }
      let muteWidth = icons.muted?.isHidden != false ? 0 : mark + Theme.Spacing.small
      let width = max(0, min(ceil(name.intrinsicContentSize.width), trailing - leading - muteWidth))
      name.frame = slot(leading, width, height)
      icons.muted?.frame = slot(leading + width + Theme.Spacing.small, mark, mark)
    }

    fileprivate func drawBackground() {
      guard let source, let context = NSGraphicsContext.current?.cgContext else { return }
      let box = source.box
      box.draw(in: bounds, context: context)
      let inset = 2 * Theme.Spacing.medium
      let top = SidebarBoxMetrics.gap + SidebarBoxMetrics.padding
      let bottom = box.closes ? top : 1
      let rect = CGRect(
        x: inset, y: top, width: max(0, bounds.width - 2 * inset),
        height: max(0, bounds.height - top - bottom))
      let shape = NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      let selected = source.opensBoard && source.pages.isBoardShown
      if selected {
        let fill = environment.appearsActive ? Theme.selection : ThemeColor.primary.opacity(0.08)
        NSColor(fill.resolve(in: environment)).setFill()
        shape.fill()
      }
      if hovered && source.opensBoard {
        NSColor(ThemeColor.hover.resolve(in: environment)).setFill()
        shape.fill()
      }
      if targeted || (selected && environment.colorSchemeContrast == .increased) {
        NSColor(ThemeColor.border.resolve(in: environment)).setStroke()
        shape.lineWidth = targeted ? 1.5 : 1
        shape.stroke()
      }
    }

    fileprivate func refreshAccessories() {
      guard let source else { return }
      let showActions = hovered && !source.project.isPlaceholder
      if showActions { prepareHoverButtons(source.project) }
      create?.isHidden = !showActions || !canCreate
      actions?.isHidden = !showActions
      setAccessibilityChildren(
        [create, actions, disclosure].compactMap { $0 }.filter { !$0.isHidden })
      activity?.isHidden = marker == nil || showActions
      if let marker, !showActions {
        let activity = activity ?? MacSidebarSessionActivity()
        if self.activity == nil {
          self.activity = activity
          addSubview(activity)
        }
        let help: String =
          if case .needsYou(let count) = marker {
            NeedsYouCapsule.help(requests: count)
          } else { marker.accessibilityText }
        activity.show(marker, appearance: .init(marker, in: environment), help: help)
      }
      setAccessibilityValue(
        [source.project.isMuted ? "Muted project" : nil, marker?.accessibilityText].compactMap {
          $0
        }.joined(separator: ", "))
      needsLayout = true
      needsDisplay = true
    }
  }
#endif
