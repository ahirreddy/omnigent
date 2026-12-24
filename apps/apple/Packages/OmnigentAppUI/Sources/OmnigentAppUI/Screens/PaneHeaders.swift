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
  #if os(macOS)
    private var header: MacPaneHeaderBar?
  #else
    private var header: PaneHeaderBar?
  #endif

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
      #if os(iOS)
        let compact = self.traitCollection.horizontalSizeClass == .compact
      #else
        let compact = false
      #endif
      guard !compact, let model = self.pane.header() else {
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

// MARK: - Mac Pane Header

#if os(macOS)
  extension PaneHeaderControls {
    func makeView(in context: NativeViewContext) -> MacPaneHeaderBar {
      let bar = MacPaneHeaderBar(frame: .zero)
      update(bar, in: context)
      return bar
    }

    func update(_ view: MacPaneHeaderBar, in context: NativeViewContext) {
      view.show(self, mirrored: context.isRightToLeft, enabled: context.isEnabled)
    }
  }

  final class MacPaneHeaderBar: NSVisualEffectView {
    private var controls: PaneHeaderControls?
    private let badge = NSTextField(labelWithString: "")
    private let picker = PaneMenuButton()
    private let more = PaneMenuButton()
    private let right = MacActionButton()
    private let down = MacActionButton()
    private let hide = MacActionButton()
    private let close = MacActionButton()
    private var mirrored = false
    private var visibleButtons: [NSButton] = []
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      material = .headerView
      blendingMode = .withinWindow
      badge.font = .monospacedDigitSystemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
      badge.alignment = .center
      badge.wantsLayer = true
      badge.layer?.cornerRadius = 3
      for view in [badge, picker, right, down, hide, more, close] { addSubview(view) }
      for button in [picker, right, down, hide, more, close] {
        button.isBordered = false
        button.controlSize = .small
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.setAccessibilityElement(true)
      }
      picker.cell?.lineBreakMode = .byTruncatingTail
      picker.provider = { [weak self] in self?.tabMenu() }
      more.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
      more.setAccessibilityLabel(String(localized: "Pane Actions"))
      more.provider = { [weak self] in self?.actionMenu() }
      install(right, .splitRight)
      install(down, .splitDown)
      install(hide, .hide)
      install(close, .close)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func install(_ button: NSButton, _ command: PaneHeaderAction) {
      button.title = ""
      button.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
      button.setAccessibilityLabel(command.title)
      button.toolTip = command.title
      button.tag = command.rawValue
      button.target = self
      button.action = #selector(performCommand(_:))
    }

    func show(_ next: PaneHeaderControls, mirrored: Bool, enabled: Bool) {
      let previous = controls?.state
      controls = next
      let state = next.state
      if picker.isEnabled != enabled {
        for button in [picker, right, down, hide, more, close] { button.isEnabled = enabled }
      }
      guard state != previous || self.mirrored != mirrored else { return }
      if previous?.focused != state.focused {
        picker.setAccessibilitySelected(state.focused)
        needsDisplay = true
      }
      self.mirrored = mirrored
      badge.stringValue = String(state.number)
      badge.setAccessibilityLabel(String(localized: "Pane \(state.number)"))
      badge.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
      if previous?.symbol != state.symbol {
        picker.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil)
      }
      if previous?.title != state.title { picker.title = state.title }
      picker.alignment = mirrored ? .right : .left
      picker.imagePosition = mirrored ? .imageRight : .imageLeft
      picker.setAccessibilityLabel(String(localized: "Pane \(state.number), \(state.title)"))
      picker.setAccessibilityIdentifier("workspace-pane-tab-\(state.id)")
      picker.toolTip = String(localized: "Choose a tab for pane \(state.number)")
      more.setAccessibilityIdentifier("workspace-pane-actions-\(state.id)")
      more.toolTip = String(localized: "Actions for pane \(state.number)")
      hide.setAccessibilityIdentifier("workspace-pane-hide-\(state.id)")
      hide.toolTip = String(localized: "Hide pane \(state.number) and keep its tab open")
      close.setAccessibilityIdentifier("workspace-pane-close-\(state.id)")
      close.setAccessibilityLabel(state.closeLabel)
      close.toolTip =
        state.canClose
        ? state.closeLabel : String(localized: "Close this pane and keep the session tab open")
      needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      badge.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
      needsDisplay = true
    }

    override func layout() {
      super.layout()
      guard let state = controls?.state else { return }
      let buttons =
        bounds.width < 280
        ? [more, close] : (state.canClose ? [right, down, hide, close] : [right, down, close])
      if buttons != visibleButtons {
        visibleButtons = buttons
        for button in [right, down, hide, more, close] {
          let visible = buttons.contains(button)
          button.isHidden = !visible
          button.setAccessibilityElement(visible)
        }
        let children: [NSView] = [badge, picker] + buttons
        setAccessibilityChildren(children)
        setAccessibilityChildrenInNavigationOrder(children)
      }
      let frames = PaneHeaderFrames(
        bounds: bounds, badgeSize: badge.intrinsicContentSize, actionCount: buttons.count,
        mirrored: mirrored)
      badge.frame = frames.badge
      picker.frame = frames.picker
      for (index, button) in buttons.enumerated() { button.frame = frames.action(at: index) }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      (controls?.state.focused == true ? NSColor.controlAccentColor : NSColor.separatorColor)
        .setFill()
      NSBezierPath.fill(CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1))
    }

    private func tabMenu() -> NSMenu? {
      guard let controls else { return nil }
      let menu = NSMenu()
      for choice in controls.tabChoices() {
        let item = menu.addItem(
          withTitle: choice.title, action: #selector(selectTab(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = controls.state.id
        item.identifier = NSUserInterfaceItemIdentifier(choice.id)
        item.image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil)
        item.state = choice.isCurrent ? .on : .off
      }
      return menu
    }

    private func actionMenu() -> NSMenu? {
      guard let controls else { return nil }
      let menu = NSMenu()
      let commands: [PaneHeaderAction] =
        controls.state.canClose ? [.splitRight, .splitDown, .hide] : [.splitRight, .splitDown]
      for command in commands {
        let item = menu.addItem(
          withTitle: command.title, action: #selector(performMenuCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = controls.state.id
        item.tag = command.rawValue
        item.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
      }
      return menu
    }

    @objc private func selectTab(_ sender: NSMenuItem) {
      guard picker.isEnabled, let controls, let pane = sender.representedObject as? String,
        controls.state.id == pane, let id = sender.identifier?.rawValue
      else { return }
      controls.store.showTab(id, inPane: pane)
    }

    @objc private func performCommand(_ sender: NSButton) {
      if let action = PaneHeaderAction(rawValue: sender.tag) { controls?.perform(action) }
    }

    @objc private func performMenuCommand(_ sender: NSMenuItem) {
      guard picker.isEnabled, let controls, let pane = sender.representedObject as? String,
        controls.state.id == pane, let action = PaneHeaderAction(rawValue: sender.tag)
      else { return }
      controls.perform(action)
    }
  }

  private final class PaneMenuButton: MacActionButton {
    var provider: (() -> NSMenu?)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      target = self
      action = #selector(openMenu)
      setAccessibilityRole(.popUpButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func menu(for event: NSEvent) -> NSMenu? { isEnabled ? provider?() : nil }

    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, !isHiddenOrHasHiddenAncestor, let menu = provider?() else { return false }
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
      return true
    }

    @objc private func openMenu() { _ = accessibilityPerformShowMenu() }
  }
