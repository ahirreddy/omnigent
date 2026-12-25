import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
  typealias MacTabModeButtons = TabModeSwitchView
  typealias MacTabOverflowFade = TabOverflowFadeMask
  typealias MacTabOverviewMenu = TabOverviewMenu
#else
  import UIKit
  typealias MobileTabModeSwitch = TabModeSwitchView
  typealias MobileTabOverviewMenu = TabOverviewMenu
#endif

class PassthroughLayoutView: NativeLayoutView {
  var hitTestDelegateView: NativeView? { nil }
  var passesAllHits: Bool { false }
}

struct TabThemeAppearance: Equatable {
  let scheme: InterfaceScheme
  let contrast: InterfaceContrast
  let theme: OmnigentTheme
  let textSize: InterfaceTextSize
  let locale: Locale
  let layoutDirection: InterfaceDirection
  let reduceMotion: Bool
  let active: Bool

  init(_ values: NativeViewContext) {
    scheme = values.colorScheme
    contrast = values.colorSchemeContrast
    theme = values.omnigentTheme
    textSize = values.dynamicTypeSize
    locale = values.locale
    layoutDirection = values.layoutDirection
    reduceMotion = values.accessibilityReduceMotion
    active = values.appearsActive && values.windowIsActive
  }
}

final class TabPaneBadgeLabel: NativeLayoutView {
  private let label: NativeLabel

  init(fontSize: CGFloat) {
    label = NativeLabel(font: .monospacedDigit(size: fontSize, weight: .semibold), lines: 1)
    super.init(frame: .zero)
    label.align(.center)
    addSubview(label)
    setSurface(background: .quaternaryFill, cornerRadius: 3, continuous: false)
    clipsToBounds = true
    configureAccessibility(isElement: false)
    setInteractionEnabled(false)
    setRequiredHorizontalCompression()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    label.contentSizeThatFits(width: limit.width, height: limit.height)
  }

  func show(_ number: Int?) {
    isHidden = number == nil
    if let number { label.value = String(number) }
  }
}

final class TabFaceIcon: NativeLayoutView {
  private let symbol = NativeIcon()

  private struct Marks {
    let pinned = NativeView(frame: .zero)
    let profile = NativeView(frame: .zero)
    let agent = NativeIcon()

    init(in owner: NativeView) {
      for child in [pinned, agent, profile] as [NativeView] {
        child.configureAccessibility(isElement: false)
        child.setInteractionEnabled(false)
        owner.addSubview(child)
      }
      TabPlatform.configureAgentBadgeIcon(agent)
    }
  }

  private var marks: Marks?
  private var data: Data?
  private var favicon: NativeImage?
  private var lastKind: TabKind?
  private var lastControl: TabAgentControl?

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    configureAccessibility(isElement: false)
    setInteractionEnabled(false)
    setRequiredHorizontalCompression()
    addSubview(symbol)
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: Theme.Control.icon, height: Theme.Control.icon)
  }

  func show(_ tab: TabItemState, selected: Bool, environment: NativeViewContext) {
    let newIcon = data != tab.favicon
    if newIcon {
      data = tab.favicon
      favicon = data.flatMap(NativeImage.originalData(_:))
    }
    if newIcon || lastKind != tab.kind {
      symbol.image =
        favicon ?? NativeImage.symbol(tab.kind.systemImage, pointSize: 12, weight: .medium)
      lastKind = tab.kind
    }
    let tint: NativeColor = selected ? .primaryLabel : .secondaryLabel
    symbol.setTint(favicon == nil ? tint : TabPlatform.faviconTint(tint))
    let dot = tab.isPinned ? tab.status.pinnedDotColor : nil
    if marks == nil, dot != nil || tab.profileColor != nil || tab.agentControl != nil {
      marks = Marks(in: self)
      requestLayout()
    }
    guard let marks else { return }
    let surface = ThemeColor.surface.resolve(in: environment)
    marks.pinned.isHidden = dot == nil
    marks.pinned.setSurface(
      background: dot?.resolve(in: environment), cornerRadius: 3, continuous: false)
    marks.profile.isHidden = tab.profileColor == nil
    marks.profile.setSurface(
      background: tab.profileColor?.resolved(in: environment), border: surface, borderWidth: 1,
      cornerRadius: 3, continuous: false)
    marks.agent.isHidden = tab.agentControl == nil
    if let control = tab.agentControl {
      if control != lastControl {
        marks.agent.image = NativeImage.symbol(control.badgeSymbol, pointSize: 7, weight: .bold)
      }
      let activeFill: NativeColor =
        control == .active ? NativeColor.systemAccent.resolved(in: environment) : surface
      marks.agent.setTint(control == .active ? .white : .secondaryLabel)
      marks.agent.setSurface(
        background: activeFill, border: .separator, borderWidth: 0.5, cornerRadius: 5.5,
        continuous: false)
    }
    lastControl = tab.agentControl
  }

  override func arrange(in rect: CGRect) {
    symbol.place(in: rect)
    guard let marks else { return }
    let rtl = isLayoutRightToLeft
    marks.pinned.place(x: rtl ? -3 : rect.maxX - 3, y: -2, width: 6, height: 6)
    marks.profile.place(x: rtl ? -3 : rect.maxX - 3, y: rect.maxY - 4, width: 6, height: 6)
    marks.agent.place(x: rtl ? rect.maxX - 7 : -4, y: -3, width: 11, height: 11)
  }
}

