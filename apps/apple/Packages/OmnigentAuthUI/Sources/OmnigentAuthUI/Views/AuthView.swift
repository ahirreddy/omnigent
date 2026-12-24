public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A platform view that can host an authentication screen.
public typealias AuthPlatformView = NativeView

/// Where the sign-in UI is shown.
public enum AuthPresentation: Hashable, Sendable {
  /// Centered in a window or a full-screen view.
  case window
  /// In a sheet: a fixed card width on the Mac, the sheet's width elsewhere.
  case sheet
}

enum AuthMetrics {
  static let cardWidth: CGFloat = 440
  static let cardPadding: CGFloat = 28
  static let compactPadding: CGFloat = 20
  static let sectionSpacing: CGFloat = 18
  static let radius: CGFloat = 12
  static let fieldSpacing: CGFloat = 6
}

/// A screen can create a native view or refresh one without replacing its editing controls.
@MainActor
public protocol AuthContent {
  /// Supplies this screen's native controls when the host lays out a new state.
  func render(in view: AuthView)
}

extension AuthContent {
  /// Displays the latest state and routes subsequent actions to this screen's owner.
  public func update(_ view: AuthView) {
    view.display(render)
  }

  /// Builds the screen with the host's presentation and link handlers.
  public func makeView(options: AuthViewOptions = .init()) -> AuthView {
    let view = AuthView(options: options)
    update(view)
    return view
  }
}

/// Settings inherited from the window or sheet that presents an authentication screen.
public struct AuthViewOptions {
  /// The default uses the available horizontal size class.
  public enum Width { case automatic, compact, regular }
  /// The default follows the host's native layout direction.
  public enum Direction { case automatic, leftToRight, rightToLeft }

  /// Whether authentication controls accept input.
  public var isEnabled = true
  /// Horizontal layout override for the presenting window or sheet.
  public var width = Width.automatic
  /// Reading direction for fields, labels and navigation controls.
  public var direction = Direction.automatic
  /// Locale used to format authentication messages.
  public var locale = Locale.current
  /// Opens an external link using the host application's URL handler.
  public var openURL: @MainActor (URL) -> Void = { url in
    #if os(macOS)
      NSWorkspace.shared.open(url)
    #else
      UIApplication.shared.open(url)
    #endif
  }
  #if os(macOS)
    /// Tint for authentication actions on macOS.
    public var accent = NSColor.controlAccentColor
  #else
    /// Actions available when linking this phone to a Mac.
    public var phonePairingActions: PhonePairingActions?
    /// Closes the presenting authentication sheet.
    public var dismiss: (@MainActor () -> Void)?
  #endif

  /// Uses system appearance, language, layout direction and link handling.
  public init() {}
}

struct AuthLayout {
  let compact: Bool
  let rtl: Bool
  let isEnabled: Bool
  let locale: Locale
  #if os(macOS)
    let accent: NSColor
  #endif

  init(_ view: AuthView) {
    let options = view.options
    isEnabled = options.isEnabled
    locale = options.locale
    #if os(macOS)
      compact = options.width == .compact
      rtl =
        options.direction == .rightToLeft
        || (options.direction == .automatic && view.userInterfaceLayoutDirection == .rightToLeft)
      accent = options.accent
    #else
      compact =
        options.width == .compact
        || (options.width == .automatic && view.traitCollection.horizontalSizeClass != .regular)
      rtl =
        options.direction == .rightToLeft
        || (options.direction == .automatic
          && view.effectiveUserInterfaceLayoutDirection == .rightToLeft)
    #endif
  }
}

extension NativeView {
  func applyDirection(_ rtl: Bool) {
    #if os(macOS)
      let direction: NSUserInterfaceLayoutDirection = rtl ? .rightToLeft : .leftToRight
      if userInterfaceLayoutDirection != direction { userInterfaceLayoutDirection = direction }
    #else
      let attribute: UISemanticContentAttribute =
        rtl ? .forceRightToLeft : .forceLeftToRight
      if semanticContentAttribute != attribute { semanticContentAttribute = attribute }
    #endif
  }
}

