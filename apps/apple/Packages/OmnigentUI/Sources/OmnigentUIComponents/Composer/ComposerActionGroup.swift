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
  let title: String
  let help: String
  var hint: String?
  var value: String?
  var busy = false
  var enabled = true
  var alternative: Alternative?
  var isStop: Bool { kind == .stop }
  var symbol: String {
    switch kind {
    case .stop: "stop.fill"
    case .submit(.queue): "text.append"
    case .submit: "arrow.up"
    }
  }
  var identifier: String { isStop ? "composer-stop" : "composer-send" }
}
struct ComposerActionAppearance: Equatable {
  let diameter: CGFloat
  let radius: CGFloat
  let pointSize: CGFloat
  let reducedMotion: Bool
  let fill: NativeColor
  let ink: NativeColor
  init(face: ComposerActionFace, environment: NativeViewContext) {
    let layout = environment.composerLayoutStyle
    (diameter, radius, reducedMotion, pointSize) = (
      layout.sendCircle, layout.sendCornerRadius, environment.accessibilityReduceMotion,
      environment.font(face.isStop ? .caption1 : .body).pointSize
    )
    if face.isStop {
      let dark = environment.colorScheme == .dark
      (fill, ink) = (
        NativeColor(white: dark ? 0.92 : 0.1, alpha: 1).resolved(in: environment),
        (dark ? NativeColor.black : .white).resolved(in: environment)
      )
    } else {
      (fill, ink) = (
        (face.value == nil ? ThemeColor.accent : .hover).resolve(in: environment),
        (face.value == nil || face.busy ? ThemeColor.onAccent : .secondary).resolve(in: environment)
      )
    }
  }
  func rect(in bounds: CGRect) -> CGRect {
    CGRect(
      x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2, width: diameter,
      height: diameter)
  }
}
final class ComposerActionButton: ContentButton {
  private let circle = CALayer()
  private var (face, faceStyle): (ComposerActionFace?, ComposerActionAppearance?) = (nil, nil)
  private var press: (() -> Void)?
  private var choose: ((ComposerSendIntent) -> Void)?
  private var progress: NativeSpinner?
  override init(frame: CGRect) {
    super.init(frame: frame)
    composerLayer?.insertSublayer(circle, at: 0)
    #if os(macOS)
      configureAccessibility(role: .button, isElement: true)
      (title, isBordered, imagePosition) = ("", false, .imageOnly)
    #else
      isOpaque = false
    #endif
    bindSelfAction(#selector(activate), press: true)
  }
  @available(*, unavailable) required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }
  func update(
    _ next: ComposerActionFace, environment: NativeViewContext, press: @escaping () -> Void,
    choose: @escaping (ComposerSendIntent) -> Void
  ) {
    self.press = press
    self.choose = choose
    let style = ComposerActionAppearance(face: next, environment: environment)
    let enabled = next.enabled && environment.isEnabled
    if face?.kind != next.kind { cancelActivePress() }
    if isEnabled != enabled { isEnabled = enabled }
    guard face != next || faceStyle != style else { return }
    let menuChanged = face?.alternative != next.alternative
    (face, faceStyle) = (next, style)
    let symbol =
      (!next.busy || style.reducedMotion)
      ? NativeImage.symbol(
        next.busy ? "hourglass" : next.symbol, pointSize: style.pointSize,
        weight: next.isStop ? .bold : .semibold) : nil
    setButtonImage(symbol)
    setButtonTint(style.ink)
    updateProgress(next.busy && !style.reducedMotion, tint: style.ink)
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
  private func updateProgress(_ busy: Bool, tint: NativeColor) {
    guard busy else {
      progress?.removeFromSuperview()
      progress = nil
      return
    }
    let indicator = progress ?? NativeSpinner(size: .small)
    if progress == nil {
      indicator.configureAccessibility(isElement: false)
      indicator.setInteractionEnabled(false)
      progress = indicator
      addSubview(indicator)
    }
    indicator.setIndicatorTint(tint)
  }
  private func syncCircle() {
    withoutLayerAnimations {
      if let faceStyle {
        (circle.isHidden, circle.backgroundColor, circle.cornerRadius, circle.frame) = (
          false, faceStyle.fill.cgColor, faceStyle.radius, faceStyle.rect(in: bounds)
        )
      } else {
        circle.isHidden = true
      }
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
  #if os(macOS)
    override func layout() {
      super.layout()
      layoutDecorations()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    private func updateAlternative(_ alternative: ComposerActionFace.Alternative?) {
      guard let alternative else {
        menu = nil
        setAccessibilityCustomActions(nil)
        return
      }
      menu = NativeMenu.makeNSMenu([
        NativeMenuItem(title: alternative.title, isEnabled: alternative.enabled) { [weak self] in
          _ = self?.select(alternative)
        }, NativeMenuItem(title: "Option-Command-Return", isEnabled: false),
      ])
      let action = NSAccessibilityCustomAction(name: alternative.title) { [weak self] in
        self?.select(alternative) == true
      }
      setAccessibilityCustomActions(alternative.enabled ? [action] : nil)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      layoutDecorations()
    }
    private func updateAlternative(_ alternative: ComposerActionFace.Alternative?) {
      guard let alternative else {
        (menu, accessibilityCustomActions) = (nil, nil)
        return
      }
      menu = NativeMenu.makeUIMenu([
        NativeMenuItem(
          title: alternative.title, isEnabled: alternative.enabled, help: "Option-Command-Return"
        ) { [weak self] in _ = self?.select(alternative) }
      ])
      showsMenuAsPrimaryAction = false
      let accessible = UIAccessibilityCustomAction(name: alternative.title) { [weak self] _ in
        self?.select(alternative) == true
      }
      accessibilityCustomActions = alternative.enabled ? [accessible] : nil
    }
  #endif
}
struct ComposerActionGroup: NativeControlConfiguration {
  let stop: ComposerActionFace?
  let send: ComposerActionFace?
  let caption: String?
  let perform: (ComposerSendIntent) -> Void
  let interrupt: (() -> Void)?
  var editor: ComposerEditorActions?
  typealias Control = ComposerActionGroupView
  typealias Coordinator = Void
  func makeControl(context: Context) -> ComposerActionGroupView { .init(frame: .zero) }
  func refresh(_ view: ComposerActionGroupView, context: Context) {
    view.update(self, environment: context.environment)
  }
  func measure(
    _ proposal: ControlSizeLimit, control view: ComposerActionGroupView, context: Context
  ) -> CGSize? { view.size(fitting: proposal.width) }
}
final class ComposerActionGroupView: NativeLayoutView {
  private let stop = ComposerActionButton(frame: .zero)
  private let send = ComposerActionButton(frame: .zero)
  private var editorViews: ComposerEditorActionViews?
  private let caption = NativeLabel("", secondary: true, lines: 1)
  private var targetSize: CGFloat = 0
  private var captionSize = CGSize.zero
  private var (captionText, captionTypeSize): (String?, InterfaceTextSize?) = (nil, nil)
  private var rtl = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    hitTestBehavior = .passThroughBackground
    for view in [stop, caption, send] as [NativeView] { addSubview(view) }
    caption.configureAccessibility(id: "composer-send-intent", isElement: false)
    caption.hideControlCellAccessibility()
  }
  func update(_ group: ComposerActionGroup, environment: NativeViewContext) {
    let (previousSize, wasRTL, stopWasHidden, previousEditor) = (
      size(fitting: nil), rtl, stop.isHidden, editorViews?.metrics
    )
    (rtl, targetSize) = (
      environment.layoutDirection == .rightToLeft, environment.composerLayoutStyle.sendTarget
    )
    if stop.isHidden != (group.stop == nil) { stop.isHidden = group.stop == nil }
    if send.isHidden != (group.send == nil) { send.isHidden = group.send == nil }
    #if os(macOS)
      if stop.keyEquivalent.isEmpty {
        (stop.keyEquivalent, stop.keyEquivalentModifierMask) = (".", .command)
      }
      let key = environment.commandReturnOwner == .approve ? "" : "\r"
      if send.keyEquivalent != key {
        (send.keyEquivalent, send.keyEquivalentModifierMask) = (key, .command)
      }
    #endif
    if let face = group.stop {
      stop.update(
        face, environment: environment, press: { group.interrupt?() }, choose: group.perform)
    } else if stop.isEnabled {
      stop.isEnabled = false
    }
    if let face = group.send, case .submit(let intent) = face.kind {
      send.update(
        face, environment: environment, press: { group.perform(intent) }, choose: group.perform)
    } else if send.isEnabled {
      send.isEnabled = false
    }
    if let controls = group.editor {
      let views = editorViews ?? ComposerEditorActionViews(in: self)
      editorViews = views
      views.update(controls, environment: environment)
    } else if let views = editorViews {
      views.remove()
      editorViews = nil
    }
    updateCaption(group.caption, environment: environment)
    if previousSize != size(fitting: nil) || wasRTL != rtl || stopWasHidden != stop.isHidden
      || previousEditor != editorViews?.metrics
    {
      requestLayout()
    }
  }
  private func updateCaption(_ text: String?, environment: NativeViewContext) {
    guard text != captionText || captionTypeSize != environment.dynamicTypeSize else { return }
    (captionText, captionTypeSize) = (text, environment.dynamicTypeSize)
    guard let text else {
      captionSize = .zero
      return
    }
    let font = environment.font(.caption1)
    if caption.font != font { caption.font = font }
    caption.value = text
    captionSize = caption.intrinsicContentSize
  }
  private var buttonsWidth: CGFloat {
    let count = (stop.isHidden ? 0 : 1) + (send.isHidden ? 0 : 1)
    return CGFloat(count) * targetSize + (count == 2 ? Theme.Spacing.small : 0)
  }
  private func fitsCaption(in width: CGFloat) -> Bool {
    captionSize.width > 0 && width >= buttonsWidth + Theme.Spacing.small + captionSize.width
  }
  func size(fitting width: CGFloat?) -> CGSize {
    let extra = editorViews?.metrics.reservedWidth ?? 0
    let shown = fitsCaption(in: (width ?? .infinity) - extra)
    return CGSize(
      width: extra + buttonsWidth + (shown ? Theme.Spacing.small + captionSize.width : 0),
      height: max(targetSize, shown ? captionSize.height : 0, editorViews?.metrics.height ?? 0))
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(fitting: limit.width) }
  override func arrange(in rect: CGRect) {
    let (gap, buttonSize) = (Theme.Spacing.small, CGSize(width: targetSize, height: targetSize))
    let editor = editorViews
    let extra = editor?.metrics.reservedWidth ?? 0
    var offset: CGFloat = 0
    func frame(_ size: CGSize, gap: CGFloat) -> CGRect {
      let placed = rect.horizontalSlot(offset, width: size.width, height: size.height, rtl: rtl)
      offset += size.width + gap
      return placed
    }
    editor?.placeChord(frame)
    if editor?.metrics.beforeSend == true { editor?.placeButtons(frame) }
    stop.frame = stop.isHidden ? .zero : frame(buttonSize, gap: gap)
    caption.isHidden = !fitsCaption(in: rect.width - extra)
    caption.frame = caption.isHidden ? .zero : frame(captionSize, gap: gap)
    send.frame = send.isHidden ? .zero : frame(buttonSize, gap: gap)
    if let editor, !editor.metrics.beforeSend {
      offset += editor.metrics.spacing - gap
      editor.placeButtons(frame)
    }
  }
  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === caption ? nil : hit
    }
  #endif
}