final class TabStatusMarkView: NativeLayoutView {
  private let glyph = NativeIcon()
  private var spinner: NativeSpinner?
  private var pulse: LoopingLayerHost?
  private var lastStatus: TabStatus?
  private(set) var preferredWidth: CGFloat = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(isElement: false)
    setInteractionEnabled(false)
    addSubview(glyph)
  }

  func show(_ status: TabStatus, environment: NativeViewContext) {
    preferredWidth = status == .none ? 0 : 12
    isHidden = status == .none
    let isBusy = status == .running || status == .loading
    let showSpinner = TabPlatform.showsStatusSpinner(
      isBusy: isBusy, reduceMotion: environment.accessibilityReduceMotion)
    let showNeedsIcon = TabPlatform.showsNeedsYouGlyph(for: status)
    if showSpinner {
      let indicator = spinner ?? NativeSpinner(size: .mini)
      if spinner == nil {
        addSubview(indicator)
        spinner = indicator
      }
      indicator.isSpinning = true
    } else {
      spinner?.removeFromSuperview()
      spinner = nil
    }
    let showDot =
      status == .terminalActivity || status == .unread
      || (!showNeedsIcon && status == .needsYou) || (isBusy && !showSpinner)
    if showDot {
      let host = pulse ?? LoopingLayerHost()
      if pulse == nil {
        addSubview(host)
        pulse = host
      }
      let shape = LoopingShape.dot(diameter: 7)
      let tone: ThemeColor =
        status == .needsYou ? Theme.attention : (status == .unread ? Theme.unread : Theme.running)
      host.configure(
        shape: shape, motion: .fade(low: 0.3, duration: 0.7),
        colors: LoopingColors(tone, for: shape, in: environment),
        isAnimating: status == .terminalActivity && !environment.accessibilityReduceMotion
          && environment.appearsActive && environment.windowIsActive)
    } else {
      pulse?.removeFromSuperview()
      pulse = nil
    }
    let showGlyph = status == .failed || status == .exited || showNeedsIcon
    glyph.isHidden = !showGlyph
    if showGlyph {
      if lastStatus != status {
        let name =
          status == .needsYou
          ? "hand.raised.fill"
          : (status == .failed ? "exclamationmark.triangle.fill" : "stop.circle")
        glyph.image = NativeImage.symbol(name, pointSize: status == .needsYou ? 11 : 10)
      }
      let tint: NativeColor =
        status == .needsYou
        ? Theme.attention.resolve(in: environment)
        : (status == .failed ? Theme.failure.resolve(in: environment) : .secondaryLabel)
      glyph.setTint(tint)
    }
    lastStatus = status
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    glyph.place(in: rect)
    spinner?.place(in: rect)
    pulse?.place(x: rect.midX - 3.5, y: rect.midY - 3.5, width: 7, height: 7)
  }
}