/// The host keeps fields, menus and focused controls across state changes on the same screen.
public final class AuthView: NativeLayoutView {
  fileprivate struct Row {
    let key: String
    let view: NativeView
    let gap: CGFloat
    let height: (CGFloat) -> CGFloat
  }

  private let document = AuthDocument(frame: .zero)
  private let pane: NativeScrollPane
  private var available: [String: NativeView] = [:]
  private var states: [ObjectIdentifier: AnyObject] = [:]
  private var activeStates: Set<ObjectIdentifier> = []
  private var populate: ((AuthView) -> Void)?
  private var updating = false
  var presentation: AuthPresentation?
  var preferredWidth: CGFloat = AuthMetrics.cardWidth
  var context: AuthLayout { AuthLayout(self) }

  /// The host can update these settings independently of a server state change.
  public var options: AuthViewOptions {
    didSet { refresh() }
  }

  /// Called after controls or messages change the required height.
  public var sizeChanged: (() -> Void)?

  /// Builds an empty host. Pass it to the screen's update method before presentation.
  public init(options: AuthViewOptions = .init()) {
    self.options = options
    pane = NativeScrollPane(content: document, centersShortContent: true)
    super.init(frame: .zero)
    #if os(iOS)
      pane.scrollView.alwaysBounceVertical = false
      pane.scrollView.keyboardDismissMode = .interactive
      registerForTraitChanges([
        UITraitHorizontalSizeClass.self, UITraitLayoutDirection.self,
        UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self,
      ]) { (view: Self, _) in view.refresh() }
    #endif
    addSubview(pane)
  }

  func display(_ build: @escaping (AuthView) -> Void) {
    populate = build
    refresh()
  }

  func refresh() {
    guard !updating, let populate else { return }
    updating = true
    for row in document.rows { available[row.key] = row.view }
    document.rows.removeAll(keepingCapacity: true)
    activeStates.removeAll(keepingCapacity: true)
    preferredWidth = AuthMetrics.cardWidth
    presentation = nil
    identify(nil)
    #if os(iOS)
      cancelKey = nil
      primaryKey = nil
    #endif
    populate(self)
    for old in available.values { old.removeFromSuperview() }
    for row in document.rows { document.display(row.view, when: true) }
    available.removeAll(keepingCapacity: true)
    states = states.filter { activeStates.contains($0.key) }
    updating = false
    resize()
  }

  /// State belongs to the active step, never a later screen reusing the host.
  func state<Value: AnyObject>(_ create: @autoclosure () -> Value) -> Value {
    let key = ObjectIdentifier(Value.self)
    activeStates.insert(key)
    if let current = states[key] as? Value { return current }
    let state = create()
    states[key] = state
    return state
  }

  /// Each native control is created once for its row. Content and action targets update in place.
  func row<Control: NativeView>(
    _ key: String, gap: CGFloat = AuthMetrics.sectionSpacing,
    make: () -> Control, height: @escaping (Control, CGFloat) -> CGFloat
  ) -> Control {
    let existing = available.removeValue(forKey: key)
    let control: Control
    if let kept = existing as? Control {
      control = kept
    } else {
      existing?.removeFromSuperview()
      control = make()
    }
    document.rows.append(Row(key: key, view: control, gap: gap, height: { height(control, $0) }))
    return control
  }

  func resize() {
    guard !updating else { return }
    syncPaneMetrics()
    document.invalidateMeasurement()
    pane.requestLayout()
    invalidateMeasurement()
    sizeChanged?()
  }

  private var padding: CGFloat {
    guard presentation != nil else { return 0 }
    return context.compact ? AuthMetrics.compactPadding : AuthMetrics.cardPadding
  }

