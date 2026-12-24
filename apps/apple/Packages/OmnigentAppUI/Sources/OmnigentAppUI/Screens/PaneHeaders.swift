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
    installPlatformObservers()
    registerPreview()
    attachmentDidChange = { [weak self] attached in
      if attached { self?.refreshHeader() } else { self?.observation.cancel() }
    }
    refreshHeader()
  }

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

  private func refreshHeader() {
    guard !context.isTabContentHidden else {
      observation.cancel()
      return
    }
    observation.observe { [weak self] in
      guard let self else { return }
      guard !isCompactHorizontal, let model = pane.header() else {
        header?.removeFromSuperview()
        header = nil
        requestLayout()
        return
      }
      if let header {
        model.update(header, in: context)
      } else {
        let header = model.makeView(in: context)
        self.header = header
        addSubview(header)
      }
      requestLayout()
    }
  }

  override func arrange(in rect: CGRect) {
    let height = header == nil ? 0 : min(rect.height, headerExtent)
    header?.place(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height))
    body.place(
      in: CGRect(
        x: rect.minX, y: rect.minY + height, width: rect.width, height: rect.height - height))
  }
}

extension PaneSurface {
  #if os(iOS)
    fileprivate func installPlatformObservers() {
      registerForTraitChanges([
        UITraitHorizontalSizeClass.self, UITraitPreferredContentSizeCategory.self,
      ]) { (view: Self, _) in
        view.refreshHeader()
      }
    }

    fileprivate func registerPreview() {
      let content = pane.tab.content
      let allowed =
        content.kind.allowsOverviewPicture
        && content.conversationID.map { pane.session.tabs.viewMode($0) != .terminal } != false
      context.registerTabPreview(of: body, id: pane.tab.id, allowed: allowed)
    }

    fileprivate var headerExtent: CGFloat {
      UIFontMetrics(forTextStyle: .caption1).scaledValue(for: 27, compatibleWith: traitCollection)
    }
  #else
    fileprivate func installPlatformObservers() {}
    fileprivate func registerPreview() {}
    fileprivate var headerExtent: CGFloat { 27 }
  #endif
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

final class PaneHeaderBar: NativeLayoutView {
  private var controls: PaneHeaderControls?
  fileprivate let platform = PaneHeaderPlatform()
  fileprivate let badge = NativeLabel("", lines: 1)
  fileprivate let picker = PaneMenuTrigger(frame: .zero)
  fileprivate let more = PaneMenuTrigger(frame: .zero)
  fileprivate let right = PaneHeaderBar.actionButton(.splitRight)
  fileprivate let down = PaneHeaderBar.actionButton(.splitDown)
  fileprivate let hide = PaneHeaderBar.actionButton(.hide)
  fileprivate let close = PaneHeaderBar.actionButton(.close)
  fileprivate let rule = NativeView(frame: .zero)
  fileprivate var mirrored = false
  private var visibleButtons: [NativeView] = []

  private static func actionButton(_ action: PaneHeaderAction) -> NativeButton {
    NativeButton(action.title, symbol: action.symbol, iconOnly: true)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    rule.setInteractionEnabled(false)
    badge.align(.center)
    badge.configureAccessibility(isElement: true)
    let actionMap: [(NativeButton, PaneHeaderAction)] = [
      (right, .splitRight), (down, .splitDown), (hide, .hide), (close, .close),
    ]
    for (button, command) in actionMap {
      button.onPress = { [weak self] in self?.controls?.perform(command) }
      button.setHelp(command.title)
      button.configureAccessibility(isElement: true)
      button.applyCompactChrome()
    }
    configurePlatformChrome(actionsLabel: String(localized: "Pane Actions"))
    for view in [badge, picker, right, down, hide, more, close, rule] as [NativeView] {
      addSubview(view)
    }
    picker.items = { [weak self] in self?.tabMenuItems() ?? [] }
    more.items = { [weak self] in self?.actionMenuItems() ?? [] }
    configureAccessibility(role: .group)
    onAppearanceChange { [weak self] in self?.updateAppearance() }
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
    setInteractionEnabled(enabled)
    guard picker.isEnabled != enabled else { return }
    for button in [right, down, hide, close] { button.isEnabled = enabled }
    picker.isEnabled = enabled
    more.isEnabled = enabled
  }