final class TabFaceView: NativeLayoutView {
  private let icon = TabFaceIcon(frame: .zero)
  private let title = NativeLabel(lines: 1)
  private var audio: NativeIcon?
  private let mark = TabStatusMarkView(frame: .zero)

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    hitTestBehavior = .ignoreAll
    setInteractionEnabled(false)
    TabPlatform.configureSingleLineTitle(title)
    for child in [icon, title, mark] as [NativeView] {
      child.configureAccessibility(isElement: false)
      child.setInteractionEnabled(false)
      addSubview(child)
    }
  }

  func show(
    _ tab: TabItemState, selected: Bool, shown: Bool, showsIcon: Bool, marks: TabFaceMarks,
    environment: NativeViewContext
  ) {
    icon.isHidden = !showsIcon
    if showsIcon { icon.show(tab, selected: selected, environment: environment) }
    title.isHidden = tab.isPinned
    if !tab.isPinned {
      title.value = tab.displayTitle
      let font = environment.font(.callout, weight: selected || shown ? .medium : .regular)
      if title.font != font { title.font = font }
      title.textColor = selected ? .primaryLabel : .secondaryLabel
    }
    if audio == nil, marks.audio {
      let speaker = NativeIcon(
        symbol: "speaker.wave.2.fill", pointSize: 10, tintColor: .secondaryLabel)
      speaker.configureAccessibility(isElement: false)
      speaker.setInteractionEnabled(false)
      addSubview(speaker)
      audio = speaker
    }
    audio?.isHidden = !marks.audio
    mark.show(marks.status, environment: environment)
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    let spacing = Theme.Spacing.small - 2
    let rtl = isLayoutRightToLeft
    func slot(_ offset: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
      CGRect(
        x: rtl ? rect.width - offset - width : offset,
        y: ((rect.height - height) / 2).rounded(), width: width, height: height)
    }
    var leading: CGFloat = 0
    var trailing = rect.width
    if !icon.isHidden {
      let size = Theme.Control.icon
      icon.place(in: slot(0, width: size, height: size))
      leading += size + spacing
    }
    let statusWidth = mark.preferredWidth
    if statusWidth > 0 {
      trailing -= statusWidth
      mark.place(in: slot(trailing, width: statusWidth, height: statusWidth))
    }
    if let audio, !audio.isHidden {
      if statusWidth > 0 { trailing -= Theme.Spacing.extraSmall }
      trailing -= 13
      audio.place(in: slot(trailing, width: 13, height: 13))
    }
    if !title.isHidden {
      if statusWidth > 0 || audio?.isHidden == false { trailing -= spacing }
      title.place(
        in: slot(
          leading, width: max(0, trailing - leading), height: title.intrinsicContentSize.height))
    }
  }
}

final class TabModeSwitchView: PassthroughLayoutView {
  fileprivate let chat = TabPlatform.makeModeButton()
  fileprivate let terminal = TabPlatform.makeModeButton()
  private let pill = CALayer()
  private var selected: SessionViewMode?
  private var accent = NativeColor.clear
  private var background = NativeColor.clear
  var choose: ((SessionViewMode) -> Void)?
  var accessibilityButtons: [ContentButton] { [chat, terminal] }

  convenience init(choose: @escaping (SessionViewMode) -> Void) {
    self.init(frame: .zero)
    self.choose = choose
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    pill.cornerCurve = .continuous
    pill.cornerRadius = TabViewModeSwitch.radius
    pill.borderWidth = 1
    addOverlayLayer(pill)
    configure(chat, side: .chat)
    configure(terminal, side: .terminal)
    configureAccessibility(
      id: TabViewModeSwitch.groupIdentifier, label: TabViewModeSwitch.label, role: .group,
      isElement: true)
    setAccessibleElements([chat, terminal])
  }

  private func configure(_ button: ContentButton, side: SessionViewMode) {
    let help = TabViewModeSwitch.help(side)
    button.configureAccessibility(
      id: TabViewModeSwitch.identifier(side), label: side.title, help: help)
    button.setToolTip(help)
    configureModeButton(button, side: side)
    addSubview(button)
  }

