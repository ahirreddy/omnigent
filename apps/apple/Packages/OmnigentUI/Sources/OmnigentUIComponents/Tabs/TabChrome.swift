import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
  typealias TabStripRail = MacTabScrollViewport
  typealias TabStripControlsRail = MacTabStripControlsView
#else
  import UIKit
  typealias TabStripRail = MobileTabStripList
  typealias TabStripControlsRail = MobileTabStripControls
#endif
typealias TabCtx = NativeViewContext
func tabJoin(_ arr: [String?], sep: String = ", ") -> String { arr.compactMap(\.self).joined(separator: sep) }
func tabSnap<ID: Hashable & Sendable>(_ ids: [ID]) -> NSDiffableDataSourceSnapshot<Int, ID> {
  var snap = NSDiffableDataSourceSnapshot<Int, ID>()
  snap.appendSections([0])
  snap.appendItems(ids)
  return snap
}
extension CGRect {
  func horizontalSlot(_ lead: CGFloat, _ width: CGFloat, _ height: CGFloat, rtl: Bool, yOffset: CGFloat = 0, roundY: Bool = false) -> CGRect {
    let raw = (self.height - height) / 2 + yOffset
    return CGRect(x: rtl ? maxX - lead - width : minX + lead, y: minY + (roundY ? raw.rounded() : raw), width: width, height: height)
  }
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
  func tabSync<Key: Hashable, Child: NativeView>(in map: inout [Key: Child], _ key: Key, make: () -> Child) -> Child {
    if let cur = map[key] { return cur }
    let child = make()
    map[key] = child
    addSubview(child)
    return child
  }
  func tabPrune<Key: Hashable, Child: NativeView>(in map: inout [Key: Child], keep: Set<Key>) {
    for key in map.keys where !keep.contains(key) { map.removeValue(forKey: key)?.removeFromSuperview() }
  }
  func tabCloseA11y(id: String, title: String) { configureAccessibility(id: "tab-close-\(id)", label: "Close \(title)") }
}
extension NativeImage {
  static func sym(_ name: String) -> NativeImage? {
    #if os(macOS)
      NSImage(systemSymbolName: name, accessibilityDescription: nil)
    #else
      UIImage(systemName: name)
    #endif
  }
  static func sym(_ name: String, _ size: CGFloat, _ wgt: NativeFontWeight = .regular) -> NativeImage? { symbol(name, pointSize: size, weight: wgt) }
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
    tabJoin([displayTitle, paneNumber.map { "Pane \($0)" }, subtitle, statusDetail ?? liveStatus ?? status.label], sep: " · ")
  }
  @MainActor func tabA11y(on view: NativeView, sel: Bool, shown: Bool, live: String?, role: NativeAccessibilityRole? = nil) {
    let lbl = tabJoin([paneNumber.map { "Pane \($0)" }, displayTitle, agentControl?.label])
    let val = tabJoin([
      kind.label, paneNumber == nil ? pane.map { "\($0.label) pane" } : nil, shown ? "Shown" : nil,
      status.label, isPinned ? "Pinned" : nil, isReadOnly ? "Read only" : nil, isPlayingAudio ? "Playing audio" : nil,
    ])
    view.configureAccessibility(id: "tab-\(kind.rawValue)-\(id)", label: lbl, value: val, help: role == nil ? tabHelp(liveStatus: live) : nil, role: role, selected: sel)
  }
}
enum TabStripItemFrames {
  @MainActor static func layout(
    in box: CGRect, pin: Bool, rtl: Bool, badge: (TabPaneBadgeLabel?, CGFloat), mode: NativeView?,
    close: (NativeView?, CGFloat, CGFloat, CGFloat), face: NativeView, faceH: CGFloat,
    narrow: Bool = false
  ) {
    let (gap, pad, iconW, badgeW) = (
      narrow ? Space.extraSmall : Space.small - 2,
      narrow ? Space.small - 1 : Space.small + 2,
      Theme.Control.icon,
      badge.0?.badgeWidth(badge.1) ?? 0
    )
    var lead = pin ? max(0, (box.width - iconW - badgeW - (badgeW == 0 ? 0 : gap)) / 2) : pad
    if badgeW > 0 {
      badge.0?.frame = box.horizontalSlot(lead, badgeW, 15, rtl: rtl)
      lead += badgeW + gap
    }
    if let mode {
      let (wid, hgt) = (TabModeSwitchView.side.width * 2 + 2, TabModeSwitchView.side.height + 2)
      mode.frame = box.horizontalSlot(lead, wid, hgt, rtl: rtl)
      lead += wid + gap
    }
    var trail = box.width - pad
    if close.1 > 0 {
      let pos = box.width - close.3 - close.1
      close.0?.frame = box.horizontalSlot(pos, close.1, close.2, rtl: rtl)
      trail = min(trail, pos - (close.3 > 0 ? gap : 0))
    }
    face.frame = box.horizontalSlot(lead, pin ? iconW : max(0, trail - lead), faceH, rtl: rtl)
  }
}
struct TabThemeAppearance: Equatable {
  let (scheme, contrast, theme): (InterfaceScheme, InterfaceContrast, OmnigentTheme)
  let (textSize, locale, layoutDirection, reduceMotion, active): (InterfaceTextSize, Locale, InterfaceDirection, Bool, Bool)
  init(_ ctx: TabCtx) {
    (scheme, contrast, theme) = (ctx.colorScheme, ctx.colorSchemeContrast, ctx.omnigentTheme)
    (textSize, locale, layoutDirection, reduceMotion, active) = (ctx.dynamicTypeSize, ctx.locale, ctx.layoutDirection, ctx.accessibilityReduceMotion, ctx.appearsActive && ctx.windowIsActive)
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
  override func preferredSize(in lim: ControlSizeLimit) -> CGSize { label.contentSizeThatFits(width: lim.width, height: lim.height) }
  func badgeWidth(_ pad: CGFloat) -> CGFloat { isHidden ? 0 : max(14, intrinsicContentSize.width + pad) }
  func show(_ num: Int?, padded: Bool = false) {
    isHidden = num == nil
    if let num { label.value = padded ? " \(num) " : String(num) }
  }
  static func sync(_ slot: inout TabPaneBadgeLabel?, _ num: Int?, in host: NativeView, _ size: CGFloat) {
    if let num { host.ensure(&slot) { .init(fontSize: size) }.show(num) } else { slot?.isHidden = true }
  }
  #if os(iOS)
    func useDynamicCaptionFont() { (label.font, label.adjustsFontForContentSizeCategory) = (.preferredFont(forTextStyle: .caption2), true) }
  #endif
}
final class TabFaceIcon: NativeLayoutView {
  private static let size = CGSize(width: Theme.Control.icon, height: Theme.Control.icon)
  private let symbol = NativeIcon()
  private var marks: (pin: NativeView, prof: NativeView, agt: NativeIcon)?
  private var (data, favicon, lastKind, lastCtrl): (Data?, NativeImage?, TabKind?, TabAgentControl?) = (nil, nil, nil, nil)
  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    tabPassive()
    tabReqHCompress()
    addSubview(symbol)
  }
  override var intrinsicContentSize: CGSize { Self.size }
  func show(_ tab: TabItemState, sel: Bool, iconOnly: Bool = false, env: TabCtx) {
    let newIcon = data != tab.favicon
    if newIcon {
      #if os(macOS)
        (data, favicon) = (tab.favicon, tab.favicon.flatMap { NSImage(data: $0) })
      #else
        (data, favicon) = (tab.favicon, tab.favicon.flatMap { UIImage(data: $0)?.withRenderingMode(.alwaysOriginal) })
      #endif
    }
    if newIcon || lastKind != tab.kind { (symbol.image, lastKind) = (favicon ?? .sym(tab.kind.systemImage, 12, .medium), tab.kind) }
    let tint: NativeColor = sel ? .primaryLabel : .secondaryLabel
    symbol.setIconTint(platformValue(mac: favicon == nil ? tint : nil, ios: tint))
    let dot = (tab.isPinned || iconOnly) ? tab.status.pinnedDotColor : nil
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
    (pin.isHidden, prof.isHidden, agt.isHidden) = (dot == nil, tab.profileColor == nil, tab.agentControl == nil)
    pin.setSurface(background: dot.map(env.tint), cornerRadius: 3, continuous: false)
    prof.setSurface(background: tab.profileColor?.resolved(in: env), border: surf, borderWidth: 1, cornerRadius: 3, continuous: false)
    if let ctrl = tab.agentControl {
      if ctrl != lastCtrl { agt.image = .sym(ctrl.badgeSymbol, 7, .bold) }
      agt.setIconTint(ctrl == .active ? .white : .secondaryLabel)
      agt.setSurface(background: ctrl == .active ? NativeColor.systemAccent.resolved(in: env) : surf, border: .separator, borderWidth: 0.5, cornerRadius: 5.5, continuous: false)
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
  private var (spinView, pulse, lastStatus): (NativeSpinner?, LoopingLayerHost?, TabStatus?) = (nil, nil, nil)
  private(set) var preferredWidth: CGFloat = 0
  override init(frame: CGRect) {
    super.init(frame: frame)
    tabPassive()
    addSubview(glyph)
  }
  func show(_ status: TabStatus, env: TabCtx) {
    (preferredWidth, isHidden) = (status == .none ? 0 : 12, status == .none)
    let busy = status == .running || status == .loading
    let (spin, needs) = platformValue(mac: (busy, status == .needsYou), ios: (busy && !env.accessibilityReduceMotion, false))
    if spin { ensure(&spinView) { .init(size: .mini) }.isSpinning = true } else { detachView(&spinView) }
    if [.terminalActivity, .unread].contains(status) || (!needs && status == .needsYou) || (busy && !spin) {
      let tone: ThemeColor = status == .needsYou ? Theme.attention : (status == .unread ? Theme.unread : Theme.running)
      ensure(&pulse) { LoopingLayerHost() }.configure(
        shape: .dot(diameter: 7), motion: .fade(low: 0.3, duration: 0.7), colors: LoopingColors(tone, for: .dot(diameter: 7), in: env),
        isAnimating: status == .terminalActivity && !env.accessibilityReduceMotion && env.appearsActive && env.windowIsActive)
    } else { detachView(&pulse) }
    let spec: (String, CGFloat, NativeColor)? = switch status {
    case .needsYou where needs: ("hand.raised.fill", 11, env.tint(Theme.attention))
    case .failed: ("exclamationmark.triangle.fill", 10, env.tint(Theme.failure))
    case .exited: ("stop.circle", 10, .secondaryLabel)
    default: nil
    }
    glyph.isHidden = spec == nil
    if let (sym, size, col) = spec {
      if lastStatus != status { glyph.image = .sym(sym, size) }
      glyph.setIconTint(col)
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
    _ tab: TabItemState, sel: Bool, shown: Bool, hov: Bool, showsIcon: Bool,
    iconOnly: Bool = false, allowsHoverClose: Bool = true, env: TabCtx
  ) -> Bool {
    let compact = tab.isPinned || iconOnly
    let close = !compact && tab.isClosable && (sel || (hov && allowsHoverClose))
    let status: TabStatus = !compact && (sel || !close) ? tab.status : .none
    let hasAudio = !compact && tab.isPlayingAudio && (sel || (!close && status == .none))
    (icon.isHidden, title.isHidden) = (!showsIcon, compact)
    if showsIcon { icon.show(tab, sel: sel, iconOnly: iconOnly, env: env) }
    if !compact {
      let font = env.font(.callout, weight: sel || shown ? .medium : .regular)
      (title.value, title.textColor) = (tab.displayTitle, sel ? .primaryLabel : .secondaryLabel)
      if title.font != font { title.font = font }
    }
    if hasAudio {
      ensure(&audio) { NativeIcon(symbol: "speaker.wave.2.fill", pointSize: 10, tintColor: .secondaryLabel).tabWith { $0.tabPassive() } }.isHidden = false
    } else { audio?.isHidden = true }
    mark.show(status, env: env)
    requestLayout()
    return close
  }
  override func arrange(in rect: CGRect) {
    let (gap, rtl, markW): (CGFloat, Bool, CGFloat) = (rect.width < 64 ? Space.extraSmall : Space.small - 2, isLayoutRightToLeft, mark.preferredWidth)
    var (lead, trail) = (CGFloat(0), rect.width)
    func put(_ view: NativeView, _ pos: CGFloat, _ wid: CGFloat, _ hgt: CGFloat) {
      view.place(in: rect.horizontalSlot(pos, wid, hgt, rtl: rtl, roundY: true))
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
  static let side = platformValue(mac: CGSize(width: 25, height: 22), ios: CGSize(width: 22, height: 20))
  static let radius = Theme.Radius.small - 2
  #if os(macOS)
    private static func makeSide() -> ContentButton { ContentButton(frame: .zero) }
  #else
    private static func makeSide() -> ContentButton { TouchPrimaryActionButton(type: .system) }
  #endif
  private let (chat, terminal, pill) = (makeSide(), makeSide(), CALayer())
  private var (selected, accent, background): (SessionViewMode?, NativeColor, NativeColor) = (nil, .clear, .clear)
  var choose: ((SessionViewMode) -> Void)?
  var accessibilityButtons: [ContentButton] { [chat, terminal] }
  convenience init(choose: @escaping (SessionViewMode) -> Void) {
    self.init(frame: .zero)
    self.choose = choose
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    (hitTestBehavior, pill.cornerCurve, pill.cornerRadius, pill.borderWidth) = (.passThroughBackground, .continuous, Self.radius, 1)
    addSublayer(pill)
    for (btn, side) in [(chat, SessionViewMode.chat), (terminal, .terminal)] {
      let help = "Show the session's \(side.title.lowercased()) (Option-Command-\\)"
      btn.configureAccessibility(id: "tab-view-mode-\(side.rawValue)", label: side.title, help: help)
      btn.setToolTip(help)
      #if os(macOS)
        (btn.title, btn.isBordered, btn.wantsLayer, btn.imagePosition, btn.target, btn.action) = ("", false, true, .imageOnly, self, #selector(chooseSide(_:)))
      #else
        btn.isPointerInteractionEnabled = true
        btn.onTap { [weak self] in self?.choose?(side) }
      #endif
    }
    addSubviews([chat, terminal])
    configureAccessibility(id: "session-view-mode", label: "Chat or Terminal", role: .group, isElement: true)
    setAccessibleElements([chat, terminal])
  }
  #if os(macOS)
    @objc private func chooseSide(_ btn: ContentButton) { choose?(btn === chat ? .chat : .terminal) }
  #endif
  func show(_ mode: SessionViewMode, in env: TabCtx) { show(mode, env: env) }
  func show(_ mode: SessionViewMode, env: TabCtx, hoverColor: NativeColor? = nil) {
    let fill = hoverColor ?? env.tint(.hover)
    #if os(macOS)
      let (tint, onCol, offCol, fillA, brdA): (NSColor, NSColor, NSColor, CGFloat, CGFloat) = (env.controlAccent, .labelColor, .secondaryLabelColor, 0.24, 0.40)
    #else
      let tint = env.tint(Theme.accent)
      let (onCol, offCol, fillA, brdA): (UIColor, UIColor, CGFloat, CGFloat) = (tint, .tertiaryLabel, 0.18, 0.45)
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
      btn.setButtonTint(active ? onCol : offCol)
    }
    if tintChg { (pill.backgroundColor, pill.borderColor) = (tint.withAlphaComponent(fillA).cgColor, tint.withAlphaComponent(brdA).cgColor) }
    if selChg { positionPill(animated: anim) }
  }
  override func arrange(in rect: CGRect) {
    let (rtl, side, posY, lead, trail) = (isLayoutRightToLeft, Self.side, rect.midY - Self.side.height / 2, rect.minX + 1, rect.maxX - Self.side.width - 1)
    chat.place(x: rtl ? trail : lead, y: posY, width: side.width, height: side.height)
    terminal.place(x: rtl ? lead : trail, y: posY, width: side.width, height: side.height)
    positionPill(animated: false)
  }
  private func positionPill(animated: Bool) {
    guard let selected, case let box = selected == .chat ? chat.frame : terminal.frame, !box.isEmpty && pill.frame != box else { return }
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
    guard box.width > 0, let layer, (left, right) != shownEdges || gradient.frame != box else { return }
    shownEdges = (left, right)
    guard left || right else {
      if layer.mask != nil { layer.mask = nil }
      return
    }
    let (edge, solid, clear) = (min(0.5, fadeWidth / box.width), NativeColor.black.cgColor, NativeColor.clear.cgColor)
    withoutLayerAnimations {
      (gradient.frame, gradient.colors, gradient.locations) = (box, [left ? clear : solid, solid, solid, right ? clear : solid], [0, edge, 1 - edge, 1].map { .init(value: Double($0)) })
      if layer.mask !== gradient { layer.mask = gradient }
    }
  }
}
enum TabOverviewMenu {
  static func makeButton() -> NativeMenuButton {
    NativeMenuButton().tabWith { btn in
      btn.identify("tab-overview")
      #if os(macOS)
        (btn.symbolConfiguration, btn.contentTintColor) = (.init(pointSize: 12, weight: .semibold), .labelColor)
      #else
        (btn.tintColor, btn.isPointerInteractionEnabled) = (.secondaryLabel, true)
      #endif
    }
  }
  static func configure(_ btn: NativeMenuButton, state: TabsState, actions: TabActions, showAll: @escaping @MainActor () -> Void, locale: Locale) {
    btn.show(locale.loc("Tab overview, \(state.tabs.count) tabs"), symbol: "chevron.down", iconOnly: true, help: locale.loc("Search and switch tabs"))
    #if os(macOS)
      btn.synchronizeTitleAndSelectedItem()
    #else
      btn.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 11, weight: .semibold)
    #endif
    btn.items = {
      let head = locale.loc("Recently Closed")
      let tabs = state.tabs.map { tab in NativeMenuItem(title: tab.displayTitle, symbol: tab.kind.systemImage, isSelected: tab.id == state.selectedID) { actions.select(tab.id) } }
      let show = NativeMenuItem(title: locale.loc("Show All Tabs"), symbol: "square.grid.2x2", separatorBefore: !state.tabs.isEmpty, perform: showAll)
      let reopen: [NativeMenuItem] = actions.reopenClosed.map { [.init(title: locale.loc("Reopen Closed Tab"), symbol: "arrow.uturn.backward", perform: $0)] } ?? []
      let recent = state.recentlyClosed.prefix(8).map { tab in
        NativeMenuItem(title: tab.displayTitle, symbol: tab.kind.systemImage, identifier: "reopen-tab-\(tab.id)", isEnabled: actions.reopenTab != nil, group: head) { actions.reopenTab?(tab.id) }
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
    static func configureSmallChooserControl(_ ctrl: NativeView, captionFont _: NativeFont?) { (ctrl as? NSControl)?.controlSize = .small }
    static func stylePaneEditorActionButtons(_ buttons: [NativeButton]) {}
  #else
    static let shortcutFooterText: String? = sloc("With a touch keyboard, Return inserts a new line.")
    static var shortcutKeysFontSize: CGFloat { UIFont.preferredFont(forTextStyle: .callout).pointSize }
    static func configureSmallChooserControl(_ ctrl: NativeView, captionFont: NativeFont?) { (ctrl as? UIButton)?.titleLabel?.font = captionFont }
    static func stylePaneEditorActionButtons(_ buttons: [NativeButton]) {
      for btn in buttons {
        var cfg = btn.configuration ?? .plain()
        (cfg.background.backgroundColor, cfg.background.cornerRadius, cfg.imagePadding, cfg.contentInsets) = (.tertiarySystemFill, 8, 6, .init(top: 8, leading: 12, bottom: 8, trailing: 12))
        btn.configuration = cfg
      }
    }
  #endif
}
#if os(macOS)
  class MacSheetPanel: NSPanel {
    static func dismiss<Window: NSWindow>(_ slot: inout Window?) {
      let win = slot
      slot = nil
      if let win { win.sheetParent?.endSheet(win) }
    }
    init(size: NSSize, style: NSWindow.StyleMask = [.titled]) {
      super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
      (isReleasedWhenClosed, isRestorable) = (false, false)
    }
    convenience init(_ content: NSView, size: NSSize, style: NSWindow.StyleMask = [.titled], defaultButton: NSButton?, firstResponder: NSResponder?, id: String? = nil, layoutNow: Bool = false) {
      self.init(size: size, style: style)
      contentView = content
      if layoutNow { (content as? NativeLayoutView)?.layoutNow() }
      (defaultButtonCell, initialFirstResponder) = (defaultButton?.cell as? NSButtonCell, firstResponder as? NSView)
      if let id { setAccessibilityIdentifier(id) }
    }
    init(owner: NSWindow, maxW: CGFloat, maxH: CGFloat, minW: CGFloat, minH: CGFloat) {
      let size = owner.contentLayoutRect.size
      let rect = cgRect(0, 0, min(maxW, max(minW, size.width)), min(maxH, max(minH, size.height)))
      super.init(contentRect: rect, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      (isReleasedWhenClosed, isRestorable) = (false, false)
    }
    @objc func closeSheet() { sheetParent?.endSheet(self) }
    override func cancelOperation(_ sender: Any?) { closeSheet() }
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
  extension ContentButton {
    func setAttributedLabel(_ text: NSAttributedString) { attributedTitle = text }
  }
  extension TabContextMenu {
    func tabMacMenu(copy: CopyAction) -> NSMenu { NSMenu().tabWith { MacTabMenu.append(commands(copy: copy), to: $0) } }
  }
  extension NSMenu {
    @discardableResult func tabWith(_ body: (NSMenu) -> Void) -> NSMenu {
      body(self)
      return self
    }
  }
  enum MacTabMenu {
    static func menu(_ entries: [TabMenuEntry], title: String = "", enabled: Bool = true) -> NSMenu {
      NSMenu(title: title).tabWith { append(entries, to: $0, enabled: enabled) }
    }
    static func append(_ entries: [TabMenuEntry], to menu: NSMenu, enabled: Bool = true) {
      menu.autoenablesItems = false
      for entry in entries {
        switch entry {
        case .divider: if menu.numberOfItems > 0 && menu.items.last?.isSeparatorItem != true { menu.addItem(.separator()) }
        case .header(let title):
          if menu.numberOfItems > 0 && menu.items.last?.isSeparatorItem != true { menu.addItem(.separator()) }
          menu.addItem(.sectionHeader(title: title))
        case .label(let title): menu.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
        case .submenu(let title, let kids, let sym, let id, let subEnabled):
          let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
          let sub = NSMenu(title: title).tabWith { append(kids, to: $0, enabled: enabled && subEnabled) }
          (item.submenu, item.image, item.isEnabled) = (sub, sym.flatMap(NativeImage.sym), enabled && subEnabled && !kids.isEmpty)
          if let id { item.setAccessibilityIdentifier(id) }
        case .action(let cmd):
          let item = NativeMenuItem(
            title: cmd.title, symbol: cmd.symbol, identifier: cmd.identifier,
            isEnabled: enabled && cmd.enabled, isSelected: cmd.checked,
            help: cmd.toolTip ?? cmd.help, perform: cmd.run
          ).makeNSMenuItem()
          if let subtitle = cmd.subtitle { item.subtitle = subtitle }
          if cmd.destructive { item.attributedTitle = NSAttributedString(string: cmd.title, attributes: [.foregroundColor: NSColor.systemRed]) }
          menu.addItem(item)
        }
      }
    }
  }
#else
  extension NativeView {
    var tabCoordinates: CGRect { convert(bounds, to: nil) }
    func tabSetRTL(_ rtl: Bool) { semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight }
    func tabHideA11y(_ hidden: Bool) { accessibilityElementsHidden = hidden }
    func tabReqHCompress() { setContentCompressionResistancePriority(.required, for: .horizontal) }
    func tabAnnounceLayout(_ target: NativeView) { unsafe UIAccessibility.post(notification: .layoutChanged, argument: target) }
    func tabWindowTitle(_ title: String) {}
    func tabLayerFrame(_ rect: CGRect) -> CGRect { rect }
    func tabNavOrder(_ els: [NativeView]) {}
    func tabSplitHinge() -> (compact: Bool, hinge: CGRect?) { (isCompactHorizontalSizeClass, sideBySideHinge()) }
  }
  extension NSLayoutXAxisAnchor { func tabPin(_ to: NSLayoutXAxisAnchor, _ off: CGFloat = 0) -> NSLayoutConstraint { constraint(equalTo: to, constant: off) } }
  extension NSLayoutYAxisAnchor { func tabPin(_ to: NSLayoutYAxisAnchor, _ off: CGFloat = 0) -> NSLayoutConstraint { constraint(equalTo: to, constant: off) } }
  extension NSLayoutDimension {
    func tabMin(_ val: CGFloat) -> NSLayoutConstraint { constraint(greaterThanOrEqualToConstant: val) }
    func tabEq(_ val: CGFloat) -> NSLayoutConstraint { constraint(equalToConstant: val) }
  }
  extension ContentButton {
    func setAttributedLabel(_ text: NSAttributedString) { setAttributedTitle(text, for: .normal) }
  }
  @MainActor enum MobileTabMenu {
    static func menu(_ entries: [TabMenuEntry], enabled: Bool = true, isCurrent: @escaping @MainActor () -> Bool = { true }) -> UIMenu? {
      entries.isEmpty ? nil : UIMenu(children: elements(entries, enabled: enabled, isCurrent: isCurrent))
    }
    static func accessible(_ entries: [TabMenuEntry], prefix: String = "") -> [TabMenuEntry.Item] {
      entries.flatMap { entry -> [TabMenuEntry.Item] in
        switch entry {
        case .action(let item): item.enabled ? [.init(title: prefix + item.title, run: item.run)] : []
        case .submenu(let title, let kids, _, _, _): accessible(kids, prefix: prefix + title + ", ")
        case .header, .label, .divider: []
        }
      }
    }
    static func customActions(_ items: [TabMenuEntry.Item], isValid: @escaping () -> Bool) -> [UIAccessibilityCustomAction] {
      items.map { item in
        UIAccessibilityCustomAction(name: item.title) { _ in
          guard isValid() else { return false }
          item.run()
          return true
        }
      }
    }
    static func elements(_ entries: [TabMenuEntry], enabled: Bool = true, isCurrent: @escaping @MainActor () -> Bool = { true }) -> [UIMenuElement] {
      var sections: [(title: String?, items: [UIMenuElement])] = []
      func flush(_ title: String? = nil) {
        if sections.last?.items.isEmpty == true && sections.last?.title == nil { sections[sections.count - 1].title = title }
        else { sections.append((title, [])) }
      }
      func append(_ el: UIMenuElement) {
        if sections.isEmpty { sections.append((nil, [])) }
        sections[sections.count - 1].items.append(el)
      }
      for entry in entries {
        switch entry {
        case .divider: flush()
        case .header(let title): flush(title)
        case .label(let title): append(UIAction(title: title, attributes: .disabled) { _ in })
        case .submenu(let title, let kids, let sym, let id, let subEnabled):
          let menu = UIMenu(title: title, image: sym.flatMap(NativeImage.sym), children: elements(kids, enabled: enabled && subEnabled, isCurrent: isCurrent))
          menu.accessibilityIdentifier = id
          append(menu)
        case .action(let item):
          var attrs: UIMenuElement.Attributes = item.destructive ? .destructive : []
          if !enabled || !item.enabled { attrs.insert(.disabled) }
          let act = UIAction(title: item.title, image: item.symbol.flatMap(NativeImage.sym), attributes: attrs, state: item.checked ? .on : .off) { _ in
            if enabled && item.enabled && isCurrent() { item.run() }
          }
          (act.subtitle, act.accessibilityHint, act.accessibilityIdentifier) = (item.subtitle ?? item.toolTip, item.help, item.identifier)
          append(act)
        }
      }
      sections.removeAll { $0.items.isEmpty }
      if sections.count == 1 && sections[0].title == nil { return sections[0].items }
      return sections.map { UIMenu(title: $0.title ?? "", options: .displayInline, children: $0.items) }
    }
  }
#endif
