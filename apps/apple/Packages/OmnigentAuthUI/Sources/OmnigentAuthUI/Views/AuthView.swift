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
  #if os(macOS)
    static let minControlHeight: CGFloat = 0
    static let oneLineRowHeight: CGFloat = 36
    static let twoLineRowHeight: CGFloat = 48
    static let hoversToRevealActions = true
    static let usesNativeLowercasing = false
    static let fieldBackground: NativeColor = .textBackgroundColor
  #else
    static let minControlHeight: CGFloat = 44
    static let oneLineRowHeight: CGFloat = 48
    static let twoLineRowHeight: CGFloat = 54
    static let hoversToRevealActions = false
    static let usesNativeLowercasing = true
    static let fieldBackground: NativeColor = .systemBackground
  #endif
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
  /// Horizontal layout override options.
  public enum Width { case automatic, compact, regular }
  /// Layout direction override options.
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
  public var openURL: @MainActor (URL) -> Void = { NativeViewContext().openURL($0) }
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
  let accent: NativeColor

  init(_ view: AuthView) {
    let options = view.options
    isEnabled = options.isEnabled
    locale = options.locale
    rtl =
      options.direction == .rightToLeft
      || (options.direction == .automatic && view.isLayoutRightToLeft)
    #if os(macOS)
      compact = options.width == .compact
      accent = options.accent
    #else
      compact =
        options.width == .compact
        || (options.width == .automatic && view.traitCollection.horizontalSizeClass != .regular)
      accent = view.tintColor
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
    configurePlatformScrollPane()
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
    resetKeys()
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
    arrangePlatformPane(in: rect)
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
    detail.identifyField(key)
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
    for model in models where model.enabled && !model.isBusy {
      if model.kind == .cancel { registerCancelKey(model.action) }
      if model.kind == .primary { registerPrimaryKey(model.action) }
    }
    return controls
  }

  func action(_ model: AuthButton, gap: CGFloat = 8) {
    buttons([model], key: model.identifier, gap: gap, fill: true)
  }

  func picker(
    _ key: String, label: String, choices: [String], selected: Int, enabled: Bool = true,
    change: @escaping @MainActor (Int) -> Void
  ) {
    let picker: NativeChoicePicker = row(
      key, gap: 6,
      make: {
        let control = NativeChoicePicker(label: label, id: key)
        control.applyLargePickerStyle()
        return control
      },
      height: { control, width in
        max(AuthMetrics.minControlHeight, ceil(control.contentSizeThatFits(width: width).height))
      })
    picker.isEnabled = enabled && options.isEnabled
    picker.identify(key, label: label)
    if picker.items.map(\.title) != choices {
      picker.items = choices.enumerated().map { index, title in
        NativeMenuItem(title: title, identifier: "\(index)")
      }
    }
    picker.selectedID = "\(selected)"
    picker.onSelect = { [weak picker] id in
      guard picker?.isEnabled == true, let index = Int(id) else { return }
      change(index)
    }
  }
}

// MARK: - Platform Bridge Helpers