  func show(_ mode: SessionViewMode, in environment: NativeViewContext) {
    show(mode, environment: environment, hoverColor: nil)
  }

  func show(_ mode: SessionViewMode, environment: NativeViewContext, hoverColor: NativeColor? = nil)
  {
    let fill = hoverColor ?? ThemeColor.hover.resolve(in: environment)
    let tint = TabPlatform.tabModeAccent(in: environment)
    let selectionChanged = selected != mode
    let tintChanged = tint != accent
    if fill != background {
      background = fill
      setSurface(background: fill, cornerRadius: TabViewModeSwitch.radius + 1)
    }
    guard selectionChanged || tintChanged else { return }
    let animated =
      selected != nil && selectionChanged && Theme.Motion.isEnabled
      && !environment.accessibilityReduceMotion
    selected = mode
    accent = tint
    for (button, side) in [(chat, SessionViewMode.chat), (terminal, .terminal)] {
      let chosen = mode == side
      if selectionChanged {
        button.setButtonImage(
          NativeImage.symbol(side.systemImage, pointSize: 12, weight: chosen ? .semibold : .regular)
        )
        button.configureAccessibility(
          value: chosen ? TabViewModeSwitch.shown : "", role: .button, selected: chosen)
      }
      button.setTint(
        chosen ? TabPlatform.tabModeSelectedTint(accent: tint) : TabPlatform.tabModeUnselectedTint()
      )
    }
    if tintChanged {
      pill.backgroundColor = tint.withAlphaComponent(TabPlatform.tabModePillFillAlpha).cgColor
      pill.borderColor = tint.withAlphaComponent(TabPlatform.tabModePillBorderAlpha).cgColor
    }
    if selectionChanged { positionPill(animated: animated) }
  }

  override func arrange(in rect: CGRect) {
    let rtl = isLayoutRightToLeft
    chat.place(in: Self.frame(for: .chat, in: rect, rightToLeft: rtl))
    terminal.place(in: Self.frame(for: .terminal, in: rect, rightToLeft: rtl))
    positionPill(animated: false)
  }

  static func frame(for side: SessionViewMode, in bounds: CGRect, rightToLeft: Bool) -> CGRect {
    let size = TabViewModeSwitch.side
    let leading = (side == .chat) != rightToLeft
    return CGRect(
      x: leading ? bounds.minX + 1 : bounds.maxX - size.width - 1,
      y: bounds.midY - size.height / 2, width: size.width, height: size.height)
  }

  private func positionPill(animated: Bool) {
    guard let selected else { return }
    let frame = selected == .chat ? chat.frame : terminal.frame
    guard !frame.isEmpty && pill.frame != frame else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(!animated)
    CATransaction.setAnimationDuration(0.16)
    CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
    pill.frame = frame
    CATransaction.commit()
  }
}

final class TabOverflowFadeMask {
  private let width: CGFloat
  private let gradient = CAGradientLayer()
  private var shownEdges = TabOverflow()

  init(width: CGFloat) {
    self.width = width
    gradient.startPoint = CGPoint(x: 0, y: 0.5)
    gradient.endPoint = CGPoint(x: 1, y: 0.5)
  }

  fileprivate func apply(bounds: CGRect, left: Bool, right: Bool, to layer: CALayer?) {
    guard bounds.width > 0, let layer else { return }
    let edges = TabOverflow(leading: left, trailing: right)
    guard edges != shownEdges || gradient.frame != bounds else { return }
    shownEdges = edges
    guard left || right else {
      if layer.mask != nil { layer.mask = nil }
      return
    }
    let edge = min(0.5, width / bounds.width)
    let opaque = NativeColor.black.cgColor
    let clear = NativeColor.clear.cgColor
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gradient.frame = bounds
    gradient.colors = [left ? clear : opaque, opaque, opaque, right ? clear : opaque]
    gradient.locations = [0, edge, 1 - edge, 1].map { .init(value: Double($0)) }
    if layer.mask !== gradient { layer.mask = gradient }
    CATransaction.commit()
  }
}

