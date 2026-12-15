#if os(macOS)
  import AppKit
  typealias AuthControl = NSButton
#else
  import UIKit
  typealias AuthControl = UIButton
#endif

nonisolated enum AuthButtonKind: Hashable, Sendable {
  case primary, cancel, secondary, link, destructive
}

struct AuthButton {
  let title: String
  var kind = AuthButtonKind.secondary
  var isBusy = false
  var enabled = true
  var icon: String?
  var label: String?
  var help: String?
  var identifier: String
  let action: () -> Void
}

extension AuthView {
  @discardableResult
  func buttons(
    _ models: [AuthButton], key: String = "actions", gap: CGFloat = AuthMetrics.sectionSpacing,
    fill: Bool = false, centered: Bool = false
  ) -> AuthButtons? {
    guard !models.isEmpty else { return nil }
    let controls = row(key, gap: gap, make: { AuthButtons() }, height: { $0.height(at: $1) })
    controls.update(models, context: context, fill: fill, centered: centered)
    #if os(iOS)
      for model in models where model.enabled && !model.isBusy {
        if model.kind == .cancel { cancelKey = model.action }
        if model.kind == .primary { primaryKey = model.action }
      }
    #endif
    return controls
  }

  func action(_ model: AuthButton, gap: CGFloat = 8) {
    buttons([model], key: model.identifier, gap: gap, fill: true)
  }
}

final class AuthPress: AuthControl {
  private var press: (() -> Void)?
  private(set) var kind = AuthButtonKind.secondary

  #if os(macOS)
    private var spinner: NSProgressIndicator?

    private func showSpinner(_ busy: Bool) {
      if !busy {
        spinner?.stopAnimation(nil)
        spinner?.removeFromSuperview()
        spinner = nil
        return
      }
      let indicator = spinner ?? NSProgressIndicator()
      if spinner == nil {
        indicator.controlSize = .small
        indicator.style = .spinning
        indicator.setAccessibilityElement(false)
        addSubview(indicator)
        spinner = indicator
      }
      image = NSImage(size: CGSize(width: 16, height: 16))
      indicator.startAnimation(nil)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      guard let spinner, let box = cell?.imageRect(forBounds: bounds) else { return }
      spinner.frame = CGRect(x: box.midX - 8, y: box.midY - 8, width: 16, height: 16)
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      target = self
      action = #selector(performAction)
      keyEquivalentModifierMask = []
    }
  #else
    override init(frame: CGRect) {
      super.init(frame: frame)
      addTarget(self, action: #selector(performAction), for: .primaryActionTriggered)
      isPointerInteractionEnabled = true
    }
    override func accessibilityActivate() -> Bool {
      guard isEnabled, !isHidden else { return false }
      if showsMenuAsPrimaryAction { return super.accessibilityActivate() }
      performAction()
      return true
    }
  #endif

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(_ model: AuthButton, context: AuthLayout) {
    kind = model.kind
    press = model.action
    isEnabled = context.isEnabled && model.enabled
    identify(model.identifier)
    let label = model.label ?? model.title
    #if os(macOS)
      cell?.setAccessibilityIdentifier(model.identifier)
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
      controlSize = kind == .link ? .small : .large
      isBordered = kind != .link
      bezelStyle = isBordered ? .rounded : .inline
      title = model.title
      image = model.icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      showSpinner(model.isBusy)
      imagePosition = image == nil ? .noImage : (title.isEmpty ? .imageOnly : .imageLeading)
      contentTintColor = kind == .link ? .linkColor : nil
      userInterfaceLayoutDirection = context.rtl ? .rightToLeft : .leftToRight
      keyEquivalent = kind == .primary ? "\r" : (kind == .cancel ? "\u{1b}" : "")
      keyEquivalentModifierMask = []
      toolTip = model.help
    #else
      var style: UIButton.Configuration
      switch kind {
      case .primary: style = .filled()
      case .link: style = .plain()
      case .destructive:
        style = .plain()
        style.baseForegroundColor = .systemRed
      case .cancel, .secondary: style = .gray()
      }
      style.title = model.title
      style.titleLineBreakMode = .byWordWrapping
      style.showsActivityIndicator = model.isBusy
      style.image = model.icon.flatMap { UIImage(systemName: $0) }
      style.imagePadding = 6
      style.buttonSize = kind == .link ? .small : .large
      configuration = style
      accessibilityLabel = label
      toolTip = model.help
      semanticContentAttribute = context.rtl ? .forceRightToLeft : .forceLeftToRight
    #endif
  }

  @objc func performAction() {
    guard isEnabled, !isHidden else { return }
    press?()
  }

  func size(at width: CGFloat) -> CGSize {
    #if os(macOS)
      let intrinsic = intrinsicContentSize
      return CGSize(width: min(width, ceil(intrinsic.width) + 12), height: ceil(intrinsic.height))
    #else
      let size = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      return CGSize(width: min(width, ceil(size.width)), height: max(44, ceil(size.height)))
    #endif
  }
}

/// A row keeps its primary action last on desktop and first when the buttons stack.
final class AuthButtons: AuthSurface {
  private(set) var controls: [AuthPress] = []
  private var fill = false
  private var compact = false
  private var centered = false
  private var rtl = false

  func update(_ models: [AuthButton], context: AuthLayout, fill: Bool, centered: Bool) {
    self.fill = fill
    self.centered = centered
    compact = context.compact
    rtl = context.rtl
    while controls.count > models.count { controls.removeLast().removeFromSuperview() }
    while controls.count < models.count {
      let button = AuthPress(frame: .zero)
      addSubview(button)
      controls.append(button)
    }
    for (control, model) in zip(controls, models) { control.configure(model, context: context) }
    requestLayout()
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      _ = arrange(width: bounds.width, place: true)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if event.charactersIgnoringModifiers == ".",
        event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
        let cancel = controls.first(where: { $0.kind == .cancel && $0.isEnabled })
      {
        cancel.performAction()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      _ = arrange(width: bounds.width, place: true)
    }
  #endif

  func height(at width: CGFloat) -> CGFloat { arrange(width: width, place: false) }

  private func arrange(width: CGFloat, place: Bool) -> CGFloat {
    let gap: CGFloat = centered ? 2 : 10
    let items = controls.map { ($0, $0.size(at: width)) }
    let total =
      items.reduce(CGFloat(0)) { $0 + $1.1.width } + CGFloat(max(0, items.count - 1)) * gap
    let stacked = compact || total > width
    let ordinary = items.filter { $0.0.kind != .primary }
    let primary = items.filter { $0.0.kind == .primary }
    let ordered = stacked ? primary + ordinary : ordinary + primary
    let height = ordered.map { $0.1.height }.max() ?? 0
    var left = centered ? (width - total) / 2 : width - total
    var top: CGFloat = 0
    for (button, size) in ordered {
      if stacked || fill {
        if place { button.frame = CGRect(x: 0, y: top, width: width, height: size.height) }
        top += size.height + gap
      } else {
        if place {
          let origin = CGPoint(
            x: rtl ? width - left - size.width : left, y: (height - size.height) / 2)
          button.frame = CGRect(origin: origin, size: size)
        }
        left += size.width + gap
      }
    }
    return stacked || fill ? max(0, top - gap) : height
  }
}