#if os(macOS)
  extension AuthView {
    func authFont(_ style: NativeFont.TextStyle, weight: NativeFont.Weight = .regular) -> NativeFont {
      let font = NSFont.preferredFont(forTextStyle: style)
      return weight == .regular ? font : .systemFont(ofSize: font.pointSize, weight: weight)
    }

    func registerCancelKey(_ action: @escaping @MainActor () -> Void) {}
    func registerPrimaryKey(_ action: @escaping @MainActor () -> Void) {}
    func resetKeys() {}
    func configurePlatformScrollPane() {}
    func arrangePlatformPane(in rect: CGRect) { pane.place(in: rect) }
  }

  extension NativeView {
    func applyDirection(_ rtl: Bool) {
      let direction: NSUserInterfaceLayoutDirection = rtl ? .rightToLeft : .leftToRight
      if userInterfaceLayoutDirection != direction { userInterfaceLayoutDirection = direction }
    }

    func hideFromAccessibility() {
      configureAccessibility(isElement: false)
      (self as? NSControl)?.cell?.setAccessibilityElement(false)
    }

    func addSublayer(_ sublayer: CALayer) {
      wantsLayer = true
      layer?.addSublayer(sublayer)
    }

    func setStaticContextMenu(_ items: [NativeMenuItem]) {
      menu = items.isEmpty ? nil : NativeMenu.makeNSMenu(items)
    }

    func setAccessibilityCustomAction(name: String?, perform: @escaping @MainActor () -> Bool) {
      let actions: [NSAccessibilityCustomAction] =
        name.map { [NSAccessibilityCustomAction(name: $0, handler: perform)] } ?? []
      setAccessibilityCustomActions(actions)
      (self as? NSControl)?.cell?.setAccessibilityCustomActions(actions)
    }

    func setBannerAccessibility(label: String?, children: [NativeView]) {
      setAccessibilityLabel(label)
      setAccessibilityChildren(children)
    }

    func measureFallbackHeight(width: CGFloat) -> CGFloat {
      max(fittingSize.height, intrinsicContentSize.height, 0)
    }
  }

  extension NativeLabel {
    func identifyField(_ id: String) {
      identify(id)
      cell?.setAccessibilityIdentifier(id)
    }
  }

  extension NativeTextField {
    func configureAuthField(key: String) { textField.cell?.setAccessibilityIdentifier(key) }
    func updateAuthField(next: Bool, host: AuthView) {}

    func focusWhenAttached() {
      guard let window = unsafe window, window.firstResponder === window else { return }
      window.initialFirstResponder = textField
      if window.isKeyWindow { window.makeFirstResponder(textField) }
    }

    func replacePreservingLowercasedSelection(_ lower: String, raw: String) {
      guard let editor = textField.currentEditor() else {
        replace(lower)
        return
      }
      let selection = editor.selectedRange
      func offset(_ end: Int) -> Int {
        String(decoding: raw.utf16.prefix(end), as: UTF16.self).lowercased().utf16.count
      }
      let start = offset(selection.location)
      replace(
        lower, selection: NSRange(location: start, length: offset(NSMaxRange(selection)) - start))
    }
  }

  extension NativeSelectableText {
    var innerTextControl: NativeView { textField }
  }

  extension NativeChoicePicker {
    func applyLargePickerStyle() { controlSize = .large }
  }

  extension NativeMenuButton {
    func makeTransparentOverlay() {
      isBordered = false
      imagePosition = .noImage
      (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      item(at: 0)?.title = ""
      item(at: 0)?.image = nil
    }

    func applyChooserStyle(accent: NativeColor) {
      isBordered = true
      controlSize = .large
      bezelColor = accent
      (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
    }
  }

  extension NativeButton {
    func setTint(_ color: NativeColor) { contentTintColor = color }

    func applySmallSecondaryChrome(title: String, symbol: String) { controlSize = .small }

    func applyInlineLinkFont(_ font: NativeFont) {
      configureAccessibility(role: .link)
      attributedTitle = NSAttributedString(
        string: title, attributes: [.foregroundColor: NSColor.linkColor, .font: font])
    }

    func applyAuthChrome(_ model: AuthButton) {
      controlSize = model.kind == .link ? .small : .large
    }

    func authSize(at width: CGFloat) -> CGSize {
      let intrinsic = intrinsicContentSize
      return CGSize(width: min(width, ceil(intrinsic.width) + 12), height: ceil(intrinsic.height))
    }
  }
#else
  extension AuthView {
    func authFont(_ style: NativeFont.TextStyle, weight: NativeFont.Weight = .regular) -> NativeFont {
      let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: traitCollection)
      return weight == .regular ? font : .systemFont(ofSize: font.pointSize, weight: weight)
    }

    func registerCancelKey(_ action: @escaping @MainActor () -> Void) { cancelKey = action }
    func registerPrimaryKey(_ action: @escaping @MainActor () -> Void) { primaryKey = action }

    func resetKeys() {
      cancelKey = nil
      primaryKey = nil
    }

    func configurePlatformScrollPane() {
      pane.scrollView.alwaysBounceVertical = false
      pane.scrollView.keyboardDismissMode = .interactive
      registerForTraitChanges([
        UITraitHorizontalSizeClass.self, UITraitLayoutDirection.self,
        UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self,
      ]) { (view: Self, _) in view.refresh() }
    }

    func arrangePlatformPane(in rect: CGRect) {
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
    }
  }

  extension NativeView {
    func applyDirection(_ rtl: Bool) {
      let attribute: UISemanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      if semanticContentAttribute != attribute { semanticContentAttribute = attribute }
    }

    func hideFromAccessibility() {
      configureAccessibility(isElement: false)
      isUserInteractionEnabled = false
    }

    func addSublayer(_ sublayer: CALayer) { layer.addSublayer(sublayer) }

    func setStaticContextMenu(_ items: [NativeMenuItem]) { attachContextMenu { items } }

    func setAccessibilityCustomAction(name: String?, perform: @escaping @MainActor () -> Bool) {
      accessibilityCustomActions = name.map { title in
        [UIAccessibilityCustomAction(name: title) { _ in perform() }]
      }
    }

    func setBannerAccessibility(label: String?, children: [NativeView]) {}

    func measureFallbackHeight(width: CGFloat) -> CGFloat {
      let size = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
      return systemLayoutSizeFitting(
        size, withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      ).height
    }
  }

  extension NativeLabel {
    func identifyField(_ id: String) { identify(id) }
  }

  extension NativeTextField {
    func configureAuthField(key: String) { textField.clearButtonMode = .whileEditing }

    func updateAuthField(next: Bool, host: AuthView) {
      let desiredFont = host.authFont(.body)
      if font != desiredFont { font = desiredFont }
      textField.returnKeyType = next ? .next : .go
      began = { [weak host, weak self] in
        if let self { host?.focus(on: self.textField) }
      }
    }

    func focusWhenAttached() {
      Task { @MainActor [weak self] in
        guard let self, self.isAttachedToWindow, self.isEnabled else { return }
        self.focus()
      }
    }

    func replacePreservingLowercasedSelection(_ lower: String, raw: String) { replace(lower) }
  }

  extension NativeSelectableText {
    var innerTextControl: NativeView { textView }
  }

  extension NativeChoicePicker {
    func applyLargePickerStyle() {
      var style = UIButton.Configuration.gray()
      style.indicator = .popup
      configuration = style
    }
  }

  extension NativeMenuButton {
    func makeTransparentOverlay() { isPointerInteractionEnabled = true }

    func applyChooserStyle(accent: NativeColor) {
      var style = UIButton.Configuration.gray()
      style.image = UIImage(systemName: "chevron.down")
      style.buttonSize = .large
      configuration = style
    }
  }

  extension NativeButton {
    func setTint(_ color: NativeColor) {
      tintColor = color
      configuration?.baseForegroundColor = color
    }

    func applySmallSecondaryChrome(title: String, symbol: String) {
      var style = UIButton.Configuration.gray()
      style.title = title
      style.image = UIImage(systemName: symbol)
      style.imagePadding = 6
      style.buttonSize = .small
      configuration = style
    }

    func applyInlineLinkFont(_ font: NativeFont) { configureAccessibility(role: .link) }

    func applyAuthChrome(_ model: AuthButton) {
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
      accessibilityHint = model.help
    }

    func authSize(at width: CGFloat) -> CGSize {
      let size = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      return CGSize(width: min(width, ceil(size.width)), height: max(44, ceil(size.height)))
    }
  }
#endif

// MARK: - Shared Auth Subviews

private final class AuthBadge: NativeLayoutView {
  private let symbol = NativeIcon()
  private let spinner = NativeSpinner(size: .regular, spinning: false)
  private var rtl = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(spinner)
    addSubview(symbol)
  }

  func show(_ title: String, icon: String, progress: Bool, rtl: Bool) {
    self.rtl = rtl
    symbol.isHidden = progress
    spinner.isSpinning = progress
    symbol.show(symbol: icon, pointSize: 30)
    spinner.configureAccessibility(label: title, isElement: progress)
    requestLayout()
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
  private let spinner = NativeSpinner(size: .small, spinning: true)

  override init(frame: CGRect) {
    super.init(frame: frame)
    spinner.configureAccessibility(isElement: false)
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
    configureAccessibility(id: "auth.server-summary", role: .staticText, isElement: true)
    for field in [name, detail] { field.configureAccessibility(isElement: false) }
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
    configureAccessibility(label: "Server \(server.displayName), \(description)")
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
    identify(model.identifier, label: model.label ?? model.title)
    applyDirection(context.rtl)
    setToolTip(model.help)
    applyAuthChrome(model)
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