struct TabOverviewMenu: NativeControlConfiguration {
  let state: TabsState
  let actions: TabActions
  let showAll: @MainActor () -> Void

  typealias Coordinator = Void
  typealias Control = NativeMenuButton

  func makeControl(context: Context) -> NativeMenuButton { Self.makeButton() }
  func refresh(_ button: NativeMenuButton, context: Context) {
    configure(button, locale: context.environment.locale)
  }

  static func makeButton() -> NativeMenuButton {
    let button = NativeMenuButton()
    button.identify("tab-overview")
    TabPlatform.configureOverviewMenuButton(button)
    return button
  }

  func configure(_ button: NativeMenuButton, locale: Locale) {
    let count = state.tabs.count
    let label = String(localized: "Tab overview, \(count) tabs", locale: locale)
    let help = String(localized: "Search and switch tabs", locale: locale)
    button.show(label, symbol: "chevron.down", iconOnly: true, help: help)
    TabPlatform.finalizeOverviewMenuButton(button)
    button.items = { [state, actions, showAll] in
      Self.menuItems(state: state, actions: actions, showAll: showAll, locale: locale)
    }
  }

  static func menuItems(
    state: TabsState, actions: TabActions, showAll: @escaping @MainActor () -> Void, locale: Locale
  ) -> [NativeMenuItem] {
    var items: [NativeMenuItem] = state.tabs.map { tab in
      NativeMenuItem(
        title: tab.displayTitle, symbol: tab.kind.systemImage,
        isSelected: tab.id == state.selectedID
      ) { actions.select(tab.id) }
    }
    items.append(
      NativeMenuItem(
        title: String(localized: "Show All Tabs", locale: locale), symbol: "square.grid.2x2",
        separatorBefore: !state.tabs.isEmpty, perform: showAll))
    if let reopen = actions.reopenClosed {
      items.append(
        NativeMenuItem(
          title: String(localized: "Reopen Closed Tab", locale: locale),
          symbol: "arrow.uturn.backward", perform: reopen))
    }
    if !state.recentlyClosed.isEmpty {
      let heading = String(localized: "Recently Closed", locale: locale)
      for tab in state.recentlyClosed.prefix(8) {
        items.append(
          NativeMenuItem(
            title: tab.displayTitle, symbol: tab.kind.systemImage,
            identifier: "reopen-tab-\(tab.id)", isEnabled: actions.reopenTab != nil, group: heading
          ) { actions.reopenTab?(tab.id) })
      }
    }
    return items
  }
}

