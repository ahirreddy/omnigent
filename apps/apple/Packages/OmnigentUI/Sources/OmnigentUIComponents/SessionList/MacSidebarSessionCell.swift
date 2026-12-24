#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UniformTypeIdentifiers

  final class MacSidebarSessionCell: NSTableCellView {
    private var creatorLookup: SidebarCreatorTooltip?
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
      guard area == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited],
        owner: self)
      addTrackingArea(area)
      self.area = area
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
      guard let row = current, let lookup = row.creatorLookup,
        let request = lookup.request(
          for: row.session.id, creator: row.info.creatorSessionID, hovered: hovered)
      else {
        clearCreatorTooltip()
        return
      }
      if creatorLookup?.request == request { return }
      face.creatorTitle = "…"
      face.updateAge(row)
      creatorLookup = SidebarCreatorTooltip(request, lookup: lookup) { [weak self] title in
        guard let self, self.creatorLookup?.request == request, let current = self.current else {
          return
        }
        self.face.creatorTitle = title
        self.face.updateAge(current)
      }
    }

    private func clearCreatorTooltip() {
      guard creatorLookup != nil else { return }
      creatorLookup = nil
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
      guard droppedItem(sender) != nil else { return [] }
      let mask = sender.draggingSourceOperationMask
      let operation: NSDragOperation = mask.contains(.move) ? .move : mask.intersection(.copy)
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
      guard let item = droppedItem(sender) else { return false }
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

    private func droppedItem(_ sender: any NSDraggingInfo) -> SidebarDragItem? {
      sender.draggingPasteboard.string(forType: .string).flatMap(SidebarDragItem.init(payload:))
    }
  }

  // MARK: - MacSidebarSessionActivity

  /// The trailing indicator in an unselected session's table row.
  final class MacSidebarSessionActivity: NSView {
    struct Appearance: Equatable {
      let tint: NativeColor
      let fill: NativeColor?
      let surface: NativeColor?
      let locale: Locale
      let animates: Bool

      init(_ marker: SidebarMarker, in values: NativeViewContext) {
        switch marker {
        case .needsYou:
          tint = Theme.attention.resolve(in: values)
          fill = ThemeColor.attentionFill.resolve(in: values)
          surface = ThemeColor.surface.resolve(in: values)
        case .unread:
          tint = Theme.unread.resolve(in: values)
          (fill, surface) = (nil, nil)
        case .working, .background:
          tint = Theme.success.resolve(in: values)
          (fill, surface) = (nil, nil)
        case .sandboxOff:
          tint = marker.disconnectedTint(contrast: values.colorSchemeContrast)
          (fill, surface) = (nil, nil)
        case .failed:
          tint = Theme.failure.resolve(in: values)
          (fill, surface) = (nil, nil)
        default:
          tint = .secondaryText
          (fill, surface) = (nil, nil)
        }
        locale = values.locale
        animates =
          marker == .working && !values.accessibilityReduceMotion && values.appearsActive
          && values.windowIsActive
      }
    }

    private(set) var marker: SidebarMarker?
    private(set) var idealSize = CGSize.zero
    private let image = NSImageView()
    private var spinner: NSProgressIndicator?
    private var markerAppearance: Appearance?
    private var title: NSAttributedString?
    private var count: NSAttributedString?
    private static let fontSize = NSFont.preferredFont(forTextStyle: .caption2).pointSize

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(false)
      image.setAccessibilityElement(false)
      image.imageScaling = .scaleProportionallyDown
      addSubview(image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: SidebarMarker, appearance: Appearance, help: String) {
      toolTip = help
      guard next != marker || markerAppearance != appearance else { return }
      marker = next
      markerAppearance = appearance
      title = nil
      count = nil
      switch next {
      case .needsYou(let requests):
        var resource = NeedsYouCapsule.title
        resource.locale = appearance.locale
        let tint = appearance.tint
        let title = NSAttributedString(
          string: String(localized: resource),
          attributes: [
            .font: NSFont.systemFont(ofSize: Self.fontSize, weight: .semibold),
            .foregroundColor: tint,
          ])
        self.title = title
        if requests > 1 {
          count = NSAttributedString(
            string: requests.formatted(.number.locale(appearance.locale)),
            attributes: [
              .font: NSFont.monospacedDigitSystemFont(ofSize: Self.fontSize, weight: .semibold),
              .foregroundColor: tint,
            ])
        }
        let textWidth =
          title.size().width + (count.map { Theme.Spacing.tiny + $0.size().width } ?? 0)
        idealSize = CGSize(
          width: ceil(textWidth + Theme.Spacing.small * 2),
          height: ceil(title.size().height + NeedsYouCapsule.verticalPadding * 2))
        image.isHidden = true
      case .working: showSymbol("progress.indicator")
      case .background: showSymbol("terminal")
      case .failed: showSymbol("exclamationmark.circle.fill")
      case .disconnected, .sandboxOff: showSymbol(SidebarMarker.disconnectedSymbol)
      case .unread: showSymbol("circle.fill")
      }
      refreshSpinner()
      needsLayout = true
      needsDisplay = true
    }

    private func showSymbol(_ name: String) {
      image.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
      image.contentTintColor =
        markerAppearance?.tint == .secondaryText
        ? .secondaryLabelColor : markerAppearance.map { $0.tint }
      image.isHidden = false
      idealSize = CGSize(width: Theme.Control.icon, height: Theme.Control.icon)
    }

    static func symbolFrame(in slot: CGRect, unread: Bool) -> CGRect {
      let side = min(unread ? 9 : 14, slot.width, slot.height)
      return CGRect(x: slot.midX - side / 2, y: slot.midY - side / 2, width: side, height: side)
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let title, let fill = markerAppearance?.fill, let surface = markerAppearance?.surface
      else {
        return
      }
      let radius = bounds.height / 2
      let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
      surface.setFill()
      path.fill()
      fill.setFill()
      path.fill()
      let labelX = bounds.minX + Theme.Spacing.small
      let labelY = floor(bounds.midY - title.size().height / 2)
      title.draw(at: CGPoint(x: labelX, y: labelY))
      count?.draw(at: CGPoint(x: labelX + title.size().width + Theme.Spacing.tiny, y: labelY))
    }

    override func layout() {
      super.layout()
      let frame = Self.symbolFrame(in: bounds, unread: marker == .unread)
      image.frame = frame
      spinner?.frame = frame
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      let notice = NSWindow.didChangeOcclusionStateNotification
      NotificationCenter.default.removeObserver(self, name: notice, object: nil)
      if let newWindow {
        NotificationCenter.default.addObserver(
          self, selector: #selector(refreshSpinner), name: notice, object: newWindow)
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      refreshSpinner()
    }

    override func viewDidHide() {
      super.viewDidHide()
      refreshSpinner()
    }

    override func viewDidUnhide() {
      super.viewDidUnhide()
      refreshSpinner()
    }

    @objc private func refreshSpinner() {
      let visible = unsafe window?.occlusionState.contains(.visible) == true
      if markerAppearance?.animates == true, visible, !isHiddenOrHasHiddenAncestor {
        image.isHidden = true
        guard spinner == nil else { return }
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .mini
        indicator.setAccessibilityElement(false)
        addSubview(indicator)
        indicator.frame = Self.symbolFrame(in: bounds, unread: false)
        indicator.startAnimation(nil)
        spinner = indicator
        image.isHidden = true
      } else if let spinner {
        spinner.stopAnimation(nil)
        spinner.removeFromSuperview()
        self.spinner = nil
        image.isHidden = title != nil
      }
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
        button.title = ""
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.setButtonType(.momentaryPushIn)
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = action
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
    private var check: NSImageView?
    private(set) var field: MacSidebarTitleField?
    private(set) var checked = false
    var isSelecting: Bool { check != nil }
    var showsControls: Bool { !isSelecting && field == nil }

    mutating func update(_ row: SessionRow, in face: MacSidebarSessionFace) {
      if isSelecting != row.isSelecting || checked != row.isChecked {
        checked = row.isChecked
        if row.isSelecting {
          let image = check ?? NSImageView()
          if check == nil {
            image.setAccessibilityElement(false)
            face.addSubview(image)
            check = image
          }
          image.image = NSImage(
            systemSymbolName: checked ? "checkmark.circle.fill" : "circle",
            accessibilityDescription: nil)
          image.contentTintColor = checked ? .controlAccentColor : .secondaryLabelColor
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
#endif
