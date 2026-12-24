import CoreGraphics
import Foundation
import OmnigentPlatform
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - Pane Header Controls

struct PaneHeaderState: Equatable {
  let id: String
  let number: Int
  let title: String
  let symbol: String
  let focused: Bool
  let canClose: Bool

  var closeLabel: String {
    canClose ? String(localized: "Close \(title)") : String(localized: "Close pane \(number)")
  }
}

enum PaneHeaderAction: Int {
  case splitRight, splitDown, hide, close

  var title: String {
    switch self {
    case .splitRight: String(localized: "Split Right")
    case .splitDown: String(localized: "Split Down")
    case .hide: String(localized: "Hide Pane")
    case .close: String(localized: "Close Pane")
    }
  }

  var symbol: String {
    switch self {
    case .splitRight: "rectangle.split.2x1"
    case .splitDown: "rectangle.split.1x2"
    case .hide: "minus.square"
    case .close: "xmark"
    }
  }
}

@MainActor
struct PaneHeaderControls {
  let state: PaneHeaderState
  let store: TabStore
  let resolve: (AppTab, SideChatNumbers?) -> TabItemState

  struct TabChoice {
    let id: String
    let title: String
    let symbol: String
    let isCurrent: Bool
  }

  /// Resolve other tab titles only when their picker opens.
  func tabChoices() -> [TabChoice] {
    let numbers = store.splitLayout?.paneNumbers ?? [:]
    let sideChats = SideChatNumbers(store.tabs)
    return store.tabs.map { tab in
      let item = resolve(tab, sideChats)
      let title = numbers[tab.id].map { "Pane \($0) · \(item.displayTitle)" } ?? item.displayTitle
      return TabChoice(
        id: tab.id, title: title, symbol: item.kind.systemImage, isCurrent: tab.id == state.id)
    }
  }

  func perform(_ action: PaneHeaderAction) {
    switch action {
    case .splitRight: store.splitPane(state.id, axis: .columns)
    case .splitDown: store.splitPane(state.id, axis: .rows)
    case .hide: store.hidePane(state.id)
    case .close: store.requestClosePane(state.id)
    }
  }
}

struct PaneHeaderFrames {
  let badge: CGRect
  let picker: CGRect
  private let bounds: CGRect
  private let mirrored: Bool
  private let actionStart: CGFloat
  private let actionWidth: CGFloat

  init(bounds: CGRect, badgeSize: CGSize, actionCount: Int, mirrored: Bool) {
    self.bounds = bounds
    self.mirrored = mirrored
    let width = max(0, bounds.width - 16)
    actionWidth = min(max(27, bounds.height), width / CGFloat(actionCount + 1))
    actionStart = 8 + width - CGFloat(actionCount) * actionWidth
    let badgeWidth = min(max(14, badgeSize.width + 6), width / 5)
    let badgeHeight = min(bounds.height, max(15, badgeSize.height))
    let pickerStart = 8 + badgeWidth + 4
    func frame(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(
        x: mirrored ? bounds.width - leading - width : leading, y: top, width: width, height: height
      )
    }
    badge = frame(8, (bounds.height - badgeHeight) / 2, badgeWidth, badgeHeight)
    picker = frame(pickerStart, 0, max(0, actionStart - pickerStart), bounds.height)
  }

  func action(at index: Int) -> CGRect {
    let leading = actionStart + CGFloat(index) * actionWidth
    return CGRect(
      x: mirrored ? bounds.width - leading - actionWidth : leading,
      y: 0, width: actionWidth, height: bounds.height)
  }
}

// MARK: - Workspace Pane Header

/// A split's header follows pane changes independently of its retained tab page.
struct WorkspacePane: PageContent {
  let tab: AppTab
  let store: TabStore?
  let session: ServerSession
  let browser: (any BrowserTabHosting)?
  var updateContent: @MainActor (NativeView, NativeViewContext) -> Void = { _, _ in }
  let content: @MainActor (NativeViewContext) -> NativeView

  func makeView(in context: NativeViewContext) -> NativeView {
    PaneSurface(self, in: context)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? PaneSurface)?.apply(self, in: context)
  }

  fileprivate func header() -> PaneHeaderControls? {
    guard let store, let number = store.splitLayout?.paneNumbers[tab.id] else { return nil }
    let numbers: SideChatNumbers? =
      if case .sideChatSession = tab.content { SideChatNumbers(store.tabs) } else { nil }
    let item = TabAdapter.item(tab, session: session, browser: browser, sideChats: numbers)
    let state = PaneHeaderState(
      id: tab.id, number: number, title: item.displayTitle, symbol: item.kind.systemImage,
      focused: store.selectedID == tab.id, canClose: store.canClose(tab.id))
    return PaneHeaderControls(state: state, store: store) { [session, browser] candidate, numbers in
      TabAdapter.item(candidate, session: session, browser: browser, sideChats: numbers)
    }
  }
}