#if os(macOS)
  enum TabPlatform {
    nonisolated static let tabDividerHandleWidth: CGFloat = 9
    static let tabBarHeight: CGFloat = 30
    static let tabStripHeight: CGFloat = 38
    static let tabModeSwitchSide = CGSize(width: 25, height: 22)
    static let tabStripTitlebarInset: CGFloat = Theme.Spacing.extraSmall
    static let tabModePillFillAlpha: CGFloat = 0.24
    static let tabModePillBorderAlpha: CGFloat = 0.40
    static let newTabChooserMinHeight: CGFloat = 22
    static let partnerPickerID = "arrange-partner"
    static let shortcutListStyle: NativeListStyle = .plain
    static let shortcutFooterText: String? = nil
    static let refreshesSectionOriginsOnArrange = true
    static var shortcutKeysFontSize: CGFloat { NSFont.smallSystemFontSize }
    static func showsNeedsYouGlyph(for status: TabStatus) -> Bool { status == .needsYou }
    static func showsStatusSpinner(isBusy: Bool, reduceMotion: Bool) -> Bool { isBusy }
    static func tabDividerWidth(scale: CGFloat) -> CGFloat { 1 }
    static func faviconTint(_ tint: NativeColor) -> NativeColor? { nil }
    static func tabModeAccent(in context: NativeViewContext) -> NativeColor {
      context.controlAccent
    }
    static func tabModeSelectedTint(accent: NativeColor) -> NativeColor { .labelColor }
    static func tabModeUnselectedTint() -> NativeColor { .secondaryLabelColor }
    static func makeModeButton() -> ContentButton { ContentButton(frame: .zero) }
    static func configureAgentBadgeIcon(_ icon: NativeIcon) {}
    static func configureSingleLineTitle(_ label: NativeLabel) { label.usesSingleLineMode = true }
    static func configureOverviewMenuButton(_ button: NativeMenuButton) {
      button.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
      button.contentTintColor = .labelColor
    }
    static func finalizeOverviewMenuButton(_ button: NativeMenuButton) {
      button.synchronizeTitleAndSelectedItem()
    }
    static func configureSmallChooserControl(_ control: NativeView, captionFont _: NativeFont?) {
      (control as? NSControl)?.controlSize = .small
    }
    static func stylePaneEditorActionButtons(_ buttons: [NativeButton]) {}
  }

  extension PassthroughLayoutView {
    override func hitTest(_ point: NSPoint) -> NSView? {
      if passesAllHits { return nil }
      if let target = hitTestDelegateView {
        return unsafe target.hitTest(convert(point, from: superview))
      }
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }
  }

  extension TabModeSwitchView {
    fileprivate func configureModeButton(_ button: ContentButton, side _: SessionViewMode) {
      button.title = ""
      button.isBordered = false
      button.wantsLayer = true
      button.imagePosition = .imageOnly
      button.target = self
      button.action = #selector(chooseSide(_:))
    }

    @objc private func chooseSide(_ sender: ContentButton) {
      choose?(sender === chat ? .chat : .terminal)
    }
  }

  extension NativeView {
    var tabCoordinates: CGRect {
      var frame = convert(bounds, to: nil)
      frame.origin.y = (unsafe window?.contentLayoutRect.maxY ?? 0) - frame.maxY
      return frame
    }
    func setLayoutDirectionRTL(_ rtl: Bool) {}
    func setAccessibilityHidden(_ hidden: Bool) {}
    func setInteractionEnabled(_ enabled: Bool) {}
    func setRequiredHorizontalCompression() {}
    func announceLayoutChange(focusing target: NativeView) {}
    func setWindowTitle(_ title: String) { unsafe window?.title = title }
    func layerFrame(for rect: CGRect) -> CGRect { convertToLayer(rect) }
    func setAccessibilityNavigationOrder(_ elements: [NativeView]) {
      setAccessibilityChildrenInNavigationOrder(elements)
    }
    func observeCompactWidthChange(_ handler: @escaping @MainActor () -> Void) {}
    func splitCompactAndHinge() -> (compact: Bool, hinge: CGRect?) { (false, nil) }
    func addOverlayLayer(_ sublayer: CALayer) {
      wantsLayer = true
      layer?.addSublayer(sublayer)
    }
    func addLayerAnimation(_ animation: CAAnimation, forKey key: String) {
      wantsLayer = true
      layer?.add(animation, forKey: key)
    }
  }

  extension NativeIcon { func setTint(_ color: NativeColor?) { contentTintColor = color } }

  extension ContentButton {
    func setTint(_ color: NativeColor?) { contentTintColor = color }
    func setAttributedLabel(_ text: NSAttributedString) { attributedTitle = text }
  }

  extension NativeImage {
    static func originalData(_ data: Data) -> NativeImage? { NSImage(data: data) }
  }

  extension TabOverflowFadeMask {
    func update(_ scroll: NSScrollView) {
      guard let document = scroll.documentView else { return }
      let visible = scroll.contentView.bounds
      apply(
        bounds: scroll.bounds, left: visible.minX > 1,
        right: visible.maxX < document.bounds.maxX - 1, to: scroll.layer)
    }
  }

  extension TabContextMenu {
    func macMenu(copy: CopyAction) -> NSMenu {
      let menu = NSMenu()
      MacTabMenu.append(commands(copy: copy), to: menu)
      return menu
    }
  }

  enum MacTabMenu {
    static func append(_ entries: [TabMenuEntry], to menu: NSMenu) {
      menu.autoenablesItems = false
      for entry in entries {
        switch entry {
        case .divider: menu.addItem(.separator())
        case .submenu(let title, let children, let symbol, let identifier):
          let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
          let submenu = NSMenu(title: title)
          append(children, to: submenu)
          item.submenu = submenu
          item.image = symbol.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)
          }
          if let identifier { item.setAccessibilityIdentifier(identifier) }
          item.isEnabled = !children.isEmpty
        case .action(let command):
          menu.addItem(
            NativeMenuItem(
              title: command.title, symbol: command.symbol, identifier: command.identifier,
              isEnabled: command.enabled, help: command.help, perform: command.run
            ).makeNSMenuItem())
        }
      }
    }
  }
