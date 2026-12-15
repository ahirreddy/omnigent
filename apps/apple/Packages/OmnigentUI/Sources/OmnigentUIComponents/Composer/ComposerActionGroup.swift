import OmnigentPlatform

struct ComposerActionGroup {
  let stop: ComposerActionFace?
  let send: ComposerActionFace?
  let caption: String?
  let perform: (ComposerSendIntent) -> Void
  let interrupt: (() -> Void)?
  var editor: ComposerEditorActions?
}

#if os(macOS)
  import AppKit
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
  import UIKit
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