  private func syncPaneMetrics() {
    let insets = ContentInsets(padding)
    let maxWidth = preferredWidth + insets.horizontal
    if pane.insets != insets { pane.insets = insets }
    if pane.maximumWidth != maxWidth { pane.maximumWidth = maxWidth }
    document.preferredWidth = preferredWidth
  }

  /// Measures the screen, including the insets of its presentation.
  public func sizeThatFits(width: CGFloat?) -> CGSize {
    let inset = padding
    let natural = preferredWidth + 2 * inset
    let proposed = width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? natural
    let fitted = presentation == .window ? proposed : min(natural, proposed)
    let column = max(0, min(preferredWidth, fitted - 2 * inset))
    return CGSize(width: fitted, height: 2 * inset + document.height(for: column))
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    sizeThatFits(width: limit.width)
  }

  public override func arrange(in rect: CGRect) {
    syncPaneMetrics()
    #if os(iOS)
      let keyboard = keyboardLayoutGuide.layoutFrame
      var viewport = rect
      if !keyboard.isEmpty, keyboard.intersects(rect) {
        viewport.size.height = max(1, keyboard.minY - rect.minY)
      }
      pane.place(in: viewport)
      pane.scrollView.isScrollEnabled = pane.scrollView.contentSize.height > viewport.height
      if let field = activeField, field.isFirstResponder {
        let frame = field.convert(field.bounds, to: pane.scrollView).insetBy(dx: 0, dy: -16)
        pane.scrollView.scrollRectToVisible(frame, animated: false)
      }
    #else
      pane.place(in: rect)
    #endif
  }

  #if os(iOS)
    var cancelKey: (@MainActor () -> Void)?
    var primaryKey: (@MainActor () -> Void)?

    private weak var activeField: UITextField?

    func focus(on field: UITextField) {
      activeField = field
      setNeedsLayout()
    }

    public override var canBecomeFirstResponder: Bool { cancelKey != nil || primaryKey != nil }
    public override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil, canBecomeFirstResponder { becomeFirstResponder() }
    }
    public override var keyCommands: [UIKeyCommand] {
      guard options.isEnabled else { return [] }
      var keys: [UIKeyCommand] = []
      if cancelKey != nil {
        keys.append(
          UIKeyCommand(
            input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancel)))
        keys.append(UIKeyCommand(input: ".", modifierFlags: .command, action: #selector(cancel)))
      }
      if primaryKey != nil, activeField?.isFirstResponder != true {
        keys.append(UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(confirm)))
      }
      return keys
    }
    @objc private func cancel() { cancelKey?() }
    @objc private func confirm() { primaryKey?() }
  #endif
}

private final class AuthDocument: NativeLayoutView {
  var rows: [AuthView.Row] = []
  var preferredWidth: CGFloat = AuthMetrics.cardWidth

  func height(for width: CGFloat) -> CGFloat {
    var total: CGFloat = 0
    for (index, row) in rows.enumerated() {
      if index > 0 { total += row.gap }
      total += ceil(row.height(width))
    }
    return total
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? preferredWidth
    return CGSize(width: width, height: height(for: width))
  }

  override func arrange(in rect: CGRect) {
    var top: CGFloat = 0
    for (index, row) in rows.enumerated() {
      if index > 0 { top += row.gap }
      let rowHeight = ceil(row.height(rect.width))
      row.view.place(x: 0, y: top, width: rect.width, height: rowHeight)
      top += rowHeight
    }
  }
}

extension AuthView {
  func heading(
    _ title: String, icon: String, subtitle: String? = nil, progress: Bool = false,
    identifier: String? = nil
  ) {
    let badge = row("badge", make: { AuthBadge() }, height: { _, _ in 36 })
    badge.show(title, icon: icon, progress: progress, rtl: context.rtl)
    label("heading", title, style: .title2, weight: .semibold, gap: 10)
    if let subtitle {
      label("subtitle", subtitle, secondary: true, gap: 10)
    }
    identify(identifier)
  }

