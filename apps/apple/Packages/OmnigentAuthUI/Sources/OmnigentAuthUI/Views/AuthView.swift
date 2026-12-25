public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A platform view that can host an authentication screen.
public typealias AuthPlatformView = NativeView

/// Where the sign-in UI is shown.
public enum AuthPresentation: Hashable, Sendable { case window, sheet }

enum AuthMetrics {
  static let cardWidth: CGFloat = 440
  static let cardPadding: CGFloat = 28
  static let compactPadding: CGFloat = 20
  static let sectionSpacing: CGFloat = 18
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
  public func update(_ view: AuthView) { view.display(render) }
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
  var textAlignment: NSTextAlignment { rtl ? .right : .left }
  init(_ view: AuthView) {
    let options = view.options
    (isEnabled, locale) = (options.isEnabled, options.locale)
    rtl =
      options.direction == .rightToLeft
      || (options.direction == .automatic && view.isLayoutRightToLeft)
    #if os(macOS)
      (compact, accent) = (options.width == .compact, options.accent)
    #else
      compact =
        options.width == .compact
        || (options.width == .automatic && view.traitCollection.horizontalSizeClass != .regular)
      accent = view.tintColor
    #endif
  }
}

/// Syncs externally pushed field values without interrupting active IME composition.
struct SyncedFieldDraft {
  var synced: String?
  var pending: String?
  @discardableResult
  mutating func sync(_ value: String, in field: NativeTextField, force: Bool = false) -> Bool {
    guard force || synced != value else { return false }
    synced = value
    if !force, field.hasMarkedText {
      pending = value
      return false
    }
    pending = nil
    field.replace(value)
    return true
  }
  mutating func flush(into field: NativeTextField) {
    guard let next = pending, !field.hasMarkedText else { return }
    pending = nil
    field.replace(next)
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
  public var options: AuthViewOptions { didSet { refresh() } }
  /// Called after controls or messages change the required height.
  public var sizeChanged: (() -> Void)?
  /// Builds an empty host. Pass it to the screen's update method before presentation.
  public init(options: AuthViewOptions = .init()) {
    self.options = options
    pane = NativeScrollPane(content: document, centersShortContent: true)
    super.init(frame: .zero)
    #if os(iOS)
      (pane.scrollView.alwaysBounceVertical, pane.scrollView.keyboardDismissMode) = (
        false, .interactive
      )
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
  func refreshing(_ run: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
    { [weak self] in
      run()
      self?.refresh()
    }
  }
  func refresh() {
    guard !updating, let populate else { return }
    updating = true
    for row in document.rows { available[row.key] = row.view }
    document.rows.removeAll(keepingCapacity: true)
    activeStates.removeAll(keepingCapacity: true)
    (preferredWidth, presentation) = (AuthMetrics.cardWidth, nil)
    identify(nil)
    #if os(iOS)
      (cancelKey, primaryKey) = (nil, nil)
    #endif
    populate(self)
    for old in available.values { old.removeFromSuperview() }
    for row in document.rows { document.display(row.view, when: true) }
    available.removeAll(keepingCapacity: true)
    states = states.filter { activeStates.contains($0.key) }
    updating = false
    resize()
  }
  func state<Value: AnyObject>(_ create: @autoclosure () -> Value) -> Value {
    let key = ObjectIdentifier(Value.self)
    activeStates.insert(key)
    if let current = states[key] as? Value { return current }
    let value = create()
    states[key] = value
    return value
  }
  func row<Control: NativeView>(
    _ key: String, gap: CGFloat = AuthMetrics.sectionSpacing, minHeight: CGFloat = 0,
    height: ((Control, CGFloat) -> CGFloat)? = nil, make: () -> Control
  ) -> Control {
    let existing = available.removeValue(forKey: key)
    let control = (existing as? Control) ?? make()
    if control !== existing { existing?.removeFromSuperview() }
    let measure: (CGFloat) -> CGFloat =
      height.map { measure in { measure(control, $0) } }
      ?? { max(minHeight, control.contentSizeThatFits(width: $0).height) }
    document.rows.append(Row(key: key, view: control, gap: gap, height: measure))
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
    return CGSize(
      width: fitted, height: 2 * inset + document.layoutRows(width: column, place: false))
  }
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    sizeThatFits(width: limit.width)
  }
  public override func arrange(in rect: CGRect) {
    syncPaneMetrics()
    #if os(macOS)
      pane.place(in: rect)
    #else
      let keyboard = keyboardLayoutGuide.layoutFrame
      var viewport = rect
      if !keyboard.isEmpty, keyboard.intersects(rect) {
        viewport.size.height = max(1, keyboard.minY - rect.minY)
      }
      pane.place(in: viewport)
      pane.scrollView.isScrollEnabled = pane.scrollView.contentSize.height > viewport.height
      if let field = activeField, field.isFirstResponder {
        pane.scrollView.scrollRectToVisible(
          field.convert(field.bounds, to: pane.scrollView).insetBy(dx: 0, dy: -16), animated: false)
      }
    #endif
  }
  func authFont(_ style: NativeFont.TextStyle, weight: NativeFont.Weight = .regular) -> NativeFont {
    #if os(macOS)
      let font = NSFont.preferredFont(forTextStyle: style)
    #else
      let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: traitCollection)
    #endif
    return weight == .regular ? font : .systemFont(ofSize: font.pointSize, weight: weight)
  }
  func registerCancelKey(_ action: @escaping @MainActor () -> Void) {
    #if os(iOS)
      cancelKey = action
    #endif
  }
  func registerPrimaryKey(_ action: @escaping @MainActor () -> Void) {
    #if os(iOS)
      primaryKey = action
    #endif
  }
  func heading(
    _ title: String, icon: String, subtitle: String? = nil, progress: Bool = false,
    identifier: String? = nil
  ) {
    row("badge", height: { _, _ in 36 }) { AuthBadge() }.show(
      title, icon: icon, progress: progress, rtl: context.rtl)
    label("heading", title, style: .title2, weight: .semibold, gap: 10)
    if let subtitle { label("subtitle", subtitle, secondary: true, gap: 10) }
    identify(identifier)
  }
  func serverHeader(
    _ title: String, icon: String, subtitle: String? = nil, progress: Bool = false,
    id: String? = nil, server: ServerIdentity, banner: AuthBanner? = nil,
    bannerTitle: String? = nil, retry: (@MainActor () -> Void)? = nil
  ) {
    heading(title, icon: icon, subtitle: subtitle, progress: progress, identifier: id)
    row("summary", minHeight: 56) { ServerSummary(frame: .zero) }.show(server, in: self)
    self.banner(banner, title: bannerTitle, retry: retry)
  }
  @discardableResult
  func label(
    _ key: String, _ text: String, style: NativeFont.TextStyle = .callout,
    weight: NativeFont.Weight = .regular, secondary: Bool = false,
    gap: CGFloat = AuthMetrics.sectionSpacing
  ) -> NativeLabel {
    let label = row(key, gap: gap, height: { $0.height(for: $1) }, make: { NativeLabel() })
    (label.font, label.value, label.isSecondary) = (
      authFont(style, weight: weight), text, secondary
    )
    label.align(rtl: context.rtl)
    label.isHeading = style == .title2
    return label
  }
  func selectable(
    _ key: String, _ text: String, font: NativeFont, label: String? = nil,
    gap: CGFloat = AuthMetrics.fieldSpacing
  ) {
    let control = row(
      key, gap: gap, height: { $0.height(for: $1) }, make: { NativeSelectableText() })
    (control.font, control.text, control.alignment) = (font, text, context.textAlignment)
    control.setAccessibility(key, label: label)
  }
  @discardableResult
  func fieldMessage(_ key: String, _ text: String, error: Bool) -> NativeLabel {
    let detail = label(
      key, text, style: .caption1, secondary: !error, gap: AuthMetrics.fieldSpacing)
    detail.identifyField(key)
    if error { detail.textColor = .systemRed }
    return detail
  }
  func waiting(_ text: String) {
    row("waiting", minHeight: 20) { AuthStatus(frame: .zero) }.show(text, host: self)
  }
  func banner(
    _ banner: AuthBanner?, title: String? = nil, retry: (@MainActor () -> Void)? = nil,
    key: String = "banner"
  ) {
    if let banner { AuthBannerView(banner, title: title, retry: retry).add(to: self, key: key) }
  }
  @discardableResult
  func buttons(
    _ models: [AuthButton], key: String = "actions", gap: CGFloat = AuthMetrics.sectionSpacing,
    fill: Bool = false, centered: Bool = false
  ) -> AuthButtons? {
    guard !models.isEmpty else { return nil }
    let controls = row(key, gap: gap) { AuthButtons(frame: .zero) }
    controls.update(models, context: context, fill: fill, centered: centered)
    for model in models where model.enabled && !model.isBusy {
      if model.role == .cancel { registerCancelKey(model.action) }
      if model.role == .primary { registerPrimaryKey(model.action) }
    }
    return controls
  }
  func confirm(
    cancel: AuthButton, primary: String, id: String, busy: Bool = false, enabled: Bool = true,
    action: @escaping @MainActor () -> Void
  ) {
    buttons([
      cancel,
      AuthButton(primary, role: .primary, busy: busy, enabled: enabled, id: id, action: action),
    ])
  }
  func action(_ model: AuthButton, gap: CGFloat = 8) {
    buttons([model], key: model.identifier, gap: gap, fill: true)
  }
  func picker(
    _ key: String, label: String, choices: [String], selected: Int, enabled: Bool = true,
    change: @escaping @MainActor (Int) -> Void
  ) {
    let picker: NativeChoicePicker = row(key, gap: 6, minHeight: AuthMetrics.minControlHeight) {
      let control = NativeChoicePicker(label: label, id: key)
      #if os(macOS)
        control.controlSize = .large
      #else
        var style = UIButton.Configuration.gray()
        style.indicator = .popup
        control.configuration = style
      #endif
      return control
    }
    picker.isEnabled = enabled && options.isEnabled
    if picker.items.map(\.title) != choices {
      picker.items = choices.enumerated().map { NativeMenuItem(title: $1, identifier: "\($0)") }
    }
    picker.selectedID = "\(selected)"
    picker.onSelect = { [weak picker] id in
      if picker?.isEnabled == true, let index = Int(id) { change(index) }
    }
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
        keys += [
          UIKeyCommand(
            input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancel)),
          UIKeyCommand(input: ".", modifierFlags: .command, action: #selector(cancel)),
        ]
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
  @discardableResult
  func layoutRows(width: CGFloat, place: Bool) -> CGFloat {
    var top: CGFloat = 0
    for (index, row) in rows.enumerated() {
      if index > 0 { top += row.gap }
      let rowHeight = ceil(row.height(width))
      if place { row.view.place(x: 0, y: top, width: width, height: rowHeight) }
      top += rowHeight
    }
    return top
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? preferredWidth
    return CGSize(width: width, height: layoutRows(width: width, place: false))
  }
  override func arrange(in rect: CGRect) { layoutRows(width: rect.width, place: true) }
}

extension NativeView {
  func addSubviews(_ views: [NativeView]) { for view in views { addSubview(view) } }
  func placeLeading(
    in bounds: CGRect, inset: CGFloat, width: CGFloat, height: CGFloat, top: CGFloat? = nil,
    rtl: Bool
  ) {
    place(
      x: rtl ? bounds.width - inset - width : inset,
      y: top ?? floor((bounds.height - height) / 2), width: width, height: height)
  }
  func placeTrailing(
    in bounds: CGRect, inset: CGFloat, width: CGFloat, height: CGFloat, top: CGFloat? = nil,
    rtl: Bool
  ) {
    placeLeading(in: bounds, inset: inset, width: width, height: height, top: top, rtl: !rtl)
  }
  func applyDirection(_ rtl: Bool) {
    #if os(macOS)
      let direction: NSUserInterfaceLayoutDirection = rtl ? .rightToLeft : .leftToRight
      if userInterfaceLayoutDirection != direction { userInterfaceLayoutDirection = direction }
    #else
      let attribute: UISemanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      if semanticContentAttribute != attribute { semanticContentAttribute = attribute }
    #endif
    for child in subviews { child.applyDirection(rtl) }
  }
  func hideFromAccessibility() {
    configureAccessibility(isElement: false)
    setInteractionEnabled(false)
    #if os(macOS)
      (self as? NSControl)?.cell?.setAccessibilityElement(false)
    #endif
  }
}

extension NativeLabel {
  func align(rtl: Bool) { align(rtl ? .right : .left) }
  func identifyField(_ id: String) {
    identify(id)
    #if os(macOS)
      cell?.setAccessibilityIdentifier(id)
    #endif
  }
}

#if os(iOS)
  extension UIButton.Configuration {
    static func authGray(
      title: String? = nil, symbol: String? = nil, size: Size = .large, busy: Bool = false
    ) -> Self {
      var style = Self.gray()
      (style.title, style.image) = (title, symbol.flatMap { UIImage(systemName: $0) })
      (style.imagePadding, style.buttonSize, style.showsActivityIndicator) = (6, size, busy)
      return style
    }
  }
#endif

extension NativeButton {
  func configureAuth(_ model: AuthButton, context: AuthLayout) {
    setTitle(model.title)
    (buttonRole, onPress, isEnabled, isBusy) = (
      model.role, model.action, context.isEnabled && model.enabled, model.isBusy
    )
    setSymbol(model.icon)
    identify(model.identifier, label: model.label ?? model.title)
    applyDirection(context.rtl)
    setToolTip(nil)
    #if os(macOS)
      controlSize = model.role == .link ? .small : .large
    #else
      if model.role == .standard {
        configuration = .authGray(title: model.title, symbol: model.icon, busy: model.isBusy)
      }
      configuration?.titleLineBreakMode = .byWordWrapping
      configuration?.imagePadding = 6
      configuration?.buttonSize = model.role == .link ? .small : .large
      accessibilityHint = nil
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

private final class AuthBadge: NativeLayoutView {
  private let symbol = NativeIcon()
  private let spinner = NativeSpinner(size: .regular, spinning: false)
  private var rtl = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([spinner, symbol])
  }
  func show(_ title: String, icon: String, progress: Bool, rtl: Bool) {
    (self.rtl, symbol.isHidden, spinner.isSpinning) = (rtl, progress, progress)
    symbol.show(symbol: icon, pointSize: 30)
    spinner.configureAccessibility(label: title, isElement: progress)
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    symbol.placeLeading(in: rect, inset: 0, width: 36, height: 36, top: 0, rtl: rtl)
    spinner.place(in: symbol.frame)
  }
}

private final class AuthStatus: NativeSlot {
  private let text = NativeLabel("", secondary: true)
  override init(frame: CGRect) {
    super.init(frame: frame)
    let stack = NativeStack(.horizontal, spacing: 8, alignment: .center)
    let spinner = NativeSpinner(size: .small, spinning: true)
    spinner.configureAccessibility(isElement: false)
    stack.append(spinner, fixed: 20)
    stack.append(text, share: 1)
    content = stack
  }
  func show(_ value: String, host: AuthView) {
    applyDirection(host.context.rtl)
    (text.font, text.value) = (host.authFont(.caption1), value)
    text.align(rtl: host.context.rtl)
    invalidateMeasurement()
  }
}

private final class ServerSummary: NativeCardView {
  private let name = NativeLabel("", lines: 1)
  private let detail = NativeLabel("", secondary: true, lines: 1)
  init(frame: CGRect) {
    let row = NativeStack(.horizontal, spacing: 12, alignment: .center)
    row.append(NativeIcon(symbol: "server.rack", pointSize: 18), fixed: 32)
    row.append(NativeStack(.vertical, spacing: 2, views: [name, detail]), share: 1)
    super.init(insets: ContentInsets(12))
    (name.lineBreakMode, detail.lineBreakMode) = (.byTruncatingTail, .byTruncatingMiddle)
    content = row
    configureAccessibility(id: "auth.server-summary", role: .staticText, isElement: true)
    for field in [name, detail] { field.configureAccessibility(isElement: false) }
  }
  func show(_ server: ServerIdentity, in host: AuthView) {
    let version = server.serverVersion.flatMap {
      $0.isEmpty ? nil : "v\(ServerText.escaped($0, limit: 32))"
    }
    let parts = [
      server.displayName != server.hostLabel ? server.hostLabel : nil, version,
      server.mode?.displayName,
    ].compactMap(\.self)
    let description = parts.isEmpty ? server.hostLabel : parts.joined(separator: " · ")
    (name.font, name.value) = (host.authFont(.headline), server.displayName)
    (detail.font, detail.value) = (host.authFont(.caption1), description)
    name.align(rtl: host.context.rtl)
    detail.align(rtl: host.context.rtl)
    applyDirection(host.context.rtl)
    configureAccessibility(label: "Server \(server.displayName), \(description)")
    invalidateMeasurement()
  }
}

struct AuthButton {
  let title: String
  let role: NativeButtonRole
  let isBusy: Bool
  let enabled: Bool
  let icon: String?
  let label: String?
  let identifier: String
  let action: @MainActor () -> Void
  init(
    _ title: String, role: NativeButtonRole = .standard, busy: Bool = false, enabled: Bool = true,
    icon: String? = nil, label: String? = nil, id: String,
    action: @escaping @MainActor () -> Void
  ) {
    (self.title, self.role, self.isBusy, self.enabled) = (title, role, busy, enabled)
    (self.icon, self.label, self.identifier, self.action) = (icon, label, id, action)
  }
  static func cancel(
    _ title: String = "Cancel", enabled: Bool = true, id: String = "auth.cancel",
    action: @escaping @MainActor () -> Void
  ) -> Self { Self(title, role: .cancel, enabled: enabled, id: id, action: action) }
  static func back(_ action: @escaping @MainActor () -> Void, enabled: Bool = true) -> Self {
    cancel("Back", enabled: enabled, id: "auth.back", action: action)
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
    (self.fill, self.centered, compact, rtl) = (fill, centered, context.compact, context.rtl)
    while controls.count > models.count { controls.removeLast().removeFromSuperview() }
    while controls.count < models.count {
      let button = NativeButton("")
      addSubview(button)
      controls.append(button)
    }
    for (control, model) in zip(controls, models) { control.configureAuth(model, context: context) }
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
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? AuthMetrics.cardWidth
    return CGSize(width: width, height: arrangeButtons(width: width, place: false))
  }
  override func arrange(in rect: CGRect) { _ = arrangeButtons(width: rect.width, place: true) }
  private func arrangeButtons(width: CGFloat, place: Bool) -> CGFloat {
    let gap: CGFloat = centered ? 2 : 10
    let items = controls.map { ($0, $0.authSize(at: width)) }
    let total =
      items.reduce(CGFloat(0)) { $0 + $1.1.width } + CGFloat(max(0, items.count - 1)) * gap
    let stacked = compact || total > width
    let ordered =
      items.filter { ($0.0.buttonRole == .primary) == stacked }
      + items.filter { ($0.0.buttonRole == .primary) != stacked }
    let height = ordered.map(\.1.height).max() ?? 0
    var (left, top) = (centered ? (width - total) / 2 : width - total, CGFloat(0))
    for (button, size) in ordered {
      if place {
        button.place(
          x: stacked || fill ? 0 : (rtl ? width - left - size.width : left),
          y: stacked || fill ? top : (height - size.height) / 2,
          width: stacked || fill ? width : size.width, height: size.height)
      }
      (left, top) = (left + size.width + gap, top + size.height + gap)
    }
    return stacked || fill ? max(0, top - gap) : height
  }
}