private final class PaneSurface: NativeLayoutView {
  private let observation = NativeObservation()
  private var pane: WorkspacePane
  private var context: NativeViewContext
  private var body: NativeView
  private var header: PaneHeaderBar?

  init(_ pane: WorkspacePane, in context: NativeViewContext) {
    self.pane = pane
    self.context = context
    body = pane.content(context).countsRenders("tab")
    super.init(frame: .zero)
    addSubview(body)
    registerPreview()
    #if os(iOS)
      registerForTraitChanges([
        UITraitHorizontalSizeClass.self, UITraitPreferredContentSizeCategory.self,
      ]) { (view: Self, _) in
        view.refreshHeader()
      }
    #endif
    attachmentDidChange = { [weak self] attached in
      if attached { self?.refreshHeader() } else { self?.observation.cancel() }
    }
    refreshHeader()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ next: WorkspacePane, in context: NativeViewContext) {
    let replace =
      next.tab.id != pane.tab.id || next.tab.content != pane.tab.content
      || next.session !== pane.session
    pane = next
    self.context = context
    if replace {
      body.removeFromSuperview()
      body = next.content(context).countsRenders("tab")
      addSubview(body)
      requestLayout()
    } else {
      next.updateContent(body, context)
    }
    registerPreview()
    refreshHeader()
  }

  private func registerPreview() {
    #if os(iOS)
      let content = pane.tab.content
      let allowed =
        content.kind.allowsOverviewPicture
        && content.conversationID.map { pane.session.tabs.viewMode($0) != .terminal } != false
      context.registerTabPreview(of: body, id: pane.tab.id, allowed: allowed)
    #endif
  }

  private func refreshHeader() {
    guard !context.isTabContentHidden else {
      observation.cancel()
      return
    }
    observation.observe { [weak self] in
      guard let self else { return }
      guard !self.isCompactHorizontal, let model = self.pane.header() else {
        self.header?.removeFromSuperview()
        self.header = nil
        self.requestLayout()
        return
      }
      if let header = self.header {
        model.update(header, in: self.context)
      } else {
        let header = model.makeView(in: self.context)
        self.header = header
        self.addSubview(header)
      }
      self.requestLayout()
    }
  }

  override func arrange(in rect: CGRect) {
    #if os(iOS)
      let metrics = UIFontMetrics(forTextStyle: .caption1)
      let extent = metrics.scaledValue(for: 27, compatibleWith: traitCollection)
    #else
      let extent: CGFloat = 27
    #endif
    let height = header == nil ? 0 : min(rect.height, extent)
    header?.place(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height))
    body.place(
      in: CGRect(
        x: rect.minX, y: rect.minY + height, width: rect.width, height: rect.height - height))
  }
}

// MARK: - Pane Header Bar

extension PaneHeaderControls {
  func makeView(in context: NativeViewContext) -> PaneHeaderBar {
    let bar = PaneHeaderBar(frame: .zero)
    update(bar, in: context)
    return bar
  }

  func update(_ view: PaneHeaderBar, in context: NativeViewContext) {
    view.show(self, mirrored: context.isRightToLeft, enabled: context.isEnabled)
  }
}

#if os(macOS)
  private final class PaneMenuButton: NSButton {
    var items: @MainActor () -> [NativeMenuItem] = { [] }

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      controlSize = .small
      imagePosition = .imageOnly
      imageScaling = .scaleProportionallyDown
      target = self
      action = #selector(openMenu)
      setAccessibilityRole(.popUpButton)
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func menu(for event: NSEvent) -> NSMenu? {
      isEnabled ? NativeMenu.makeNSMenu(items()) : nil
    }

    override func accessibilityPerformPress() -> Bool {
      isEnabled && !isHiddenOrHasHiddenAncestor && sendAction(action, to: target)
    }

    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, !isHiddenOrHasHiddenAncestor else { return false }
      NativeMenu.makeNSMenu(items()).popUp(
        positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
      return true
    }

    @objc private func openMenu() { _ = accessibilityPerformShowMenu() }
  }

  private typealias PaneMenuTrigger = PaneMenuButton