  @discardableResult
  func label(
    _ key: String, _ text: String, style: NativeFont.TextStyle = .callout,
    weight: NativeFont.Weight = .regular, secondary: Bool = false,
    gap: CGFloat = AuthMetrics.sectionSpacing
  ) -> NativeLabel {
    let label = row(key, gap: gap, make: { NativeLabel() }, height: { $0.height(for: $1) })
    label.font = authFont(style, weight: weight)
    label.value = text
    label.isSecondary = secondary
    label.align(context.rtl ? .right : .left)
    label.isHeading = style == .title2
    return label
  }

  func authFont(_ style: NativeFont.TextStyle, weight: NativeFont.Weight = .regular) -> NativeFont {
    #if os(macOS)
      let font = NSFont.preferredFont(forTextStyle: style)
    #else
      let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: traitCollection)
    #endif
    return weight == .regular ? font : .systemFont(ofSize: font.pointSize, weight: weight)
  }

  func selectable(
    _ key: String, _ text: String, font: NativeFont, label: String? = nil,
    gap: CGFloat = AuthMetrics.fieldSpacing
  ) {
    let control = row(
      key, gap: gap, make: { NativeSelectableText() }, height: { $0.height(for: $1) })
    control.font = font
    control.text = text
    control.alignment = context.rtl ? .right : .left
    control.setAccessibility(key, label: label)
  }

  @discardableResult
  func fieldMessage(_ key: String, _ text: String, error: Bool) -> NativeLabel {
    let detail = label(key, text, style: .caption1, secondary: !error, gap: AuthMetrics.fieldSpacing)
    detail.identify(key)
    #if os(macOS)
      detail.cell?.setAccessibilityIdentifier(key)
    #endif
    if error { detail.textColor = .systemRed }
    return detail
  }

  func serverSummary(_ server: ServerIdentity) {
    let summary = row(
      "summary", make: { ServerSummary(frame: .zero) },
      height: { $0.contentSizeThatFits(width: $1).height })
    summary.show(server, in: self)
  }

  func waiting(_ text: String) {
    let status = row(
      "waiting", make: { AuthStatus(frame: .zero) },
      height: { $0.contentSizeThatFits(width: $1).height })
    status.show(text, host: self)
  }

  @discardableResult
  func buttons(
    _ models: [AuthButton], key: String = "actions", gap: CGFloat = AuthMetrics.sectionSpacing,
    fill: Bool = false, centered: Bool = false
  ) -> AuthButtons? {
    guard !models.isEmpty else { return nil }
    let controls = row(
      key, gap: gap, make: { AuthButtons(frame: .zero) },
      height: { $0.height(at: $1) })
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

  func picker(
    _ key: String, label: String, choices: [String], selected: Int, enabled: Bool = true,
    change: @escaping @MainActor (Int) -> Void
  ) {
    let button = row(
      key, gap: 6, make: { NativeMenuButton() },
      height: { control, width in
        #if os(macOS)
          ceil(control.intrinsicContentSize.height)
        #else
          max(44, control.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        #endif
      })
    button.isEnabled = enabled && options.isEnabled
    button.show(choices[selected], symbol: "")
    #if os(macOS)
      button.controlSize = .large
    #else
      var style = UIButton.Configuration.gray()
      style.title = choices[selected]
      style.image = UIImage(systemName: "chevron.up.chevron.down")
      style.imagePlacement = .trailing
      style.imagePadding = 6
      button.configuration = style
    #endif
    button.identify(key, label: label)
    button.items = { [weak button] in
      choices.enumerated().map { index, title in
        NativeMenuItem(title: title, isSelected: selected == index) {
          guard button?.isEnabled == true else { return }
          change(index)
        }
      }
    }
  }
}

private final class AuthBadge: NativeLayoutView {
  private let symbol = NativeIcon()
  #if os(macOS)
    private let spinner = NSProgressIndicator()
  #else
    private let spinner = UIActivityIndicatorView(style: .large)
  #endif
  private var rtl = false
  private var showsProgress = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      spinner.style = .spinning
      spinner.controlSize = .large
    #endif
    addSubview(spinner)
    addSubview(symbol)
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      self.updateAnimation(attached: attached)
    }
  }

  func show(_ title: String, icon: String, progress: Bool, rtl: Bool) {
    self.rtl = rtl
    showsProgress = progress
    symbol.isHidden = progress
    spinner.isHidden = !progress
    symbol.show(symbol: icon, pointSize: 30)
    #if os(macOS)
      spinner.setAccessibilityLabel(title)
    #else
      spinner.accessibilityLabel = title
      spinner.isAccessibilityElement = progress
    #endif
    updateAnimation(attached: true)
    requestLayout()
  }

  private func updateAnimation(attached: Bool) {
    let animate = showsProgress && attached
    #if os(macOS)
      if animate { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    #else
      if animate { spinner.startAnimating() } else { spinner.stopAnimating() }
    #endif
  }

  override func arrange(in rect: CGRect) {
    let frame = CGRect(x: rtl ? rect.width - 36 : 0, y: 0, width: 36, height: 36)
    symbol.place(in: frame)
    spinner.place(in: frame)
  }
}

