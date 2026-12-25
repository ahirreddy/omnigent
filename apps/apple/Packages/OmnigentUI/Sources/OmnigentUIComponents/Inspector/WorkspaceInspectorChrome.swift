import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  extension NativeButtonBase {
    func setImageOnly() { imagePosition = .imageOnly }
    func setCancelKey() { keyEquivalent = "\u{1b}" }
  }
#else
  import UIKit
  extension NativeButtonBase {
    func setImageOnly() {}
    func setCancelKey() {}
  }
#endif
final class WorkspaceInspectorHeader: NativeLayoutView {
  static let controlSize: CGFloat = platformValue(mac: 24, ios: 36)
  private let tabs = InspectorTabBar(frame: .zero)
  private let commands = InspectorCommandBar(frame: .zero)
  private var documents: InspectorDocumentStrip?
  private let title = NativeLabel(font: Theme.Typography.label, lines: 1)
  private let (divider, separator) = (NativeRule(.horizontal), NativeRule(.vertical))
  private var rightToLeft = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(
      id: "inspector-tabs", label: String(localized: "Workspace tabs"), role: .group,
      isElement: true)
    (title.isHeading, title.isHidden) = (true, true)
    addSubviews([tabs, commands, title, divider, separator])
  }
  func show(_ model: InspectorHeader, environment: NativeViewContext) {
    rightToLeft = environment.isRightToLeft
    tabs.update(model, environment: environment)
    commands.show(model, environment: environment)
    if let next = model.documents, !next.tabs.isEmpty {
      let strip = documents ?? InspectorDocumentStrip(frame: .zero)
      if documents == nil {
        insert(strip, below: commands)
        documents = strip
      }
      strip.show(next, environment: environment)
    } else {
      documents?.removeFromSuperview()
      documents = nil
    }
    title.value = model.heading ?? ""
    title.isHidden = platformValue(mac: true, ios: model.heading == nil)
    let files = model.documents
    configureAccessibility(
      value: model.heading ?? files?.tabs.first { $0.id == files?.selected }?.title)
    invalidateMeasurement()
  }
  #if os(macOS)
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(
        width: limit.width ?? bounds.width, height: Self.controlSize + 2 * Theme.Spacing.medium + 1)
    }
    override func arrange(in rect: CGRect) {
      let (inset, gap) = (Theme.Spacing.small, Theme.Spacing.extraSmall)
      let width = max(0, rect.width - 2 * inset)
      let commandW = commands.preferredSize(in: .init()).width
      let sepW: CGFloat = documents != nil || commands.hasOpenButton ? 2 * inset + 1 : 0
      let fileSpace = documents.map { $0.minimumLabelWidth + gap } ?? 0
      let tabW =
        documents != nil && rect.width < 400
        ? 0 : tabs.width(fitting: width - commandW - sepW - fileSpace)
      let (middle, center) = (tabW > 0 ? tabW + sepW : 0, floor((rect.height - 1) / 2))
      func put(
        _ view: NativeView?, _ left: CGFloat, _ span: CGFloat, height: CGFloat = Self.controlSize
      ) {
        view?.placeDirected(
          CGRect(x: left, y: center - height / 2, width: span, height: height),
          in: width, inset: inset, rtl: rightToLeft)
      }
      if tabW == 0, !tabs.isHidden, tabs.containsFocusedResponder { commands.focusPicker() }
      (tabs.isHidden, separator.isHidden) = (tabW == 0, tabW == 0 || sepW == 0)
      put(tabs, 0, tabW)
      put(separator, tabW + inset, 1, height: 14)
      let actionStart = documents == nil ? middle : max(0, width - commandW)
      put(documents, middle, max(0, actionStart - middle - gap))
      put(commands, actionStart, max(0, width - actionStart))
      divider.place(x: 0, y: rect.maxY - 1, width: rect.width, height: 1)
    }
  #else
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = limit.width ?? bounds.width
      let rowH = Self.controlSize + 2 * Theme.Spacing.small
      let titleH: CGFloat =
        title.isHidden
        ? 0 : title.height(for: max(1, width - 2 * Theme.Spacing.large)) + Theme.Spacing.small
      return CGSize(width: width, height: rowH + (documents == nil ? 0 : 48) + titleH + 1)
    }
    override func arrange(in rect: CGRect) {
      let (inset, gap) = (Theme.Spacing.small, Theme.Spacing.extraSmall)
      let width = max(0, rect.width - 2 * inset)
      (separator.isHidden, tabs.isHidden) = (true, false)
      let rowH = Self.controlSize + 2 * inset
      let actions = min(width, commands.preferredSize(in: .init()).width)
      let tabW = tabs.width(fitting: max(0, width - actions - gap))
      let controlY = floor((rowH - Self.controlSize) / 2)
      tabs.placeDirected(
        CGRect(x: 0, y: controlY, width: tabW, height: Self.controlSize),
        in: width, inset: inset, rtl: rightToLeft)
      commands.placeDirected(
        CGRect(x: width - actions, y: controlY, width: actions, height: Self.controlSize),
        in: width, inset: inset, rtl: rightToLeft)
      var top = rowH
      if let documents {
        documents.place(x: 0, y: top, width: rect.width, height: 40)
        top += 48
      }
      if !title.isHidden {
        let margin = Theme.Spacing.large
        let titleW = max(0, rect.width - 2 * margin)
        title.place(x: margin, y: top, width: titleW, height: title.height(for: titleW))
      }
      divider.place(x: 0, y: rect.maxY - 1, width: rect.width, height: 1)
    }
  #endif
}
private final class InspectorTabBar: NativeLayoutView {
  private static let side = WorkspaceInspectorHeader.controlSize
  private static let compactSide: CGFloat = platformValue(mac: 22, ios: 32)
  private var tabs: [InspectorTab] = []
  private var buttons: [InspectorTab: InspectorTabButton] = [:]
  private var selection: InspectorTab?
  private var select: ((InspectorTab) -> Void)?
  private var rightToLeft = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(
      label: "Right panel tab", help: "Switches the right panel", role: .group, isElement: true)
  }
  var preferredWidth: CGFloat {
    max(0, CGFloat(tabs.count) * (Self.side + Theme.Spacing.extraSmall) - Theme.Spacing.extraSmall)
  }
  private func capacity(_ width: CGFloat) -> Int {
    let gap = Theme.Spacing.tiny
    return min(tabs.count, Int((max(0, width) + gap) / (Self.compactSide + gap)))
  }
  func width(fitting available: CGFloat) -> CGFloat {
    if available >= preferredWidth { return preferredWidth }
    let gap = Theme.Spacing.tiny
    return max(0, CGFloat(capacity(available)) * (Self.compactSide + gap) - gap)
  }
  func update(_ model: InspectorHeader, environment: NativeViewContext) {
    select = model.select
    let changedTabs = tabs != model.panels
    let restoreFocus = changedTabs && replaceTabs(model.panels)
    if changedTabs || selection != model.selection || rightToLeft != environment.isRightToLeft {
      (rightToLeft, selection) = (environment.isRightToLeft, model.selection)
      requestLayout()
    }
    let primary = ThemeColor.primary.resolve(in: environment)
    let secondary = ThemeColor.mutedText.resolve(in: environment)
    let fill = primary.applyingOpacity(environment.colorSchemeContrast == .increased ? 0.22 : 0.11)
    for tab in tabs {
      guard let button = buttons[tab] else { continue }
      button.isEnabled = environment.isEnabled
      button.show(
        title: model.label(tab), selected: model.selection == tab,
        primary: primary, secondary: secondary, fill: fill)
    }
    if restoreFocus, let tab = model.selection ?? tabs.first { buttons[tab]?.focusKeyboard() }
  }
  private func replaceTabs(_ next: [InspectorTab]) -> Bool {
    var restoreFocus = false
    for old in tabs where !next.contains(old) {
      if let button = buttons.removeValue(forKey: old) {
        if button.containsFocusedResponder { restoreFocus = true }
        button.removeFromSuperview()
      }
    }
    tabs = next
    for tab in next where buttons[tab] == nil {
      let button = InspectorTabButton(tab: tab) { [weak self] in self?.select?(tab) }
      buttons[tab] = button
      addSubview(button)
    }
    return restoreFocus
  }
  override func arrange(in rect: CGRect) {
    let compact = rect.width < preferredWidth
    let side = compact ? Self.compactSide : Self.side
    let gap = compact ? Theme.Spacing.tiny : Theme.Spacing.extraSmall
    var visible = Array(tabs.prefix(capacity(rect.width)))
    if let selection, !visible.isEmpty, !visible.contains(selection) {
      visible[visible.count - 1] = selection
    }
    for (tab, button) in buttons {
      guard let index = visible.firstIndex(of: tab) else {
        if button.containsFocusedResponder, let selection, let replacement = buttons[selection] {
          replacement.isHidden = false
          replacement.focusKeyboard()
        }
        button.isHidden = true
        continue
      }
      button.isHidden = false
      button.placeDirected(
        CGRect(
          x: CGFloat(index) * (side + gap), y: floor((rect.height - side) / 2), width: side,
          height: side), in: rect.width, rtl: rightToLeft)
    }
    setAccessibleElements(visible.compactMap { buttons[$0] })
  }
}
private final class InspectorTabButton: InteractiveRowButton {
  private let symbol: String
  private var (primary, secondary, fill) = (
    NativeColor.primaryLabel, NativeColor.secondaryLabel, NativeColor.clear
  )
  private var isCurrent = false
  private var lastTitle: String?
  init(tab: InspectorTab, onPress: @escaping @MainActor () -> Void) {
    symbol = tab.systemImage
    super.init(frame: .zero)
    self.onPress = onPress
    setImageOnly()
    setAccessibleElements([])
    identify("inspector-tab-\(tab.rawValue)")
  }
  func show(
    title: String, selected: Bool, primary: NativeColor, secondary: NativeColor, fill: NativeColor
  ) {
    if lastTitle != title {
      lastTitle = title
      setToolTip(title)
      configureAccessibility(label: title)
    }
    guard
      isCurrent != selected || self.primary != primary || self.secondary != secondary
        || self.fill != fill
    else { return }
    (isCurrent, self.primary, self.secondary, self.fill) = (selected, primary, secondary, fill)
    configureAccessibility(selected: selected)
    updateFace()
  }
  override func updateHighlight() { updateFace() }
  private func updateFace() {
    let tint = isCurrent || isHovered ? primary : secondary
    setButtonImage(NativeImage.symbol(symbol, pointSize: 13, weight: .regular, tint: tint))
    setButtonTint(tint)
    let background: NativeColor? = isCurrent ? fill : (isHovered ? fill.applyingOpacity(0.55) : nil)
    setSurface(background: background, cornerRadius: 6)
  }
  #if os(macOS)
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
  #endif
}
private final class InspectorCommandBar: NativeLayoutView {
  private static let side = WorkspaceInspectorHeader.controlSize
  private var (open, picker): (NativeMenuButton?, NativeMenuButton?) = (nil, nil)
  private var (zoom, closeSheet): (NativeButton?, NativeButton?) = (nil, nil)
  private var rightToLeft = false
  var hasOpenButton: Bool { open != nil }
  func focusPicker() { picker?.focusKeyboard() }
  private var controls: [NativeView] { [open, picker, zoom, closeSheet].compactMap(\.self) }
  private func slot<View: NativeView>(_ target: inout View?, when present: Bool, make: () -> View)
    -> View?
  {
    guard present else {
      target?.removeFromSuperview()
      target = nil
      return nil
    }
    let view = target ?? make()
    if target == nil {
      addSubview(view)
      target = view
    }
    return view
  }
  func show(_ model: InspectorHeader, environment: NativeViewContext) {
    let (priorCount, newDirection) = (controls.count, environment.layoutDirection == .rightToLeft)
    let tint = ThemeColor.mutedText.resolve(in: environment)
    let (locale, enabled) = (environment.locale, environment.isEnabled)
    if let button = slot(&open, when: !model.sections.isEmpty, make: { NativeMenuButton() }) {
      let label = String(localized: "Open new", locale: locale)
      button.show(label, symbol: "plus", iconOnly: true, help: label)
      button.identify("inspector-open-new", label: label)
      button.isEnabled = enabled
      button.items = { Self.openNewItems(model.openNewSections?() ?? model.sections) }
      button.setButtonTint(tint)
    }
    if let button = slot(
      &picker, when: platformValue(mac: true, ios: model.documents?.tabs.isEmpty == false),
      make: { NativeMenuButton() })
    {
      let label = String(localized: "Select panel", locale: locale)
      button.show(label, symbol: "chevron.down", iconOnly: true, help: label)
      button.identify("inspector-select-panel", label: label)
      button.isEnabled = enabled
      button.items = { Self.pickerItems(for: model, locale: locale) }
      button.setButtonTint(tint)
    }
    let isMax = model.isMaximized
    let zoomTitle = String(localized: isMax ? "Exit full screen" : "Full screen", locale: locale)
    let zoomHelp =
      isMax && model.documents?.selected != nil
      ? String(localized: "Exit full screen (Esc)", locale: locale) : zoomTitle
    let zoomSymbol =
      isMax ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
    if let button = slot(
      &zoom, when: model.maximized != nil,
      make: {
        NativeButton(zoomTitle, symbol: zoomSymbol, id: "inspector-full-screen", iconOnly: true)
      })
    {
      button.configureIcon(
        id: "inspector-full-screen", title: zoomTitle, symbol: zoomSymbol, help: zoomHelp)
      button.isEnabled = enabled
      button.onPress = { model.maximized?.wrappedValue.toggle() }
      button.setButtonTint(tint)
    }
    if let button = slot(
      &closeSheet, when: environment.showsInspectorSheetClose,
      make: {
        NativeButton(
          "Close right sidebar", symbol: "xmark", id: "close-inspector-sheet", iconOnly: true)
      })
    {
      button.configureAccessibility(id: "close-inspector-sheet", label: "Close right sidebar")
      (button.isEnabled, button.onPress) = (enabled, environment.dismiss)
      button.setButtonTint(tint)
    }
    if priorCount != controls.count || newDirection != rightToLeft {
      rightToLeft = newDirection
      invalidateMeasurement()
    }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let count = CGFloat(controls.count)
    return CGSize(
      width: count * Self.side + max(0, count - 1) * Theme.Spacing.extraSmall, height: Self.side)
  }
  override func arrange(in rect: CGRect) {
    let trailing = max(0, rect.width - preferredSize(in: .init()).width)
    for (index, button) in controls.enumerated() {
      let step = CGFloat(index) * (Self.side + Theme.Spacing.extraSmall)
      button.placeDirected(
        CGRect(x: button === open ? 0 : trailing + step, y: 0, width: Self.side, height: Self.side),
        in: rect.width, rtl: rightToLeft)
    }
  }
  private static func openNewItems(_ sections: [InspectorMenuSection]) -> [NativeMenuItem] {
    sections.enumerated().flatMap { sectionIndex, section in
      section.items.enumerated().map { itemIndex, item in
        NativeMenuItem(
          title: item.title, symbol: item.systemImage, isEnabled: item.isEnabled,
          group: section.title, separatorBefore: sectionIndex > 0 && itemIndex == 0,
          perform: item.action)
      }
    }
  }
  private static func pickerItems(for model: InspectorHeader, locale: Locale) -> [NativeMenuItem] {
    let panelsGroup = String(localized: "Panels", locale: locale)
    var items = model.panels.map { panel in
      NativeMenuItem(
        title: model.label(panel), symbol: panel.systemImage, isSelected: model.selection == panel,
        group: panelsGroup
      ) { model.select(panel) }
    }
    guard let documents = model.documents, !documents.tabs.isEmpty else { return items }
    let filesGroup = String(localized: "Open Files", locale: locale)
    items += documents.tabs.enumerated().map { index, tab in
      NativeMenuItem(
        title: tab.detail, isSelected: documents.selected == tab.id, group: filesGroup,
        separatorBefore: index == 0
      ) { documents.select(tab.id) }
    }
    return items
  }
}
private final class InspectorDocumentStrip: NativeLayoutView {
  private let row = NativeStack(.horizontal, spacing: Theme.Spacing.tiny)
  private let scroller: NativeScrollPane
  private var chips: [String: InspectorDocumentChip] = [:]
  private var ids: [String] = []
  private var (documents, pendingReveal): (InspectorDocuments?, String?) = (nil, nil)
  #if os(macOS)
    private let fade = MacTabOverflowFade(width: 16)
    private func setupScroller() {
      scroller.scrollView.hasHorizontalScroller = false
      scroller.scrolled = { [weak self] _ in self?.updateOverflowFade() }
    }
    private func updateOverflowFade() { fade.update(scroller.scrollView) }
  #else
    private func setupScroller() {
      scroller.scrollView.showsHorizontalScrollIndicator = false
      row.insets = .init(horizontal: Theme.Spacing.small, vertical: 0)
    }
    private func updateOverflowFade() {}
  #endif
  override init(frame: CGRect) {
    scroller = NativeScrollPane(content: row, axis: .horizontal)
    super.init(frame: frame)
    configureAccessibility(id: "inspector-open-files", label: "Open files")
    setupScroller()
    addSubview(scroller)
  }
  var minimumLabelWidth: CGFloat {
    (documents?.tabs.count ?? 0) > 1
      ? 2 * InspectorDocumentChip.minimumWidth + Theme.Spacing.tiny
      : InspectorDocumentChip.minimumWidth
  }
  func show(_ next: InspectorDocuments, environment: NativeViewContext) {
    let previous = documents
    documents = next
    let nextIDs = next.tabs.map(\.id)
    if nextIDs != ids {
      let retained = Set(nextIDs)
      chips = chips.filter { retained.contains($0.key) }
      row.setViews(
        nextIDs.map { id in
          let chip = chips[id] ?? InspectorDocumentChip(frame: .zero)
          chips[id] = chip
          return chip
        })
      ids = nextIDs
    }
    for tab in next.tabs { chips[tab.id]?.show(tab, in: next, environment: environment) }
    if nextIDs != previous?.tabs.map(\.id) || previous?.selected != next.selected {
      pendingReveal = next.selected
    }
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    let count = CGFloat(ids.count)
    let limit: CGFloat
    if rect.width > 0, count > 0 {
      let share = floor((rect.width - (count - 1) * Theme.Spacing.tiny) / count)
      limit =
        share < InspectorDocumentChip.minimumWidth
        ? 0 : min(InspectorDocumentChip.maximumWidth, share)
    } else {
      limit = InspectorDocumentChip.maximumWidth
    }
    for id in ids { chips[id]?.widthLimit = limit }
    scroller.place(in: rect)
    if let pendingReveal, let chip = chips[pendingReveal] {
      self.pendingReveal = nil
      scroller.reveal(chip)
    }
    updateOverflowFade()
  }
}
private final class InspectorDocumentChip: NativeLayoutView {
  static let minimumWidth: CGFloat = platformValue(mac: 64, ios: 80)
  static let maximumWidth: CGFloat = platformValue(mac: 320, ios: 180)
  static let chipHeight: CGFloat = platformValue(mac: WorkspaceInspectorHeader.controlSize, ios: 40)
  static let font = NativeFont.systemFont(
    ofSize: platformValue(mac: NativeFont.preferredFont(forTextStyle: .body).pointSize, ios: 14),
    weight: .medium)
  private static let chromeWidth = 2 * Theme.Spacing.small + 22 + Theme.Spacing.extraSmall + 14
  private let name = NativeButton("", role: .standard)
  private let cross = NativeButton("Close", symbol: "xmark", iconOnly: true)
  private var tab: InspectorDocumentTab?
  private var (selected, hovered) = (false, false)
  private var hoverColor = NativeColor.clear
  private var contextMenuItems: [NativeMenuItem] = []
  var widthLimit: CGFloat = InspectorDocumentChip.maximumWidth {
    didSet { if widthLimit != oldValue { invalidateMeasurement() } }
  }
  #if os(macOS)
    private func configureChrome() {
      (name.isBordered, name.font, name.lineBreakMode) = (false, Self.font, .byTruncatingTail)
      (name.alignment, name.imagePosition, cross.isBordered) = (.natural, .imageLeading, false)
      cross.image = NativeImage.symbol("xmark", pointSize: 10, weight: .semibold)
    }
    private func updateCompactImage(compact: Bool, narrow: Bool) {
      let position: NSControl.ImagePosition =
        compact ? .imageOnly : (narrow ? .noImage : .imageLeading)
      if name.imagePosition != position { name.imagePosition = position }
    }
  #else
    private func configureChrome() { name.configuration?.titleLineBreakMode = .byTruncatingMiddle }
    private func updateCompactImage(compact: Bool, narrow: Bool) {}
  #endif
  override init(frame: CGRect) {
    super.init(frame: frame)
    configureChrome()
    addSubviews([name, cross])
    let menuBuilder: @MainActor () -> [NativeMenuItem] = { [weak self] in
      self?.contextMenuItems ?? []
    }
    for target in [self, name, cross] as [NativeView] { target.attachContextMenu(menuBuilder) }
    onHover { [weak self] inside in
      guard let self, self.hovered != inside else { return }
      self.hovered = inside
      self.updateBackdrop()
      self.requestLayout()
    }
  }
  func show(
    _ tab: InspectorDocumentTab, in documents: InspectorDocuments, environment: NativeViewContext
  ) {
    let isSelected = documents.selected == tab.id
    if self.tab != tab {
      if self.tab?.id != tab.id { hovered = false }
      self.tab = tab
      setToolTip(tab.detail)
      name.configureIcon(
        id: "inspector-document-\(tab.id)", title: tab.title, symbol: tab.systemImage,
        help: tab.detail)
      let closeTitle = "Close \(tab.title)"
      cross.configureIcon(
        id: "inspector-close-document-\(tab.id)", title: closeTitle, help: closeTitle)
    }
    (selected, name.isEnabled, cross.isEnabled) = (
      isSelected, environment.isEnabled, environment.isEnabled
    )
    name.configureAccessibility(selected: isSelected)
    (name.onPress, cross.onPress) = ({ documents.select(tab.id) }, { documents.close(tab.id) })
    var menu = [NativeMenuItem(title: "Close Tab") { documents.close(tab.id) }]
    if let closeGroup = documents.closeGroup {
      menu += [
        NativeMenuItem(title: "Close Other Tabs", isEnabled: documents.tabs.count > 1) {
          closeGroup(tab.id)
        }, NativeMenuItem(title: "Close All Tabs") { closeGroup(nil) },
      ]
    }
    contextMenuItems = menu
    let foreground = (isSelected ? ThemeColor.primary : ThemeColor.mutedText).resolve(
      in: environment)
    name.setButtonTint(foreground)
    cross.setButtonTint(foreground)
    hoverColor = (isSelected ? ThemeColor.primary.opacity(0.11) : ThemeColor.hover).resolve(
      in: environment)
    updateBackdrop()
    invalidateMeasurement()
  }
  private func updateBackdrop() {
    setSurface(background: (hovered || selected) ? hoverColor : nil, cornerRadius: 6)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    guard let tab else { return CGSize(width: Self.minimumWidth, height: Self.chipHeight) }
    let titleWidth = ceil(tab.title.size(withAttributes: [.font: Self.font]).width)
    let width: CGFloat =
      widthLimit < Self.minimumWidth
      ? (selected ? 46 : 32)
      : min(widthLimit, max(Self.minimumWidth, titleWidth + Self.chromeWidth))
    return CGSize(width: width, height: Self.chipHeight)
  }
  override func arrange(in rect: CGRect) {
    let (compact, narrow) = (rect.width < Self.minimumWidth, rect.width < 96)
    updateCompactImage(compact: compact, narrow: narrow)
    cross.isHidden = !selected && (compact || (narrow && !hovered))
    let inset: CGFloat = compact ? 4 : (narrow ? 6 : Theme.Spacing.small)
    let crossSide: CGFloat = Self.chipHeight > 30 ? 24 : 14
    let reserved: CGFloat = cross.isHidden ? 0 : crossSide + Theme.Spacing.extraSmall
    let (inner, rtl) = (max(0, rect.width - 2 * inset), isLayoutRightToLeft)
    name.placeDirected(
      CGRect(x: 0, y: 0, width: inner - reserved, height: rect.height),
      in: inner, inset: inset, rtl: rtl)
    cross.placeDirected(
      CGRect(
        x: inner - crossSide, y: floor((rect.height - crossSide) / 2), width: crossSide,
        height: crossSide), in: inner, inset: inset, rtl: rtl)
  }
}
#if os(macOS)
  struct MacInspectorSplit: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = InspectorSplitController
    let content: NSView
    func makeControl(context: Context) -> InspectorSplitController {
      let controller = InspectorSplitController()
      controller.install(content)
      return controller
    }
    func refresh(_ control: InspectorSplitController, context: Context) {
      control.main.content = content
    }
  }
  final class ConversationColumn: NativeSlot {
    override var intrinsicContentSize: NSSize {
      NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
    var hiddenTab = false { didSet { if oldValue != hiddenTab { requestLayout() } } }
    override func arrange(in rect: CGRect) {
      if !hiddenTab || content?.frame.isEmpty != false { super.arrange(in: rect) }
    }
  }
  private final class InspectorSplitView: NSSplitView {
    var didDrag: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
      let before = arrangedSubviews.last?.frame.width
      super.mouseDown(with: event)
      if before != arrangedSubviews.last?.frame.width { didDrag?() }
    }
  }
  final class InspectorSplitController: NSSplitViewController {
    let main = ConversationColumn(frame: .zero)
    let inspector = NativeLayoutView(frame: .zero)
    let sizing = InspectorWindowSize.Probe()
    private let (relay, divider) = (InspectorColumnRelay(), InspectorSplitView())
    private lazy var slide = SidebarSlide(
      self, mode: SidebarSlideMode.launchValue == .instant ? .instant : .prerendered,
      inspector: column)
    private static let initialWidth: CGFloat = 360
    private lazy var width = inspector.widthAnchor.constraint(equalToConstant: Self.initialWidth)
    private var (session, collapse): (String?, NSKeyValueObservation?) = (nil, nil)
    private var defaults: NativeDefaultsObservation?
    private var enabled = false
    private var column: NSSplitViewItem { splitViewItems[1] }
    var outgoingPanel: NSView? { slide.outgoingInspector }
    func stopSlide() { slide.finish() }
    private func splitItem(for view: NSView) -> NSSplitViewItem {
      let controller = NSViewController()
      controller.view = view
      return NSSplitViewItem(viewController: controller)
    }
    func install(_ content: NSView) {
      splitView = divider
      (divider.isVertical, divider.dividerStyle) = (true, .thin)
      for view in [splitView, main, inspector] { view.wantsLayer = true }
      main.content = content
      let mainItem = splitItem(for: main)
      mainItem.minimumThickness = 1
      let readable = main.widthAnchor.constraint(
        greaterThanOrEqualToConstant: UnmeasuredMinimum.column.width)
      readable.priority = .init(NSLayoutConstraint.Priority.required.rawValue - 1)
      readable.isActive = true
      addSplitViewItem(mainItem)
      let item = splitItem(for: inspector)
      (item.minimumThickness, item.maximumThickness) = (180, NSSplitViewItem.unspecifiedDimension)
      (item.canCollapse, item.canCollapseFromWindowResize) = (true, false)
      item.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
      inspector.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      (width.priority, width.isActive) = (.init(item.holdingPriority.rawValue + 1), true)
      addSplitViewItem(item)
      collapse = item.observe(\.isCollapsed, options: [.new]) { [weak self] _, change in
        if let collapsed = change.newValue {
          MainActor.assumeIsolated { self?.relay.report(!collapsed) }
        }
      }
      readPreference()
      defaults = NativeDefaultsObservation(.standard) { [weak self] in self?.readPreference() }
    }
    override func splitView(
      _ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
      forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int
    ) -> NSRect {
      let area = super.splitView(
        splitView, effectiveRect: proposedEffectiveRect, forDrawnRect: drawnRect,
        ofDividerAt: dividerIndex)
      return area.isEmpty ? area : area.union(drawnRect.insetBy(dx: -5, dy: 0))
    }
    private func readPreference() {
      let next = UserDefaults.standard.bool(forKey: InterfacePreferences.widenWindowForInspectorKey)
      guard enabled != next else { return }
      enabled = next
      updateWindowSize()
    }
    private func centeredWidth(in context: NativeViewContext) -> CGFloat {
      let appearance = context.transcriptAppearance
      guard context.layoutWidth != .compact, appearance.contentWidth != .edgeToEdge else {
        return .infinity
      }
      let sides = TranscriptColumnInsets(
        layoutWidth: context.layoutWidth, hasHinge: context.hasDeviceHinge,
        cliPoints: appearance.isCLI ? CLIFontSize(context).points : nil)
      return appearance.contentWidth.maxWidth + sides.leading + sides.trailing
    }
    func setColumn(in host: InspectorChrome, visible: Bool, allowsSlide: Bool) {
      let (model, id) = (host.model, host.model.state.header.id)
      let choice = model.preferredWidth
      if choice != nil || session != id {
        let requested = choice?.value ?? Self.initialWidth
        if width.constant != requested { width.constant = requested }
      }
      divider.didDrag = { [weak self] in
        guard let self, session == id, !column.isCollapsed else { return }
        width.constant = inspector.frame.width
        choice?.value = width.constant
        updateWindowSize()
      }
      let presented = model.isPresented
      relay.hand(NativeValue({ visible }, { presented.value = $0 }))
      slide.setInspectorCollapsed(
        !relay.isPresented, animated: allowsSlide && session == id,
        centeredWidth: centeredWidth(in: host.context), panel: host.panel, in: host)
      session = allowsSlide ? id : nil
      relay.report(!column.isCollapsed)
      updateWindowSize()
    }
    private func updateWindowSize() {
      sizing.update(
        InspectorWindowSize(
          isPresented: !column.isCollapsed, width: width.constant, enabled: enabled))
    }
  }
  struct InspectorWindowSize {
    var isPresented: Bool
    var width: CGFloat
    var enabled: Bool
    final class Probe: NSView {
      private var presentation: InspectorWindowSize?
      private var growth: (width: CGFloat, shift: CGFloat)?
      private var pending: Task<Void, Never>?
      override func viewWillMove(toWindow next: NSWindow?) {
        if let window = unsafe self.window, next !== window {
          NotificationCenter.default.removeObserver(self, name: nil, object: window)
          restore(window)
          growth = nil
        }
        super.viewWillMove(toWindow: next)
      }
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window = unsafe self.window else { return }
        for name in [NSWindow.didExitFullScreenNotification, NSWindow.didResizeNotification] {
          NotificationCenter.default.addObserver(
            self, selector: #selector(windowRestored), name: name, object: window)
        }
        schedule()
      }
      func update(_ next: InspectorWindowSize) {
        presentation = next
        schedule()
      }
      @objc private func windowRestored() {
        if growth != nil, presentation?.isPresented == false { schedule() }
      }
      private var needsResize: Bool {
        guard let presentation else { return false }
        return presentation.isPresented
          ? presentation.enabled && presentation.width > 0 && growth == nil : growth != nil
      }
      private func schedule() {
        guard pending == nil, needsResize else { return }
        pending = Task { @MainActor [weak self] in
          self?.pending = nil
          self?.apply()
        }
      }
      private func apply() {
        guard needsResize, let window = unsafe self.window, let presentation else { return }
        guard presentation.isPresented else {
          restore(window)
          return
        }
        guard let area = window.screen?.visibleFrame, canResize(window) else { return }
        var frame = window.frame
        let extra = min(presentation.width.rounded(), area.width - frame.width)
        guard extra > 0 else { return }
        frame.size.width += extra
        let moved = frame.maxX > area.maxX ? max(area.minX, area.maxX - frame.width) : frame.minX
        (growth, frame.origin.x) = ((extra, moved - frame.minX), moved)
        window.setFrame(frame, display: true)
      }
      private func restore(_ window: NSWindow) {
        guard let growth, let area = window.screen?.visibleFrame, canResize(window) else { return }
        self.growth = nil
        var frame = window.frame
        let contentMin = window.frameRect(
          forContentRect: CGRect(origin: .zero, size: window.contentMinSize)
        ).width
        frame.size.width = max(max(window.minSize.width, contentMin), frame.width - growth.width)
        if growth.shift != 0 {
          frame.origin.x = max(area.minX, min(frame.minX - growth.shift, area.maxX - frame.width))
        }
        window.setFrame(frame, display: true)
      }
      private func canResize(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.resizable) && !window.styleMask.contains(.fullScreen)
          && !window.isZoomed
      }
    }
  }
  enum FullScreenEscapeWatcher {
    final class WatcherView: NSView {
      static let escapeKeyCode: UInt16 = 53
      var isActive = false
      var exit: (@MainActor () -> Void)?
      private var monitor: Any?
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard unsafe window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
          guard let self, unsafe event.window === self.window,
            self.handle(
              keyCode: event.keyCode, modifiers: event.modifierFlags,
              responder: unsafe self.window?.firstResponder)
          else { return event }
          return nil
        }
      }
      func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
      }
      func handle(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, responder: NSResponder?)
        -> Bool
      {
        guard isActive, let exit, Self.isBareEscape(keyCode: keyCode, modifiers: modifiers),
          !Self.isEditing(responder)
        else { return false }
        exit()
        return true
      }
      static func isBareEscape(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        keyCode == escapeKeyCode
          && modifiers.isDisjoint(with: [.shift, .command, .control, .option])
      }
      static func isEditing(_ responder: NSResponder?) -> Bool {
        (responder as? NSTextView)?.isEditable == true
      }
    }
  }
#endif
