#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform

  final class MacSidebarProjectCell: NSTableCellView {
    private static let newLabel = "New session in project"
    private let name = NSTextField(labelWithString: "")
    private let icons = MacSidebarProjectIcons()
    private(set) var activity: MacSidebarSessionActivity?
    private let disclosure = NSButton()
    private var create: NSButton?
    private var actions: NSButton?
    private struct NativeValue: Equatable {
      let closed: MacSidebarProjectRow.Closed
      let revision: Int
      let fontSize: CGFloat
    }

    private var binding: NativeValue?
    private var pendingActions: (() -> SidebarProjectSource)?
    private var source: SidebarProjectSource?
    private var actionSource: SidebarProjectSource? { pendingActions?() ?? source }
    private var environment = NativeViewContext()
    private var openBoard: () -> Void = {}
    private var tracking: NSTrackingArea?
    private var hovered = false
    private var targeted = false
    private var marker: SidebarMarker?
    private var observation = MacSidebarProjectActivity()
    private let pager = SidebarProjectSource.Pager()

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
      configure(disclosure, symbol: "chevron.forward", action: #selector(toggle))
      disclosure.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func show(
      _ source: SidebarProjectSource, environment: NativeViewContext,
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
      if name.stringValue != source.project.name {
        name.stringValue = source.project.name
        name.toolTip = source.project.name
      }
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
          systemSymbolName: expanded ? "chevron.down" : "chevron.forward",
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

    /// Read live hidden sessions outside the enclosing table update.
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
      return source.menu.nativeMenu(in: environment)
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
      source?.drawBackground(
        in: bounds, environment: environment, hovered: hovered, targeted: targeted)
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
      _ row: MacSidebarProjectRow, revision: Int, environment: NativeViewContext, fontSize: CGFloat,
      openBoard: @escaping (String) -> Void
    ) {
      let next = row.closed.map { NativeValue(closed: $0, revision: revision, fontSize: fontSize) }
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

    private func updateAccessibility(_ source: SidebarProjectSource) {
      for button in [disclosure, create, actions].compactMap({ $0 }) {
        button.isEnabled = environment.isEnabled
      }
      setAccessibilityEnabled(environment.isEnabled)
      setAccessibilitySelected(source.opensBoard && source.pages.isBoardShown)
      setAccessibilityCustomActions(canCreate ? [newAction] : nil)
    }

    fileprivate func placeControls() {
      let inset = SidebarBoxMetrics.contentInset
      let rtl = environment.layoutDirection == .rightToLeft
      let alignment: NSTextAlignment = rtl ? .right : .left
      if name.alignment != alignment { name.alignment = alignment }
      func slot(_ leading: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? bounds.width - leading - width : leading, y: floor((bounds.height - height) / 2),
          width: width, height: height)
      }
      let mark = SessionFamilyMetrics.markWidth
      let iconLeading = inset + SessionFamilyMetrics.lead
      let leading = iconLeading + mark + Theme.Spacing.small
      let height = ceil(name.intrinsicContentSize.height)
      disclosure.frame = slot(inset, SessionFamilyMetrics.gutter, bounds.height)
      icons.folder.frame = slot(iconLeading, mark, mark)
      if let emoji = icons.emoji, !emoji.isHidden {
        let size = emoji.intrinsicContentSize
        let center = iconLeading + mark / 2
        emoji.frame = emoji.frame(
          forAlignmentRect: slot(center - ceil(size.width) / 2, ceil(size.width), ceil(size.height))
        )
      }
      var trailing = bounds.width - inset
      for view in ([actions, create, activity] as [NSView?]).compactMap({ $0 })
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
      let width = max(0, trailing - leading - muteWidth)
      name.frame = name.frame(forAlignmentRect: slot(leading, width, height))
      if let muted = icons.muted, !muted.isHidden {
        let textWidth = min(ceil(name.intrinsicContentSize.width) + 4, width)
        muted.frame = slot(leading + textWidth + Theme.Spacing.small, mark, mark)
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

  // MARK: - MacSidebarProjectActivity

  /// Disclosure moves the same hidden-session activity between the project and its Show more row.
  @MainActor final class MacSidebarProjectActivity {
    private final class Entry {
      weak var cell: NSView?
      let activity = SidebarHiddenActivity()
    }
    private var entries: [String: Entry] = [:]

    func show(
      _ hidden: SidebarHiddenMarker?, projectID: String?, in cell: NSView,
      apply: @escaping (SidebarMarker?) -> Void
    ) {
      guard let projectID, let hidden, !hidden.sessions.isEmpty, hidden.live != nil else {
        end(projectID, in: cell)
        apply(hidden?.marker)
        return
      }
      let entry: Entry
      if let existing = entries[projectID] {
        entry = existing
      } else {
        entry = Entry()
        entries[projectID] = entry
      }
      if entry.cell !== cell {
        entry.activity.detach()
        entry.cell = cell
      }
      entry.activity.show(hidden, apply: apply)
    }

    func startIfNeeded(_ projectID: String?, in cell: NSView) {
      guard let projectID, let entry = entries[projectID], entry.cell === cell else { return }
      entry.activity.startIfNeeded()
    }

    func end(_ projectID: String?, in cell: NSView) {
      guard let projectID, let entry = entries[projectID], entry.cell === cell else { return }
      entry.activity.detach()
      entry.cell = nil
      // AppKit installs the other visible row during layout. Drop offscreen projects after that pass.
      MainRunLoop.performAfterDisplay { [weak self, weak entry] in
        MainActor.assumeIsolated {
          guard let self, let entry, entry.cell == nil, self.entries[projectID] === entry else {
            return
          }
          self.entries.removeValue(forKey: projectID)
        }
      }
    }
  }

  // MARK: - MacSidebarProjectBackground

  extension SidebarProjectSource {
    func drawBackground(
      in bounds: CGRect, environment: NativeViewContext, hovered: Bool, targeted: Bool
    ) {
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      box.draw(in: bounds, context: context)
      let inset = SidebarBoxMetrics.rowInset
      let top = SidebarBoxMetrics.gap + SidebarBoxMetrics.padding
      let bottom = box.closes ? top : 1
      let rect = CGRect(
        x: inset, y: top, width: max(0, bounds.width - 2 * inset),
        height: max(0, bounds.height - top - bottom))
      let shape = NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      let selected = opensBoard && pages.isBoardShown
      if selected {
        let fill = environment.appearsActive ? Theme.selection : ThemeColor.primary.opacity(0.08)
        fill.resolve(in: environment).setFill()
        shape.fill()
      }
      if hovered && opensBoard {
        ThemeColor.hover.resolve(in: environment).setFill()
        shape.fill()
      }
      if targeted || (selected && environment.colorSchemeContrast == .increased) {
        ThemeColor.border.resolve(in: environment).setStroke()
        shape.lineWidth = targeted ? 1.5 : 1
        shape.stroke()
      }
    }
  }

  // MARK: - MacSidebarProjectIcons

  @MainActor final class MacSidebarProjectIcons {
    let folder = NSImageView()
    private(set) var emoji: NSTextField?
    private(set) var muted: NSImageView?

    init() {
      folder.setAccessibilityElement(false)
      folder.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
    }

    func show(
      _ project: SessionProject, font: NSFont, environment: NativeViewContext, in parent: NSView
    ) {
      folder.isHidden = project.icon != nil
      folder.contentTintColor = ThemeColor.controlTint.resolve(in: environment)
      if let icon = project.icon {
        let label = emoji ?? NSTextField(labelWithString: "")
        if emoji == nil {
          emoji = label
          label.alignment = .center
          label.setAccessibilityElement(false)
          parent.addSubview(label)
        }
        if label.font != font { label.font = font }
        if label.stringValue != icon { label.stringValue = icon }
      }
      emoji?.isHidden = project.icon == nil
      if project.isMuted, muted == nil {
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: "bell.slash", accessibilityDescription: nil)
        image.contentTintColor = .secondaryLabelColor
        image.setAccessibilityElement(false)
        parent.addSubview(image)
        muted = image
      }
      muted?.isHidden = !project.isMuted
    }
  }

  // MARK: - MacSidebarProjectMenu

  extension ProjectMenu {
    func nativeMenu(in environment: NativeViewContext) -> NSMenu {
      let menu = NSMenu.sidebarMenu()
      let enabled = environment.isEnabled
      func localized(_ title: String) -> String {
        String(localized: String.LocalizationValue(title), locale: environment.locale)
      }
      for command in commands {
        menu.sidebarAction(
          localized(command.title), symbol: command.symbol, enabled: enabled,
          perform: command.run)
      }
      if let sortPicker {
        menu.sidebarSubmenu(localized(sortPicker.title), enabled: enabled).addSidebarChoices(
          SessionGroupSort.allCases.map { ($0, $0.title) }, selection: sortPicker.selection,
          enabled: enabled)
      }
      if let showAll {
        menu.sidebarAction(
          localized("Show All Sessions"), checked: showAll.wrappedValue,
          enabled: enabled
        ) { showAll.wrappedValue.toggle() }
      }
      if let moveMenu {
        let move = menu.sidebarSubmenu(
          localized(moveMenu.title), symbol: "arrow.up.arrow.down",
          enabled: enabled)
        let items = moveMenu.items()
        for choice in ProjectMove.allCases {
          let moved = items.moved(moveMenu.id, choice)
          move.sidebarAction(choice.title, enabled: enabled && !moved.isEmpty) {
            moveMenu.save(moved)
          }
        }
      }
      if let deleteCommand {
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        let title = localized(deleteCommand.title)
        let item = menu.sidebarAction(
          title, symbol: deleteCommand.symbol, enabled: enabled,
          perform: deleteCommand.run)
        item.attributedTitle = NSAttributedString(
          string: title,
          attributes: [.foregroundColor: NSColor.systemRed])
      }
      return menu
    }
  }

  // MARK: - MacSidebarProjectSource

  @MainActor final class MacSidebarProjectRow {
    struct Closed: Equatable {
      let id: String
      let composes: Bool
      let opensBoard: Bool
      let selected: Bool
    }
    let closed: Closed?
    let source: () -> SidebarProjectSource

    init(closed: Closed?, source: @escaping () -> SidebarProjectSource) {
      self.closed = closed
      self.source = source
    }
  }
#endif
