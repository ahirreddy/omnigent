import OmnigentCoreFFI
import OmnigentPlatform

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
    diameter = layout.sendCircle
    radius = layout.sendCornerRadius
    reducedMotion = environment.accessibilityReduceMotion
    #if os(macOS)
      pointSize = NSFont.preferredFont(forTextStyle: face.isStop ? .caption1 : .body).pointSize
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      pointSize =
        UIFont.preferredFont(forTextStyle: face.isStop ? .caption1 : .body, compatibleWith: traits)
        .pointSize
    #endif
    if face.isStop {
      let dark = environment.colorScheme == .dark
      fill = NativeColor(white: dark ? 0.92 : 0.1, alpha: 1).resolved(in: environment)
      ink = (dark ? NativeColor.black : .white).resolved(in: environment)
    } else {
      let background = face.value == nil ? ThemeColor.accent : .hover
      let foreground = face.value == nil || face.busy ? ThemeColor.onAccent : .secondary
      fill = background.resolve(in: environment)
      ink = foreground.resolve(in: environment)
    }
  }

  func rect(in bounds: CGRect) -> CGRect {
    CGRect(
      x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2, width: diameter,
      height: diameter)
  }
}

#if os(macOS)
  typealias ComposerPlatformButton = MacPressButton
#else
  typealias ComposerPlatformButton = UIButton
#endif

final class ComposerActionButton: ComposerPlatformButton {
  private var face: ComposerActionFace?
  private var faceStyle: ComposerActionAppearance?
  private var press: (() -> Void)?
  private var choose: ((ComposerSendIntent) -> Void)?
  #if os(macOS)
    private var progress: NSProgressIndicator?
  #else
    private var progress: UIActivityIndicatorView?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      title = ""
      isBordered = false
      imagePosition = .imageOnly
      target = self
      action = #selector(activate)
    #else
      isOpaque = false
      addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func update(
    _ next: ComposerActionFace, environment: NativeViewContext,
    press: @escaping () -> Void, choose: @escaping (ComposerSendIntent) -> Void
  ) {
    self.press = press
    self.choose = choose
    let style = ComposerActionAppearance(face: next, environment: environment)
    let enabled = next.enabled && environment.isEnabled
    #if os(macOS)
      if face?.kind != next.kind { cancelPress() }
    #endif
    if isEnabled != enabled { isEnabled = enabled }
    guard face != next || faceStyle != style else { return }
    let menuChanged = face?.alternative != next.alternative
    face = next
    faceStyle = style
    updateSymbol(next, style: style)
    updateProgress(next.busy && !style.reducedMotion)
    if menuChanged { updateAlternative(next.alternative) }
    #if os(macOS)
      setAccessibilityLabel(next.title)
      setAccessibilityIdentifier(next.identifier)
      setAccessibilityValue(next.value)
      setAccessibilityHelp(next.hint ?? next.help)
      toolTip = next.help
      needsDisplay = true
      needsLayout = true
    #else
      accessibilityLabel = next.title
      accessibilityIdentifier = next.identifier
      accessibilityValue = next.value
      accessibilityHint = next.hint ?? next.help
      toolTip = next.help
      setNeedsDisplay()
      setNeedsLayout()
    #endif
  }

  @objc private func activate() {
    guard isEnabled else { return }
    press?()
  }

  private func select(_ item: ComposerActionFace.Alternative) -> Bool {
    guard isEnabled, item.enabled, face?.alternative == item else { return false }
    choose?(item.intent)
    return true
  }

