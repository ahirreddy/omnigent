#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UniformTypeIdentifiers

  final class MacSidebarSessionCell: NSTableCellView {
    private let creator = SidebarCreatorTracker()
    private let feed = SidebarSessionFeed()
    let face = MacSidebarSessionFace()
    private var source: SidebarSessionSource?
    private var rowID: MacSidebarTable.RowID?
    private var environment = NativeViewContext()
    private var current: SessionRow?
    var bindBeforeInteraction: (() -> Void)?
    var canDeferBinding: Bool {
      current != nil && !hovered && face.editing.field == nil
        && face.dropTarget == nil
    }
    /// A standalone row outside a project keeps its position in its group when a family folds.
    func retainsStandaloneSession(_ id: MacSidebarTable.RowID) -> Bool {
      guard case .session = id, rowID == id, let source else { return false }
      return source.snapshot.session.family == nil
    }
    weak var table: NSTableView?
    var quickActions = true
    private var hovered = false
    private var area: NSTrackingArea?

    override init(frame: NSRect) {
      super.init(frame: frame)
      // Give the table the shorter height back when a live goal or metadata line disappears.
      setContentHuggingPriority(.defaultHigh, for: .vertical)
      addSubview(face)
      face.willReadActions = { [weak self] in self?.bindIfNeeded() }
      face.selectSession = { [weak self] in
        guard let self, current != nil, environment.isEnabled, let table, table.isEnabled else {
          return false
        }
        let index = table.row(for: self)
        guard index >= 0 else { return false }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        return true
      }
      registerForDraggedTypes([.string])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ source: SidebarSessionSource, id: MacSidebarTable.RowID, environment: NativeViewContext
    ) {
      bindBeforeInteraction = nil
      let reusing = rowID != id
      self.source = source
      rowID = id
      self.environment = environment
      if reusing { face.dropTarget = nil }
      feed.follow(source) { [weak self] row in
        self?.current = row
        self?.refresh()
      }
    }

    override func viewWillDraw() {
      feed.startIfNeeded()
      super.viewWillDraw()
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      table = nil
      bindBeforeInteraction = nil
      feed.cancel()
      clearCreatorTooltip()
      face.editing.closeField(in: face)
      face.dropTarget = nil
      current = nil
      source = nil
      rowID = nil
      hovered = false
    }

    private func refresh() {
      guard let source, let row = current else { return }
      face.projectBox = source.box
      face.hasNestTarget = source.drag.joinsNest
      let previousHeight = face.intrinsicContentSize.height
      face.show(row, in: environment)
      if previousHeight != face.intrinsicContentSize.height { invalidateIntrinsicContentSize() }
      updateFaceInteraction()
    }

    func tick() {
      if let current { face.updateAge(current) }
    }

    override var intrinsicContentSize: NSSize { face.intrinsicContentSize }

    override func layout() {
      super.layout()
      if face.frame != bounds { face.frame = bounds }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      installHoverTracking(&area)
    }

    override func mouseEntered(with event: NSEvent) {
      guard !hovered else { return }
      hovered = true
      bindIfNeeded()
      updateFaceInteraction()
    }

    override func mouseExited(with event: NSEvent) {
      guard hovered else { return }
      hovered = false
      updateFaceInteraction()
    }

    private func bindIfNeeded() {
      guard let update = bindBeforeInteraction else { return }
      bindBeforeInteraction = nil
      update()
      feed.startIfNeeded()
    }

    private func updateFaceInteraction() {
      updateCreatorTooltip()
      face.updateInteraction(
        selected: source?.selected == true, hovered: hovered,
        quickActions: quickActions, in: environment)
    }

    private func updateCreatorTooltip() {
      guard let row = current else {
        clearCreatorTooltip()
        return
      }
      creator.update(for: row, hovered: hovered) { [weak self] in
        guard let self, let current = self.current else { return }
        self.face.creatorTitle = self.creator.title
        self.face.updateAge(current)
      }
    }

    private func clearCreatorTooltip() {
      guard creator.clear() else { return }
      face.creatorTitle = nil
      if let current { face.updateAge(current) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      bindIfNeeded()
      guard let current else { return super.menu(for: event) }
      return current.menu.nativeMenu(in: environment)
    }

    func dragWriter() -> NSPasteboardItem? {
      bindIfNeeded()
      guard let drag = source?.drag, let payload = drag.payload else { return nil }
      let item = NSPasteboardItem()
      item.setString(payload, forType: .string)
      if let account = drag.gridAccount,
        let data = try? JSONEncoder().encode(GridSessionDrag(id: drag.id, account: account))
      {
        item.setData(data, forType: .init(UTType.gridSession.identifier))
      }
      return item
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      bindIfNeeded()
      guard sender.sidebarDragItem != nil else { return [] }
      let operation = sender.sidebarDropOperation
      if !operation.isEmpty {
        face.dropTarget =
          face.hasNestTarget
          ? NativeColor.systemAccent : ThemeColor.border.resolve(in: environment)
      }
      return operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
      face.dropTarget = nil
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      face.dropTarget = nil
      guard let item = sender.sidebarDragItem else { return false }
      return drop(item, at: face.convert(sender.draggingLocation, from: nil).y)
    }

    func drop(_ item: SidebarDragItem, at offset: CGFloat) -> Bool {
      bindIfNeeded()
      guard let source else { return false }
      let zone =
        source.drag.joinsNest
        ? SidebarRowDropZone.at(offset, height: Theme.Control.sidebarRow) : .row
      return source.drop(item, zone)
    }
  }

  // MARK: - MacSidebarHelpers

  extension NSTableView {
    func reuseCell<Cell: NSTableCellView>(_ identifier: String, make: () -> Cell = { Cell() })
      -> Cell
    {
      let id = NSUserInterfaceItemIdentifier(identifier)
      let cell = makeView(withIdentifier: id, owner: nil) as? Cell ?? make()
      cell.identifier = id
      return cell
    }
  }

  extension NSView {
    func installHoverTracking(_ area: inout NSTrackingArea?) {
      guard area == nil else { return }
      let tracking = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited],
        owner: self)
      addTrackingArea(tracking)
      area = tracking
    }
  }

  extension NSDraggingInfo {
    var sidebarDragItem: SidebarDragItem? {
      draggingPasteboard.string(forType: .string).flatMap(SidebarDragItem.init(payload:))
    }

    var sidebarDropOperation: NSDragOperation {
      let mask = draggingSourceOperationMask
      return mask.contains(.move) ? .move : mask.intersection(.copy)
    }
  }

  extension NSButton {
    func configureSidebarIcon(symbol: String? = nil, target: AnyObject?, action: Selector) {
      title = ""
      isBordered = false
      imagePosition = .imageOnly
      setButtonType(.momentaryPushIn)
      imageScaling = .scaleProportionallyDown
      contentTintColor = .secondaryLabelColor
      if let symbol {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      }
      self.target = target
      self.action = action
    }
  }

  // MARK: - MacSidebarSessionControls

  /// Trailing actions for the session under the pointer. The menu is built only when requested.
  final class MacSidebarSessionControls: NSView {
    let pin = NSButton()
    let archive = NSButton()
    private let more = NSButton()
    private var current: SessionRowMenu?
    private var environment = NativeViewContext()

    override init(frame: NSRect) {
      super.init(frame: frame)
      for (button, action) in [
        (pin, #selector(togglePin)), (archive, #selector(toggleArchive)),
        (more, #selector(openMenu)),
      ] {
        button.configureSidebarIcon(target: self, action: action)
        addSubview(button)
      }
      set(more, title: String(localized: "More actions"), symbol: "ellipsis")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ menu: SessionRowMenu, quickActions: Bool, in environment: NativeViewContext) {
      current = menu
      if self.environment.layoutDirection != environment.layoutDirection { needsLayout = true }
      self.environment = environment
      let session = menu.session
      let hidePin = !quickActions || !menu.offersPin
      let hideArchive = !quickActions || menu.actions.setArchived == nil || !session.canArchive
      if pin.isHidden != hidePin || archive.isHidden != hideArchive {
        pin.isHidden = hidePin
        archive.isHidden = hideArchive
        needsLayout = true
      }
      pin.isEnabled = environment.isEnabled && (session.isPinned || !menu.pinLimitReached)
      archive.isEnabled = environment.isEnabled
      more.isEnabled = environment.isEnabled
      if !pin.isHidden {
        set(
          pin, title: session.isPinned ? String(localized: "Unpin") : String(localized: "Pin"),
          symbol: session.isPinned ? "pin.slash" : "pin")
      }
      if !archive.isHidden {
        set(
          archive,
          title: session.isArchived ? String(localized: "Unarchive") : String(localized: "Archive"),
          symbol: session.isArchived ? "tray.and.arrow.up" : "archivebox")
      }
    }

    private func set(_ button: NSButton, title: String, symbol: String) {
      guard button.toolTip != title else { return }
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
      button.toolTip = title
      button.setAccessibilityLabel(title)
    }

    @objc private func togglePin() { current?.togglePin() }

    @objc private func toggleArchive() {
      guard let current, current.session.canArchive else { return }
      current.actions.setArchived?(current.session, !current.session.isArchived)
    }

    var actionMenu: NSMenu? { current?.nativeMenu(in: environment) }

    @objc private func openMenu() {
      actionMenu?
        .popUp(positioning: nil, at: CGPoint(x: 0, y: more.bounds.maxY), in: more)
    }

    private static let buttonWidth: CGFloat = 19
    private var buttons: [NSButton] { [pin, archive, more].filter { !$0.isHidden } }
    var width: CGFloat {
      CGFloat(buttons.count) * (Self.buttonWidth + Theme.Spacing.tiny) - Theme.Spacing.tiny
    }

    override func layout() {
      super.layout()
      let shown = buttons
      let spacing = Theme.Spacing.tiny
      let width = min(
        Self.buttonWidth,
        max(0, (bounds.width - CGFloat(shown.count - 1) * spacing) / CGFloat(shown.count)))
      for (index, button) in shown.enumerated() {
        let slot = environment.layoutDirection == .rightToLeft ? shown.count - 1 - index : index
        button.frame = NSRect(
          x: CGFloat(slot) * (width + spacing), y: 0, width: width, height: bounds.height)
      }
    }
  }

  struct MacSidebarRowHighlight: Equatable {
    let selection: NativeColor?
    let hover: NativeColor?
    let border: NativeColor?

    init(selected: Bool, hovered: Bool, in environment: NativeViewContext) {
      let fill = environment.appearsActive ? Theme.selection : ThemeColor.primary.opacity(0.08)
      selection = selected ? fill.resolve(in: environment) : nil
      hover = hovered ? ThemeColor.hover.resolve(in: environment) : nil
      border =
        selected && environment.colorSchemeContrast == .increased
        ? ThemeColor.border.resolve(in: environment) : nil
    }

    func draw(in bounds: CGRect, box: SidebarBoxPart?, indent: CGFloat) {
      guard selection != nil || hover != nil else { return }
      let inset = SidebarBoxMetrics.rowInset
      let top = box?.opens == true ? SidebarBoxMetrics.padding + SidebarBoxMetrics.gap : 1
      let bottom = box?.closes == true ? SidebarBoxMetrics.padding + SidebarBoxMetrics.gap : 1
      let rect = CGRect(
        x: inset + indent, y: top, width: bounds.width - 2 * inset - indent,
        height: bounds.height - top - bottom)
      guard rect.width > 0, rect.height > 0 else { return }
      let shape = NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      if let selection {
        selection.setFill()
        shape.fill()
      }
      if let hover {
        hover.setFill()
        shape.fill()
      }
      if let border {
        border.setStroke()
        shape.stroke()
      }
    }
  }

  // MARK: - MacSidebarSessionEditing

  /// Controls that appear while checking session rows or editing one title.
  struct MacSidebarSessionEditing {
    private var check: NativeIcon?
    private(set) var field: MacSidebarTitleField?
    private(set) var checked = false
    var isSelecting: Bool { check != nil }
    var showsControls: Bool { !isSelecting && field == nil }

    mutating func update(_ row: SessionRow, in face: MacSidebarSessionFace) {
      if isSelecting != row.isSelecting || checked != row.isChecked {
        checked = row.isChecked
        if row.isSelecting {
          let image = check ?? NativeIcon()
          if check == nil {
            face.addSubview(image)
            check = image
          }
          image.show(
            symbol: checked ? "checkmark.circle.fill" : "circle",
            tintColor: checked ? .controlAccentColor : .secondaryLabelColor)
        } else {
          check?.removeFromSuperview()
          check = nil
        }
        face.needsLayout = true
      }
      if let rename = row.inlineRename, field?.sessionID == row.session.id {
        field?.update(rename)
      } else {
        if field != nil { closeField(in: face) }
        if let rename = row.inlineRename {
          let editor = MacSidebarTitleField(sessionID: row.session.id, rename: rename)
          field = editor
          face.addSubview(editor)
          face.labels.isEditingTitle = true
          face.needsLayout = true
        }
      }
    }

    mutating func closeField(in face: MacSidebarSessionFace) {
      field?.retire()
      field = nil
      face.labels.isEditingTitle = false
    }

    func placeCheck(at leading: CGFloat, in bounds: CGRect, rtl: Bool) -> CGFloat {
      guard let check else { return leading }
      let size = SessionFamilyMetrics.markWidth
      check.frame = CGRect(
        x: rtl ? bounds.maxX - leading - size : leading, y: bounds.midY - size / 2, width: size,
        height: size)
      return leading + size + Theme.Spacing.small
    }

    func placeField(in labels: MacSessionRowTextView) {
      guard let field else { return }
      let frame = labels.frame
      if field.font != labels.currentTitleFont { field.font = labels.currentTitleFont }
      field.alignment = labels.userInterfaceLayoutDirection == .rightToLeft ? .right : .left
      let height = max(field.intrinsicContentSize.height, labels.firstLineHeight)
      field.frame = CGRect(
        x: frame.minX, y: frame.minY + (labels.firstLineHeight - height) / 2,
        width: frame.width, height: height)
    }
  }

  // MARK: - MacSessionFamilyDisclosure

  final class MacSessionFamilyButton: NSButton {
    var willToggle: (() -> Void)?
    private var toggle: (@MainActor () -> Void)?
    private var sessionID: String?
    private var expanded = false

    init() {
      super.init(frame: .zero)
      title = ""
      isBordered = false
      setButtonType(.momentaryPushIn)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      target = self
      action = #selector(toggleFamily)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: CGSize {
      CGSize(width: SessionFamilyMetrics.gutter, height: SessionFamilyMetrics.gutter)
    }

    func show(sessionID: String, expanded: Bool, toggle: @escaping @MainActor () -> Void) {
      self.toggle = toggle
      guard self.sessionID != sessionID || self.expanded != expanded else { return }
      self.sessionID = sessionID
      self.expanded = expanded
      toolTip = expanded ? "Collapse session family" : "Expand session family"
      setAccessibilityLabel(toolTip)
      setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
      setAccessibilityIdentifier("session-family-toggle-\(sessionID)")
      needsDisplay = true
    }

    @objc private func toggleFamily() {
      willToggle?()
      if unsafe superview != nil || willToggle == nil { toggle?() }
    }

    override func draw(_ dirtyRect: NSRect) {
      let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
      let span = SessionFamilyMetrics.chevronWidth
      let start = rightToLeft ? bounds.maxX : bounds.minX
      let direction: CGFloat = rightToLeft ? -1 : 1
      let center = CGPoint(x: start + direction * span / 2, y: bounds.midY)
      let path = NSBezierPath()
      if expanded {
        path.move(to: CGPoint(x: center.x - span / 2, y: center.y - span / 4))
        path.line(to: CGPoint(x: center.x, y: center.y + span / 4))
        path.line(to: CGPoint(x: center.x + span / 2, y: center.y - span / 4))
      } else {
        path.move(to: CGPoint(x: center.x - direction * span / 4, y: center.y - span / 2))
        path.line(to: CGPoint(x: center.x + direction * span / 4, y: center.y))
        path.line(to: CGPoint(x: center.x - direction * span / 4, y: center.y + span / 2))
      }
      path.lineJoinStyle = .round
      path.lineCapStyle = .round
      path.lineWidth = 1.5
      (isHighlighted ? NSColor.labelColor : .secondaryLabelColor).setStroke()
      path.stroke()
    }
  }

  // MARK: - MacSidebarFamilyGutter

  /// The disclosure or connector at the leading edge of a session in the native table.
  @MainActor struct MacSidebarFamilyGutter {
    private(set) var disclosure: MacSessionFamilyButton?
    struct Branch: Equatable {
      let continues: Bool
      let ink: NativeColor
    }
    private(set) var branch: Branch?

    var indent: CGFloat { branch == nil ? 0 : SessionFamilyMetrics.step }

    mutating func show(_ row: SessionRow, in view: NSView, environment: NativeViewContext) {
      if case .head(let expanded, let toggle) = row.family {
        let button = disclosure ?? MacSessionFamilyButton()
        if disclosure == nil {
          disclosure = button
          view.addSubview(button)
          view.needsLayout = true
        }
        button.userInterfaceLayoutDirection =
          environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        button.show(sessionID: row.session.id, expanded: expanded, toggle: toggle)
      } else if let disclosure {
        disclosure.removeFromSuperview()
        self.disclosure = nil
      }
      let next: Branch? =
        if case .nested(let continues) = row.family {
          Branch(continues: continues, ink: Theme.mutedText.resolve(in: environment))
        } else { nil }
      if branch != next {
        branch = next
        view.needsLayout = true
        view.needsDisplay = true
      }
    }

    func layout(in bounds: CGRect, inset: CGFloat) {
      let size = SessionFamilyMetrics.gutter
      let rtl = disclosure?.userInterfaceLayoutDirection == .rightToLeft
      disclosure?.frame = CGRect(
        x: rtl ? bounds.maxX - inset - size : inset, y: bounds.midY - size / 2, width: size,
        height: size)
    }

    func draw(in bounds: CGRect, inset: CGFloat, turn: CGFloat) {
      guard let branch, let context = NSGraphicsContext.current?.cgContext else {
        return
      }
      let rect = CGRect(
        x: inset + SessionFamilyMetrics.connectorX, y: bounds.minY,
        width: SessionFamilyMetrics.connectorEnd - SessionFamilyMetrics.connectorX,
        height: bounds.height)
      let connector = SessionFamilyConnector(
        turn: turn, continues: branch.continues, cornerRadius: SessionFamilyMetrics.connectorRadius)
      context.saveGState()
      context.setLineWidth(1)
      context.setStrokeColor(branch.ink.applyingOpacity(0.4).cgColor)
      context.addPath(connector.path(in: rect))
      context.strokePath()
      context.restoreGState()
    }
  }

  extension SessionRow: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MacSidebarSessionCell
    func makeControl(context: Context) -> MacSidebarSessionCell { MacSidebarSessionCell() }

    func refresh(_ cell: MacSidebarSessionCell, context: Context) {
      cell.show(standaloneSource, id: .session(session.id), environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control cell: MacSidebarSessionCell, context: Context
    ) -> CGSize? {
      let height = cell.face.intrinsicContentSize.height
      let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? cell.fittingSize.width
      return CGSize(width: width, height: height)
    }
  }
#endif