#else
  enum TabPlatform {
    nonisolated static let tabDividerHandleWidth: CGFloat = 44
    static let tabBarHeight: CGFloat = 34
    static let tabStripHeight: CGFloat = 44
    static let tabModeSwitchSide = CGSize(width: 22, height: 20)
    static let tabStripTitlebarInset: CGFloat = 0
    static let tabModePillFillAlpha: CGFloat = 0.18
    static let tabModePillBorderAlpha: CGFloat = 0.45
    static let newTabChooserMinHeight: CGFloat = 44
    static let partnerPickerID = "arrange-split-partner"
    static let shortcutListStyle: NativeListStyle = .insetGrouped
    static let refreshesSectionOriginsOnArrange = false
    static var shortcutFooterText: String? {
      String(localized: "With a touch keyboard, Return inserts a new line.")
    }
    static var shortcutKeysFontSize: CGFloat {
      UIFont.preferredFont(forTextStyle: .callout).pointSize
    }
    static func showsNeedsYouGlyph(for status: TabStatus) -> Bool { false }
    static func showsStatusSpinner(isBusy: Bool, reduceMotion: Bool) -> Bool {
      isBusy && !reduceMotion
    }
    static func tabDividerWidth(scale: CGFloat) -> CGFloat { 1 / max(1, scale) }
    static func faviconTint(_ tint: NativeColor) -> NativeColor? { tint }
    static func tabModeAccent(in context: NativeViewContext) -> NativeColor {
      Theme.accent.resolve(in: context)
    }
    static func tabModeSelectedTint(accent: NativeColor) -> NativeColor { accent }
    static func tabModeUnselectedTint() -> NativeColor { .tertiaryLabel }
    static func makeModeButton() -> ContentButton { TouchPrimaryActionButton(type: .system) }
    static func configureAgentBadgeIcon(_ icon: NativeIcon) { icon.contentMode = .center }
    static func configureSingleLineTitle(_ label: NativeLabel) {
      label.lineBreakMode = .byTruncatingTail
    }
    static func configureOverviewMenuButton(_ button: NativeMenuButton) {
      button.tintColor = .secondaryLabel
      button.isPointerInteractionEnabled = true
    }
    static func finalizeOverviewMenuButton(_ button: NativeMenuButton) {
      button.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
        pointSize: 11, weight: .semibold)
    }
    static func configureSmallChooserControl(_ control: NativeView, captionFont: NativeFont?) {
      (control as? UIButton)?.titleLabel?.font = captionFont
    }
    static func stylePaneEditorActionButtons(_ buttons: [NativeButton]) {
      for button in buttons {
        var config = button.configuration ?? .plain()
        config.background.backgroundColor = .tertiarySystemFill
        config.background.cornerRadius = 8
        config.imagePadding = 6
        config.contentInsets = .init(top: 8, leading: 12, bottom: 8, trailing: 12)
        button.configuration = config
      }
    }
  }

  extension PassthroughLayoutView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      if passesAllHits { return nil }
      if let target = hitTestDelegateView {
        return target.hitTest(convert(point, to: target), with: event)
      }
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }
  }

  extension TabModeSwitchView {
    fileprivate func configureModeButton(_ button: ContentButton, side: SessionViewMode) {
      button.isPointerInteractionEnabled = true
      button.addAction(
        UIAction { [weak self] _ in self?.choose?(side) }, for: .primaryActionTriggered)
    }
  }

  extension NativeView {
    var tabCoordinates: CGRect { convert(bounds, to: nil) }
    func setLayoutDirectionRTL(_ rtl: Bool) {
      semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
    }
    func setAccessibilityHidden(_ hidden: Bool) { accessibilityElementsHidden = hidden }
    func setInteractionEnabled(_ enabled: Bool) { isUserInteractionEnabled = enabled }
    func setRequiredHorizontalCompression() {
      setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    func announceLayoutChange(focusing target: NativeView) {
      unsafe UIAccessibility.post(notification: .layoutChanged, argument: target)
    }
    func setWindowTitle(_ title: String) {}
    func layerFrame(for rect: CGRect) -> CGRect { rect }
    func setAccessibilityNavigationOrder(_ elements: [NativeView]) {}
    func observeCompactWidthChange(_ handler: @escaping @MainActor () -> Void) {
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (_: UIView, _) in handler() }
    }
    func splitCompactAndHinge() -> (compact: Bool, hinge: CGRect?) {
      (traitCollection.horizontalSizeClass == .compact, sideBySideHinge())
    }
    func addOverlayLayer(_ sublayer: CALayer) { layer.addSublayer(sublayer) }
    func addLayerAnimation(_ animation: CAAnimation, forKey key: String) {
      layer.add(animation, forKey: key)
    }
  }

  extension NativeIcon { func setTint(_ color: NativeColor?) { tintColor = color } }

  extension ContentButton {
    func setTint(_ color: NativeColor?) { tintColor = color }
    func setAttributedLabel(_ text: NSAttributedString) { setAttributedTitle(text, for: .normal) }
  }

  extension NativeImage {
    static func originalData(_ data: Data) -> NativeImage? {
      UIImage(data: data)?.withRenderingMode(.alwaysOriginal)
    }
  }

  extension TabOverflowFadeMask {
    func update(_ scroll: UIScrollView) {
      guard scroll.isScrollEnabled else {
        if scroll.layer.mask != nil { scroll.layer.mask = nil }
        return
      }
      apply(
        bounds: scroll.bounds, left: scroll.bounds.minX > 1,
        right: scroll.bounds.maxX < scroll.contentSize.width - 1, to: scroll.layer)
    }
  }

  @MainActor enum MobileTabMenu {
    static func menu(_ entries: [TabMenuEntry]) -> UIMenu? {
      entries.isEmpty ? nil : UIMenu(children: elements(entries))
    }

    static func accessible(_ entries: [TabMenuEntry]) -> [TabMenuEntry.Item] {
      func actions(_ entries: [TabMenuEntry], prefix: String) -> [TabMenuEntry.Item] {
        entries.flatMap { entry -> [TabMenuEntry.Item] in
          switch entry {
          case .action(let item):
            item.enabled ? [.init(title: prefix + item.title, run: item.run)] : []
          case .submenu(let title, let children, _, _):
            actions(children, prefix: prefix + title + ", ")
          case .divider: []
          }
        }
      }
      return actions(entries, prefix: "")
    }

    static func elements(_ entries: [TabMenuEntry]) -> [UIMenuElement] {
      let sections = entries.split { if case .divider = $0 { true } else { false } }
      let children: [[UIMenuElement]] = sections.map { section in
        section.compactMap { entry in
          switch entry {
          case .action(let item):
            let action = UIAction(
              title: item.title, image: item.symbol.flatMap { UIImage(systemName: $0) },
              attributes: item.enabled ? [] : [.disabled]
            ) { _ in item.run() }
            action.subtitle = item.subtitle
            action.accessibilityHint = item.help
            action.accessibilityIdentifier = item.identifier
            return action
          case .submenu(let title, let children, let symbol, let identifier):
            let menu = UIMenu(
              title: title, image: symbol.flatMap { UIImage(systemName: $0) },
              children: elements(children))
            menu.accessibilityIdentifier = identifier
            return menu
          case .divider: return nil
          }
        }
      }
      return children.count == 1
        ? children[0] : children.map { UIMenu(options: .displayInline, children: $0) }
    }
  }
#endif