#else
  private typealias PaneMenuTrigger = NativeMenuButton
#endif

final class PaneHeaderBar: NativeLayoutView {
  private var controls: PaneHeaderControls?
  #if os(macOS)
    private let backdrop = NativeBlurSurface(style: .popover)
  #endif
  private let badge = NativeLabel("", lines: 1)
  private let picker = PaneMenuTrigger(frame: .zero)
  private let more = PaneMenuTrigger(frame: .zero)
  private let right = NativeButton(
    PaneHeaderAction.splitRight.title, symbol: PaneHeaderAction.splitRight.symbol, iconOnly: true)
  private let down = NativeButton(
    PaneHeaderAction.splitDown.title, symbol: PaneHeaderAction.splitDown.symbol, iconOnly: true)
  private let hide = NativeButton(
    PaneHeaderAction.hide.title, symbol: PaneHeaderAction.hide.symbol, iconOnly: true)
  private let close = NativeButton(
    PaneHeaderAction.close.title, symbol: PaneHeaderAction.close.symbol, iconOnly: true)
  private let rule = NativeView(frame: .zero)
  private var mirrored = false
  private var visibleButtons: [NativeView] = []

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      backdrop.effectView.material = .headerView
      backdrop.effectView.blendingMode = .withinWindow
      addSubview(backdrop)
    #else
      setSurface(background: .surfaceFill)
      badge.clipsToBounds = true
      rule.isUserInteractionEnabled = false
    #endif
    badge.align(.center)
    badge.configureAccessibility(isElement: true)
    let actionMap: [(NativeButton, PaneHeaderAction)] = [
      (right, .splitRight), (down, .splitDown), (hide, .hide), (close, .close),
    ]
    for (button, command) in actionMap {
      button.onPress = { [weak self] in self?.controls?.perform(command) }
      button.setHelp(command.title)
      button.configureAccessibility(isElement: true)
      #if os(macOS)
        button.controlSize = .small
        button.imageScaling = .scaleProportionallyDown
      #endif
    }
    for view in [badge, picker, right, down, hide, more, close, rule] as [NativeView] {
      addSubview(view)
    }
    picker.items = { [weak self] in self?.tabMenuItems() ?? [] }
    more.items = { [weak self] in self?.actionMenuItems() ?? [] }
    let actionsLabel = String(localized: "Pane Actions")
    #if os(macOS)
      picker.cell?.lineBreakMode = .byTruncatingTail
      more.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
      more.configureAccessibility(label: actionsLabel)
      badge.font = .monospacedDigit(
        size: NativeFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
    #else
      picker.contentHorizontalAlignment = .leading
      more.show(actionsLabel, symbol: "ellipsis.circle", iconOnly: true)
      updateTouchFonts()
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
        view.updateTouchFonts()
        view.requestLayout()
      }
    #endif
    configureAccessibility(role: .group)
    updateAppearance()
  }

  func show(_ next: PaneHeaderControls, mirrored: Bool, enabled: Bool) {
    let previous = controls?.state
    controls = next
    let state = next.state
    setControlsEnabled(enabled)
    guard state != previous || self.mirrored != mirrored else { return }
    self.mirrored = mirrored
    if previous?.focused != state.focused {
      picker.configureAccessibility(selected: state.focused)
      updateAppearance()
    }
    badge.value = String(state.number)
    badge.configureAccessibility(label: String(localized: "Pane \(state.number)"))
    updatePicker(state, previous: previous)
    let tabHelp = String(localized: "Choose a tab for pane \(state.number)")
    picker.configureAccessibility(
      id: "workspace-pane-tab-\(state.id)",
      label: String(localized: "Pane \(state.number), \(state.title)"), help: tabHelp)
    picker.setToolTip(tabHelp)
    let moreHelp = String(localized: "Actions for pane \(state.number)")
    more.configureAccessibility(id: "workspace-pane-actions-\(state.id)", help: moreHelp)
    more.setToolTip(moreHelp)
    let hideHelp = String(localized: "Hide pane \(state.number) and keep its tab open")
    hide.configureAccessibility(id: "workspace-pane-hide-\(state.id)", help: hideHelp)
    hide.setHelp(hideHelp)
    let closeHelp =
      state.canClose
      ? state.closeLabel : String(localized: "Close this pane and keep the session tab open")
    close.configureAccessibility(
      id: "workspace-pane-close-\(state.id)", label: state.closeLabel, help: closeHelp)
    close.setHelp(closeHelp)
    requestLayout()
  }

  private func setControlsEnabled(_ enabled: Bool) {
    #if os(iOS)
      isUserInteractionEnabled = enabled
    #endif
    guard picker.isEnabled != enabled else { return }
    for button in [right, down, hide, close] { button.isEnabled = enabled }
    picker.isEnabled = enabled
    more.isEnabled = enabled
  }

  private func updatePicker(_ state: PaneHeaderState, previous: PaneHeaderState?) {
    #if os(macOS)
      if previous?.symbol != state.symbol {
        picker.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil)
      }
      if previous?.title != state.title { picker.title = state.title }
      picker.alignment = mirrored ? .right : .left
      picker.imagePosition = mirrored ? .imageRight : .imageLeft
    #else
      if previous?.title != state.title || previous?.symbol != state.symbol {
        picker.show(state.title, symbol: state.symbol)
        picker.configuration?.titleLineBreakMode = .byTruncatingTail
        updateTouchFonts()
      }
    #endif
  }

  private func updateAppearance() {
    badge.setSurface(background: .quaternaryFill, cornerRadius: 3, continuous: false)
    rule.setSurface(
      background: controls?.state.focused == true ? .controlAccent : .separator)
  }

  #if os(macOS)
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateAppearance()
    }
  #else
    private func updateTouchFonts() {
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
      badge.font = .monospacedDigit(size: caption.pointSize, weight: .semibold)
      let pickerFont = UIFont.preferredFont(
        forTextStyle: .subheadline, compatibleWith: traitCollection)
      let symbols = UIImage.SymbolConfiguration(font: caption)
      picker.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer
      {
        var attributes = $0
        attributes.font = pickerFont
        return attributes
      }
      for button in [picker, right, down, hide, more, close] as [UIButton] {
        button.configuration?.preferredSymbolConfigurationForImage = symbols
      }
    }

    override func tintColorDidChange() {
      super.tintColorDidChange()
      updateAppearance()
    }
  #endif

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      backdrop.place(in: rect)
    #endif
    guard let state = controls?.state else { return }
    #if os(iOS)
      let collapsed =
        rect.width < 280 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
    #else
      let collapsed = rect.width < 280
      let rtl = mirrored
    #endif
    let buttons: [NativeView] =
      collapsed
      ? [more, close] : (state.canClose ? [right, down, hide, close] : [right, down, close])
    if buttons != visibleButtons {
      visibleButtons = buttons
      for button in [right, down, hide, more, close] as [NativeView] {
        let visible = buttons.contains(button)
        button.isHidden = !visible
        button.configureAccessibility(isElement: visible)
      }
      let children: [NativeView] = [badge, picker] + buttons
      #if os(macOS)
        setAccessibilityChildren(children)
        setAccessibilityChildrenInNavigationOrder(children)
      #else
        accessibilityElements = children
      #endif
    }
    let frames = PaneHeaderFrames(
      bounds: rect, badgeSize: badge.intrinsicContentSize, actionCount: buttons.count,
      mirrored: rtl)
    badge.place(in: frames.badge)
    picker.place(in: frames.picker)
    for (index, button) in buttons.enumerated() { button.place(in: frames.action(at: index)) }
    rule.place(in: CGRect(x: 0, y: rect.height - 1, width: rect.width, height: 1))
  }

  private func tabMenuItems() -> [NativeMenuItem] {
    guard let controls else { return [] }
    let paneID = controls.state.id
    return controls.tabChoices().map { choice in
      NativeMenuItem(
        title: choice.title, symbol: choice.symbol, identifier: choice.id,
        isSelected: choice.isCurrent
      ) { [weak self] in
        guard let self, self.picker.isEnabled, self.controls?.state.id == paneID else { return }
        self.controls?.store.showTab(choice.id, inPane: paneID)
      }
    }
  }

  private func actionMenuItems() -> [NativeMenuItem] {
    guard let controls else { return [] }
    let paneID = controls.state.id
    let commands: [PaneHeaderAction] =
      controls.state.canClose ? [.splitRight, .splitDown, .hide] : [.splitRight, .splitDown]
    return commands.map { command in
      NativeMenuItem(title: command.title, symbol: command.symbol) { [weak self] in
        guard let self, self.picker.isEnabled, self.controls?.state.id == paneID else { return }
        self.controls?.perform(command)
      }
    }
  }
}
