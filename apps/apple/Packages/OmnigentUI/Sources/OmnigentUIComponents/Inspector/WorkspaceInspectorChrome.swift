import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - WorkspaceInspectorHeader

/// Cross-platform inspector header hosting fixed panel tabs, open document chips, and trailing commands.
final class WorkspaceInspectorHeader: NativeLayoutView {
  #if os(macOS)
    static let controlSize: CGFloat = 24
  #else
    static let controlSize: CGFloat = 36
  #endif

  private let tabs = InspectorTabBar(frame: .zero)
  private let commands = InspectorCommandBar(frame: .zero)
  private var documents: InspectorDocumentStrip?
  private let title = NativeLabel(font: Theme.Typography.label, lines: 1)
  private let divider = NativeRule(.horizontal)
  private let separator = NativeRule(.vertical)
  private var rightToLeft = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(
      id: "inspector-tabs", label: String(localized: "Workspace tabs"), role: .group,
      isElement: true)
    title.isHeading = true
    title.isHidden = true
    for child in [tabs, commands, title, divider, separator] as [NativeView] { addSubview(child) }
  }

  func show(_ model: InspectorHeader, environment: NativeViewContext) {
    rightToLeft = environment.isRightToLeft
    tabs.update(
      tabs: model.commands.panels, selected: model.selection, label: model.commands.label,
      select: model.commands.select, environment: environment)
    commands.show(
      model.commands, selection: model.selection, sections: model.sections,
      isMaximized: model.isMaximized, environment: environment)
    if let next = model.commands.documents, !next.tabs.isEmpty {
      let strip = documents ?? InspectorDocumentStrip(frame: .zero)
      if documents == nil {
        #if os(macOS)
          addSubview(strip, positioned: .below, relativeTo: commands)
        #else
          addSubview(strip)
        #endif
        documents = strip
      }
      strip.show(next, environment: environment)
    } else if let strip = documents {
      strip.removeFromSuperview()
      documents = nil
    }
    #if os(iOS)
      title.value = model.heading ?? ""
      title.isHidden = model.heading == nil
    #endif
    let files = model.commands.documents
    let spoken = model.heading ?? files?.tabs.first { $0.id == files?.selected }?.title
    configureAccessibility(value: spoken)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    #if os(macOS)
      return CGSize(width: width, height: Self.controlSize + 2 * Theme.Spacing.medium + 1)
    #else
      let rowHeight = Self.controlSize + 2 * Theme.Spacing.small
      let docsHeight: CGFloat = documents == nil ? 0 : 48
      let headingHeight: CGFloat =
        title.isHidden ? 0 : title.height(for: max(1, width - 2 * Theme.Spacing.large))
          + Theme.Spacing.small
      return CGSize(width: width, height: rowHeight + docsHeight + headingHeight + 1)
    #endif
  }

  override func arrange(in rect: CGRect) {
    let inset = Theme.Spacing.small
    let gap = Theme.Spacing.extraSmall
    let width = max(0, rect.width - 2 * inset)
    let commandWidth = commands.preferredSize(in: .init()).width

    #if os(macOS)
      let separatorWidth: CGFloat = documents != nil || commands.hasOpenButton ? 2 * inset + 1 : 0
      // With files open, narrow panels keep the file strip and put tools in the picker.
      let compact = documents != nil && rect.width < 400
      let fileSpace = documents.map { $0.minimumLabelWidth + gap } ?? 0
      let tabWidth =
        compact ? 0 : tabs.width(fitting: width - commandWidth - separatorWidth - fileSpace)
      let middle = tabWidth > 0 ? tabWidth + separatorWidth : 0
      let center = floor((rect.height - 1) / 2)
      func slot(_ leading: CGFloat, _ span: CGFloat, height: CGFloat = Self.controlSize) -> CGRect {
        CGRect(
          x: inset + (rightToLeft ? width - leading - span : leading),
          y: center - height / 2, width: max(0, span), height: height)
      }
      if tabWidth == 0, !tabs.isHidden,
        let focused = unsafe window?.firstResponder as? NSView, focused.isDescendant(of: tabs)
      {
        commands.focusPicker()
      }
      tabs.isHidden = tabWidth == 0
      tabs.place(in: slot(0, tabWidth))
      separator.isHidden = tabWidth == 0 || separatorWidth == 0
      separator.place(in: slot(tabWidth + inset, 1, height: 14))
      let actionStart = documents == nil ? middle : max(0, width - commandWidth)
      documents?.place(in: slot(middle, max(0, actionStart - middle - gap)))
      commands.place(in: slot(actionStart, max(0, width - actionStart)))
    #else
      separator.isHidden = true
      let rowHeight = Self.controlSize + 2 * inset
      let actions = min(width, commandWidth)
      let available = max(0, width - actions - gap)
      let tabWidth = tabs.width(fitting: available)
      tabs.isHidden = false
      tabs.place(
        x: rightToLeft ? rect.width - inset - tabWidth : inset,
        y: floor((rowHeight - Self.controlSize) / 2), width: tabWidth, height: Self.controlSize)
      commands.place(
        x: rightToLeft ? inset : rect.width - inset - actions,
        y: floor((rowHeight - Self.controlSize) / 2), width: actions, height: Self.controlSize)
      var top = rowHeight
      if let documents {
        documents.place(x: 0, y: top, width: rect.width, height: 40)
        top += 48
      }
      if !title.isHidden {
        let margin = Theme.Spacing.large
        let titleW = max(0, rect.width - 2 * margin)
        title.place(x: margin, y: top, width: titleW, height: title.height(for: titleW))
      }
    #endif
    divider.place(x: 0, y: rect.maxY - 1, width: rect.width, height: 1)
  }
}

