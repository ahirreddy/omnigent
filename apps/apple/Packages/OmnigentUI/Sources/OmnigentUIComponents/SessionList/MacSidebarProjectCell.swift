#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform

  final class MacSidebarProjectCell: NSTableCellView {
    private static let newLabel = "New session in project"
    private let name = NativeLabel("", lines: 1)
    private let folderIcon = NativeIcon(symbol: "folder")
    private var emojiIcon: NSTextField?
    private var mutedIcon: NativeIcon?
    private(set) var activity: SidebarActivityView?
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
      configureAccessibility(role: .group, isElement: true)
      name.configureAccessibility(isElement: false)
      addSubview(name)
      addSubview(folderIcon)
      configure(disclosure, symbol: "chevron.forward", action: #selector(toggle))
      disclosure.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    private func show(
      _ source: SidebarProjectSource, environment: NativeViewContext,
      fontSize: CGFloat, openBoard: @escaping () -> Void
    ) {
      let previous = self.source
      pendingActions = nil
      (binding, self.source, self.environment) = (nil, source, environment)
      self.openBoard = openBoard
      if source.project.id != previous?.project.id {
        observation.end(previous?.project.id, in: self)
        (marker, targeted) = (nil, false)
      }
      if previous?.project.isPlaceholder != source.project.isPlaceholder {
        if source.project.isPlaceholder { unregisterDraggedTypes() } else {
          registerForDraggedTypes([.string])
        }
      }
      if name.value != source.project.name {
        (name.value, name.toolTip) = (source.project.name, source.project.name)
      }
      let font = NSFont.systemFont(
        ofSize: fontSize, weight: environment.legibilityWeight == .bold ? .semibold : .regular)
      if font != name.font {
        name.font = font
        invalidateIntrinsicContentSize()
      }
      showIcons(source.project, font: font)
      if previous?.expanded != source.expanded {
        let label = source.expanded ? "Collapse project" : "Expand project"
        (disclosure.image, disclosure.toolTip) = (
          NSImage(
            systemSymbolName: source.expanded ? "chevron.down" : "chevron.forward",
            accessibilityDescription: nil), label
        )
        disclosure.configureAccessibility(
          label: label, value: source.expanded ? "Expanded" : "Collapsed")
      }
      if previous?.project.id != source.project.id || previous?.project.name != source.project.name
      {
        disclosure.identify("sidebar-project-toggle-\(source.project.id)")
        create?.setAccessibilityLabel("New session in \(source.project.name)")
        configureAccessibility(
          id: "sidebar-project-\(source.project.id)", label: source.project.name)
      }
      for button in [disclosure, create, actions].compactMap({ $0 }) {
        button.isEnabled = environment.isEnabled
      }
      setAccessibilityEnabled(environment.isEnabled)
      setAccessibilitySelected(source.opensBoard && source.pages.isBoardShown)
      setAccessibilityCustomActions(canCreate ? [newAction] : nil)
      refreshAccessories()
      if unsafe window != nil {
        observeMarker()
        pager.update(source)
      }
    }

    private func showIcons(_ project: SessionProject, font: NSFont) {
      (folderIcon.isHidden, folderIcon.contentTintColor) = (
        project.icon != nil, ThemeColor.controlTint.resolve(in: environment)
      )
      if let icon = project.icon {
        let label = emojiIcon ?? NSTextField(labelWithString: "")
        if emojiIcon == nil {
          (emojiIcon, label.alignment) = (label, .center)
          label.configureAccessibility(isElement: false)
          addSubview(label)
        }
        if label.font != font { label.font = font }
        if label.stringValue != icon { label.stringValue = icon }
      }
      emojiIcon?.isHidden = project.icon == nil
      if project.isMuted, mutedIcon == nil {
        let image = NativeIcon(symbol: "bell.slash", tintColor: .secondaryLabelColor)
        addSubview(image)
        mutedIcon = image
      }
      mutedIcon?.isHidden = !project.isMuted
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

    private func observeMarker() {
      observation.show(source?.marker, projectID: source?.project.id, in: self) { [weak self] in
        guard let self, marker != $0 else { return }
        marker = $0
        refreshAccessories()
      }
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
      if let source = actionSource, canCreate {
        source.menu.actions.newSessionInProject?(source.project)
      }
    }
    @objc private func toggle() { actionSource?.toggle() }

    override func accessibilityPerformPress() -> Bool {
      guard let source, environment.isEnabled else { return false }
      if source.opensBoard { openBoard() } else { toggle() }
      return true
    }

    override func menu(for event: NSEvent) -> NSMenu? { projectMenu() }
    private func projectMenu() -> NSMenu? {
      actionSource.flatMap { $0.project.isPlaceholder ? nil : $0.menu.nativeMenu(in: environment) }
    }
    @objc private func showMenu() {
      if let actions {
        projectMenu()?.popUp(positioning: nil, at: NSPoint(x: 0, y: actions.bounds.maxY), in: actions)
      }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      installHoverTracking(&tracking)
    }
    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ active: Bool) {
      guard hovered != active else { return }
      hovered = active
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
      let operation = sender.sidebarDropOperation
      (targeted, needsDisplay) = (!operation.isEmpty, true)
      return operation
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
      (targeted, needsDisplay) = (false, true)
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      (targeted, needsDisplay) = (false, true)
      return dragItem(sender).flatMap { actionSource?.drop($0) } == true
    }

    static func reusing(in table: NSTableView) -> MacSidebarProjectCell {
      let cell: MacSidebarProjectCell = table.reuseCell("sidebar-project-folder")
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
      source?.project.isPlaceholder == false ? sender.sidebarDragItem : nil
    }

    private func configure(_ button: NSButton, symbol: String, action: Selector) {
      button.configureSidebarIcon(symbol: symbol, target: self, action: action)
      button.setAccessibilityElement(true)
      button.isEnabled = environment.isEnabled
      addSubview(button)
    }

    private func prepareHoverButtons(_ project: SessionProject) {
      if canCreate, create == nil {
        let button = NSButton()
        configure(button, symbol: "plus.bubble", action: #selector(newSession))
        button.configureAccessibility(
          id: "project-new-session", label: "New session in \(project.name)")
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

    private func placeControls() {
      let (inset, rtl, mark) = (
        SidebarBoxMetrics.contentInset, environment.layoutDirection == .rightToLeft,
        SessionFamilyMetrics.markWidth
      )
      name.align(rtl ? .right : .left)
      func slot(_ leading: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        bounds.horizontalSlot(leading, width: width, height: height, rtl: rtl)
      }
      let iconLeading = inset + SessionFamilyMetrics.lead
      let leading = iconLeading + mark + Theme.Spacing.small
      (disclosure.frame, folderIcon.frame) = (
        slot(inset, SessionFamilyMetrics.gutter, bounds.height), slot(iconLeading, mark, mark)
      )
      if let emoji = emojiIcon, !emoji.isHidden {
        let size = emoji.intrinsicContentSize
        emoji.frame = emoji.frame(
          forAlignmentRect: slot(
            iconLeading + mark / 2 - ceil(size.width) / 2, ceil(size.width), ceil(size.height)))
      }
      var trailing = bounds.width - inset
      for view in ([actions, create, activity] as [NSView?]).compactMap({ $0 }) where !view.isHidden
      {
        let size =
          view === activity
          ? (activity?.idealSize ?? .zero)
          : CGSize(width: mark, height: max(mark, Theme.Control.sidebarRow))
        trailing -= size.width
        view.frame = slot(trailing, size.width, size.height)
        trailing -= Theme.Spacing.tiny
      }
      let muteWidth = mutedIcon?.isHidden != false ? 0 : mark + Theme.Spacing.small
      let width = max(0, trailing - leading - muteWidth)
      name.frame = name.frame(
        forAlignmentRect: slot(leading, width, ceil(name.intrinsicContentSize.height)))
      if let muted = mutedIcon, !muted.isHidden {
        muted.frame = slot(
          leading + min(ceil(name.intrinsicContentSize.width) + 4, width) + Theme.Spacing.small,
          mark, mark)
      }
    }

    private func refreshAccessories() {
      guard let source else { return }
      let showActions = hovered && !source.project.isPlaceholder
      if showActions { prepareHoverButtons(source.project) }
      create?.isHidden = !showActions || !canCreate
      actions?.isHidden = !showActions
      setAccessibleElements(
        [create, actions, disclosure].compactMap { $0 }.filter { !$0.isHidden })
      activity?.isHidden = marker == nil || showActions
      if let marker, !showActions {
        let view = activity ?? SidebarActivityView()
        if activity == nil {
          activity = view
          addSubview(view)
        }
        view.show(marker, in: environment, help: marker.defaultHelp)
      }
      setAccessibilityValue(
        [source.project.isMuted ? "Muted project" : nil, marker?.accessibilityText]
          .compactMap { $0 }.joined(separator: ", "))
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
      let entry = entries[projectID] ?? {
        let created = Entry()
        entries[projectID] = created
        return created
      }()
      if entry.cell !== cell {
        entry.activity.detach()
        entry.cell = cell
      }
      entry.activity.show(hidden, apply: apply)
    }

    func startIfNeeded(_ projectID: String?, in cell: NSView) {
      if let projectID, let entry = entries[projectID], entry.cell === cell {
        entry.activity.startIfNeeded()
      }
    }

    func end(_ projectID: String?, in cell: NSView) {
      guard let projectID, let entry = entries[projectID], entry.cell === cell else { return }
      entry.activity.detach()
      entry.cell = nil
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

  extension SidebarProjectSource {
    func drawBackground(
      in bounds: CGRect, environment: NativeViewContext, hovered: Bool, targeted: Bool
    ) {
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      box.draw(in: bounds, context: context)
      let (inset, top) = (
        SidebarBoxMetrics.rowInset, SidebarBoxMetrics.gap + SidebarBoxMetrics.padding
      )
      let rect = CGRect(
        x: inset, y: top, width: max(0, bounds.width - 2 * inset),
        height: max(0, bounds.height - top - (box.closes ? top : 1)))
      let shape = NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      let selected = opensBoard && pages.isBoardShown
      if selected {
        (environment.appearsActive ? Theme.selection : ThemeColor.primary.opacity(0.08))
          .resolve(in: environment).setFill()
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

  final class MacSidebarNavigationButton: NSButton {
    private let glyph = NSImageView()
    private let name = NativeLabel("", lines: 1)
    private let count = NativeLabel("", lines: 1)
    private var source: SidebarNavigationSource?
    private struct Style: Equatable {
      let item: SidebarNavigationItem
      let selected: Bool
      let fonts: MacSidebarNavigationCell.Fonts
      let canDeleteGrid: Bool
      let bold: Bool
      let enabled: Bool
      let direction: InterfaceDirection
      let selection: NativeColor
      let hover: NativeColor
      let outline: NativeColor?
      let contrast: ThemeContrast.Key
    }
    private var style: Style?
    private var badgeFill: NSColor = .clear
    private var press: @MainActor () -> Void = {}
    private var tracking: NSTrackingArea?
    private var hovered = false
    private var symbol: String?
    private var symbolSize: CGFloat = 0
    private var symbolWeight = NSFont.Weight.regular
    @objc var drawnText: String { name.value + "\t" + count.value }

    override init(frame: NSRect) {
      super.init(frame: frame)
      (title, isBordered, focusRingType, target, action, glyph.imageScaling) = (
        "", false, .exterior, self, #selector(activate), .scaleProportionallyDown
      )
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
      _ source: SidebarNavigationSource, environment: NativeViewContext,
      fonts: MacSidebarNavigationCell.Fonts, press: @escaping @MainActor () -> Void
    ) {
      self.press = press
      (self.source, toolTip) = (source, source.help)
      let selection = environment.appearsActive ? Theme.selection : ThemeColor.primary.opacity(0.08)
      let contrast = ThemeContrast.Key(
        palette: environment.omnigentTheme.palette(for: environment.colorScheme),
        dark: environment.colorScheme == .dark,
        increased: environment.colorSchemeContrast == .increased)
      let style = Style(
        item: source.item, selected: source.selected, fonts: fonts,
        canDeleteGrid: source.deleteGrid != nil, bold: environment.legibilityWeight == .bold,
        enabled: environment.isEnabled, direction: environment.layoutDirection,
        selection: selection.resolve(in: environment),
        hover: ThemeColor.hover.resolve(in: environment),
        outline: environment.colorSchemeContrast == .increased
          ? ThemeColor.border.resolve(in: environment) : nil,
        contrast: contrast)
      setAccessibilityHelp(source.hint)
      guard self.style != style else { return }
      self.style = style
      updateAppearance(for: source, style: style, in: environment)
      configureAccessibility(
        id: source.label.identifier, label: source.label.title, selected: source.selected)
      setAccessibilityCustomActions(
        style.canDeleteGrid
          ? [
            NSAccessibilityCustomAction(name: SidebarGrid.deleteTitle) { [weak self] in
              self?.deleteGrid(source.label.identifier) == true
            }
          ] : [])
      (needsLayout, needsDisplay) = (true, true)
    }

    func showBadge(_ text: String?) {
      let value = text ?? ""
      guard count.value != value else { return }
      (count.value, needsLayout, needsDisplay) = (value, true, true)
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
      if let failure = source.help {
        menu.addItem(withTitle: failure, action: nil, keyEquivalent: "").isEnabled = false
      }
      menu.sidebarAction(
        SidebarGadgets.refreshTitle, symbol: "arrow.clockwise", enabled: true, perform: refresh)
      return menu
    }

    private func deleteGrid(_ identifier: String) -> Bool {
      guard isEnabled, let source, source.label.identifier == identifier,
        let delete = source.deleteGrid
      else { return false }
      delete()
      return true
    }

    override var acceptsFirstResponder: Bool {
      source?.toggle != nil && super.acceptsFirstResponder
    }
    override var intrinsicContentSize: NSSize {
      NSSize(
        width: NSView.noIntrinsicMetric,
        height: max(Theme.Control.sidebarRow, name.intrinsicContentSize.height + 4))
    }

    override func layout() {
      super.layout()
      var content = bounds.insetBy(dx: Theme.Spacing.medium, dy: 0)
      let indent = source?.item.indent ?? 0
      if style?.direction != .rightToLeft { content.origin.x += indent }
      content.size.width -= indent
      guard !content.isEmpty else {
        (glyph.frame, name.frame, count.frame) = (.zero, .zero, .zero)
        return
      }
      let (iconWidth, statusWidth, spacing, reverse) = (
        min(ceil(symbolSize * 1.4), content.width),
        Theme.Control.icon + 2 * Theme.Spacing.extraSmall, Theme.Spacing.small,
        style?.direction == .rightToLeft
      )
      let badgeWidth =
        count.value.isEmpty
        ? 0
        : min(
          content.width / 2, content.width - iconWidth,
          max(statusWidth, ceil(count.intrinsicContentSize.width) + Theme.Spacing.extraSmall))
      func rect(_ leading: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
        content.horizontalSlot(
          leading, width: width, height: min(height, content.height), rtl: reverse)
      }
      name.align(reverse ? .right : .left)
      let overhang = min(Theme.Spacing.extraSmall, max(0, badgeWidth - statusWidth) / 2)
      (glyph.frame, name.frame, count.frame) = (
        rect(0, iconWidth, iconWidth),
        rect(
          min(iconWidth + spacing, content.width),
          max(0, content.width - iconWidth - spacing - badgeWidth - (badgeWidth > 0 ? spacing : 0)),
          name.intrinsicContentSize.height),
        rect(content.width - badgeWidth + overhang, badgeWidth, count.intrinsicContentSize.height)
      )
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      installHoverTracking(&tracking)
    }
    override func mouseEntered(with event: NSEvent) { (hovered, needsDisplay) = (true, true) }
    override func mouseExited(with event: NSEvent) { (hovered, needsDisplay) = (false, true) }

    override var focusRingMaskBounds: NSRect {
      let rect = bounds.insetBy(dx: Theme.Spacing.medium, dy: 1)
      return rect.isEmpty ? .zero : rect
    }

    override func drawFocusRingMask() {
      if !focusRingMaskBounds.isEmpty {
        NSBezierPath(
          roundedRect: focusRingMaskBounds, xRadius: Theme.Radius.small,
          yRadius: Theme.Radius.small
        ).fill()
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let source, let style, !focusRingMaskBounds.isEmpty else { return }
      let fill = NSBezierPath(
        roundedRect: focusRingMaskBounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      if source.selected {
        style.selection.setFill()
        fill.fill()
      }
      if hovered || isHighlighted {
        style.hover.setFill()
        fill.fill()
      }
      if source.selected, let outline = style.outline {
        outline.setStroke()
        fill.stroke()
      }
      if !count.value.isEmpty {
        let capsule = count.frame.insetBy(dx: 0, dy: -Theme.Spacing.tiny)
        badgeFill.setFill()
        NSBezierPath(
          roundedRect: capsule, xRadius: capsule.height / 2, yRadius: capsule.height / 2
        ).fill()
      }
    }

    private func updateAppearance(
      for source: SidebarNavigationSource, style: Style, in environment: NativeViewContext
    ) {
      let fonts = style.fonts
      let weight: NSFont.Weight =
        environment.legibilityWeight == .bold || (source.toggle != nil && source.selected)
        ? .semibold : (source.item == .newSession ? .medium : .regular)
      let font = NSFont.systemFont(ofSize: fonts.body, weight: weight)
      if name.font != font {
        name.font = font
        invalidateIntrinsicContentSize()
      }
      if symbol != source.label.symbol || symbolSize != fonts.body || symbolWeight != weight {
        (symbol, symbolSize, symbolWeight) = (source.label.symbol, fonts.body, weight)
        glyph.image = NSImage(systemSymbolName: source.label.symbol, accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: fonts.body, weight: weight))
      }
      (name.value, isEnabled) = (source.label.title, environment.isEnabled)
      let ink = isEnabled ? NSColor.labelColor : .disabledControlTextColor
      (name.textColor, glyph.contentTintColor, count.font) = (
        ink, ink, .monospacedDigitSystemFont(ofSize: fonts.badge, weight: .semibold)
      )
      switch source.item {
      case .inbox, .filter(.running):
        let badge = ThemeContrast.attention(
          SRGB((source.item == .inbox ? Theme.unread : Theme.success).resolve(in: environment)),
          key: style.contrast, minimum: ThemeContrast.textMinimum(increased: style.contrast.increased)
        )
        (count.textColor, badgeFill) = (
          badge.color.color, badge.color.color.withAlphaComponent(badge.capsuleOpacity)
        )
      case .filter(.needsResponse):
        (count.textColor, badgeFill) = (
          Theme.attention.resolve(in: environment), ThemeColor.attentionFill.resolve(in: environment)
        )
      default: (count.textColor, badgeFill) = (.secondaryLabelColor, .clear)
      }
    }
  }

  final class MacSidebarNavigationCell: NSTableCellView {
    struct Fonts: Equatable {
      var body = NSFont.preferredFont(forTextStyle: .body).pointSize
      var badge = NSFont.preferredFont(forTextStyle: .caption1).pointSize
    }
    private let observation = SidebarCellObservation()
    let button = MacSidebarNavigationButton()
    private var source: SidebarNavigationSource?

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(button)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { button.intrinsicContentSize }
    override func layout() {
      super.layout()
      if button.frame != bounds { button.frame = bounds }
    }

    func show(
      _ source: SidebarNavigationSource, environment: NativeViewContext, fonts: Fonts,
      select: @escaping @MainActor () -> Void
    ) {
      let (reused, previousHeight) = (
        self.source?.item != source.item, button.intrinsicContentSize.height
      )
      self.source = source
      button.show(source, environment: environment, fonts: fonts, press: source.toggle ?? select)
      if previousHeight != button.intrinsicContentSize.height { invalidateIntrinsicContentSize() }
      if reused || source.liveBadge == nil { button.showBadge(source.snapshotBadge) }
      if let liveBadge = source.liveBadge {
        observation.observe(liveBadge) { [weak button] value in button?.showBadge(value) }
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
