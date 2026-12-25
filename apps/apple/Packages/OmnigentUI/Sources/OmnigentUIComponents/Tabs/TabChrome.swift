import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
  typealias MacTabModeButtons = TabModeSwitchView
  typealias MacTabOverflowFade = TabOverflowFadeMask
  typealias TabStripRail = MacTabScrollViewport
  typealias TabStripControlsRail = MacTabStripControlsView
#else
  import UIKit
  typealias MobileTabModeSwitch = TabModeSwitchView
  typealias TabStripRail = MobileTabStripList
  typealias TabStripControlsRail = MobileTabStripControls
#endif
typealias TabCtx = NativeViewContext
@MainActor func withoutLayerAnimations(_ body: () -> Void) {
  CATransaction.begin()
  CATransaction.setDisableActions(true)
  body()
  CATransaction.commit()
}
func tabJoin(_ arr: [String?], sep: String = ", ") -> String {
  arr.compactMap(\.self).joined(separator: sep)
}
func tabSnap<ID: Hashable & Sendable>(_ ids: [ID]) -> NSDiffableDataSourceSnapshot<Int, ID> {
  var snap = NSDiffableDataSourceSnapshot<Int, ID>()
  snap.appendSections([0])
  snap.appendItems(ids)
  return snap
}
extension CGRect {
  func horizontalSlot(
    _ lead: CGFloat, width: CGFloat, height: CGFloat, rtl: Bool, yOffset: CGFloat = 0,
    roundY: Bool = false
  ) -> CGRect {
    let raw = (self.height - height) / 2 + yOffset
    let posX = rtl ? maxX - lead - width : minX + lead
    return CGRect(x: posX, y: minY + (roundY ? raw.rounded() : raw), width: width, height: height)
  }
  func tabSlot(
    _ lead: CGFloat, _ wid: CGFloat, _ hgt: CGFloat, _ rtl: Bool, yOff: CGFloat = 0
  ) -> CGRect { horizontalSlot(lead, width: wid, height: hgt, rtl: rtl, yOffset: yOff) }
}
extension NativeView {
  @discardableResult func tabWith(_ body: (Self) -> Void) -> Self {
    body(self)
    return self
  }
  func tabPassive() {
    configureAccessibility(isElement: false)
    setInteractionEnabled(false)
  }
  func tabDrop<Child: NativeView>(_ slot: inout Child?) {
    slot?.removeFromSuperview()
    slot = nil
  }
  func tabSync<Key: Hashable, Child: NativeView>(
    in map: inout [Key: Child], _ key: Key, make: () -> Child
  ) -> Child {
    if let cur = map[key] { return cur }
    let child = make()
    map[key] = child
    addSubview(child)
    return child
  }
  func tabPrune<Key: Hashable, Child: NativeView>(in map: inout [Key: Child], keep: Set<Key>) {
    for key in map.keys where !keep.contains(key) {
      map.removeValue(forKey: key)?.removeFromSuperview()
    }
  }
  func tabCloseA11y(id: String, title: String) {
    configureAccessibility(id: "tab-close-\(id)", label: "Close \(title)")
  }
}
extension NativeImage {
  static func sym(_ name: String) -> NativeImage? {
    #if os(macOS)
      NSImage(systemSymbolName: name, accessibilityDescription: nil)
    #else
      UIImage(systemName: name)
    #endif
  }
  static func sym(_ name: String, _ size: CGFloat, _ wgt: NativeFontWeight = .regular)
    -> NativeImage?
  { symbol(name, pointSize: size, weight: wgt) }
}
extension NativeLabel {
  func tabStyle(_ text: String, _ font: NativeFont, _ color: NativeColor, rtl: Bool) {
    (self.font, textColor, value) = (font, color, text)
    align(rtl ? .right : .left)
  }
}
extension TabItemState {
  static let closeHelp = "Close tab (Command-W)"
  func tabHelp(liveStatus: String?) -> String {
    let end = statusDetail ?? liveStatus ?? status.label
    return tabJoin([displayTitle, paneNumber.map { "Pane \($0)" }, subtitle, end], sep: " · ")
  }
  @MainActor func tabA11y(
    on view: NativeView, sel: Bool, shown: Bool, live: String?, role: NativeAccessibilityRole? = nil
  ) {
    let lbl = tabJoin([paneNumber.map { "Pane \($0)" }, displayTitle, agentControl?.label])
    let val = tabJoin([
      kind.label, paneNumber == nil ? pane.map { "\($0.label) pane" } : nil, shown ? "Shown" : nil,
      status.label, isPinned ? "Pinned" : nil, isReadOnly ? "Read only" : nil,
      isPlayingAudio ? "Playing audio" : nil,
    ])
    view.configureAccessibility(
      id: "tab-\(kind.rawValue)-\(id)", label: lbl, value: val,
      help: role == nil ? tabHelp(liveStatus: live) : nil, role: role, selected: sel)
  }
}
enum TabStripItemFrames {
  @MainActor static func layout(
    in box: CGRect, pin: Bool, rtl: Bool, badge: (TabPaneBadgeLabel?, CGFloat), mode: NativeView?,
    close: (NativeView?, CGFloat, CGFloat, CGFloat), face: NativeView, faceH: CGFloat
  ) {
    let (gap, pad, iconW) = (Space.small - 2, Space.small + 2, Theme.Control.icon)
    let badgeW = badge.0?.badgeWidth(badge.1) ?? 0
    var lead = pin ? max(0, (box.width - iconW - badgeW - (badgeW == 0 ? 0 : gap)) / 2) : pad
    if badgeW > 0 {
      badge.0?.frame = box.tabSlot(lead, badgeW, 15, rtl)
      lead += badgeW + gap
    }
    if let mode {
      let (wid, hgt) = (TabModeSwitchView.side.width * 2 + 2, TabModeSwitchView.side.height + 2)
      mode.frame = box.tabSlot(lead, wid, hgt, rtl)
      lead += wid + gap
    }
    var trail = box.width - pad
    if close.1 > 0 {
      let pos = box.width - close.3 - close.1
      close.0?.frame = box.tabSlot(pos, close.1, close.2, rtl)
      trail = min(trail, pos - (close.3 > 0 ? gap : 0))
    }
    face.frame = box.tabSlot(lead, pin ? iconW : max(0, trail - lead), faceH, rtl)
  }
}
struct TabThemeAppearance: Equatable {
  let (scheme, contrast, theme): (InterfaceScheme, InterfaceContrast, OmnigentTheme)
  let (textSize, locale, layoutDirection): (InterfaceTextSize, Locale, InterfaceDirection)
  let (reduceMotion, active): (Bool, Bool)
  init(_ ctx: TabCtx) {
    (scheme, contrast, theme) = (ctx.colorScheme, ctx.colorSchemeContrast, ctx.omnigentTheme)
    (textSize, locale, layoutDirection) = (ctx.dynamicTypeSize, ctx.locale, ctx.layoutDirection)
    reduceMotion = ctx.accessibilityReduceMotion
    active = ctx.appearsActive && ctx.windowIsActive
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
    tabPassive()
    tabReqHCompress()
  }
  override func preferredSize(in lim: ControlSizeLimit) -> CGSize {
    label.contentSizeThatFits(width: lim.width, height: lim.height)
  }
  func badgeWidth(_ pad: CGFloat) -> CGFloat {
    isHidden ? 0 : max(14, intrinsicContentSize.width + pad)
  }
  func show(_ num: Int?, padded: Bool = false) {
    isHidden = num == nil
    if let num { label.value = padded ? " \(num) " : String(num) }
  }
  static func sync(_ slot: inout TabPaneBadgeLabel?, _ num: Int?, in host: NativeView, _ size: CGFloat) {
    if let num {
      host.ensure(&slot) { .init(fontSize: size) }.show(num)
    } else {
      slot?.isHidden = true
    }
  }
  #if os(iOS)
    func useDynamicCaptionFont() {
      label.font = .preferredFont(forTextStyle: .caption2)
      label.adjustsFontForContentSizeCategory = true
    }
  #endif
}
final class TabFaceIcon: NativeLayoutView {
  private static let size = CGSize(width: Theme.Control.icon, height: Theme.Control.icon)
  private let symbol = NativeIcon()
  private var marks: (pin: NativeView, prof: NativeView, agt: NativeIcon)?
  private var (data, favicon): (Data?, NativeImage?) = (nil, nil)
  private var (lastKind, lastCtrl): (TabKind?, TabAgentControl?) = (nil, nil)
  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    tabPassive()
    tabReqHCompress()
    addSubview(symbol)
  }
  override var intrinsicContentSize: CGSize { Self.size }
  func show(_ tab: TabItemState, sel: Bool, env: TabCtx) {
    let newIcon = data != tab.favicon
    if newIcon {
      #if os(macOS)
        (data, favicon) = (tab.favicon, tab.favicon.flatMap { NSImage(data: $0) })
      #else
        data = tab.favicon
        favicon = tab.favicon.flatMap { UIImage(data: $0)?.withRenderingMode(.alwaysOriginal) }
      #endif
    }
    if newIcon || lastKind != tab.kind {
      (symbol.image, lastKind) = (favicon ?? .sym(tab.kind.systemImage, 12, .medium), tab.kind)
    }
    let tint: NativeColor = sel ? .primaryLabel : .secondaryLabel
    symbol.tabTint(platformValue(mac: favicon == nil ? tint : nil, ios: tint))
    let dot = tab.isPinned ? tab.status.pinnedDotColor : nil
    if marks == nil, dot != nil || tab.profileColor != nil || tab.agentControl != nil {
      let (pin, prof, agt) = (NativeView(), NativeView(), NativeIcon())
      addPassive([pin, agt, prof], interactive: false)
      #if os(iOS)
        agt.contentMode = .center
      #endif
      marks = (pin, prof, agt)
      requestLayout()
    }
    guard let (pin, prof, agt) = marks else { return }
    let surf = env.tint(.surface)
    pin.isHidden = dot == nil
    (prof.isHidden, agt.isHidden) = (tab.profileColor == nil, tab.agentControl == nil)
    pin.setSurface(background: dot.map(env.tint), cornerRadius: 3, continuous: false)
    prof.setSurface(
      background: tab.profileColor?.resolved(in: env), border: surf, borderWidth: 1,
      cornerRadius: 3, continuous: false)
    if let ctrl = tab.agentControl {
      if ctrl != lastCtrl { agt.image = .sym(ctrl.badgeSymbol, 7, .bold) }
      agt.tabTint(ctrl == .active ? .white : .secondaryLabel)
      let fill = ctrl == .active ? NativeColor.systemAccent.resolved(in: env) : surf
      agt.setSurface(
        background: fill, border: .separator, borderWidth: 0.5, cornerRadius: 5.5, continuous: false
      )
    }
    lastCtrl = tab.agentControl
  }
  override func arrange(in rect: CGRect) {
    symbol.place(in: rect)
    guard let (pin, prof, agt) = marks else { return }
    let edge = isLayoutRightToLeft ? -3 : rect.maxX - 3
    pin.place(x: edge, y: -2, width: 6, height: 6)
    prof.place(x: edge, y: rect.maxY - 4, width: 6, height: 6)
    agt.place(x: isLayoutRightToLeft ? rect.maxX - 7 : -4, y: -3, width: 11, height: 11)
  }
}
final class TabStatusMarkView: NativeLayoutView {
  private let glyph = NativeIcon()
  private var (spinView, pulse): (NativeSpinner?, LoopingLayerHost?) = (nil, nil)
  private var lastStatus: TabStatus?
  private(set) var preferredWidth: CGFloat = 0
  override init(frame: CGRect) {
    super.init(frame: frame)
    tabPassive()
    addSubview(glyph)
  }
  func show(_ status: TabStatus, env: TabCtx) {
    (preferredWidth, isHidden) = (status == .none ? 0 : 12, status == .none)
    let busy = status == .running || status == .loading
    let (spin, needs) = platformValue(
      mac: (busy, status == .needsYou), ios: (busy && !env.accessibilityReduceMotion, false))
    if spin {
      ensure(&spinView) { .init(size: .mini) }.isSpinning = true
    } else {
      tabDrop(&spinView)
    }
    let dot =
      [.terminalActivity, .unread].contains(status) || (!needs && status == .needsYou)
      || (busy && !spin)
    if dot {
      let tone: ThemeColor =
        status == .needsYou ? Theme.attention : (status == .unread ? Theme.unread : Theme.running)
      let live = !env.accessibilityReduceMotion && env.appearsActive && env.windowIsActive
      ensure(&pulse) { LoopingLayerHost() }.configure(
        shape: .dot(diameter: 7), motion: .fade(low: 0.3, duration: 0.7),
        colors: LoopingColors(tone, for: .dot(diameter: 7), in: env),
        isAnimating: status == .terminalActivity && live)
    } else {
      tabDrop(&pulse)
    }
    let spec: (String, CGFloat, NativeColor)? =
      switch status {
      case .needsYou where needs: ("hand.raised.fill", 11, env.tint(Theme.attention))
      case .failed: ("exclamationmark.triangle.fill", 10, env.tint(Theme.failure))
      case .exited: ("stop.circle", 10, .secondaryLabel)
      default: nil
      }
    glyph.isHidden = spec == nil
    if let (sym, size, col) = spec {
      if lastStatus != status { glyph.image = .sym(sym, size) }
      glyph.tabTint(col)
    }
    lastStatus = status
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    glyph.place(in: rect)
    spinView?.place(in: rect)
    pulse?.place(x: rect.midX - 3.5, y: rect.midY - 3.5, width: 7, height: 7)
  }
}
final class TabFaceView: NativeLayoutView {
  private let (icon, title, mark) = (TabFaceIcon(), NativeLabel(lines: 1), TabStatusMarkView())
  private var audio: NativeIcon?
  override init(frame: CGRect) {
    super.init(frame: frame)
    (clipsToBounds, hitTestBehavior) = (false, .ignoreAll)
    setInteractionEnabled(false)
    #if os(macOS)
      title.usesSingleLineMode = true
    #else
      title.lineBreakMode = .byTruncatingTail
    #endif
    addPassive([icon, title, mark], interactive: false)
  }
  @discardableResult func show(
    _ tab: TabItemState, sel: Bool, shown: Bool, hov: Bool, showsIcon: Bool, env: TabCtx
  ) -> Bool {
    let close = !tab.isPinned && tab.isClosable && (sel || hov)
    let status: TabStatus = !tab.isPinned && (sel || !close) ? tab.status : .none
    let hasAudio = !tab.isPinned && tab.isPlayingAudio && (sel || (!close && status == .none))
    (icon.isHidden, title.isHidden) = (!showsIcon, tab.isPinned)
    if showsIcon { icon.show(tab, sel: sel, env: env) }
    if !tab.isPinned {
      let font = env.font(.callout, weight: sel || shown ? .medium : .regular)
      (title.value, title.textColor) = (tab.displayTitle, sel ? .primaryLabel : .secondaryLabel)
      if title.font != font { title.font = font }
    }
    if hasAudio {
      ensure(&audio) {
        NativeIcon(symbol: "speaker.wave.2.fill", pointSize: 10, tintColor: .secondaryLabel)
          .tabWith { $0.tabPassive() }
      }.isHidden = false
    } else {
      audio?.isHidden = true
    }
    mark.show(status, env: env)
    requestLayout()
    return close
  }
  override func arrange(in rect: CGRect) {
    let (gap, rtl, markW) = (Space.small - 2, isLayoutRightToLeft, mark.preferredWidth)
    var (lead, trail) = (CGFloat(0), rect.width)
    func put(_ view: NativeView, _ pos: CGFloat, _ wid: CGFloat, _ hgt: CGFloat) {
      view.place(in: rect.horizontalSlot(pos, width: wid, height: hgt, rtl: rtl, roundY: true))
    }
    if !icon.isHidden {
      put(icon, 0, Theme.Control.icon, Theme.Control.icon)
      lead += Theme.Control.icon + gap
    }
    if markW > 0 {
      trail -= markW
      put(mark, trail, markW, markW)
    }
    if let audio, !audio.isHidden {
      trail -= (markW > 0 ? Space.extraSmall : 0) + 13
      put(audio, trail, 13, 13)
    }
    if !title.isHidden {
      if markW > 0 || audio?.isHidden == false { trail -= gap }
      put(title, lead, max(0, trail - lead), title.intrinsicContentSize.height)
    }
  }
}
final class TabModeSwitchView: NativeLayoutView {
  static let side = platformValue(
    mac: CGSize(width: 25, height: 22), ios: CGSize(width: 22, height: 20))
  static let radius = Theme.Radius.small - 2
  #if os(macOS)
    private static func makeSide() -> ContentButton { ContentButton(frame: .zero) }
  #else
    private static func makeSide() -> ContentButton { TouchPrimaryActionButton(type: .system) }
  #endif
  private let (chat, terminal, pill) = (makeSide(), makeSide(), CALayer())
  private var selected: SessionViewMode?
  private var (accent, background) = (NativeColor.clear, NativeColor.clear)
  var choose: ((SessionViewMode) -> Void)?
  var accessibilityButtons: [ContentButton] { [chat, terminal] }
  convenience init(choose: @escaping (SessionViewMode) -> Void) {
    self.init(frame: .zero)
    self.choose = choose
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    hitTestBehavior = .passThroughBackground
    (pill.cornerCurve, pill.cornerRadius, pill.borderWidth) = (.continuous, Self.radius, 1)
    addSublayer(pill)
    for (btn, side) in [(chat, SessionViewMode.chat), (terminal, .terminal)] {
      let help = "Show the session's \(side.title.lowercased()) (Option-Command-\\)"
      btn.configureAccessibility(
        id: "tab-view-mode-\(side.rawValue)", label: side.title, help: help)
      btn.setToolTip(help)
      #if os(macOS)
        (btn.title, btn.isBordered, btn.wantsLayer) = ("", false, true)
        (btn.imagePosition, btn.target, btn.action) = (.imageOnly, self, #selector(chooseSide(_:)))
      #else
        btn.isPointerInteractionEnabled = true
        btn.onTap { [weak self] in self?.choose?(side) }
      #endif
    }
    addSubviews([chat, terminal])
    configureAccessibility(
      id: "session-view-mode", label: "Chat or Terminal", role: .group, isElement: true)
    setAccessibleElements([chat, terminal])
  }
  #if os(macOS)
    @objc private func chooseSide(_ btn: ContentButton) {
      choose?(btn === chat ? .chat : .terminal)
    }
  #endif
  func show(_ mode: SessionViewMode, in env: TabCtx) { show(mode, env: env) }
  func show(_ mode: SessionViewMode, env: TabCtx, hoverColor: NativeColor? = nil) {
    let fill = hoverColor ?? env.tint(.hover)
    #if os(macOS)
      let tint = env.controlAccent
      let (onCol, offCol): (NSColor, NSColor) = (.labelColor, .secondaryLabelColor)
      let (fillA, brdA): (CGFloat, CGFloat) = (0.24, 0.40)
    #else
      let tint = env.tint(Theme.accent)
      let (onCol, offCol): (UIColor, UIColor) = (tint, .tertiaryLabel)
      let (fillA, brdA): (CGFloat, CGFloat) = (0.18, 0.45)
    #endif
    if fill != background {
      background = fill
      setSurface(background: fill, cornerRadius: Self.radius + 1)
    }
    let (selChg, tintChg) = (selected != mode, tint != accent)
    guard selChg || tintChg else { return }
    let anim = selected != nil && selChg && Theme.Motion.isEnabled && !env.accessibilityReduceMotion
    (selected, accent) = (mode, tint)
    for (btn, side) in [(chat, SessionViewMode.chat), (terminal, .terminal)] {
      let active = mode == side
      if selChg {
        btn.setButtonImage(.sym(side.systemImage, 12, active ? .semibold : .regular))
        btn.configureAccessibility(value: active ? "Shown" : "", role: .button, selected: active)
      }
      btn.tabTint(active ? onCol : offCol)
    }
    if tintChg {
      pill.backgroundColor = tint.withAlphaComponent(fillA).cgColor
      pill.borderColor = tint.withAlphaComponent(brdA).cgColor
    }
    if selChg { positionPill(animated: anim) }
  }
  override func arrange(in rect: CGRect) {
    let (rtl, side, posY) = (isLayoutRightToLeft, Self.side, rect.midY - Self.side.height / 2)
    let (lead, trail) = (rect.minX + 1, rect.maxX - side.width - 1)
    chat.place(x: rtl ? trail : lead, y: posY, width: side.width, height: side.height)
    terminal.place(x: rtl ? lead : trail, y: posY, width: side.width, height: side.height)
    positionPill(animated: false)
  }
  private func positionPill(animated: Bool) {
    guard let selected, case let box = selected == .chat ? chat.frame : terminal.frame,
      !box.isEmpty && pill.frame != box
    else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(!animated)
    CATransaction.setAnimationDuration(0.16)
    CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
    pill.frame = box
    CATransaction.commit()
  }
}
final class TabOverflowFadeMask {
  private let gradient = CAGradientLayer()
  private var (fadeWidth, shownEdges) = (CGFloat(28), (false, false))
  init(width: CGFloat = 28) {
    fadeWidth = width
    (gradient.startPoint, gradient.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
  }
  #if os(macOS)
    func update(_ scroll: NSScrollView) {
      guard let doc = scroll.documentView else { return }
      let vis = scroll.contentView.bounds
      apply(scroll.bounds, vis.minX > 1, vis.maxX < doc.bounds.maxX - 1, scroll.layer)
    }
  #else
    func update(_ scroll: UIScrollView) {
      guard scroll.isScrollEnabled else {
        if scroll.layer.mask != nil { scroll.layer.mask = nil }
        return
      }
      let box = scroll.bounds
      apply(box, box.minX > 1, box.maxX < scroll.contentSize.width - 1, scroll.layer)
    }
  #endif
  private func apply(_ box: CGRect, _ left: Bool, _ right: Bool, _ layer: CALayer?) {
    guard box.width > 0, let layer, (left, right) != shownEdges || gradient.frame != box else {
      return
    }
    shownEdges = (left, right)
    guard left || right else {
      if layer.mask != nil { layer.mask = nil }
      return
    }
    let edge = min(0.5, fadeWidth / box.width)
    let (solid, clear) = (NativeColor.black.cgColor, NativeColor.clear.cgColor)
    withoutLayerAnimations {
      gradient.frame = box
      gradient.colors = [left ? clear : solid, solid, solid, right ? clear : solid]
      gradient.locations = [0, edge, 1 - edge, 1].map { .init(value: Double($0)) }
      if layer.mask !== gradient { layer.mask = gradient }
    }
  }
}
enum TabOverviewMenu {
  static func makeButton() -> NativeMenuButton {
    NativeMenuButton().tabWith { btn in
      btn.identify("tab-overview")
      #if os(macOS)
        btn.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        btn.contentTintColor = .labelColor
      #else
        (btn.tintColor, btn.isPointerInteractionEnabled) = (.secondaryLabel, true)
      #endif
    }
  }
  static func configure(
    _ btn: NativeMenuButton, state: TabsState, actions: TabActions,
    showAll: @escaping @MainActor () -> Void, locale: Locale
  ) {
    let lbl = locale.loc("Tab overview, \(state.tabs.count) tabs")
    btn.show(
      lbl, symbol: "chevron.down", iconOnly: true, help: locale.loc("Search and switch tabs"))
    #if os(macOS)
      btn.synchronizeTitleAndSelectedItem()
    #else
      btn.configuration?.preferredSymbolConfigurationForImage = .init(
        pointSize: 11, weight: .semibold)
    #endif
    btn.items = {
      let head = locale.loc("Recently Closed")
      let tabs = state.tabs.map { tab in
        NativeMenuItem(
          title: tab.displayTitle, symbol: tab.kind.systemImage,
          isSelected: tab.id == state.selectedID
        ) { actions.select(tab.id) }
      }
      let show = NativeMenuItem(
        title: locale.loc("Show All Tabs"), symbol: "square.grid.2x2",
        separatorBefore: !state.tabs.isEmpty, perform: showAll)
      let reopen: [NativeMenuItem] =
        actions.reopenClosed.map { act in
          [
            .init(
              title: locale.loc("Reopen Closed Tab"), symbol: "arrow.uturn.backward",
              perform: act)
          ]
        } ?? []
      let recent = state.recentlyClosed.prefix(8).map { tab in
        NativeMenuItem(
          title: tab.displayTitle, symbol: tab.kind.systemImage, identifier: "reopen-tab-\(tab.id)",
          isEnabled: actions.reopenTab != nil, group: head
        ) { actions.reopenTab?(tab.id) }
      }
      return tabs + [show] + reopen + recent
    }
  }
}
enum TabPlatform {
  static let shortcutListStyle: NativeListStyle = platformValue(mac: .plain, ios: .insetGrouped)
  #if os(macOS)
    static let shortcutFooterText: String? = nil
    static var shortcutKeysFontSize: CGFloat { NSFont.smallSystemFontSize }
    static func configureSmallChooserControl(_ ctrl: NativeView, captionFont _: NativeFont?) {
      (ctrl as? NSControl)?.controlSize = .small
    }
    static func stylePaneEditorActionButtons(_ buttons: [NativeButton]) {}
  #else
    static let shortcutFooterText: String? =
      sloc("With a touch keyboard, Return inserts a new line.")
    static var shortcutKeysFontSize: CGFloat {
      UIFont.preferredFont(forTextStyle: .callout).pointSize
    }
    static func configureSmallChooserControl(_ ctrl: NativeView, captionFont: NativeFont?) {
      (ctrl as? UIButton)?.titleLabel?.font = captionFont
    }
    static func stylePaneEditorActionButtons(_ buttons: [NativeButton]) {
      for btn in buttons {
        var cfg = btn.configuration ?? .plain()
        (cfg.background.backgroundColor, cfg.background.cornerRadius) = (.tertiarySystemFill, 8)
        cfg.imagePadding = 6
        cfg.contentInsets = .init(top: 8, leading: 12, bottom: 8, trailing: 12)
        btn.configuration = cfg
      }
    }
  #endif
}
#if os(macOS)
  final class MacSheetPanel<Content: NSView>: NSPanel {
    let content: Content
    init(
      _ content: Content, size: NSSize, style: NSWindow.StyleMask = [.titled],
      defaultButton: NSButton?, firstResponder: NSResponder?, id: String? = nil,
      layoutNow: Bool = false
    ) {
      self.content = content
      super.init(
        contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered,
        defer: false)
      (isReleasedWhenClosed, isRestorable, contentView) = (false, false, content)
      if layoutNow { (content as? NativeLayoutView)?.layoutNow() }
      defaultButtonCell = defaultButton?.cell as? NSButtonCell
      initialFirstResponder = firstResponder as? NSView
      if let id { setAccessibilityIdentifier(id) }
    }
    override func cancelOperation(_ sender: Any?) { sheetParent?.endSheet(self) }
  }
  extension NativeView {
    var tabCoordinates: CGRect {
      var box = convert(bounds, to: nil)
      box.origin.y = (unsafe window?.contentLayoutRect.maxY ?? 0) - box.maxY
      return box
    }
    func tabSetRTL(_ rtl: Bool) {}
    func tabHideA11y(_ hidden: Bool) {}
    func tabReqHCompress() {}
    func tabAnnounceLayout(_ target: NativeView) {}
    func tabWindowTitle(_ title: String) { unsafe window?.title = title }
    func tabLayerFrame(_ rect: CGRect) -> CGRect { convertToLayer(rect) }
    func tabNavOrder(_ els: [NativeView]) { setAccessibilityChildrenInNavigationOrder(els) }
    func tabSplitHinge() -> (compact: Bool, hinge: CGRect?) { (false, nil) }
  }
  extension NativeIcon { func tabTint(_ color: NativeColor?) { contentTintColor = color } }
  extension ContentButton {
    func tabTint(_ color: NativeColor?) { contentTintColor = color }
    func setAttributedLabel(_ text: NSAttributedString) { attributedTitle = text }
  }
  extension TabContextMenu {
    func tabMacMenu(copy: CopyAction) -> NSMenu {
      NSMenu().tabWith { MacTabMenu.append(commands(copy: copy), to: $0) }
    }
  }
  extension NSMenu {
    @discardableResult func tabWith(_ body: (NSMenu) -> Void) -> NSMenu {
      body(self)
      return self
    }
  }
  enum MacTabMenu {
    static func append(_ entries: [TabMenuEntry], to menu: NSMenu) {
      menu.autoenablesItems = false
      for entry in entries {
        switch entry {
        case .divider: menu.addItem(.separator())
        case .submenu(let title, let kids, let sym, let id):
          let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
          let sub = NSMenu(title: title).tabWith { append(kids, to: $0) }
          item.submenu = sub
          (item.image, item.isEnabled) = (sym.flatMap(NativeImage.sym), !kids.isEmpty)
          if let id { item.setAccessibilityIdentifier(id) }
        case .action(let cmd):
          menu.addItem(
            NativeMenuItem(
              title: cmd.title, symbol: cmd.symbol, identifier: cmd.identifier,
              isEnabled: cmd.enabled, help: cmd.help, perform: cmd.run
            ).makeNSMenuItem())
        }
      }
    }
  }
#else
  extension NativeView {
    var tabCoordinates: CGRect { convert(bounds, to: nil) }
    func tabSetRTL(_ rtl: Bool) {
      semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
    }
    func tabHideA11y(_ hidden: Bool) { accessibilityElementsHidden = hidden }
    func tabReqHCompress() { setContentCompressionResistancePriority(.required, for: .horizontal) }
    func tabAnnounceLayout(_ target: NativeView) {
      unsafe UIAccessibility.post(notification: .layoutChanged, argument: target)
    }
    func tabWindowTitle(_ title: String) {}
    func tabLayerFrame(_ rect: CGRect) -> CGRect { rect }
    func tabNavOrder(_ els: [NativeView]) {}
    func tabSplitHinge() -> (compact: Bool, hinge: CGRect?) {
      (isCompactHorizontalSizeClass, sideBySideHinge())
    }
  }
  extension NSLayoutAnchor {
    func tabPin(_ to: NSLayoutAnchor<AnchorType>, _ off: CGFloat = 0) -> NSLayoutConstraint {
      constraint(equalTo: to, constant: off)
    }
  }
  extension NSLayoutDimension {
    func tabMin(_ val: CGFloat) -> NSLayoutConstraint {
      constraint(greaterThanOrEqualToConstant: val)
    }
    func tabEq(_ val: CGFloat) -> NSLayoutConstraint { constraint(equalToConstant: val) }
  }
  extension NativeIcon { func tabTint(_ color: NativeColor?) { tintColor = color } }
  extension ContentButton {
    func tabTint(_ color: NativeColor?) { tintColor = color }
    func setAttributedLabel(_ text: NSAttributedString) { setAttributedTitle(text, for: .normal) }
  }
  @MainActor enum MobileTabMenu {
    static func menu(_ entries: [TabMenuEntry]) -> UIMenu? {
      entries.isEmpty ? nil : UIMenu(children: elements(entries))
    }
    static func accessible(_ entries: [TabMenuEntry], prefix: String = "") -> [TabMenuEntry.Item] {
      entries.flatMap { entry -> [TabMenuEntry.Item] in
        switch entry {
        case .action(let item):
          item.enabled ? [.init(title: prefix + item.title, run: item.run)] : []
        case .submenu(let title, let kids, _, _): accessible(kids, prefix: prefix + title + ", ")
        case .divider: []
        }
      }
    }
    static func customActions(_ items: [TabMenuEntry.Item], isValid: @escaping () -> Bool)
      -> [UIAccessibilityCustomAction]
    {
      items.map { item in
        UIAccessibilityCustomAction(name: item.title) { _ in
          guard isValid() else { return false }
          item.run()
          return true
        }
      }
    }
    static func elements(_ entries: [TabMenuEntry]) -> [UIMenuElement] {
      let groups: [[UIMenuElement]] = entries.split {
        if case .divider = $0 { true } else { false }
      }.map { sec in
        sec.compactMap { entry in
          switch entry {
          case .action(let item):
            let attrs: UIMenuElement.Attributes = item.enabled ? [] : [.disabled]
            let act = UIAction(
              title: item.title, image: item.symbol.flatMap(NativeImage.sym), attributes: attrs
            ) { _ in item.run() }
            act.subtitle = item.subtitle
            (act.accessibilityHint, act.accessibilityIdentifier) = (item.help, item.identifier)
            return act
          case .submenu(let title, let kids, let sym, let id):
            let menu = UIMenu(
              title: title, image: sym.flatMap(NativeImage.sym), children: elements(kids))
            menu.accessibilityIdentifier = id
            return menu
          case .divider: return nil
          }
        }
      }
      return groups.count == 1
        ? groups[0] : groups.map { UIMenu(options: .displayInline, children: $0) }
    }
  }
#endif