// MARK: - InspectorTabBar

final class InspectorTabBar: NativeLayoutView {
  private static let side = WorkspaceInspectorHeader.controlSize
  #if os(macOS)
    private static let compactSide: CGFloat = 22
  #else
    private static let compactSide: CGFloat = 32
  #endif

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

  func update(
    tabs next: [InspectorTab], selected: InspectorTab?, label: (InspectorTab) -> String,
    select: @escaping (InspectorTab) -> Void, environment: NativeViewContext
  ) {
    self.select = select
    let changedTabs = tabs != next
    let restoreFocus = changedTabs && replaceTabs(next)
    if changedTabs || selection != selected || rightToLeft != environment.isRightToLeft {
      rightToLeft = environment.isRightToLeft
      selection = selected
      requestLayout()
    }
    let primary = ThemeColor.primary.resolve(in: environment)
    let secondary = ThemeColor.mutedText.resolve(in: environment)
    let fill = primary.applyingOpacity(environment.colorSchemeContrast == .increased ? 0.22 : 0.11)
    for tab in tabs {
      guard let button = buttons[tab] else { continue }
      let title = label(tab)
      button.isEnabled = environment.isEnabled
      button.show(
        title: title, selected: selected == tab, primary: primary, secondary: secondary, fill: fill)
    }
    #if os(macOS)
      if restoreFocus, let tab = selected ?? tabs.first, let replacement = buttons[tab] {
        _ = unsafe window?.makeFirstResponder(replacement)
      }
    #else
      _ = restoreFocus
    #endif
  }

