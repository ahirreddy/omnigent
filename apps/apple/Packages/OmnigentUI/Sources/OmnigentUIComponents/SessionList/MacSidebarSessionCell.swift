#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UniformTypeIdentifiers
  class MacSidebarCell: NSTableCellView {
    override init(frame: NSRect) {
      super.init(frame: frame)
      setup()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func setup() {}
  }
  class MacSidebarHoverCell: MacSidebarCell {
    private var hoverArea: NSTrackingArea?
    private(set) var hovered = false
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      installHoverTracking(&hoverArea)
    }
    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    func setHovered(_ active: Bool) {
      guard hovered != active else { return }
      hovered = active
      hoverChanged(active)
    }
    func resetHover() { hovered = false }
    func hoverChanged(_ active: Bool) {}
  }
  final class MacSidebarSessionCell: MacSidebarHoverCell {
    private let (creator, feed) = (SidebarCreatorTracker(), SidebarSessionFeed())
    let face = MacSidebarSessionFace()
    private var (source, rowID): (SidebarSessionSource?, MacSidebarTable.RowID?) = (nil, nil)
    private var (env, current) = (NativeViewContext(), nil as SessionRow?)
    var bindBeforeInteraction: (() -> Void)?
    var canDeferBinding: Bool {
      current != nil && !hovered && face.field == nil && face.dropTarget == nil
    }
    weak var table: NSTableView?
    var quickActions = true
    func retainsStandaloneSession(_ id: MacSidebarTable.RowID) -> Bool {
      if case .session = id, rowID == id { return source?.snapshot.session.family == nil }
      return false
    }
    override func setup() {
      setContentHuggingPriority(.defaultHigh, for: .vertical)
      addSubview(face)
      face.willReadActions = { [weak self] in self?.bindIfNeeded() }
      face.selectSession = { [weak self] in
        guard let self, current != nil, env.isEnabled, let table, table.isEnabled else {
          return false
        }
        let idx = table.row(for: self)
        guard idx >= 0 else { return false }
        table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        return true
      }
      registerForDraggedTypes([.string])
    }
    func show(_ source: SidebarSessionSource, id: MacSidebarTable.RowID, env: NativeViewContext) {
      bindBeforeInteraction = nil
      if rowID != id { face.dropTarget = nil }
      (self.source, rowID, self.env) = (source, id, env)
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
      feed.cancel()
      clearCreatorTooltip()
      face.closeField()
      resetHover()
      (bindBeforeInteraction, table, face.dropTarget) = (nil, nil, nil)
      (current, source, rowID) = (nil, nil, nil)
    }
    private func refresh() {
      guard let source, let row = current else { return }
      (face.projectBox, face.hasNestTarget) = (source.box, source.drag.joinsNest)
      let prevH = face.intrinsicContentSize.height
      face.show(row, in: env)
      if prevH != face.intrinsicContentSize.height { invalidateIntrinsicContentSize() }
      updateFaceInteraction()
    }
    func tick() { if let current { face.updateAge(current) } }
    override var intrinsicContentSize: NSSize { face.intrinsicContentSize }
    override func layout() {
      super.layout()
      if face.frame != bounds { face.frame = bounds }
    }
    override func hoverChanged(_ active: Bool) {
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
      let sel = source?.selected == true
      face.updateInteraction(selected: sel, hovered: hovered, quickActions: quickActions, in: env)
    }
    private func clearCreatorTooltip() {
      guard creator.clear() else { return }
      face.creatorTitle = nil
      if let current { face.updateAge(current) }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
      bindIfNeeded()
      return current?.menu.nativeMenu(in: env) ?? super.menu(for: event)
    }
    func dragWriter() -> NSPasteboardItem? {
      bindIfNeeded()
      guard let drag = source?.drag, let payload = drag.payload else { return nil }
      let item = NSPasteboardItem.sidebarString(payload)
      if let acc = drag.gridAccount,
        let data = try? JSONEncoder().encode(GridSessionDrag(id: drag.id, account: acc))
      {
        item.setData(data, forType: .init(UTType.gridSession.identifier))
      }
      return item
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      bindIfNeeded()
      return handleSidebarDrag(sender, item: sender.sidebarDragItem) { active in
        if active {
          let border = env.tint(.border)
          face.dropTarget = face.hasNestTarget ? .systemAccent : border
        }
      }
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { face.dropTarget = nil }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      face.dropTarget = nil
      let offset = face.convert(sender.draggingLocation, from: nil).y
      return sender.sidebarDragItem.map { drop($0, at: offset) } ?? false
    }
    func drop(_ item: SidebarDragItem, at offset: CGFloat) -> Bool {
      bindIfNeeded()
      guard let source else { return false }
      let nestZone = SidebarRowDropZone.at(offset, height: Theme.Control.sidebarRow)
      return source.drop(item, source.drag.joinsNest ? nestZone : .row)
    }
  }
  final class MacSidebarSessionFace: NSView {
    private struct Branch: Equatable {
      let (continues, ink): (Bool, NativeColor)
    }
    private struct Display: Equatable {
      let (session, labels, info, requests): (SessionSummary, SessionRowLabels, SessionRowInfo, Int)
      let (details, projectName, family): (Set<SessionRowDetail>, String?, String?)
      let (harnessKey, env, unreadColor, indicator):
        (
          AgentHarnessImageKey?, SidebarTextEnv, NativeColor, SessionActivityContent
        )
    }
    let (labels, activity) = (MacSessionRowTextView(), SidebarActivityView())
    private let harness = NSImageView()
    private var (check, sharingMark): (NativeIcon?, NativeIcon?) = (nil, nil)
    private(set) var field: MacSidebarTitleField?
    private var disclosure: MacSessionFamilyButton?
    private var controls: MacSidebarSessionControls?
    private var branch: Branch?
    private var (display, highlight): (Display?, MacSidebarRowHighlight?) = (nil, nil)
    private var checked = false
    fileprivate var hasNestTarget = false
    fileprivate var dropTarget: NSColor? {
      didSet { if dropTarget != oldValue { needsDisplay = true } }
    }
    fileprivate var projectBox: SidebarBoxPart? {
      didSet { if projectBox != oldValue { needsDisplay = true } }
    }
    private var height = Theme.Control.sidebarRow
    private var (updatedAt, refDate) = (nil as Int64?, nil as Date?)
    private var (markKey, sessionMenu): (AgentHarnessImageKey?, SessionRowMenu?) = (nil, nil)
    var creatorTitle: String?
    var (willReadActions, selectSession): ((() -> Void)?, (() -> Bool)?) = (nil, nil)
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
      .init(width: NSView.noIntrinsicMetric, height: height)
    }
    func closeField() {
      field?.retire()
      (field, labels.isEditingTitle) = (nil, false)
    }
    func show(_ row: SessionRow, in env: NativeViewContext) {
      updateEditing(row)
      sessionMenu = row.menu
      updateFamily(row, in: env)
      var keySession = row.session
      (keySession.updatedAt, keySession.preview) = (0, "")
      let text = row.nativeText(row.visibleDetails)
      let indicator = SessionActivityContent(row, now: row.now ?? Date(), in: env)
      let key = row.harnessImageKey(in: env)
      let next = Display(
        session: keySession, labels: text, info: row.info, requests: row.attention,
        details: row.details, projectName: row.project?.name, family: row.familyDetail,
        harnessKey: key, env: SidebarTextEnv(env), unreadColor: env.tint(Theme.unread),
        indicator: indicator)
      guard next != display else {
        if updatedAt != row.session.updatedAt || refDate != row.now { updateAge(row) }
        return
      }
      display = next
      if row.info.isShared {
        let icon = ensure(&sharingMark) {
          let img = NativeIcon(symbol: "person.2")
          img.imageScaling = .scaleProportionallyDown
          return img
        }
        icon.isHidden = false
      } else {
        sharingMark?.isHidden = true
      }
      labels.show(text, env: env)
      applyDirection(env)
      let nextH = max(Theme.Control.sidebarRow, labels.idealHeight)
      if height != nextH {
        height = nextH
        invalidateIntrinsicContentSize()
      }
      harness.isHidden = key == nil
      if key != markKey {
        markKey = key
        if let key { harness.image = key.image() }
      }
      let help = row.activityMarker.map { row.help(for: $0) }
      activity.show(indicator, marker: row.activityMarker, help: help)
      activity.isHidden = indicator.isEmpty
      identify("session-row-\(row.session.id)")
      updateAge(row)
      needsLayout = true
    }
    private func updateEditing(_ row: SessionRow) {
      if (check != nil) != row.isSelecting || checked != row.isChecked {
        checked = row.isChecked
        if row.isSelecting {
          let sym = checked ? "checkmark.circle.fill" : "circle"
          let tint: NSColor = checked ? .controlAccentColor : .secondaryLabelColor
          ensure(&check) { NativeIcon() }.show(symbol: sym, tintColor: tint)
        } else {
          check?.removeFromSuperview()
          check = nil
        }
        needsLayout = true
      }
      if let rename = row.inlineRename, field?.sessionID == row.session.id {
        field?.update(rename)
      } else {
        if field != nil { closeField() }
        if let rename = row.inlineRename {
          _ = ensure(&field) { MacSidebarTitleField(sessionID: row.session.id, rename: rename) }
          (labels.isEditingTitle, needsLayout) = (true, true)
        }
      }
    }
    private func updateFamily(_ row: SessionRow, in env: NativeViewContext) {
      if case .head(let expanded, let toggle) = row.family {
        if disclosure == nil { needsLayout = true }
        let btn = ensure(&disclosure) { MacSessionFamilyButton() }
        btn.willToggle = willReadActions
        btn.applyDirection(env)
        btn.show(sessionID: row.session.id, expanded: expanded, toggle: toggle)
      } else if let disclosure {
        disclosure.removeFromSuperview()
        self.disclosure = nil
      }
      var next: Branch?
      if case .nested(let cont) = row.family {
        next = Branch(continues: cont, ink: env.tint(Theme.mutedText))
      }
      if branch != next { (branch, needsLayout, needsDisplay) = (next, true, true) }
    }
    func updateAge(_ row: SessionRow) {
      (updatedAt, refDate) = (row.session.updatedAt, row.now)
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
      selected: Bool, hovered: Bool, quickActions: Bool, in env: NativeViewContext
    ) {
      let active = check != nil ? checked : selected
      let paint = MacSidebarRowHighlight(selected: active, hovered: hovered, in: env)
      if paint != highlight {
        (highlight, needsDisplay) = (paint, true)
        setAccessibilitySelected(active)
      }
      let showCtrls =
        check == nil && field == nil && hovered && sessionMenu?.showsHoverActions == true
      if showCtrls, let sessionMenu {
        let view = ensure(&controls) { MacSidebarSessionControls() }
        let (wasHidden, oldW) = (view.isHidden, view.width)
        view.show(sessionMenu, quickActions: quickActions, in: env)
        if wasHidden { view.isHidden = false }
        if wasHidden || oldW != view.width || view.frame.isEmpty { needsLayout = true }
      } else if let controls, !controls.isHidden {
        (controls.isHidden, needsLayout) = (true, true)
      }
      sharingMark?.isHidden = showCtrls || display?.info.isShared != true
      activity.isHidden = showCtrls || activity.isEmpty
    }
    override func accessibilityPerformPress() -> Bool {
      willReadActions?()
      return field == nil ? (selectSession?() ?? false) : false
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
            guard let cur = self?.sessionMenu, cur.session.id == id,
              let act = cur.accessibleActions.first(where: { $0.title == title && $0.enabled })
            else { return false }
            act.perform()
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
      let ctx = NSGraphicsContext.current?.cgContext
      if let projectBox, let ctx { projectBox.draw(in: bounds, context: ctx) }
      let mirrored = userInterfaceLayoutDirection == .rightToLeft ? ctx : nil
      mirrored?.saveGState()
      mirrored?.translateBy(x: bounds.width, y: 0)
      mirrored?.scaleBy(x: -1, y: 1)
      let indent = branch == nil ? 0 : SessionFamilyMetrics.step
      highlight?.draw(in: bounds, box: projectBox, indent: indent)
      if let branch, let ctx {
        let inset = SidebarBoxMetrics.contentInset
        let turn = harness.isHidden ? labels.frame.minY + labels.firstLineHeight / 2 : bounds.midY
        let span = SessionFamilyMetrics.connectorEnd - SessionFamilyMetrics.connectorX
        let rect = CGRect(
          x: inset + SessionFamilyMetrics.connectorX, y: bounds.minY, width: span,
          height: bounds.height)
        let rad = SessionFamilyMetrics.connectorRadius
        let conn = SessionFamilyConnector(
          turn: turn, continues: branch.continues, cornerRadius: rad)
        ctx.saveGState()
        ctx.setLineWidth(1)
        ctx.setStrokeColor(branch.ink.applyingOpacity(0.4).cgColor)
        ctx.addPath(conn.path(in: rect))
        ctx.strokePath()
        ctx.restoreGState()
      }
      mirrored?.restoreGState()
      if let dropTarget {
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        NSBezierPath.strokeDropBorder(in: rect, color: dropTarget, fill: hasNestTarget)
      }
    }
    override func layout() {
      super.layout()
      let inset = SidebarBoxMetrics.contentInset
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let mark = SessionFamilyMetrics.markWidth
      let gSize = SessionFamilyMetrics.gutter
      let discRTL = disclosure?.userInterfaceLayoutDirection == .rightToLeft
      disclosure?.frame = bounds.hSlot(inset, gSize, gSize, rtl: discRTL)
      var lead = inset + (branch == nil ? 0 : SessionFamilyMetrics.step) + SessionFamilyMetrics.lead
      for view in ([check, harness.isHidden ? nil : harness] as [NSView?]).compactMap(\.self) {
        view.frame = bounds.hSlot(lead, mark, mark, rtl: rtl)
        lead += mark + Space.small
      }
      let end = max(lead, bounds.maxX - inset)
      var trail = end
      if let controls, !controls.isHidden {
        let wide = min(controls.width, max(0, end - lead))
        trail -= wide
        controls.frame = bounds.hSlot(trail, wide, bounds.height, rtl: rtl)
      } else if !activity.isHidden {
        let size = activity.idealSize
        let wide = min(size.width, max(0, end - lead))
        trail -= wide
        activity.frame = bounds.hSlot(trail, wide, size.height, rtl: rtl)
      }
      if let sharingMark, !sharingMark.isHidden {
        if trail < end { trail -= Space.extraSmall }
        let cap = NSFont.preferredFont(forTextStyle: .caption2).pointSize
        let size = min(cap, max(0, trail - lead))
        trail -= size
        sharingMark.frame = bounds.hSlot(trail, size, size, rtl: rtl)
      }
      labels.frame = bounds.hSlot(lead, max(0, trail - lead - 4), labels.idealHeight, rtl: rtl)
      if let field {
        let frame = labels.frame
        if field.font != labels.currentTitleFont { field.font = labels.currentTitleFont }
        field.alignment = rtl ? .right : .left
        let fldH = max(field.intrinsicContentSize.height, labels.firstLineHeight)
        let fldY = frame.minY + (labels.firstLineHeight - fldH) / 2
        field.frame = CGRect(x: frame.minX, y: fldY, width: frame.width, height: fldH)
      }
    }
  }
  final class MacSessionRowTextView: NSView {
    private static let titleFont = NSFont.preferredFont(forTextStyle: .callout)
    private static let unreadFont = NSFont.sidebar(titleFont.pointSize, bold: true)
    private static let captionFont = NSFont.preferredFont(forTextStyle: .caption1)
    private static let rightAligned = paragraphStyle(.right)
    private static let truncating = paragraphStyle(.natural)
    static let titleHeight = titleFont.lineHeight
    var isEditingTitle = false { didSet { if isEditingTitle != oldValue { needsDisplay = true } } }
    private var (content, style): (SessionRowLabels?, Style?) = (nil, nil)
    private(set) var currentTitleFont = MacSessionRowTextView.titleFont
    var firstLineHeight: CGFloat { lines.first?.height ?? Self.titleHeight }
    private struct Style: Equatable { var (size, bold, rtl): (InterfaceTextSize, Bool, Bool) }
    private var lines: [Line] = []
    private(set) var idealHeight: CGFloat = 0
    @objc var drawnText: String { lines.map(\.text.string).joined(separator: "\n") }
    private struct Line {
      var (text, symbol, height): (NSAttributedString, NSImage?, CGFloat)
      var inset: CGFloat { symbol.map { $0.size.width + Space.tiny } ?? 0 }
    }
    private struct Symbol: Hashable { let (name, size, color): (String, CGFloat, NSColor) }
    private static var symbols = BoundedCache<Symbol, NSImage?>(limit: 32)
    private static func paragraphStyle(_ align: NSTextAlignment) -> NSParagraphStyle {
      let para = NSMutableParagraphStyle()
      (para.lineBreakMode, para.alignment) = (.byTruncatingTail, align)
      return para
    }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func show(_ next: SessionRowLabels, env: NativeViewContext = NativeViewContext()) {
      let bold = env.legibilityWeight == .bold
      let nextStyle = Style(size: env.dynamicTypeSize, bold: bold, rtl: env.isRightToLeft)
      guard next != content || nextStyle != style else { return }
      (content, style) = (next, nextStyle)
      applyDirection(env)
      let capFont: NSFont
      if nextStyle.size == .large && !nextStyle.bold {
        currentTitleFont = next.unread ? Self.unreadFont : Self.titleFont
        capFont = Self.captionFont
      } else {
        let weight: NativeFontWeight = next.unread || nextStyle.bold ? .semibold : .regular
        currentTitleFont = env.font(.callout, weight: weight)
        capFont = env.font(.caption1, weight: nextStyle.bold ? .semibold : .regular)
      }
      let titleCol: NSColor = next.muted ? .secondaryLabelColor : .labelColor
      let caps = [next.goal, next.metadata].compactMap(\.self).map {
        line($0, font: capFont, color: .secondaryLabelColor)
      }
      lines = [line(.init(text: next.title), font: currentTitleFont, color: titleCol)] + caps
      idealHeight = lines.reduce(CGFloat(lines.count - 1)) { $0 + $1.height }
      needsDisplay = true
    }
    private func line(_ cap: SessionRowLabels.Caption, font: NSFont, color: NSColor) -> Line {
      let para = style?.rtl == true ? Self.rightAligned : Self.truncating
      let attrs: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: color, .paragraphStyle: para,
      ]
      let text = NSAttributedString(string: cap.text, attributes: attrs)
      let img = cap.symbol.flatMap { name in
        Self.symbols.value(for: Symbol(name: name, size: font.pointSize, color: color)) {
          NativeImage.symbol(name, pointSize: font.pointSize, tint: color)
        }
      }
      return Line(text: text, symbol: img, height: font.lineHeight)
    }
    override func draw(_ dirtyRect: NSRect) {
      var top: CGFloat = 0
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      for (idx, line) in lines.enumerated() {
        defer { top += line.height + 1 }
        if idx == 0 && isEditingTitle { continue }
        var frame = CGRect(x: 0, y: top, width: bounds.width, height: line.height)
        if let img = line.symbol {
          let size = img.size
          let imgX = rtl ? bounds.maxX - size.width : bounds.minX
          let pos = CGRect(
            x: imgX, y: frame.midY - size.height / 2, width: size.width, height: size.height)
          img.draw(
            in: pos, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
            hints: nil)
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
    func reuseCell<Cell: NSTableCellView>(_ id: String, setup: (Cell) -> Void = { _ in }) -> Cell {
      let ident = NSUserInterfaceItemIdentifier(id)
      let cell = makeView(withIdentifier: ident, owner: nil) as? Cell ?? Cell()
      cell.identifier = ident
      setup(cell)
      return cell
    }
  }
  extension NSView {
    func applyDirection(_ env: NativeViewContext) {
      userInterfaceLayoutDirection = env.isRightToLeft ? .rightToLeft : .leftToRight
    }
    func setAcceptsStringDrop(_ accepts: Bool) {
      if accepts { registerForDraggedTypes([.string]) } else { unregisterDraggedTypes() }
    }
    func popUpSidebarMenu(_ menu: NSMenu?) {
      menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
    }
    func handleSidebarDrag(
      _ sender: any NSDraggingInfo, item: SidebarDragItem?, setTargeted: (Bool) -> Void
    ) -> NSDragOperation {
      guard item != nil else { return [] }
      let oper = sender.sidebarDropOperation
      setTargeted(!oper.isEmpty)
      return oper
    }
    func installHoverTracking(_ area: inout NSTrackingArea?) {
      guard area == nil else { return }
      let opts: NSTrackingArea.Options = [
        .inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited,
      ]
      let track = NSTrackingArea(rect: .zero, options: opts, owner: self)
      addTrackingArea(track)
      area = track
    }
  }
  extension NSPasteboardItem {
    static func sidebarString(_ payload: String) -> NSPasteboardItem {
      let item = NSPasteboardItem()
      item.setString(payload, forType: .string)
      return item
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
      (title, isBordered, imagePosition) = ("", false, .imageOnly)
      (imageScaling, contentTintColor) = (.scaleProportionallyDown, .secondaryLabelColor)
      (self.target, self.action) = (target, action)
      setButtonType(.momentaryPushIn)
      if let symbol { image = .sym(symbol) }
    }
  }
  final class MacSidebarSessionControls: NSView {
    let (pin, archive) = (NSButton(), NSButton())
    private let more = NSButton()
    private var (current, env) = (nil as SessionRowMenu?, NativeViewContext())
    override init(frame: NSRect) {
      super.init(frame: frame)
      let items: [(NSButton, Selector)] = [
        (pin, #selector(togglePin)), (archive, #selector(toggleArchive)),
        (more, #selector(openMenu)),
      ]
      for (btn, act) in items {
        btn.configureSidebarIcon(target: self, action: act)
        addSubview(btn)
      }
      set(more, title: sloc("More actions"), symbol: "ellipsis")
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ menu: SessionRowMenu, quickActions: Bool, in env: NativeViewContext) {
      current = menu
      if self.env.layoutDirection != env.layoutDirection { needsLayout = true }
      self.env = env
      let (session, hidePin) = (menu.session, !quickActions || !menu.offersPin)
      let hideArch = !quickActions || menu.actions.setArchived == nil || !session.canArchive
      if pin.isHidden != hidePin || archive.isHidden != hideArch {
        (pin.isHidden, archive.isHidden, needsLayout) = (hidePin, hideArch, true)
      }
      pin.isEnabled = env.isEnabled && (session.isPinned || !menu.pinLimitReached)
      (archive.isEnabled, more.isEnabled) = (env.isEnabled, env.isEnabled)
      if !pin.isHidden { set(pin, title: sloc(.init(menu.pinTitle)), symbol: menu.pinSym) }
      if !archive.isHidden {
        set(archive, title: sloc(.init(menu.archiveTitle)), symbol: menu.archSym)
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
      if let cur = current, cur.session.canArchive { cur.toggleArchive() }
    }
    @objc private func openMenu() { more.popUpSidebarMenu(current?.nativeMenu(in: env)) }
    private static let buttonWidth: CGFloat = 19
    private var buttons: [NSButton] { [pin, archive, more].filter { !$0.isHidden } }
    var width: CGFloat { CGFloat(buttons.count) * (Self.buttonWidth + Space.tiny) - Space.tiny }
    override func layout() {
      super.layout()
      let (shown, gap) = (buttons, Space.tiny)
      let avail = (bounds.width - CGFloat(shown.count - 1) * gap) / CGFloat(shown.count)
      let each = min(Self.buttonWidth, max(0, avail))
      for (idx, btn) in shown.enumerated() {
        let slot = env.isRightToLeft ? shown.count - 1 - idx : idx
        btn.frame = NSRect(
          x: CGFloat(slot) * (each + gap), y: 0, width: each, height: bounds.height)
      }
    }
  }
  struct MacSidebarRowHighlight: Equatable {
    let (selection, hover, border): (NativeColor?, NativeColor?, NativeColor?)
    init(selected: Bool, hovered: Bool, in environment: NativeViewContext) {
      let fill = environment.appearsActive ? Theme.selection : ThemeColor.primary.opacity(0.08)
      selection = selected ? environment.tint(fill) : nil
      hover = hovered ? environment.tint(.hover) : nil
      let highContrast = selected && environment.colorSchemeContrast == .increased
      border = highContrast ? environment.tint(.border) : nil
    }
    func draw(
      in rect: CGRect, showHover: Bool = true, borderColor: NativeColor? = nil,
      borderWidth: CGFloat = 1
    ) {
      let activeHover = showHover ? hover : nil
      guard !rect.isEmpty, selection != nil || activeHover != nil || borderColor != nil else {
        return
      }
      let rad = Theme.Radius.small
      let shape = NSBezierPath(roundedRect: rect, xRadius: rad, yRadius: rad)
      for color in [selection, activeHover].compactMap(\.self) {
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
      let pad = SidebarBoxMetrics.padding + SidebarBoxMetrics.gap
      let top: CGFloat = box?.opens == true ? pad : 1
      let bot: CGFloat = box?.closes == true ? pad : 1
      let wide = bounds.width - 2 * inset - indent
      draw(in: CGRect(x: inset + indent, y: top, width: wide, height: bounds.height - top - bot))
    }
  }
  extension NSBezierPath {
    static func strokeDropBorder(in rect: CGRect, color: NSColor, fill: Bool = false) {
      let rad = Theme.Radius.small
      let outline = NSBezierPath(roundedRect: rect, xRadius: rad, yRadius: rad)
      outline.lineWidth = 1.5
      if fill {
        color.withAlphaComponent(0.12).setFill()
        outline.fill()
      }
      color.setStroke()
      outline.stroke()
    }
  }
  final class MacSessionFamilyButton: NSButton {
    var willToggle: (() -> Void)?
    private var toggle: (@MainActor () -> Void)?
    private var (sessionID, expanded): (String?, Bool) = (nil, false)
    init() {
      super.init(frame: .zero)
      (title, isBordered, target, action) = ("", false, self, #selector(toggleFamily))
      setButtonType(.momentaryPushIn)
      configureAccessibility(role: .button, isElement: true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: CGSize {
      .init(width: SessionFamilyMetrics.gutter, height: SessionFamilyMetrics.gutter)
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
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let (span, dir): (CGFloat, CGFloat) = (SessionFamilyMetrics.chevronWidth, rtl ? -1 : 1)
      let mid = CGPoint(x: (rtl ? bounds.maxX : bounds.minX) + dir * span / 2, y: bounds.midY)
      let pts: [CGPoint] =
        expanded
        ? [
          .init(x: mid.x - span / 2, y: mid.y - span / 4), .init(x: mid.x, y: mid.y + span / 4),
          .init(x: mid.x + span / 2, y: mid.y - span / 4),
        ]
        : [
          .init(x: mid.x - dir * span / 4, y: mid.y - span / 2),
          .init(x: mid.x + dir * span / 4, y: mid.y),
          .init(x: mid.x - dir * span / 4, y: mid.y + span / 2),
        ]
      let path = NSBezierPath()
      path.move(to: pts[0])
      for point in pts.dropFirst() { path.line(to: point) }
      (path.lineJoinStyle, path.lineCapStyle, path.lineWidth) = (.round, .round, 1.5)
      (isHighlighted ? NSColor.labelColor : .secondaryLabelColor).setStroke()
      path.stroke()
    }
  }
  extension SessionRow: NativeControlConfiguration {
    typealias Control = MacSidebarSessionCell
    typealias Coordinator = Void
    func makeControl(context: Context) -> MacSidebarSessionCell { MacSidebarSessionCell() }
    func refresh(_ cell: MacSidebarSessionCell, context: Context) {
      cell.show(standaloneSource, id: .session(session.id), env: context.environment)
    }
    func measure(
      _ proposal: ControlSizeLimit, control cell: MacSidebarSessionCell, context: Context
    ) -> CGSize? {
      let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? cell.fittingSize.width
      return CGSize(width: width, height: cell.face.intrinsicContentSize.height)
    }
  }
#endif