private final class AuthStatus: NativeLayoutView {
  private let stack = NativeStack(.horizontal, spacing: 8, alignment: .center)
  private let text = NativeLabel("", secondary: true)
  #if os(macOS)
    private let spinner = NSProgressIndicator()
  #else
    private let spinner = UIActivityIndicatorView(style: .medium)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.setAccessibilityElement(false)
      spinner.startAnimation(nil)
    #else
      spinner.isAccessibilityElement = false
      spinner.startAnimating()
    #endif
    stack.append(spinner, fixed: 20)
    stack.append(text, share: 1)
    addSubview(stack)
  }

  func show(_ value: String, host: AuthView) {
    let rtl = host.context.rtl
    stack.applyDirection(rtl)
    text.font = host.authFont(.caption1)
    text.value = value
    text.align(rtl ? .right : .left)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let measured = stack.preferredSize(in: limit)
    return CGSize(width: limit.width ?? measured.width, height: max(20, measured.height))
  }
}

/// The server name, address, version and authentication method above a form.
private final class ServerSummary: NativeCardView {
  private let row = NativeStack(.horizontal, spacing: 12, alignment: .center)
  private let labels = NativeStack(.vertical, spacing: 2)
  private let symbol = NativeIcon(symbol: "server.rack", pointSize: 18)
  private let name = NativeLabel("", lines: 1)
  private let detail = NativeLabel("", secondary: true, lines: 1)

  init(frame: CGRect) {
    super.init(cornerRadius: AuthMetrics.radius, borderWidth: 0.5, insets: ContentInsets(12))
    name.lineBreakMode = .byTruncatingTail
    detail.lineBreakMode = .byTruncatingMiddle
    labels.append(name)
    labels.append(detail)
    row.append(symbol, fixed: 32)
    row.append(labels, share: 1)
    content = row
    identify("auth.server-summary")
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      for field in [name, detail] { field.setAccessibilityElement(false) }
    #else
      isAccessibilityElement = true
      for field in [name, detail] { field.isAccessibilityElement = false }
    #endif
  }

  func show(_ server: ServerIdentity, in host: AuthView) {
    let rtl = host.context.rtl
    var parts: [String] = []
    if server.displayName != server.hostLabel { parts.append(server.hostLabel) }
    if let version = server.serverVersion, !version.isEmpty {
      parts.append("v\(ServerText.escaped(version, limit: 32))")
    }
    if let mode = server.mode { parts.append(mode.displayName) }
    let description = parts.isEmpty ? server.hostLabel : parts.joined(separator: " · ")
    name.font = host.authFont(.headline)
    name.value = server.displayName
    name.align(rtl ? .right : .left)
    detail.font = host.authFont(.caption1)
    detail.value = description
    detail.align(rtl ? .right : .left)
    for view in [self, row, labels] as [NativeView] { view.applyDirection(rtl) }
    let label = "Server \(server.displayName), \(description)"
    #if os(macOS)
      setAccessibilityLabel(label)
    #else
      accessibilityLabel = label
    #endif
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let measured = super.preferredSize(in: limit)
    return CGSize(width: limit.width ?? measured.width, height: max(56, measured.height))
  }
}