#endif

// MARK: - Mac Action Button

#if os(macOS)
  class MacActionButton: NSButton {
    override func accessibilityPerformPress() -> Bool {
      isEnabled && !isHiddenOrHasHiddenAncestor && sendAction(action, to: target)
    }
  }
#endif

// MARK: - Mobile Pane Header

#if os(iOS)
  extension PaneHeaderControls {
    func makeView(in context: NativeViewContext) -> PaneHeaderBar {
      let bar = PaneHeaderBar(frame: .zero)
      update(bar, in: context)
      return bar
    }

    func update(_ view: PaneHeaderBar, in context: NativeViewContext) {
      view.isUserInteractionEnabled = context.isEnabled
      view.show(self)
    }

    func tabActions() -> [UIAction] {
      tabChoices().map { choice in
        UIAction(
          title: choice.title, image: UIImage(systemName: choice.symbol),
          state: choice.isCurrent ? .on : .off
        ) { _ in store.showTab(choice.id, inPane: state.id) }
      }
    }
  }

  final class PaneHeaderBar: UIView {
    private var controls: PaneHeaderControls?
    private let badge = UILabel()
    private let picker = UIButton(type: .system)
    private let right = UIButton(type: .system)
    private let down = UIButton(type: .system)
    private let hide = UIButton(type: .system)
    private let more = UIButton(type: .system)
    private let close = UIButton(type: .system)
    private let rule = UIView()
    private var visibleButtons: [UIButton] = []

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .secondarySystemBackground
      badge.textAlignment = .center
      badge.adjustsFontForContentSizeCategory = true
      badge.backgroundColor = .quaternarySystemFill
      badge.layer.cornerRadius = 3
      badge.clipsToBounds = true
      badge.isAccessibilityElement = true
      rule.isUserInteractionEnabled = false
      for view in [badge, picker, right, down, hide, more, close, rule] { addSubview(view) }
      picker.showsMenuAsPrimaryAction = true
      picker.contentHorizontalAlignment = .leading
      picker.titleLabel?.lineBreakMode = .byTruncatingTail
      picker.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] completion in
          completion(self?.controls?.tabActions() ?? [])
        }
      ])
      install(right, .splitRight)
      install(down, .splitDown)
      install(hide, .hide)
      install(close, .close)
      more.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
      more.accessibilityLabel = String(localized: "Pane Actions")
      more.showsMenuAsPrimaryAction = true
      updateFonts()
      let traits = [UITraitPreferredContentSizeCategory.self]
      registerForTraitChanges(traits) { (view: Self, _) in
        view.updateFonts()
        view.setNeedsLayout()
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func install(_ button: UIButton, _ action: PaneHeaderAction) {
      let image = UIImage(systemName: action.symbol)
      button.setImage(image, for: .normal)
      button.accessibilityLabel = action.title
      button.addAction(
        UIAction(title: action.title, image: image) { [weak self] _ in
          self?.controls?.perform(action)
        }, for: .primaryActionTriggered)
    }

    private func updateFonts() {
      let font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
      badge.font = .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .semibold)
      picker.titleLabel?.font = .preferredFont(
        forTextStyle: .subheadline, compatibleWith: traitCollection)
      let symbols = UIImage.SymbolConfiguration(font: font)
      for button in [picker, right, down, hide, more, close] {
        button.setPreferredSymbolConfiguration(symbols, forImageIn: .normal)
      }
    }

    func show(_ next: PaneHeaderControls) {
      let previous = controls?.state
      controls = next
      let state = next.state
      guard state != previous else { return }
      if previous?.id != state.id || previous?.canClose != state.canClose {
        let available = state.canClose ? [right, down, hide] : [right, down]
        let commands = available.map { button in
          let action: UIActionHandler = { [weak button] _ in
            button?.sendActions(for: .primaryActionTriggered)
          }
          return UIAction(
            title: button.accessibilityLabel ?? "", image: button.image(for: .normal),
            handler: action)
        }
        more.menu = UIMenu(children: commands)
        picker.accessibilityIdentifier = "workspace-pane-tab-\(state.id)"
        more.accessibilityIdentifier = "workspace-pane-actions-\(state.id)"
        hide.accessibilityIdentifier = "workspace-pane-hide-\(state.id)"
        close.accessibilityIdentifier = "workspace-pane-close-\(state.id)"
      }
      if previous?.focused != state.focused {
        rule.backgroundColor = state.focused ? tintColor : .separator
        if state.focused {
          picker.accessibilityTraits.insert(.selected)
        } else {
          picker.accessibilityTraits.remove(.selected)
        }
      }
      if previous?.title != state.title { picker.setTitle(" \(state.title)", for: .normal) }
      if previous?.symbol != state.symbol {
        picker.setImage(UIImage(systemName: state.symbol), for: .normal)
      }
      picker.accessibilityLabel = String(localized: "Pane \(state.number), \(state.title)")
      picker.accessibilityHint = String(localized: "Choose a tab for pane \(state.number)")
      badge.text = String(state.number)
      badge.accessibilityLabel = String(localized: "Pane \(state.number)")
      more.accessibilityHint = String(localized: "Actions for pane \(state.number)")
      close.accessibilityLabel = state.closeLabel
      close.accessibilityHint =
        state.canClose ? nil : String(localized: "Close this pane and keep the session tab open")
      hide.accessibilityHint = String(localized: "Hide pane \(state.number) and keep its tab open")
      setNeedsLayout()
    }

    override func tintColorDidChange() {
      super.tintColorDidChange()
      if controls?.state.focused == true { rule.backgroundColor = tintColor }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let state = controls?.state else { return }
      let collapsed =
        bounds.width < 280 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      let buttons =
        collapsed
        ? [more, close] : (state.canClose ? [right, down, hide, close] : [right, down, close])
      if buttons != visibleButtons {
        visibleButtons = buttons
        for button in [right, down, hide, more, close] {
          button.isHidden = !buttons.contains(button)
        }
        accessibilityElements = [badge, picker] + buttons
      }
      let frames = PaneHeaderFrames(
        bounds: bounds, badgeSize: badge.intrinsicContentSize, actionCount: buttons.count,
        mirrored: effectiveUserInterfaceLayoutDirection == .rightToLeft)
      badge.frame = frames.badge
      picker.frame = frames.picker
      for (index, button) in buttons.enumerated() { button.frame = frames.action(at: index) }
      rule.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
    }
  }
#endif