  private func updateSymbol(_ face: ComposerActionFace, style: ComposerActionAppearance) {
    let name = face.busy ? "hourglass" : face.symbol
    let showsSymbol = !face.busy || style.reducedMotion
    #if os(macOS)
      let config = NSImage.SymbolConfiguration(
        pointSize: style.pointSize, weight: face.isStop ? .bold : .semibold)
      image =
        showsSymbol
        ? NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
          config) : nil
      contentTintColor = style.ink
    #else
      let config = UIImage.SymbolConfiguration(
        pointSize: style.pointSize, weight: face.isStop ? .bold : .semibold)
      setImage(
        showsSymbol ? UIImage(systemName: name, withConfiguration: config) : nil, for: .normal)
      tintColor = style.ink
    #endif
  }

  private func updateProgress(_ busy: Bool) {
    guard busy else {
      progress?.removeFromSuperview()
      progress = nil
      return
    }
    if progress == nil {
      #if os(macOS)
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.setAccessibilityElement(false)
      #else
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.isUserInteractionEnabled = false
        indicator.isAccessibilityElement = false
      #endif
      progress = indicator
      addSubview(indicator)
    }
    #if os(iOS)
      progress?.color = tintColor
    #endif
    animateProgress()
  }

  private func animateProgress() {
    #if os(macOS)
      if unsafe window != nil {
        progress?.startAnimation(nil)
      } else {
        progress?.stopAnimation(nil)
      }
    #else
      if window != nil { progress?.startAnimating() } else { progress?.stopAnimating() }
    #endif
  }

  private func layoutProgress() {
    guard let progress else { return }
    let size = progress.intrinsicContentSize
    progress.frame = CGRect(
      x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width,
      height: size.height)
  }

  #if os(macOS)
    override func draw(_ dirtyRect: NSRect) {
      if let faceStyle {
        faceStyle.fill.setFill()
        NSBezierPath(
          roundedRect: faceStyle.rect(in: bounds), xRadius: faceStyle.radius,
          yRadius: faceStyle.radius
        ).fill()
      }
      super.draw(dirtyRect)
    }

    override func layout() {
      super.layout()
      layoutProgress()
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      animateProgress()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    private func updateAlternative(_ alternative: ComposerActionFace.Alternative?) {
      guard let alternative else {
        menu = nil
        setAccessibilityCustomActions(nil)
        return
      }
      let item = NSMenuItem(
        title: alternative.title, action: #selector(menuSelected(_:)), keyEquivalent: "")
      item.target = self
      item.isEnabled = alternative.enabled
      let choices = NSMenu()
      choices.autoenablesItems = false
      choices.addItem(item)
      choices.addItem(withTitle: "Option-Command-Return", action: nil, keyEquivalent: "")
        .isEnabled = false
      menu = choices
      let action = NSAccessibilityCustomAction(name: alternative.title) { [weak self] in
        self?.select(alternative) == true
      }
      setAccessibilityCustomActions(alternative.enabled ? [action] : nil)
    }

    @objc private func menuSelected(_ item: NSMenuItem) {
      guard item === menu?.items.first, let alternative = face?.alternative else { return }
      _ = select(alternative)
    }
  #else
    override func draw(_ rect: CGRect) {
      if let faceStyle {
        faceStyle.fill.setFill()
        UIBezierPath(roundedRect: faceStyle.rect(in: bounds), cornerRadius: faceStyle.radius)
          .fill()
      }
      super.draw(rect)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      layoutProgress()
    }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      animateProgress()
    }

    private func updateAlternative(_ alternative: ComposerActionFace.Alternative?) {
      guard let alternative else {
        menu = nil
        accessibilityCustomActions = nil
        return
      }
      let action = UIAction(
        title: alternative.title, subtitle: "Option-Command-Return",
        attributes: alternative.enabled ? [] : [.disabled]
      ) { [weak self] _ in
        _ = self?.select(alternative)
      }
      menu = UIMenu(children: [action])
      showsMenuAsPrimaryAction = false
      let accessible = UIAccessibilityCustomAction(name: alternative.title) { [weak self] _ in
        self?.select(alternative) == true
      }
      accessibilityCustomActions = alternative.enabled ? [accessible] : nil
    }
  #endif
}

struct ComposerActionGroup {
  let stop: ComposerActionFace?
  let send: ComposerActionFace?
  let caption: String?
  let perform: (ComposerSendIntent) -> Void
  let interrupt: (() -> Void)?
  var editor: ComposerEditorActions?
}

#if os(macOS)
  typealias ComposerActionGroupBase = NSView

  extension ComposerActionGroup: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = ComposerActionGroupView
    func makeControl(context: Context) -> ComposerActionGroupView { .init(frame: .zero) }
    func refresh(_ view: ComposerActionGroupView, context: Context) {
      view.update(self, environment: context.environment)
    }
    func measure(
      _ proposal: ControlSizeLimit, control nsView: ComposerActionGroupView, context: Context
    ) -> CGSize? {
      nsView.size(fitting: proposal.width)
    }
  }
#else
  typealias ComposerActionGroupBase = UIView

  extension ComposerActionGroup: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = ComposerActionGroupView
    func makeControl(context: Context) -> ComposerActionGroupView { .init(frame: .zero) }
    func refresh(_ view: ComposerActionGroupView, context: Context) {
      view.update(self, environment: context.environment)
    }
    func measure(
      _ proposal: ControlSizeLimit, control uiView: ComposerActionGroupView, context: Context
    ) -> CGSize? {
      uiView.size(fitting: proposal.width)
    }
  }