nonisolated enum AuthButtonKind: Hashable, Sendable {
  case primary, cancel, secondary, link, destructive

  var role: NativeButtonRole {
    switch self {
    case .primary: .primary
    case .cancel: .cancel
    case .secondary: .standard
    case .link: .link
    case .destructive: .destructive
    }
  }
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
  let action: @MainActor () -> Void
}

extension NativeButton {
  func configureAuth(_ model: AuthButton, context: AuthLayout) {
    setTitle(model.title)
    buttonRole = model.kind.role
    onPress = model.action
    isEnabled = context.isEnabled && model.enabled
    setSymbol(model.icon)
    isBusy = model.isBusy
    let accessible = model.label ?? model.title
    identify(model.identifier, label: accessible)
    applyDirection(context.rtl)
    #if os(macOS)
      controlSize = model.kind == .link ? .small : .large
      toolTip = model.help
    #else
      if model.kind == .secondary {
        var style = UIButton.Configuration.gray()
        style.title = model.title
        style.image = model.icon.flatMap { UIImage(systemName: $0) }
        style.showsActivityIndicator = model.isBusy
        configuration = style
      }
      configuration?.titleLineBreakMode = .byWordWrapping
      configuration?.imagePadding = 6
      configuration?.buttonSize = model.kind == .link ? .small : .large
      toolTip = model.help
      accessibilityHint = model.help
    #endif
  }

  func authSize(at width: CGFloat) -> CGSize {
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
final class AuthButtons: NativeLayoutView {
  private(set) var controls: [NativeButton] = []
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
      let button = NativeButton("")
      addSubview(button)
      controls.append(button)
    }
    for (control, model) in zip(controls, models) {
      control.configureAuth(model, context: context)
    }
    invalidateMeasurement()
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if event.charactersIgnoringModifiers == ".",
        event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
        let cancel = controls.first(where: { $0.buttonRole == .cancel && $0.isEnabled })
      {
        cancel.performPress()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  #endif

  func height(at width: CGFloat) -> CGFloat { arrangeButtons(width: width, place: false) }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? AuthMetrics.cardWidth
    return CGSize(width: width, height: height(at: width))
  }

  override func arrange(in rect: CGRect) {
    _ = arrangeButtons(width: rect.width, place: true)
  }

  private func arrangeButtons(width: CGFloat, place: Bool) -> CGFloat {
    let gap: CGFloat = centered ? 2 : 10
    let items = controls.map { ($0, $0.authSize(at: width)) }
    let total =
      items.reduce(CGFloat(0)) { $0 + $1.1.width } + CGFloat(max(0, items.count - 1)) * gap
    let stacked = compact || total > width
    let ordinary = items.filter { $0.0.buttonRole != .primary }
    let primary = items.filter { $0.0.buttonRole == .primary }
    let ordered = stacked ? primary + ordinary : ordinary + primary
    let height = ordered.map { $0.1.height }.max() ?? 0
    var left = centered ? (width - total) / 2 : width - total
    var top: CGFloat = 0
    for (button, size) in ordered {
      if stacked || fill {
        if place { button.place(x: 0, y: top, width: width, height: size.height) }
        top += size.height + gap
      } else {
        if place {
          let originX = rtl ? width - left - size.width : left
          button.place(
            x: originX, y: (height - size.height) / 2, width: size.width, height: size.height)
        }
        left += size.width + gap
      }
    }
    return stacked || fill ? max(0, top - gap) : height
  }
}