  fileprivate func updateAppearance() {
    badge.setSurface(background: .quaternaryFill, cornerRadius: 3, continuous: false)
    rule.setSurface(background: controls?.state.focused == true ? .controlAccent : .separator)
  }

  override func arrange(in rect: CGRect) {
    let layout = arrangePlatform(in: rect)
    guard let state = controls?.state else { return }
    let buttons: [NativeView] =
      layout.collapsed
      ? [more, close] : (state.canClose ? [right, down, hide, close] : [right, down, close])
    if buttons != visibleButtons {
      visibleButtons = buttons
      for button in [right, down, hide, more, close] as [NativeView] {
        let visible = buttons.contains(button)
        button.isHidden = !visible
        button.configureAccessibility(isElement: visible)
      }
      setAccessibleElements([badge, picker] + buttons)
    }
    let frames = PaneHeaderFrames(
      bounds: rect, badgeSize: badge.intrinsicContentSize, actionCount: buttons.count,
      mirrored: layout.rtl)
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
        guard let self, picker.isEnabled, self.controls?.state.id == paneID else { return }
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
        guard let self, picker.isEnabled, self.controls?.state.id == paneID else { return }
        self.controls?.perform(command)
      }
    }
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

  @MainActor private struct PaneHeaderPlatform {
    let backdrop = NativeBlurSurface(style: .popover)
  }

  extension PaneHeaderBar {
    fileprivate func configurePlatformChrome(actionsLabel: String) {
      platform.backdrop.effectView.material = .headerView
      platform.backdrop.effectView.blendingMode = .withinWindow
      addSubview(platform.backdrop)
      picker.cell?.lineBreakMode = .byTruncatingTail
      more.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
      more.configureAccessibility(label: actionsLabel)
      badge.font = .monospacedDigit(
        size: NativeFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
    }

    fileprivate func updatePicker(_ state: PaneHeaderState, previous: PaneHeaderState?) {
      if previous?.symbol != state.symbol {
        picker.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil)
      }
      if previous?.title != state.title { picker.title = state.title }
      picker.alignment = mirrored ? .right : .left
      picker.imagePosition = mirrored ? .imageRight : .imageLeft
    }

    fileprivate func arrangePlatform(in rect: CGRect) -> (collapsed: Bool, rtl: Bool) {
      platform.backdrop.place(in: rect)
      return (rect.width < 280, mirrored)
    }
  }
#else
  private typealias PaneMenuTrigger = NativeMenuButton
  @MainActor private struct PaneHeaderPlatform {}

  extension PaneHeaderBar {
    fileprivate func configurePlatformChrome(actionsLabel: String) {
      setSurface(background: .surfaceFill)
      badge.clipsToBounds = true
      picker.contentHorizontalAlignment = .leading
      more.show(actionsLabel, symbol: "ellipsis.circle", iconOnly: true)
      updateTouchFonts()
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
        view.updateTouchFonts()
        view.requestLayout()
      }
    }

    fileprivate func updatePicker(_ state: PaneHeaderState, previous: PaneHeaderState?) {
      guard previous?.title != state.title || previous?.symbol != state.symbol else { return }
      picker.show(state.title, symbol: state.symbol)
      picker.configuration?.titleLineBreakMode = .byTruncatingTail
      updateTouchFonts()
    }

    fileprivate func arrangePlatform(in rect: CGRect) -> (collapsed: Bool, rtl: Bool) {
      (
        rect.width < 280 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory,
        isLayoutRightToLeft
      )
    }

    private func updateTouchFonts() {
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
      badge.font = .monospacedDigit(size: caption.pointSize, weight: .semibold)
      let pickerFont = UIFont.preferredFont(
        forTextStyle: .subheadline, compatibleWith: traitCollection)
      let symbols = UIImage.SymbolConfiguration(font: caption)
      picker.configuration?.titleTextAttributesTransformer =
        UIConfigurationTextAttributesTransformer {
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
  }
#endif
