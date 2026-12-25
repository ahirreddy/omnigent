#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UniformTypeIdentifiers
  final class MacSidebarSessionCell: NSTableCellView {
    private let (creator, feed) = (SidebarCreatorTracker(), SidebarSessionFeed())
    let face = MacSidebarSessionFace()
    private var (source, rowID): (SidebarSessionSource?, MacSidebarTable.RowID?) = (nil, nil)
    private var environment = NativeViewContext()
    private var current: SessionRow?
    var bindBeforeInteraction: (() -> Void)?
    var canDeferBinding: Bool {
      current != nil && !hovered && face.editing.field == nil && face.dropTarget == nil
    }
    weak var table: NSTableView?
    var quickActions = true
    private var hovered = false
    private var area: NSTrackingArea?
    func retainsStandaloneSession(_ id: MacSidebarTable.RowID) -> Bool {
      if case .session = id, rowID == id { return source?.snapshot.session.family == nil }
      return false
    }
    override init(frame: NSRect) {
      super.init(frame: frame)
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
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(
      _ source: SidebarSessionSource, id: MacSidebarTable.RowID, environment: NativeViewContext
    ) {
      bindBeforeInteraction = nil
      if rowID != id { face.dropTarget = nil }
      (self.source, rowID, self.environment) = (source, id, environment)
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
      bindBeforeInteraction = nil
      feed.cancel()
      clearCreatorTooltip()
      face.editing.closeField(in: face)
      (table, face.dropTarget, current, source, rowID, hovered) = (nil, nil, nil, nil, nil, false)
    }
    private func refresh() {
      guard let source, let row = current else { return }
      (face.projectBox, face.hasNestTarget) = (source.box, source.drag.joinsNest)
      let previousHeight = face.intrinsicContentSize.height
      face.show(row, in: environment)
      if previousHeight != face.intrinsicContentSize.height { invalidateIntrinsicContentSize() }
      updateFaceInteraction()
    }
    func tick() { if let current { face.updateAge(current) } }
    override var intrinsicContentSize: NSSize { face.intrinsicContentSize }
    override func layout() {
      super.layout()
      if face.frame != bounds { face.frame = bounds }
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      installHoverTracking(&area)
    }
    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    private func setHovered(_ active: Bool) {
      guard hovered != active else { return }
      hovered = active
      if active { bindIfNeeded() }
      updateFaceInteraction()
    }
    private func bindIfNeeded() {
      guard let update = bindBeforeInteraction else { return }
      bindBeforeInteraction = nil
      update()
      feed.startIfNeeded()
    }
    private func updateFaceInteraction() {
      if let row = current {
        creator.update(for: row, hovered: hovered) { [weak self] in
          guard let self, let current else { return }
          face.creatorTitle = creator.title
          face.updateAge(current)
        }
      } else {
        clearCreatorTooltip()
      }
      face.updateInteraction(
        selected: source?.selected == true, hovered: hovered, quickActions: quickActions,
        in: environment)
    }
    private func clearCreatorTooltip() {
      guard creator.clear() else { return }
      face.creatorTitle = nil
      if let current { face.updateAge(current) }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
      bindIfNeeded()
      return current?.menu.nativeMenu(in: environment) ?? super.menu(for: event)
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
          face.hasNestTarget ? NativeColor.systemAccent : ThemeColor.border.resolve(in: environment)
      }
      return operation
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { face.dropTarget = nil }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      face.dropTarget = nil
      return sender.sidebarDragItem.map {
        drop($0, at: face.convert(sender.draggingLocation, from: nil).y)
      } ?? false
    }
    func drop(_ item: SidebarDragItem, at offset: CGFloat) -> Bool {
      bindIfNeeded()
      guard let source else { return false }
      return source.drop(
        item,
        source.drag.joinsNest
          ? SidebarRowDropZone.at(offset, height: Theme.Control.sidebarRow) : .row)
    }
  }
  final class MacSidebarSessionFace: NSView {
    private struct Display: Equatable {
      let sessionID: String
      let title: String
      let attention: SessionAttentionState
      let failure: String?
      let archived: Bool
      let pinned: Bool
      let muted: Bool
      let representative: String?
      let info: SessionRowInfo
      let isUnread: Bool
      let requests: Int
      let details: Set<SessionRowDetail>
      let projectName: String?
      let projectIcon: String?
      let family: String?
      let harness: HarnessIconStyle
      let dark: Bool
      let scale: CGFloat
      let contrast: InterfaceContrast
      let direction: InterfaceDirection
      let size: InterfaceTextSize
      let bold: Bool
      let unread: NativeColor
      let indicator: SessionActivityContent
    }
    var editing = MacSidebarSessionEditing()
    let labels = MacSessionRowTextView(frame: .zero)
    private(set) var family = MacSidebarFamilyGutter()
    var hasNestTarget = false
    var dropTarget: NSColor? { didSet { if dropTarget != oldValue { needsDisplay = true } } }
    private let harness = NSImageView()
    private(set) var sharingMark: NativeIcon?
    let activity = SidebarActivityView()
    private var height = Theme.Control.sidebarRow
    var projectBox: SidebarBoxPart? { didSet { if projectBox != oldValue { needsDisplay = true } } }
    private var (display, updatedAt, referenceDate): (Display?, Int64?, Date?) = (nil, nil, nil)
    private var sessionMenu: SessionRowMenu?
    private(set) var controls: MacSidebarSessionControls?
    private var (highlight, markKey): (MacSidebarRowHighlight?, AgentHarnessImageKey?) = (nil, nil)
    var creatorTitle: String?
    var willReadActions: (() -> Void)?
    var selectSession: (() -> Bool)?
    override init(frame: NSRect) {
      super.init(frame: frame)
      for child in [harness, labels, activity] as [NSView] {
        child.configureAccessibility(isElement: false)
        addSubview(child)
      }
      configureAccessibility(role: .group, isElement: true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
      NSSize(width: NSView.noIntrinsicMetric, height: height)
    }
    func show(_ row: SessionRow, in environment: NativeViewContext) {
      editing.update(row, in: self)
      sessionMenu = row.menu
      family.show(row, in: self, environment: environment)
      family.disclosure?.willToggle = willReadActions
      let session = row.session
      let indicator = SessionActivityContent(row, now: row.now ?? Date(), in: environment)
      let next = Display(
        sessionID: session.id, title: session.title, attention: session.attention,
        failure: session.failureMessage, archived: session.isArchived, pinned: session.isPinned,
        muted: session.isMuted, representative: session.family?.representativeID, info: row.info,
        isUnread: row.isUnread, requests: row.attention, details: row.details,
        projectName: row.project?.name, projectIcon: row.project?.icon, family: row.familyDetail,
        harness: row.harnessIcon, dark: environment.colorScheme == .dark,
        scale: environment.displayScale, contrast: environment.colorSchemeContrast,
        direction: environment.layoutDirection, size: environment.dynamicTypeSize,
        bold: environment.legibilityWeight == .bold, unread: Theme.unread.resolve(in: environment),
        indicator: indicator)
      guard next != display else {
        if updatedAt != row.session.updatedAt || referenceDate != row.now { updateAge(row) }
        return
      }
      display = next
      if row.info.isShared, sharingMark == nil {
        let icon = NativeIcon(symbol: "person.2")
        icon.imageScaling = .scaleProportionallyDown
        addSubview(icon)
        sharingMark = icon
      }
      sharingMark?.isHidden = !row.info.isShared
      labels.show(row.nativeText(row.visibleDetails), environment: environment)
      userInterfaceLayoutDirection = next.direction == .rightToLeft ? .rightToLeft : .leftToRight
      let nextHeight = max(Theme.Control.sidebarRow, labels.idealHeight)
      if height != nextHeight {
        height = nextHeight
        invalidateIntrinsicContentSize()
      }
      let key = row.harnessImageKey(in: environment)
      harness.isHidden = key == nil
      if key != markKey {
        markKey = key
        if let key { harness.image = key.image() }
      }
      activity.show(
        indicator, marker: row.activityMarker, help: row.activityMarker.map { row.help(for: $0) })
      activity.isHidden = indicator.isEmpty
      identify("session-row-\(row.session.id)")
      updateAge(row)
      needsLayout = true
    }
    func updateAge(_ row: SessionRow) {
      (updatedAt, referenceDate) = (row.session.updatedAt, row.now)
      let now = row.now ?? Date()
      if activity.updateAgeText(RelativeTime.short(row.session.updatedDate, now: now)) {
        needsLayout = true
      }
      let help = SessionRowTooltip.text(
        row.session, info: row.info, now: now, family: row.familyDetail, creatorTitle: creatorTitle)
      if toolTip != help { toolTip = help }
      let label = row.accessibilityText(for: row.visibleDetails)
      if accessibilityLabel() != label { setAccessibilityLabel(label) }
    }
    func updateInteraction(
      selected: Bool, hovered: Bool, quickActions: Bool, in environment: NativeViewContext
    ) {
      let selected = editing.isSelecting ? editing.checked : selected
      let paint = MacSidebarRowHighlight(selected: selected, hovered: hovered, in: environment)
      if paint != highlight {
        (highlight, needsDisplay) = (paint, true)
        setAccessibilitySelected(selected)
      }
      let showsControls = editing.showsControls && hovered && sessionMenu?.showsHoverActions == true
      if showsControls, let sessionMenu {
        let view = controls ?? MacSidebarSessionControls(frame: .zero)
        if controls == nil {
          controls = view
          addSubview(view)
        }
        let (wasHidden, oldWidth) = (view.isHidden, view.width)
        view.show(sessionMenu, quickActions: quickActions, in: environment)
        if wasHidden { view.isHidden = false }
        if wasHidden || oldWidth != view.width || view.frame.isEmpty { needsLayout = true }
      } else if let controls, !controls.isHidden {
        (controls.isHidden, needsLayout) = (true, true)
      }
      sharingMark?.isHidden = showsControls || display?.info.isShared != true
      activity.isHidden = showsControls || activity.isEmpty
    }
    override func accessibilityPerformPress() -> Bool {
      willReadActions?()
      return editing.field == nil ? (selectSession?() ?? false) : false
    }
    // AppKit declares the collection optional.
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
      willReadActions?()
      guard let menu = sessionMenu else { return nil }
      return menu.accessibleActions.filter(\.enabled).map { action in
        let (title, id) = (action.title, menu.session.id)
        return NSAccessibilityCustomAction(name: title) { [weak self] in
          MainActor.assumeIsolated {
            self?.willReadActions?()
            guard let menu = self?.sessionMenu, menu.session.id == id,
              let current = menu.accessibleActions.first(where: { $0.title == title && $0.enabled })
            else { return false }
            current.perform()
            return true
          }
        }
      }
    }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      if projectBox != nil { needsDisplay = true }
    }
    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if let projectBox, let context = NSGraphicsContext.current?.cgContext {
        projectBox.draw(in: bounds, context: context)
      }
      let mirrored =
        userInterfaceLayoutDirection == .rightToLeft ? NSGraphicsContext.current?.cgContext : nil
      mirrored?.saveGState()
      mirrored?.translateBy(x: bounds.width, y: 0)
      mirrored?.scaleBy(x: -1, y: 1)
      highlight?.draw(in: bounds, box: projectBox, indent: family.indent)
      let turn = harness.isHidden ? labels.frame.minY + labels.firstLineHeight / 2 : bounds.midY
      family.draw(in: bounds, inset: SidebarBoxMetrics.contentInset, turn: turn)
      mirrored?.restoreGState()
      if let dropTarget {
        NSBezierPath.strokeDropBorder(
          in: bounds.insetBy(dx: 0.75, dy: 0.75), color: dropTarget, fill: hasNestTarget)
      }
    }
    override func layout() {
      super.layout()
      let (inset, rtl) = (
        SidebarBoxMetrics.contentInset, userInterfaceLayoutDirection == .rightToLeft
      )
      family.layout(in: bounds, inset: inset)
      var leading = editing.placeCheck(
        at: inset + family.indent + SessionFamilyMetrics.lead, in: bounds, rtl: rtl)
      let end = max(leading, bounds.maxX - inset)
      if !harness.isHidden {
        let width = SessionFamilyMetrics.markWidth
        harness.frame = bounds.horizontalSlot(leading, width: width, height: width, rtl: rtl)
        leading += width + Theme.Spacing.small
      }
      var trailing = end
      if let controls, !controls.isHidden {
        let width = min(controls.width, max(0, end - leading))
        trailing -= width
        controls.frame = bounds.horizontalSlot(
          trailing, width: width, height: bounds.height, rtl: rtl)
      } else if !activity.isHidden {
        let size = activity.idealSize
        let width = min(size.width, max(0, end - leading))
        trailing -= width
        activity.frame = bounds.horizontalSlot(
          trailing, width: width, height: size.height, rtl: rtl)
      }
      if let sharingMark, !sharingMark.isHidden {
        if trailing < end { trailing -= Theme.Spacing.extraSmall }
        let size = min(
          NSFont.preferredFont(forTextStyle: .caption2).pointSize, max(0, trailing - leading))
        trailing -= size
        sharingMark.frame = bounds.horizontalSlot(trailing, width: size, height: size, rtl: rtl)
      }
      labels.frame = bounds.horizontalSlot(
        leading, width: max(0, trailing - leading - 4), height: labels.idealHeight, rtl: rtl)
      editing.placeField(in: labels)
    }
  }
  final class MacSessionRowTextView: NSView {
    private static let titleFont = NSFont.preferredFont(forTextStyle: .callout)
    private static let unreadFont = NSFont.systemFont(
      ofSize: titleFont.pointSize, weight: .semibold)
    private static let captionFont = NSFont.preferredFont(forTextStyle: .caption1)
    private static let rightAligned = paragraphStyle(.right)
    private static let truncating = paragraphStyle(.natural)
    static let titleHeight = titleFont.lineHeight
    var isEditingTitle = false { didSet { if isEditingTitle != oldValue { needsDisplay = true } } }
    private var (content, style): (SessionRowLabels?, Style?) = (nil, nil)
    private(set) var currentTitleFont = MacSessionRowTextView.titleFont
    var firstLineHeight: CGFloat { lines.first?.height ?? Self.titleHeight }
    private struct Style: Equatable {
      var size: InterfaceTextSize
      var bold: Bool
      var rtl: Bool
    }
    private var lines: [Line] = []
    private(set) var idealHeight: CGFloat = 0
    var idealSize: CGSize {
      CGSize(
        width: lines.reduce(0) { max($0, ceil($1.inset + $1.text.size().width)) },
        height: idealHeight)
    }
    @objc var drawnText: String { lines.map(\.text.string).joined(separator: "\n") }
    private struct Line {
      var text: NSAttributedString
      var symbol: NSImage?
      var height: CGFloat
      var inset: CGFloat { symbol.map { $0.size.width + Theme.Spacing.tiny } ?? 0 }
    }
    private struct Symbol: Hashable {
      let name: String
      let size: CGFloat
      let color: NSColor
    }
    private static var symbols = BoundedCache<Symbol, NSImage?>(limit: 32)
    private static func paragraphStyle(_ alignment: NSTextAlignment) -> NSParagraphStyle {
      let paragraph = NSMutableParagraphStyle()
      (paragraph.lineBreakMode, paragraph.alignment) = (.byTruncatingTail, alignment)
      return paragraph
    }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func show(_ next: SessionRowLabels, environment: NativeViewContext = NativeViewContext()) {
      let nextStyle = Style(
        size: environment.dynamicTypeSize, bold: environment.legibilityWeight == .bold,
        rtl: environment.layoutDirection == .rightToLeft)
      guard next != content || nextStyle != style else { return }
      (content, style, userInterfaceLayoutDirection) = (
        next, nextStyle, nextStyle.rtl ? .rightToLeft : .leftToRight
      )
      let captionFont: NSFont
      if nextStyle.size == .large && !nextStyle.bold {
        (currentTitleFont, captionFont) = (
          next.unread ? Self.unreadFont : Self.titleFont, Self.captionFont
        )
      } else {
        (currentTitleFont, captionFont) = (
          environment.font(.callout, weight: next.unread || nextStyle.bold ? .semibold : .regular),
          environment.font(.caption1, weight: nextStyle.bold ? .semibold : .regular)
        )
      }
      lines =
        [
          line(
            .init(text: next.title), font: currentTitleFont,
            color: next.muted ? .secondaryLabelColor : .labelColor)
        ]
        + [next.goal, next.metadata].compactMap { $0 }.map {
          line($0, font: captionFont, color: .secondaryLabelColor)
        }
      (idealHeight, needsDisplay) = (
        lines.reduce(CGFloat(lines.count - 1)) { $0 + $1.height }, true
      )
    }
    private func line(_ caption: SessionRowLabels.Caption, font: NSFont, color: NSColor) -> Line {
      let text = NSAttributedString(
        string: caption.text,
        attributes: [
          .font: font, .foregroundColor: color,
          .paragraphStyle: style?.rtl == true ? Self.rightAligned : Self.truncating,
        ])
      let image = caption.symbol.flatMap { name in
        Self.symbols.value(for: Symbol(name: name, size: font.pointSize, color: color)) {
          NativeImage.symbol(name, pointSize: font.pointSize, tint: color)
        }
      }
      return Line(text: text, symbol: image, height: font.lineHeight)
    }
    override func draw(_ dirtyRect: NSRect) {
      var top: CGFloat = 0
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      for (index, line) in lines.enumerated() {
        defer { top += line.height + 1 }
        if index == 0 && isEditingTitle { continue }
        var frame = CGRect(x: 0, y: top, width: bounds.width, height: line.height)
        if let image = line.symbol {
          let size = image.size
          image.draw(
            in: CGRect(
              x: rtl ? bounds.maxX - size.width : bounds.minX, y: frame.midY - size.height / 2,
              width: size.width, height: size.height), from: .zero, operation: .sourceOver,
            fraction: 1, respectFlipped: true, hints: nil)
          if !rtl { frame.origin.x += line.inset }
          frame.size.width = max(0, frame.width - line.inset)
        }
        line.text.draw(with: frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
      }
    }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsDisplay = true
    }
  }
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
      (title, isBordered, imagePosition, imageScaling, contentTintColor, self.target, self.action) =
        ("", false, .imageOnly, .scaleProportionallyDown, .secondaryLabelColor, target, action)
      setButtonType(.momentaryPushIn)
      if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }
  }
  final class MacSidebarSessionControls: NSView {
    let (pin, archive) = (NSButton(), NSButton())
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
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ menu: SessionRowMenu, quickActions: Bool, in environment: NativeViewContext) {
      current = menu
      if self.environment.layoutDirection != environment.layoutDirection { needsLayout = true }
      self.environment = environment
      let (session, hidePin) = (menu.session, !quickActions || !menu.offersPin)
      let hideArchive = !quickActions || menu.actions.setArchived == nil || !session.canArchive
      if pin.isHidden != hidePin || archive.isHidden != hideArchive {
        (pin.isHidden, archive.isHidden, needsLayout) = (hidePin, hideArchive, true)
      }
      (pin.isEnabled, archive.isEnabled, more.isEnabled) = (
        environment.isEnabled && (session.isPinned || !menu.pinLimitReached), environment.isEnabled,
        environment.isEnabled
      )
      if !pin.isHidden {
        set(
          pin, title: String(localized: session.isPinned ? "Unpin" : "Pin"),
          symbol: session.isPinned ? "pin.slash" : "pin")
      }
      if !archive.isHidden {
        set(
          archive, title: String(localized: session.isArchived ? "Unarchive" : "Archive"),
          symbol: session.isArchived ? "tray.and.arrow.up" : "archivebox")
      }
    }
    private func set(_ button: NSButton, title: String, symbol: String) {
      guard button.toolTip != title else { return }
      (button.image, button.toolTip) = (
        NSImage(systemSymbolName: symbol, accessibilityDescription: title), title
      )
      button.setAccessibilityLabel(title)
    }
    @objc private func togglePin() { current?.togglePin() }
    @objc private func toggleArchive() {
      if let current, current.session.canArchive {
        current.actions.setArchived?(current.session, !current.session.isArchived)
      }
    }
    var actionMenu: NSMenu? { current?.nativeMenu(in: environment) }
    @objc private func openMenu() {
      actionMenu?.popUp(positioning: nil, at: CGPoint(x: 0, y: more.bounds.maxY), in: more)
    }
    private static let buttonWidth: CGFloat = 19
    private var buttons: [NSButton] { [pin, archive, more].filter { !$0.isHidden } }
    var width: CGFloat {
      CGFloat(buttons.count) * (Self.buttonWidth + Theme.Spacing.tiny) - Theme.Spacing.tiny
    }
    override func layout() {
      super.layout()
      let (shown, spacing) = (buttons, Theme.Spacing.tiny)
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
      (selection, hover, border) = (
        selected ? fill.resolve(in: environment) : nil,
        hovered ? ThemeColor.hover.resolve(in: environment) : nil,
        selected && environment.colorSchemeContrast == .increased
          ? ThemeColor.border.resolve(in: environment) : nil
      )
    }
    func draw(in rect: CGRect, borderColor: NativeColor? = nil, borderWidth: CGFloat = 1) {
      guard !rect.isEmpty, selection != nil || hover != nil || borderColor != nil else { return }
      let shape = NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      for color in [selection, hover].compactMap(\.self) {
        color.setFill()
        shape.fill()
      }
      if let stroke = borderColor ?? border {
        stroke.setStroke()
        shape.lineWidth = borderWidth
        shape.stroke()
      }
    }
    func draw(in bounds: CGRect, box: SidebarBoxPart?, indent: CGFloat) {
      let inset = SidebarBoxMetrics.rowInset
      let top = box?.opens == true ? SidebarBoxMetrics.padding + SidebarBoxMetrics.gap : 1
      let bottom = box?.closes == true ? SidebarBoxMetrics.padding + SidebarBoxMetrics.gap : 1
      draw(
        in: CGRect(
          x: inset + indent, y: top, width: bounds.width - 2 * inset - indent,
          height: bounds.height - top - bottom))
    }
  }
  extension NSBezierPath {
    static func strokeDropBorder(in rect: CGRect, color: NSColor, fill: Bool = false) {
      let outline = NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      outline.lineWidth = 1.5
      if fill {
        color.withAlphaComponent(0.12).setFill()
        outline.fill()
      }
      color.setStroke()
      outline.stroke()
    }
  }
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
          (face.labels.isEditingTitle, face.needsLayout) = (true, true)
        }
      }
    }
    mutating func closeField(in face: MacSidebarSessionFace) {
      field?.retire()
      (field, face.labels.isEditingTitle) = (nil, false)
    }
    func placeCheck(at leading: CGFloat, in bounds: CGRect, rtl: Bool) -> CGFloat {
      guard let check else { return leading }
      let size = SessionFamilyMetrics.markWidth
      check.frame = bounds.horizontalSlot(leading, width: size, height: size, rtl: rtl)
      return leading + size + Theme.Spacing.small
    }
    func placeField(in labels: MacSessionRowTextView) {
      guard let field else { return }
      let frame = labels.frame
      if field.font != labels.currentTitleFont { field.font = labels.currentTitleFont }
      field.alignment = labels.userInterfaceLayoutDirection == .rightToLeft ? .right : .left
      let height = max(field.intrinsicContentSize.height, labels.firstLineHeight)
      field.frame = CGRect(
        x: frame.minX, y: frame.minY + (labels.firstLineHeight - height) / 2, width: frame.width,
        height: height)
    }
  }
  final class MacSessionFamilyButton: NSButton {
    var willToggle: (() -> Void)?
    private var toggle: (@MainActor () -> Void)?
    private var sessionID: String?
    private var expanded = false
    init() {
      super.init(frame: .zero)
      (title, isBordered, target, action) = ("", false, self, #selector(toggleFamily))
      setButtonType(.momentaryPushIn)
      configureAccessibility(role: .button, isElement: true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: CGSize {
      CGSize(width: SessionFamilyMetrics.gutter, height: SessionFamilyMetrics.gutter)
    }
    func show(sessionID: String, expanded: Bool, toggle: @escaping @MainActor () -> Void) {
      self.toggle = toggle
      guard self.sessionID != sessionID || self.expanded != expanded else { return }
      (self.sessionID, self.expanded, needsDisplay) = (sessionID, expanded, true)
      SessionRow.configureFamilyDisclosure(self, sessionID: sessionID, expanded: expanded)
    }
    @objc private func toggleFamily() {
      willToggle?()
      if unsafe superview != nil || willToggle == nil { toggle?() }
    }
    override func draw(_ dirtyRect: NSRect) {
      let (rtl, span) = (
        userInterfaceLayoutDirection == .rightToLeft, SessionFamilyMetrics.chevronWidth
      )
      let direction: CGFloat = rtl ? -1 : 1
      let center = CGPoint(
        x: (rtl ? bounds.maxX : bounds.minX) + direction * span / 2, y: bounds.midY)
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
      (path.lineJoinStyle, path.lineCapStyle, path.lineWidth) = (.round, .round, 1.5)
      (isHighlighted ? NSColor.labelColor : .secondaryLabelColor).setStroke()
      path.stroke()
    }
  }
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
      if branch != next { (branch, view.needsLayout, view.needsDisplay) = (next, true, true) }
    }
    func layout(in bounds: CGRect, inset: CGFloat) {
      let size = SessionFamilyMetrics.gutter
      disclosure?.frame = bounds.horizontalSlot(
        inset, width: size, height: size,
        rtl: disclosure?.userInterfaceLayoutDirection == .rightToLeft)
    }
    func draw(in bounds: CGRect, inset: CGFloat, turn: CGFloat) {
      guard let branch, let context = NSGraphicsContext.current?.cgContext else { return }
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
    typealias Control = MacSidebarSessionCell
    typealias Coordinator = Void
    func makeControl(context: Context) -> MacSidebarSessionCell { MacSidebarSessionCell() }
    func refresh(_ cell: MacSidebarSessionCell, context: Context) {
      cell.show(standaloneSource, id: .session(session.id), environment: context.environment)
    }
    func measure(
      _ proposal: ControlSizeLimit, control cell: MacSidebarSessionCell, context: Context
    ) -> CGSize? {
      CGSize(
        width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? cell.fittingSize.width,
        height: cell.face.intrinsicContentSize.height)
    }
  }
#endif