#endif

/// Retains each action while turns change and shows the intent caption wherever it fits.
final class ComposerActionGroupView: ComposerActionGroupBase {
  private let stop = ComposerActionButton(frame: .zero)
  private let send = ComposerActionButton(frame: .zero)
  private var editorViews: ComposerEditorActionViews?
  #if os(macOS)
    private let caption = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }
  #else
    private let caption = UILabel()
  #endif
  private var targetSize: CGFloat = 0
  private var captionSize = CGSize.zero
  private var captionText: String?
  private var captionTypeSize: InterfaceTextSize?
  private var rtl = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(stop)
    addSubview(caption)
    addSubview(send)
    #if os(macOS)
      caption.textColor = .secondaryLabelColor
      caption.setAccessibilityElement(false)
      caption.cell?.setAccessibilityElement(false)
      caption.setAccessibilityIdentifier("composer-send-intent")
    #else
      caption.textColor = .secondaryLabel
      caption.isAccessibilityElement = false
      caption.accessibilityIdentifier = "composer-send-intent"
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func update(_ group: ComposerActionGroup, environment: NativeViewContext) {
    let previousSize = size(fitting: nil)
    let wasRTL = rtl
    let stopWasHidden = stop.isHidden
    let previousEditor = editorViews?.metrics
    rtl = environment.layoutDirection == .rightToLeft
    targetSize = environment.composerLayoutStyle.sendTarget
    let hidesStop = group.stop == nil
    let hidesSend = group.send == nil
    if stop.isHidden != hidesStop { stop.isHidden = hidesStop }
    if send.isHidden != hidesSend { send.isHidden = hidesSend }
    #if os(macOS)
      if stop.keyEquivalent.isEmpty {
        stop.keyEquivalent = "."
        stop.keyEquivalentModifierMask = .command
      }
      let key = environment.commandReturnOwner == .approve ? "" : "\r"
      if send.keyEquivalent != key {
        send.keyEquivalent = key
        send.keyEquivalentModifierMask = .command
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
    updateEditor(group.editor, environment: environment)
    updateCaption(group.caption, environment: environment)
    if previousSize != size(fitting: nil) || wasRTL != rtl || stopWasHidden != stop.isHidden
      || previousEditor != editorViews?.metrics
    {
      #if os(macOS)
        needsLayout = true
      #else
        setNeedsLayout()
      #endif
    }
  }

  private func updateEditor(_ controls: ComposerEditorActions?, environment: NativeViewContext) {
    if let controls {
      let views = editorViews ?? ComposerEditorActionViews(in: self)
      editorViews = views
      views.update(controls, environment: environment)
    } else if let views = editorViews {
      views.remove()
      editorViews = nil
    }
  }

  private func updateCaption(_ text: String?, environment: NativeViewContext) {
    guard text != captionText || captionTypeSize != environment.dynamicTypeSize else { return }
    captionText = text
    captionTypeSize = environment.dynamicTypeSize
    guard let text else {
      captionSize = .zero
      return
    }
    #if os(macOS)
      let font = NSFont.preferredFont(forTextStyle: .caption1)
      if caption.font != font { caption.font = font }
      if caption.stringValue != text { caption.stringValue = text }
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      let font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      if caption.font != font { caption.font = font }
      if caption.text != text { caption.text = text }
    #endif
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

  private func placeContents() {
    let gap = Theme.Spacing.small
    let buttonSize = CGSize(width: targetSize, height: targetSize)
    let editor = editorViews
    let extra = editor?.metrics.reservedWidth ?? 0
    var offset: CGFloat = 0
    func frame(_ size: CGSize, gap: CGFloat) -> CGRect {
      let rect = CGRect(
        x: rtl ? bounds.maxX - offset - size.width : bounds.minX + offset,
        y: bounds.midY - size.height / 2, width: size.width, height: size.height)
      offset += size.width + gap
      return rect
    }
    editor?.placeChord(frame)
    if editor?.metrics.beforeSend == true { editor?.placeButtons(frame) }
    stop.frame = stop.isHidden ? .zero : frame(buttonSize, gap: gap)
    caption.isHidden = !fitsCaption(in: bounds.width - extra)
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
      return hit === self || hit === caption ? nil : hit
    }

    override func layout() {
      super.layout()
      placeContents()
    }
  #else
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      placeContents()
    }
  #endif
}
