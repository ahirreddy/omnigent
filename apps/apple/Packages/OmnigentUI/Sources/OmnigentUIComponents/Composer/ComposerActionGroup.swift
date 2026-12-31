import CoreGraphics
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct ComposerActionFace: Equatable {
  struct Alternative: Equatable {
    let intent: ComposerSendIntent
    let title: String
    let enabled: Bool
  }
  enum Kind: Equatable {
    case stop
    case submit(ComposerSendIntent)
  }
  let kind: Kind
  let title, help: String
  var hint: String?
  var value: String?
  var busy = false
  var enabled = true
  var alternative: Alternative?
  var isStop: Bool { kind == .stop }
  var identifier: String { isStop ? "composer-stop" : "composer-send" }
  var symbol: String {
    switch kind {
    case .stop: "stop.fill"
    case .submit(.queue): "text.append"
    case .submit: "arrow.up"
    }
  }
}
final class ComposerActionButton: ContentButton {
  private struct Style: Equatable {
    let diameter, radius, pointSize: CGFloat
    let reducedMotion: Bool
    let fill, ink: NativeColor
    init(face: ComposerActionFace, env: NativeViewContext) {
      let layout = env.composerLayoutStyle
      (diameter, radius) = (layout.sendCircle, layout.sendCornerRadius)
      reducedMotion = env.accessibilityReduceMotion
      pointSize = env.font(face.isStop ? .caption1 : .body).pointSize
      if face.isStop {
        let dark = env.colorScheme == .dark
        fill = NativeColor(white: dark ? 0.92 : 0.1, alpha: 1).resolved(in: env)
        ink = (dark ? NativeColor.black : .white).resolved(in: env)
      } else {
        let accent = face.value == nil
        fill = env.tint(accent ? .accent : .hover)
        ink = env.tint(accent || face.busy ? .onAccent : .secondary)
      }
    }
  }
  private let circle = CALayer()
  private var (face, faceStyle): (ComposerActionFace?, Style?) = (nil, nil)
  private var press: (() -> Void)?
  private var choose: ((ComposerSendIntent) -> Void)?
  private var progress: NativeSpinner?
  override init(frame: CGRect) {
    super.init(frame: frame)
    circle.zPosition = -1
    backingLayer?.insertSublayer(circle, at: 0)
    #if os(macOS)
      configureAccessibility(role: .button, isElement: true)
      (title, isBordered, imagePosition) = ("", false, .imageOnly)
    #else
      isOpaque = false
    #endif
    bindSelfAction(#selector(activate), press: true)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  func update(
    _ next: ComposerActionFace, env: NativeViewContext, press: @escaping () -> Void,
    choose: @escaping (ComposerSendIntent) -> Void
  ) {
    (self.press, self.choose) = (press, choose)
    let (style, enabled) = (Style(face: next, env: env), next.enabled && env.isEnabled)
    if face?.kind != next.kind { cancelButtonTracking() }
    if isEnabled != enabled { isEnabled = enabled }
    guard face != next || faceStyle != style else { return }
    let menuChanged = face?.alternative != next.alternative
    (face, faceStyle) = (next, style)
    let sym =
      (!next.busy || style.reducedMotion)
      ? NativeImage.symbol(
        next.busy ? "hourglass" : next.symbol, pointSize: style.pointSize,
        weight: next.isStop ? .bold : .semibold) : nil
    setButtonImage(sym)
    setButtonTint(style.ink)
    if next.busy && !style.reducedMotion {
      let indicator = progress ?? NativeSpinner(size: .small)
      if progress == nil {
        indicator.configureAccessibility(isElement: false)
        indicator.setInteractionEnabled(false)
        progress = indicator
        addSubview(indicator)
      }
      indicator.setIndicatorTint(style.ink)
    } else {
      progress?.removeFromSuperview()
      progress = nil
    }
    if menuChanged { updateAlternative(next.alternative) }
    configureAccessibility(
      id: next.identifier, label: next.title, value: next.value, help: next.hint ?? next.help)
    setToolTip(next.help)
    syncCircle()
    requestLayout()
  }
  @objc private func activate() { if isEnabled { press?() } }
  private func select(_ item: ComposerActionFace.Alternative) -> Bool {
    guard isEnabled, item.enabled, face?.alternative == item else { return false }
    choose?(item.intent)
    return true
  }
  private func syncCircle() {
    withoutLayerAnimations {
      guard let style = faceStyle else {
        circle.isHidden = true
        return
      }
      #if !os(macOS)
        if circle.superlayer === layer, layer.sublayers?.first !== circle {
          layer.insertSublayer(circle, at: 0)
        }
      #endif
      let side = style.diameter
      circle.isHidden = false
      (circle.backgroundColor, circle.cornerRadius) = (style.fill.cgColor, style.radius)
      circle.frame = CGRect(
        x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
    }
  }
  private func layoutDecorations() {
    syncCircle()
    guard let progress else { return }
    let size = progress.intrinsicContentSize
    progress.place(
      x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width,
      height: size.height)
  }
  private func updateAlternative(_ alt: ComposerActionFace.Alternative?) {
    guard let alt else {
      menu = nil
      setCustomAccessibilityActions([])
      return
    }
    #if os(macOS)
      menu = NativeMenu.makeNSMenu([
        NativeMenuItem(title: alt.title, isEnabled: alt.enabled) { [weak self] in
          _ = self?.select(alt)
        }, NativeMenuItem(title: "Option-Command-Return", isEnabled: false),
      ])
    #else
      menu = NativeMenu.makeUIMenu([
        NativeMenuItem(title: alt.title, isEnabled: alt.enabled, help: "Option-Command-Return") {
          [weak self] in _ = self?.select(alt)
        }
      ])
      showsMenuAsPrimaryAction = false
    #endif
    let action: @MainActor @Sendable () -> Bool = { [weak self] in
      guard let self, let cur = face?.alternative else { return false }
      return select(cur)
    }
    setCustomAccessibilityActions(alt.enabled ? [(alt.title, action)] : [])
  }
  #if os(macOS)
    override func layout() {
      super.layout()
      layoutDecorations()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      layoutDecorations()
    }
  #endif
}
struct ComposerActionGroup {
  let stop, send: ComposerActionFace?
  let caption: String?
  let perform: (ComposerSendIntent) -> Void
  let interrupt: (() -> Void)?
  let editor: ComposerEditorActions
}
final class ComposerActionGroupView: NativeLayoutView {
  private struct LayoutKey: Equatable {
    let (rtl, stopHidden, sendHidden, dictateHidden, expandHidden, beforeSend):
      (Bool, Bool, Bool, Bool, Bool, Bool)
    let (targetSize, editorSpacing, captionPointSize): (CGFloat, CGFloat, CGFloat)
    let (chordTitle, captionText): (String?, String?)
  }
  private let (stop, send) = (ComposerActionButton(), ComposerActionButton())
  private let (dictate, expand) = (ComposerEditorButtonView(), ComposerEditorButtonView())
  private let chord = NativeLabel(
    "", font: .preferredFont(forTextStyle: .callout), secondary: true, lines: 1)
  private let caption = NativeLabel("", secondary: true, lines: 1)
  private var (targetSize, editorSpacing): (CGFloat, CGFloat) = (0, Gap.extraSmall)
  private var (beforeSend, rtl): (Bool, Bool) = (false, false)
  private var captionText: String?
  private var lastLayout: LayoutKey?
  override init(frame: CGRect) {
    super.init(frame: frame)
    hitTestBehavior = .passThroughBackground
    addSubviews([chord, dictate, expand, stop, caption, send])
    caption.configureAccessibility(id: "composer-send-intent", isElement: false)
    chord.configureAccessibility(id: "composer-send-chord", isElement: false)
    caption.hideControlCellAccessibility()
    chord.hideControlCellAccessibility()
  }
  func update(_ group: ComposerActionGroup, environment env: NativeViewContext) {
    (rtl, targetSize) = (env.isRightToLeft, env.composerLayoutStyle.sendTarget)
    (stop.isHidden, send.isHidden) = (group.stop == nil, group.send == nil)
    #if os(macOS)
      if stop.keyEquivalent.isEmpty {
        (stop.keyEquivalent, stop.keyEquivalentModifierMask) = (".", .command)
      }
      let key = env.commandReturnOwner == .approve ? "" : "\r"
      if send.keyEquivalent != key {
        (send.keyEquivalent, send.keyEquivalentModifierMask) = (key, .command)
      }
    #endif
    if let face = group.stop {
      stop.update(face, env: env, press: { group.interrupt?() }, choose: group.perform)
    } else {
      stop.isEnabled = false
    }
    if let face = group.send, case .submit(let intent) = face.kind {
      send.update(face, env: env, press: { group.perform(intent) }, choose: group.perform)
    } else {
      send.isEnabled = false
    }
    let ctrls = group.editor
    if let cmd = ctrls.dictate {
      let dictEnv = env.setting(\.isEnabled, env.isEnabled && ctrls.dictateEnabled)
      dictate.update(cmd.command, shortcutOnly: cmd.shortcutOnly, action: cmd.action, env: dictEnv)
    }
    dictate.isHidden = ctrls.dictate == nil
    if let cmd = ctrls.expand {
      expand.update(cmd.command, shortcutOnly: cmd.shortcutOnly, action: cmd.action, env: env)
    }
    expand.isHidden = platformValue(
      mac: ctrls.expand == nil, ios: ctrls.expand?.shortcutOnly != false)
    chord.isHidden = ctrls.sendChord == nil
    if let sendChord = ctrls.sendChord, chord.value != sendChord.title {
      chord.value = sendChord.title
      chord.setToolTip(sendChord.help)
    }
    (beforeSend, editorSpacing, captionText) = (ctrls.beforeSend, ctrls.spacing, group.caption)
    let captionPointSize = env.font(.caption1).pointSize
    if let text = group.caption {
      caption.font = env.font(.caption1)
      caption.value = text
    }
    let nextLayout = LayoutKey(
      rtl: rtl, stopHidden: stop.isHidden, sendHidden: send.isHidden,
      dictateHidden: dictate.isHidden, expandHidden: expand.isHidden, beforeSend: beforeSend,
      targetSize: targetSize, editorSpacing: editorSpacing, captionPointSize: captionPointSize,
      chordTitle: ctrls.sendChord?.title, captionText: captionText)
    if lastLayout != nextLayout {
      lastLayout = nextLayout
      invalidateMeasurement()
      requestLayout()
    }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    layout(width: limit.width, rect: nil)
  }
  override func arrange(in rect: CGRect) { _ = layout(width: rect.width, rect: rect) }
  private func layout(width proposal: CGFloat?, rect: CGRect?) -> CGSize {
    let (gap, btnSize) = (Gap.small, CGSize(width: targetSize, height: targetSize))
    let chordS = chord.isHidden ? .zero : chord.intrinsicContentSize
    let dictS = dictate.isHidden ? .zero : dictate.intrinsicContentSize
    let expS = expand.isHidden ? .zero : expand.intrinsicContentSize
    let capS = captionText == nil ? .zero : caption.intrinsicContentSize
    let extra = [chordS, dictS, expS].reduce(0) {
      $0 + ($1.width > 0 ? editorSpacing + $1.width : 0)
    }
    let btnCount = (stop.isHidden ? 0 : 1) + (send.isHidden ? 0 : 1)
    let btnsW = CGFloat(btnCount) * targetSize + (btnCount == 2 ? gap : 0)
    let showCap = capS.width > 0 && (proposal ?? .infinity) - extra >= btnsW + gap + capS.width
    if let rect {
      var offset: CGFloat = 0
      func slot(_ size: CGSize, _ space: CGFloat) -> CGRect {
        let placed = rect.horizontalSlot(offset, size.width, size.height, rtl: rtl)
        offset += size.width + space
        return placed
      }
      func placeButtons() {
        dictate.frame = dictS.width == 0 ? .zero : slot(dictS, editorSpacing)
        expand.frame = expS.width == 0 ? .zero : slot(expS, editorSpacing)
      }
      if chordS.width > 0 { chord.frame = slot(chordS, editorSpacing) }
      if beforeSend { placeButtons() }
      stop.frame = stop.isHidden ? .zero : slot(btnSize, gap)
      caption.isHidden = !showCap
      caption.frame = showCap ? slot(capS, gap) : .zero
      send.frame = send.isHidden ? .zero : slot(btnSize, gap)
      if !beforeSend {
        offset += editorSpacing - gap
        placeButtons()
      }
    }
    let height = max(
      targetSize, showCap ? capS.height : 0, max(chordS.height, dictS.height, expS.height))
    return CGSize(width: extra + btnsW + (showCap ? gap + capS.width : 0), height: height)
  }
  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === caption ? nil : hit
    }
  #endif
}
