#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform
  final class MacSidebarProjectCell: MacSidebarHoverCell {
    struct Closed: Equatable {
      let (id, composes, opensBoard, selected): (String, Bool, Bool, Bool)
    }
    private struct Binding: Equatable { let (closed, revision, fontSize): (Closed, Int, CGFloat) }
    private static let newLabel = "New session in project"
    private let (name, folderIcon) = (NativeLabel("", lines: 1), NativeIcon(symbol: "folder"))
    private let disclosure = NSButton()
    private var (emojiIcon, mutedIcon): (NSTextField?, NativeIcon?) = (nil, nil)
    private(set) var activity: SidebarActivityView?
    private var (create, actions): (NSButton?, NSButton?) = (nil, nil)
    private var binding: Binding?
    private var (source, marker): (ProjectFolder?, SidebarMarker?) = (nil, nil)
    private var pendingActions: (() -> ProjectFolder)?
    private var actionSource: ProjectFolder? { pendingActions?() ?? source }
    private var (env, openBoard, targeted) = (NativeViewContext(), {} as () -> Void, false)
    var observation = MacSidebarProjectActivity()
    private let pager = ProjectFolder.Pager()
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
      let tall = max(Theme.Control.sidebarRow, name.intrinsicContentSize.height + 4)
      return .init(width: NSView.noIntrinsicMetric, height: tall)
    }
    override func setup() {
      configureAccessibility(role: .group, isElement: true)
      name.configureAccessibility(isElement: false)
      addSubviews([name, folderIcon])
      configure(disclosure, symbol: "chevron.forward", action: #selector(toggle))
      disclosure.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
    }
    private func show(
      _ source: ProjectFolder, env: NativeViewContext, fontSize: CGFloat,
      openBoard: @escaping () -> Void
    ) {
      let prev = self.source
      (pendingActions, binding, self.source) = (nil, nil, source)
      (self.env, self.openBoard) = (env, openBoard)
      let proj = source.project
      if proj.id != prev?.project.id {
        observation.end(prev?.project.id, in: self)
        (marker, targeted) = (nil, false)
      }
      if prev?.project.isPlaceholder != proj.isPlaceholder {
        setAcceptsStringDrop(!proj.isPlaceholder)
      }
      if name.value != proj.name { (name.value, name.toolTip) = (proj.name, proj.name) }
      let font = NSFont.sidebar(fontSize, bold: env.legibilityWeight == .bold)
      if font != name.font {
        name.font = font
        invalidateIntrinsicContentSize()
      }
      showIcons(proj, font: font)
      if prev?.isExpanded != source.isExpanded {
        let label = source.isExpanded ? "Collapse project" : "Expand project"
        let sym = source.isExpanded ? "chevron.down" : "chevron.forward"
        (disclosure.image, disclosure.toolTip) = (.sym(sym), label)
        let val = source.isExpanded ? "Expanded" : "Collapsed"
        disclosure.configureAccessibility(label: label, value: val)
      }
      if prev?.project.id != proj.id || prev?.project.name != proj.name {
        disclosure.identify("sidebar-project-toggle-\(proj.id)")
        create?.setAccessibilityLabel("New session in \(proj.name)")
        configureAccessibility(id: "sidebar-project-\(proj.id)", label: proj.name)
      }
      for btn in [disclosure, create, actions].compactMap(\.self) { btn.isEnabled = env.isEnabled }
      setAccessibilityEnabled(env.isEnabled)
      setAccessibilitySelected(source.boardsEnabled && source.pages.isBoardShown)
      setAccessibilityCustomActions(canCreate ? [newAction] : nil)
      refreshAccessories()
      if unsafe window != nil {
        observeMarker()
        pager.update(source)
      }
    }
    private func showIcons(_ project: SessionProject, font: NSFont) {
      folderIcon.isHidden = project.icon != nil
      folderIcon.contentTintColor = env.tint(.controlTint)
      if let icon = project.icon {
        let label = ensure(&emojiIcon) {
          let txt = NSTextField(labelWithString: "")
          txt.alignment = .center
          txt.configureAccessibility(isElement: false)
          return txt
        }
        if label.font != font { label.font = font }
        if label.stringValue != icon { label.stringValue = icon }
      }
      emojiIcon?.isHidden = project.icon == nil
      if project.isMuted {
        _ = ensure(&mutedIcon) { NativeIcon(symbol: "bell.slash", tintColor: .secondaryLabelColor) }
      }
      mutedIcon?.isHidden = !project.isMuted
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil {
        observation.end(source?.project.id, in: self)
        pager.update(nil)
        if hovered {
          resetHover()
          refreshAccessories()
        }
      } else {
        observeMarker()
        pager.update(source)
      }
    }
    private func observeMarker() {
      observation.show(source?.folderMarker, projectID: source?.project.id, in: self) {
        [weak self] in
        guard let self, marker != $0 else { return }
        marker = $0
        refreshAccessories()
      }
    }
    private var canCreate: Bool {
      source?.project.isPlaceholder == false && source?.menu.actions.newSessionInProject != nil
    }
    private lazy var newAction = NSAccessibilityCustomAction(name: Self.newLabel) { [weak self] in
      guard let self, canCreate, env.isEnabled else { return false }
      newSession()
      return true
    }
    @objc private func newSession() {
      if let src = actionSource, canCreate { src.menu.actions.newSessionInProject?(src.project) }
    }
    @objc private func toggle() { actionSource?.toggle() }
    override func accessibilityPerformPress() -> Bool {
      guard let source, env.isEnabled else { return false }
      if source.boardsEnabled { openBoard() } else { toggle() }
      return true
    }
    override func menu(for event: NSEvent) -> NSMenu? { projectMenu() }
    private func projectMenu() -> NSMenu? {
      actionSource.flatMap { $0.project.isPlaceholder ? nil : $0.folderMenu.nativeMenu(in: env) }
    }
    @objc private func showMenu() { actions?.popUpSidebarMenu(projectMenu()) }
    override func hoverChanged(_ active: Bool) { refreshAccessories() }
    override func layout() {
      super.layout()
      observation.startIfNeeded(source?.project.id, in: self)
      placeControls()
    }
    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let source, let ctx = NSGraphicsContext.current?.cgContext else { return }
      source.box.draw(in: bounds, context: ctx)
      let inset = SidebarBoxMetrics.rowInset
      let top = SidebarBoxMetrics.gap + SidebarBoxMetrics.padding
      let tall = max(0, bounds.height - top - (source.box.closes ? top : 1))
      let rect = CGRect(x: inset, y: top, width: max(0, bounds.width - 2 * inset), height: tall)
      let border = targeted ? env.tint(.border) : nil
      let sel = source.boardsEnabled && source.pages.isBoardShown
      MacSidebarRowHighlight(selected: sel, hovered: hovered && source.boardsEnabled, in: env).draw(
        in: rect, borderColor: border, borderWidth: targeted ? 1.5 : 1)
    }
    func dragWriter() -> NSPasteboardItem? {
      source.flatMap {
        $0.project.isPlaceholder
          ? nil : .sidebarString(SidebarDragItem.project($0.project.id).payload)
      }
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      handleSidebarDrag(sender, item: dragItem(sender)) { (targeted, needsDisplay) = ($0, true) }
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
      (targeted, needsDisplay) = (false, true)
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      (targeted, needsDisplay) = (false, true)
      return dragItem(sender).flatMap { actionSource?.drop($0) } == true
    }
    func bind(
      closed: Closed?, source make: @escaping () -> ProjectFolder, revision: Int,
      env: NativeViewContext, fontSize: CGFloat, openBoard: @escaping (String) -> Void
    ) {
      let next = closed.map { Binding(closed: $0, revision: revision, fontSize: fontSize) }
      if let next, next == binding {
        (self.env, self.openBoard, pendingActions) = (env, { openBoard(next.closed.id) }, make)
        return
      }
      let current = make()
      let id = current.project.id
      show(current, env: env, fontSize: fontSize) { openBoard(id) }
      binding = next
    }
    private func dragItem(_ sender: any NSDraggingInfo) -> SidebarDragItem? {
      source?.project.isPlaceholder == false ? sender.sidebarDragItem : nil
    }
    private func configure(_ button: NSButton, symbol: String, action: Selector) {
      button.configureSidebarIcon(symbol: symbol, target: self, action: action)
      button.setAccessibilityElement(true)
      button.isEnabled = env.isEnabled
      addSubview(button)
    }
    private func prepareHoverButtons(_ project: SessionProject) {
      func makeBtn(
        _ sym: String, _ sel: Selector, _ id: String?, _ label: String, _ tip: String
      ) -> NSButton {
        let btn = NSButton()
        configure(btn, symbol: sym, action: sel)
        btn.configureAccessibility(id: id, label: label)
        btn.toolTip = tip
        return btn
      }
      if canCreate, create == nil {
        let lbl = "New session in \(project.name)"
        create = makeBtn(
          "plus.bubble", #selector(newSession), "project-new-session", lbl, Self.newLabel)
      }
      if actions == nil {
        actions = makeBtn(
          "ellipsis", #selector(showMenu), nil, "Project actions", "Project actions")
      }
    }
    private func placeControls() {
      let inset = SidebarBoxMetrics.contentInset
      let (rtl, mark) = (env.isRightToLeft, SessionFamilyMetrics.markWidth)
      name.align(rtl ? .right : .left)
      let iconLead = inset + SessionFamilyMetrics.lead
      let leading = iconLead + mark + Space.small
      disclosure.frame = bounds.hSlot(inset, SessionFamilyMetrics.gutter, bounds.height, rtl: rtl)
      folderIcon.frame = bounds.hSlot(iconLead, mark, mark, rtl: rtl)
      if let emoji = emojiIcon, !emoji.isHidden {
        let size = emoji.intrinsicContentSize
        let left = iconLead + mark / 2 - ceil(size.width) / 2
        let box = bounds.hSlot(left, ceil(size.width), ceil(size.height), rtl: rtl)
        emoji.frame = emoji.frame(forAlignmentRect: box)
      }
      var trailing = bounds.width - inset
      for view in ([actions, create, activity] as [NSView?]).compactMap(\.self) where !view.isHidden
      {
        let btnSize = CGSize(width: mark, height: max(mark, Theme.Control.sidebarRow))
        let size = view === activity ? (activity?.idealSize ?? .zero) : btnSize
        trailing -= size.width
        view.frame = bounds.hSlot(trailing, size.width, size.height, rtl: rtl)
        trailing -= Space.tiny
      }
      let muteW = mutedIcon?.isHidden != false ? 0 : mark + Space.small
      let width = max(0, trailing - leading - muteW)
      let nameSz = name.intrinsicContentSize
      let nameBox = bounds.hSlot(leading, width, ceil(nameSz.height), rtl: rtl)
      name.frame = name.frame(forAlignmentRect: nameBox)
      if let muted = mutedIcon, !muted.isHidden {
        let muteX = leading + min(ceil(nameSz.width) + 4, width) + Space.small
        muted.frame = bounds.hSlot(muteX, mark, mark, rtl: rtl)
      }
    }
    private func refreshAccessories() {
      guard let source else { return }
      let showActs = hovered && !source.project.isPlaceholder
      if showActs { prepareHoverButtons(source.project) }
      create?.isHidden = !showActs || !canCreate
      actions?.isHidden = !showActs
      let elems = [create, actions, disclosure].compactMap(\.self).filter { !$0.isHidden }
      setAccessibleElements(elems)
      activity?.isHidden = marker == nil || showActs
      if let marker, !showActs {
        ensure(&activity) { SidebarActivityView() }.show(marker, in: env, help: marker.defaultHelp)
      }
      let muted = source.project.isMuted ? "Muted project" : nil
      let val = [muted, marker?.accessibilityText].compactMap(\.self).joined(separator: ", ")
      setAccessibilityValue(val)
      (needsLayout, needsDisplay) = (true, true)
    }
  }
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
      let entry =
        entries[projectID]
        ?? {
          let item = Entry()
          entries[projectID] = item
          return item
        }()
      if entry.cell !== cell {
        entry.activity.detach()
        entry.cell = cell
      }
      entry.activity.show(hidden, apply: apply)
    }
    func startIfNeeded(_ projectID: String?, in cell: NSView) {
      if let id = projectID, let entry = entries[id], entry.cell === cell {
        entry.activity.startIfNeeded()
      }
    }
    func end(_ projectID: String?, in cell: NSView) {
      guard let projectID, let entry = entries[projectID], entry.cell === cell else { return }
      entry.activity.detach()
      entry.cell = nil
      MainRunLoop.onMainAfterDisplay { [weak self, weak entry] in
        guard let self, let entry, entry.cell == nil, entries[projectID] === entry else { return }
        entries.removeValue(forKey: projectID)
      }
    }
  }
  final class MacSidebarNavigationButton: NSButton {
    private let (glyph, name) = (NSImageView(), NativeLabel("", lines: 1))
    private let count = NativeLabel("", lines: 1)
    private var (source, style): (SidebarNavigationSource?, Style?) = (nil, nil)
    private struct Style: Equatable {
      let (item, selected, fonts): (SidebarNavigationItem, Bool, MacSidebarNavigationCell.Fonts)
      let (canDeleteGrid, env, highlight, contrast):
        (
          Bool, SidebarTextEnv, MacSidebarRowHighlight, ThemeContrast.Key
        )
    }
    private var (badgeFill, tracking, hovered) = (NSColor.clear, nil as NSTrackingArea?, false)
    private var press: @MainActor () -> Void = {}
    private var symbol: String?
    private var (symbolSize, symbolWeight) = (CGFloat(0), NSFont.Weight.regular)
    @objc var drawnText: String { name.value + "\t" + count.value }
    override init(frame: NSRect) {
      super.init(frame: frame)
      (title, isBordered, focusRingType) = ("", false, .exterior)
      (target, action, glyph.imageScaling) = (self, #selector(activate), .scaleProportionallyDown)
      setButtonType(.momentaryPushIn)
      count.align(.center)
      for view in [glyph, name, count] as [NSView] {
        view.configureAccessibility(isElement: false)
        addSubview(view)
      }
      setAccessibilityElement(true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    @objc private func activate() { press() }
    func show(
      _ source: SidebarNavigationSource, env: NativeViewContext,
      fonts: MacSidebarNavigationCell.Fonts, press: @escaping @MainActor () -> Void
    ) {
      (self.press, self.source, toolTip) = (press, source, source.help)
      let palette = env.omnigentTheme.palette(for: env.colorScheme)
      let contrast = ThemeContrast.Key(
        palette: palette, dark: env.isDark, increased: env.colorSchemeContrast == .increased)
      let high = MacSidebarRowHighlight(selected: source.selected, hovered: true, in: env)
      let next = Style(
        item: source.item, selected: source.selected, fonts: fonts,
        canDeleteGrid: source.deleteGrid != nil, env: .init(env), highlight: high,
        contrast: contrast)
      setAccessibilityHelp(source.hint)
      guard style != next else { return }
      style = next
      updateAppearance(for: source, style: next, in: env)
      let lbl = source.label
      configureAccessibility(id: lbl.identifier, label: lbl.title, selected: source.selected)
      let delAct = NSAccessibilityCustomAction(name: SidebarGrid.deleteTitle) { [weak self] in
        self?.deleteGrid(lbl.identifier) == true
      }
      setAccessibilityCustomActions(next.canDeleteGrid ? [delAct] : [])
      (needsLayout, needsDisplay) = (true, true)
    }
    func showBadge(_ text: String?) {
      let val = text ?? ""
      guard count.value != val else { return }
      (count.value, needsLayout, needsDisplay) = (val, true, true)
      setAccessibilityValue(text)
    }
    override func accessibilityPerformPress() -> Bool {
      guard isEnabled else { return false }
      press()
      return true
    }
    override func menu(for event: NSEvent) -> NSMenu? { gadgetMenu() ?? super.menu(for: event) }
    func gridMenu() -> NSMenu? {
      guard isEnabled, let source, source.deleteGrid != nil else { return nil }
      let menu = NSMenu.sidebarMenu()
      menu.sidebarAction(SidebarGrid.deleteTitle, symbol: "trash") { [weak self] in
        _ = self?.deleteGrid(source.label.identifier)
      }
      return menu
    }
    func gadgetMenu() -> NSMenu? {
      guard isEnabled, let source, let refresh = source.refreshPins else { return nil }
      let menu = NSMenu.sidebarMenu()
      if let fail = source.help {
        menu.addItem(withTitle: fail, action: nil, keyEquivalent: "").isEnabled = false
      }
      menu.sidebarAction(SidebarGadgets.refreshTitle, symbol: "arrow.clockwise", perform: refresh)
      return menu
    }
    private func deleteGrid(_ id: String) -> Bool {
      guard isEnabled, let source, source.label.identifier == id, let del = source.deleteGrid else {
        return false
      }
      del()
      return true
    }
    override var acceptsFirstResponder: Bool {
      source?.toggle != nil && super.acceptsFirstResponder
    }
    override var intrinsicContentSize: NSSize {
      let tall = max(Theme.Control.sidebarRow, name.intrinsicContentSize.height + 4)
      return .init(width: NSView.noIntrinsicMetric, height: tall)
    }
    override func layout() {
      super.layout()
      var area = bounds.insetBy(dx: Space.medium, dy: 0)
      let (indent, rtl) = (source?.item.indent ?? 0, style?.env.rtl == true)
      if !rtl { area.origin.x += indent }
      area.size.width -= indent
      guard !area.isEmpty else {
        (glyph.frame, name.frame, count.frame) = (.zero, .zero, .zero)
        return
      }
      let iconW = min(ceil(symbolSize * 1.4), area.width)
      let statusW = Theme.Control.icon + 2 * Space.extraSmall
      let gap = Space.small
      let rawBadge = max(statusW, ceil(count.intrinsicContentSize.width) + Space.extraSmall)
      let badgeW = count.value.isEmpty ? 0 : min(area.width / 2, area.width - iconW, rawBadge)
      name.align(rtl ? .right : .left)
      let over = min(Space.extraSmall, max(0, badgeW - statusW) / 2)
      let nameW = max(0, area.width - iconW - gap - badgeW - (badgeW > 0 ? gap : 0))
      glyph.frame = area.hSlot(0, iconW, min(iconW, area.height), rtl: rtl)
      let nameH = min(name.intrinsicContentSize.height, area.height)
      name.frame = area.hSlot(min(iconW + gap, area.width), nameW, nameH, rtl: rtl)
      let countH = min(count.intrinsicContentSize.height, area.height)
      count.frame = area.hSlot(area.width - badgeW + over, badgeW, countH, rtl: rtl)
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      installHoverTracking(&tracking)
    }
    override func mouseEntered(with event: NSEvent) { (hovered, needsDisplay) = (true, true) }
    override func mouseExited(with event: NSEvent) { (hovered, needsDisplay) = (false, true) }
    override var focusRingMaskBounds: NSRect {
      let rect = bounds.insetBy(dx: Space.medium, dy: 1)
      return rect.isEmpty ? .zero : rect
    }
    override func drawFocusRingMask() {
      if !focusRingMaskBounds.isEmpty {
        let rad = Theme.Radius.small
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: rad, yRadius: rad).fill()
      }
    }
    override func draw(_ dirtyRect: NSRect) {
      guard let style, !focusRingMaskBounds.isEmpty else { return }
      style.highlight.draw(in: focusRingMaskBounds, showHover: hovered || isHighlighted)
      if !count.value.isEmpty {
        let cap = count.frame.insetBy(dx: 0, dy: -Space.tiny)
        badgeFill.setFill()
        NSBezierPath(roundedRect: cap, xRadius: cap.height / 2, yRadius: cap.height / 2).fill()
      }
    }
    private func updateAppearance(
      for source: SidebarNavigationSource, style: Style, in env: NativeViewContext
    ) {
      let fonts = style.fonts
      let semi = style.env.bold || (source.toggle != nil && source.selected)
      let weight: NSFont.Weight =
        semi ? .semibold : (source.item == .newSession ? .medium : .regular)
      let font = NSFont.systemFont(ofSize: fonts.body, weight: weight)
      if name.font != font {
        name.font = font
        invalidateIntrinsicContentSize()
      }
      if symbol != source.label.symbol || symbolSize != fonts.body || symbolWeight != weight {
        (symbol, symbolSize, symbolWeight) = (source.label.symbol, fonts.body, weight)
        let cfg = NSImage.SymbolConfiguration(pointSize: fonts.body, weight: weight)
        glyph.image = NativeImage.sym(source.label.symbol)?.withSymbolConfiguration(cfg)
      }
      (name.value, isEnabled) = (source.label.title, env.isEnabled)
      let ink = isEnabled ? NSColor.labelColor : .disabledControlTextColor
      (name.textColor, glyph.contentTintColor) = (ink, ink)
      count.font = .monospacedDigitSystemFont(ofSize: fonts.badge, weight: .semibold)
      switch source.item {
      case .inbox, .filter(.running):
        let base = env.tint(source.item == .inbox ? Theme.unread : Theme.success)
        let minC = ThemeContrast.textMinimum(increased: style.contrast.increased)
        let badge = ThemeContrast.attention(SRGB(base), key: style.contrast, minimum: minC)
        let col = badge.color.color
        (count.textColor, badgeFill) = (col, col.withAlphaComponent(badge.capsuleOpacity))
      case .filter(.needsResponse):
        count.textColor = env.tint(Theme.attention)
        badgeFill = env.tint(.attentionFill)
      default: (count.textColor, badgeFill) = (.secondaryLabelColor, .clear)
      }
    }
  }
  final class MacSidebarNavigationCell: MacSidebarCell {
    struct Fonts: Equatable {
      var body = NSFont.preferredFont(forTextStyle: .body).pointSize
      var badge = NSFont.preferredFont(forTextStyle: .caption1).pointSize
    }
    private let observation = SidebarCellObservation()
    let button = MacSidebarNavigationButton()
    private var source: SidebarNavigationSource?
    override func setup() { addSubview(button) }
    override var intrinsicContentSize: NSSize { button.intrinsicContentSize }
    override func layout() {
      super.layout()
      if button.frame != bounds { button.frame = bounds }
    }
    func show(
      _ source: SidebarNavigationSource, env: NativeViewContext, fonts: Fonts,
      select: @escaping @MainActor () -> Void
    ) {
      let (reused, prevH) = (self.source?.item != source.item, button.intrinsicContentSize.height)
      self.source = source
      button.show(source, env: env, fonts: fonts, press: source.toggle ?? select)
      if prevH != button.intrinsicContentSize.height { invalidateIntrinsicContentSize() }
      if reused || source.liveBadge == nil { button.showBadge(source.snapshotBadge) }
      if let live = source.liveBadge {
        observation.observe(live) { [weak button] in button?.showBadge($0) }
      } else {
        observation.cancel()
      }
    }
    override func viewWillDraw() {
      observation.startIfNeeded()
      super.viewWillDraw()
    }
    override func prepareForReuse() {
      super.prepareForReuse()
      observation.cancel()
      source = nil
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
      source?.toggle != nil && super.hitTest(point) != nil ? button : nil
    }
  }
#endif