  private func replaceTabs(_ next: [InspectorTab]) -> Bool {
    var restoreFocus = false
    #if os(macOS)
      let focused = unsafe window?.firstResponder
    #endif
    for old in tabs where !next.contains(old) {
      if let button = buttons.removeValue(forKey: old) {
        #if os(macOS)
          if focused === button { restoreFocus = true }
        #endif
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
    // Keep the active panel in the last slot when the others move into Select panel.
    var visible = Array(tabs.prefix(capacity(rect.width)))
    if let selection, !visible.isEmpty, !visible.contains(selection) {
      visible[visible.count - 1] = selection
    }
    #if os(macOS)
      let focused = unsafe window?.firstResponder
    #endif
    for (tab, button) in buttons {
      guard let index = visible.firstIndex(of: tab) else {
        #if os(macOS)
          if focused === button, let selection, let replacement = buttons[selection] {
            replacement.isHidden = false
            _ = unsafe window?.makeFirstResponder(replacement)
          }
        #endif
        button.isHidden = true
        continue
      }
      button.isHidden = false
      let leading = CGFloat(index) * (side + gap)
      button.place(
        x: rightToLeft ? rect.width - side - leading : leading,
        y: floor((rect.height - side) / 2), width: side, height: side)
    }
    let accessible = visible.compactMap { buttons[$0] }
    #if os(macOS)
      setAccessibilityChildren(accessible)
    #else
      accessibilityElements = accessible
    #endif
  }
}

private final class InspectorTabButton: ContentButton {
  private let symbol: String
  private let onPress: @MainActor () -> Void
  private var primary = NativeColor.primaryLabel
  private var secondary = NativeColor.secondaryLabel
  private var fill = NativeColor.clear
  private var isCurrent = false
  private var hovered = false
  private var hoverTracker: NativeHoverTracker?
  private var lastTitle: String?

  init(tab: InspectorTab, onPress: @escaping @MainActor () -> Void) {
    symbol = tab.systemImage
    self.onPress = onPress
    super.init(frame: .zero)
    #if os(macOS)
      isBordered = false
      title = tab.shortTitle
      imagePosition = .imageOnly
      target = self
      action = #selector(activate)
      setAccessibilityChildren([])
    #else
      addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
    #endif
    configureAccessibility(id: "inspector-tab-\(tab.rawValue)", role: .button, isElement: true)
    hoverTracker = onHover { [weak self] inside in
      self?.hovered = inside
      self?.updateFace()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(
    title: String, selected: Bool, primary: NativeColor, secondary: NativeColor, fill: NativeColor
  ) {
    if lastTitle != title {
      lastTitle = title
      setToolTip(title)
      configureAccessibility(label: title)
    }
    guard isCurrent != selected || self.primary != primary || self.secondary != secondary
      || self.fill != fill
    else { return }
    isCurrent = selected
    self.primary = primary
    self.secondary = secondary
    self.fill = fill
    configureAccessibility(selected: selected)
    updateFace()
  }

  private func updateFace() {
    let tint = isCurrent || hovered ? primary : secondary
    let icon = NativeImage.symbol(symbol, pointSize: 13, weight: .regular, tint: tint)
    #if os(macOS)
      image = icon
      contentTintColor = tint
    #else
      setImage(icon, for: .normal)
      tintColor = tint
    #endif
    let bg: NativeColor? = isCurrent ? fill : (hovered ? fill.applyingOpacity(0.55) : nil)
    setSurface(background: bg, cornerRadius: 6)
  }

  @objc private func activate() { if isEnabled { onPress() } }

  #if os(macOS)
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
  #endif
}

// MARK: - InspectorCommandBar

/// Trailing header commands ("Open new", panel/file picker, Full Screen, and optional iOS close).
final class InspectorCommandBar: NativeLayoutView {
  private static let side = WorkspaceInspectorHeader.controlSize

  private var open: NativeMenuButton?
  private var picker: NativeMenuButton?
  private var zoom: NativeButton?
  private var closeSheet: NativeButton?
  private var rightToLeft = false

  var hasOpenButton: Bool { open != nil }

  func focusPicker() {
    #if os(macOS)
      if let picker { _ = unsafe window?.makeFirstResponder(picker) }
    #endif
  }

  private var controls: [NativeView] {
    [open, picker, zoom, closeSheet].compactMap { $0 }
  }

  func show(
    _ model: InspectorTrailingControls, selection: InspectorTab?,
    sections: [InspectorMenuSection], isMaximized: Bool, environment: NativeViewContext
  ) {
    let priorCount = controls.count
    let newDirection = environment.layoutDirection == .rightToLeft
    let tint = ThemeColor.mutedText.resolve(in: environment)
    let locale = environment.locale

    if sections.isEmpty {
      open?.removeFromSuperview()
      open = nil
    } else {
      let button = open ?? makeMenuButton(id: "inspector-open-new")
      open = button
      let label = String(localized: "Open new", locale: locale)
      button.show(label, symbol: "plus", iconOnly: true, help: label)
      button.identify("inspector-open-new", label: label)
      button.isEnabled = environment.isEnabled
      applyTint(tint, to: button)
      button.items = {
        Self.openNewItems(model.openNewSections?() ?? sections)
      }
    }

    let configurePicker = {
      let button = self.picker ?? self.makeMenuButton(id: "inspector-select-panel")
      self.picker = button
      let label = String(localized: "Select panel", locale: locale)
      button.show(label, symbol: "chevron.down", iconOnly: true, help: label)
      button.identify("inspector-select-panel", label: label)
      button.isEnabled = environment.isEnabled
      self.applyTint(tint, to: button)
      button.items = {
        Self.pickerItems(for: model, selection: selection, locale: locale)
      }
    }
    #if os(macOS)
      configurePicker()
    #else
      if model.documents?.tabs.isEmpty == false {
        configurePicker()
      } else {
        picker?.removeFromSuperview()
        picker = nil
      }
    #endif

    if let binding = model.maximized {
      let button = zoom ?? {
        let created = NativeButton("", id: "inspector-full-screen", iconOnly: true)
        addSubview(created)
        return created
      }()
      zoom = button
      let title = String(
        localized: isMaximized ? "Exit full screen" : "Full screen", locale: locale)
      let help =
        isMaximized && model.documents?.selected != nil
        ? String(localized: "Exit full screen (Esc)", locale: locale) : title
      button.setSymbol(
        isMaximized
          ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
      button.setTitle(title)
      button.setHelp(help)
      button.configureAccessibility(id: "inspector-full-screen", label: title, help: help)
      button.isEnabled = environment.isEnabled
      button.onPress = { binding.wrappedValue.toggle() }
      applyTint(tint, to: button)
    } else {
      zoom?.removeFromSuperview()
      zoom = nil
    }

    #if os(iOS)
      if environment.showsInspectorSheetClose {
        let button = closeSheet ?? {
          let created = NativeButton(
            "Close right sidebar", symbol: "xmark", id: "close-inspector-sheet", iconOnly: true)
          addSubview(created)
          return created
        }()
        closeSheet = button
        button.isEnabled = environment.isEnabled
        button.onPress = environment.dismiss
        applyTint(tint, to: button)
      } else {
        closeSheet?.removeFromSuperview()
        closeSheet = nil
      }
    #endif

    if priorCount != controls.count || newDirection != rightToLeft {
      rightToLeft = newDirection
      invalidateMeasurement()
    }
  }

  private func makeMenuButton(id: String) -> NativeMenuButton {
    let button = NativeMenuButton()
    button.identify(id)
    addSubview(button)
    return button
  }

  private func applyTint(_ tint: NativeColor, to view: NativeView) {
    #if os(macOS)
      (view as? NSButton)?.contentTintColor = tint
    #else
      view.tintColor = tint
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let count = CGFloat(controls.count)
    return CGSize(
      width: count * Self.side + max(0, count - 1) * Theme.Spacing.extraSmall, height: Self.side)
  }

  override func arrange(in rect: CGRect) {
    let total = preferredSize(in: .init()).width
    let trailingInset = max(0, rect.width - total)
    for (index, button) in controls.enumerated() {
      let offset = CGFloat(index) * (Self.side + Theme.Spacing.extraSmall)
      let leading = button === open ? 0 : trailingInset + offset
      button.place(
        x: rightToLeft ? rect.width - Self.side - leading : leading, y: 0,
        width: Self.side, height: Self.side)
    }
  }

  private static func openNewItems(_ sections: [InspectorMenuSection]) -> [NativeMenuItem] {
    var result: [NativeMenuItem] = []
    for (sectionIndex, section) in sections.enumerated() {
      for (itemIndex, item) in section.items.enumerated() {
        result.append(
          NativeMenuItem(
            title: item.title, symbol: item.systemImage, isEnabled: item.isEnabled,
            group: section.title, separatorBefore: sectionIndex > 0 && itemIndex == 0,
            perform: item.action))
      }
    }
    return result
  }

  private static func pickerItems(
    for model: InspectorTrailingControls, selection: InspectorTab?, locale: Locale
  ) -> [NativeMenuItem] {
    let panelsGroup = String(localized: "Panels", locale: locale)
    var items = model.panels.map { panel in
      NativeMenuItem(
        title: model.label(panel), symbol: panel.systemImage, isSelected: selection == panel,
        group: panelsGroup
      ) { model.select(panel) }
    }
    guard let documents = model.documents, !documents.tabs.isEmpty else { return items }
    let filesGroup = String(localized: "Open Files", locale: locale)
    for (index, tab) in documents.tabs.enumerated() {
      items.append(
        NativeMenuItem(
          title: tab.detail, isSelected: documents.selected == tab.id, group: filesGroup,
          separatorBefore: index == 0
        ) { documents.select(tab.id) })
    }
    return items
  }
}

// MARK: - InspectorDocumentStrip

/// Horizontal scrolling strip of open file/diff chips shared across macOS and iOS.
final class InspectorDocumentStrip: NativeLayoutView {
  private let row = NativeStack(.horizontal, spacing: Theme.Spacing.tiny)
  private let scroller: NativeScrollPane
  #if os(macOS)
    private let fade = MacTabOverflowFade(width: 16)
  #endif
  private var chips: [String: InspectorDocumentChip] = [:]
  private var ids: [String] = []
  private var documents: InspectorDocuments?
  private var pendingReveal: String?

  override init(frame: CGRect) {
    scroller = NativeScrollPane(content: row, axis: .horizontal)
    super.init(frame: frame)
    configureAccessibility(id: "inspector-open-files", label: "Open files")
    #if os(macOS)
      scroller.scrollView.hasHorizontalScroller = false
      scroller.scrolled = { [weak self] _ in
        guard let self else { return }
        self.fade.update(self.scroller.scrollView)
      }
    #else
      scroller.scrollView.showsHorizontalScrollIndicator = false
      row.insets = .init(horizontal: Theme.Spacing.small, vertical: 0)
    #endif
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
      let ordered = nextIDs.map { id -> InspectorDocumentChip in
        if let existing = chips[id] { return existing }
        let chip = InspectorDocumentChip(frame: .zero)
        chips[id] = chip
        return chip
      }
      row.setViews(ordered)
      ids = nextIDs
    }
    for tab in next.tabs {
      chips[tab.id]?.show(tab, in: next, environment: environment)
    }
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
      limit = share < InspectorDocumentChip.minimumWidth ? 0 : min(InspectorDocumentChip.maximumWidth, share)
    } else {
      limit = InspectorDocumentChip.maximumWidth
    }
    for id in ids { chips[id]?.widthLimit = limit }
    scroller.place(in: rect)
    if let pendingReveal, let chip = chips[pendingReveal] {
      self.pendingReveal = nil
      scroller.reveal(chip)
    }
    #if os(macOS)
      fade.update(scroller.scrollView)
    #endif
  }
}

private final class InspectorDocumentChip: NativeLayoutView {
  #if os(macOS)
    static let minimumWidth: CGFloat = 64
    static let maximumWidth: CGFloat = 320
    static let chipHeight: CGFloat = WorkspaceInspectorHeader.controlSize
    static let font = NativeFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
  #else
    static let minimumWidth: CGFloat = 80
    static let maximumWidth: CGFloat = 180
    static let chipHeight: CGFloat = 40
    static let font = NativeFont.systemFont(ofSize: 14, weight: .medium)
  #endif
  private static let chromeWidth = 2 * Theme.Spacing.small + 22 + Theme.Spacing.extraSmall + 14

  private let name = NativeButton("", role: .standard)
  private let cross = NativeButton("Close", symbol: "xmark", iconOnly: true)
  private var tab: InspectorDocumentTab?
  private var selected = false
  private var hovered = false
  private var hoverColor = NativeColor.clear
  private var hoverTracker: NativeHoverTracker?
  private var contextMenuItems: [NativeMenuItem] = []
  var widthLimit: CGFloat = InspectorDocumentChip.maximumWidth {
    didSet { if widthLimit != oldValue { invalidateMeasurement() } }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      name.isBordered = false
      name.font = Self.font
      name.lineBreakMode = .byTruncatingTail
      name.alignment = .natural
      name.imagePosition = .imageLeading
      cross.isBordered = false
      cross.image = NativeImage.symbol("xmark", pointSize: 10, weight: .semibold)
    #else
      name.configuration?.titleLineBreakMode = .byTruncatingMiddle
    #endif
    addSubview(name)
    addSubview(cross)
    let menuBuilder: @MainActor () -> [NativeMenuItem] = { [weak self] in
      self?.contextMenuItems ?? []
    }
    attachContextMenu(menuBuilder)
    name.attachContextMenu(menuBuilder)
    cross.attachContextMenu(menuBuilder)
    hoverTracker = onHover { [weak self] inside in
      guard let self, self.hovered != inside else { return }
      self.hovered = inside
      self.updateBackdrop()
      self.requestLayout()
    }
  }

  func show(_ tab: InspectorDocumentTab, in documents: InspectorDocuments, environment: NativeViewContext) {
    let isSelected = documents.selected == tab.id
    if self.tab != tab {
      if self.tab?.id != tab.id { hovered = false }
      self.tab = tab
      setToolTip(tab.detail)
      name.setTitle(tab.title)
      name.setSymbol(tab.systemImage)
      name.configureAccessibility(id: "inspector-document-\(tab.id)", label: tab.title, help: tab.detail)
      let closeTitle = "Close \(tab.title)"
      cross.setTitle(closeTitle)
      cross.setHelp(closeTitle)
      cross.configureAccessibility(id: "inspector-close-document-\(tab.id)", label: closeTitle)
    }
    selected = isSelected
    name.isEnabled = environment.isEnabled
    cross.isEnabled = environment.isEnabled
    name.configureAccessibility(selected: isSelected)
    name.onPress = { documents.select(tab.id) }
    cross.onPress = { documents.close(tab.id) }

    var menu: [NativeMenuItem] = [
      NativeMenuItem(title: "Close Tab") { documents.close(tab.id) }
    ]
    if let closeGroup = documents.closeGroup {
      menu.append(
        NativeMenuItem(title: "Close Other Tabs", isEnabled: documents.tabs.count > 1) {
          closeGroup(tab.id)
        })
      menu.append(NativeMenuItem(title: "Close All Tabs") { closeGroup(nil) })
    }
    contextMenuItems = menu

    let foreground = (isSelected ? ThemeColor.primary : ThemeColor.mutedText).resolve(in: environment)
    #if os(macOS)
      name.contentTintColor = foreground
      cross.contentTintColor = foreground
    #else
      name.tintColor = foreground
      cross.tintColor = foreground
    #endif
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
    let width: CGFloat
    if widthLimit < Self.minimumWidth {
      width = selected ? 46 : 32
    } else {
      let titleW = ceil(tab.title.size(withAttributes: [.font: Self.font]).width)
      width = min(widthLimit, max(Self.minimumWidth, titleW + Self.chromeWidth))
    }
    return CGSize(width: width, height: Self.chipHeight)
  }

  override func arrange(in rect: CGRect) {
    let compact = rect.width < Self.minimumWidth
    let narrow = rect.width < 96
    #if os(macOS)
      let position: NSControl.ImagePosition =
        compact ? .imageOnly : (narrow ? .noImage : .imageLeading)
      if name.imagePosition != position { name.imagePosition = position }
    #endif
    cross.isHidden = !selected && (compact || (narrow && !hovered))
    let inset: CGFloat = compact ? 4 : (narrow ? 6 : Theme.Spacing.small)
    let crossSide: CGFloat = Self.chipHeight > 30 ? 24 : 14
    let reserved: CGFloat = cross.isHidden ? 0 : crossSide + Theme.Spacing.extraSmall
    let width = max(0, rect.width - 2 * inset - reserved)
    let rtl = isLayoutRightToLeft
    name.place(x: rtl ? rect.width - inset - width : inset, y: 0, width: width, height: rect.height)
    cross.place(
      x: rtl ? inset : rect.width - inset - crossSide,
      y: floor((rect.height - crossSide) / 2), width: crossSide, height: crossSide)
  }
}
