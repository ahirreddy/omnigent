#if os(macOS)
  public import AppKit
  /// An AppKit view that can host an authentication screen.
  public typealias AuthPlatformView = NSView
  typealias AuthFont = NSFont
  typealias AuthColor = NSColor
  typealias AuthImage = NSImage
  typealias AuthImageView = NSImageView
  typealias AuthLabel = NSTextField
  typealias AuthScroll = NSScrollView
#else
  public import UIKit
  /// A UIKit view that can host an authentication screen.
  public typealias AuthPlatformView = UIView
  typealias AuthFont = UIFont
  typealias AuthColor = UIColor
  typealias AuthImage = UIImage
  typealias AuthImageView = UIImageView
  typealias AuthLabel = UILabel
  typealias AuthScroll = UIScrollView
#endif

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
  public var openURL: (URL) -> Void = { url in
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
    public var dismiss: (() -> Void)?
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

class AuthSurface: AuthPlatformView {
  #if os(macOS)
    override var isFlipped: Bool { true }
  #endif
}

/// The host keeps fields, menus and focused controls across state changes on the same screen.
public final class AuthView: AuthPlatformView {
  private struct Row {
    let key: String
    let view: AuthPlatformView
    let gap: CGFloat
    let height: (CGFloat) -> CGFloat
  }

  private let scroll = AuthScroll()
  private let document = AuthSurface(frame: .zero)
  private var rows: [Row] = []
  private var available: [String: AuthPlatformView] = [:]
  private var states: [ObjectIdentifier: AnyObject] = [:]
  private var activeStates: Set<ObjectIdentifier> = []
  private var populate: ((AuthView) -> Void)?
  private var updating = false
  var presentation: AuthPresentation?
  var preferredWidth: CGFloat = AuthMetrics.cardWidth
  var fillsWindow = false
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
    super.init(frame: .zero)
    #if os(macOS)
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.horizontalScrollElasticity = .none
      scroll.documentView = document
    #else
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.alwaysBounceVertical = false
      scroll.keyboardDismissMode = .interactive
      scroll.showsHorizontalScrollIndicator = false
      scroll.addSubview(document)
      registerForTraitChanges([
        UITraitHorizontalSizeClass.self, UITraitLayoutDirection.self,
        UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self,
      ]) { (view: Self, _) in view.refresh() }
    #endif
    addSubview(scroll)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func display(_ build: @escaping (AuthView) -> Void) {
    populate = build
    refresh()
  }

  func refresh() {
    guard !updating, let populate else { return }
    updating = true
    for row in rows { available[row.key] = row.view }
    rows.removeAll(keepingCapacity: true)
    activeStates.removeAll(keepingCapacity: true)
    preferredWidth = AuthMetrics.cardWidth
    presentation = nil
    identify(nil)
    fillsWindow = false
    #if os(iOS)
      cancelKey = nil
      primaryKey = nil
    #endif
    populate(self)
    for old in available.values { old.removeFromSuperview() }
    for row in rows where !document.subviews.contains(row.view) { document.addSubview(row.view) }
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
  func row<Control: AuthPlatformView>(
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
    rows.append(Row(key: key, view: control, gap: gap, height: { height(control, $0) }))
    return control
  }

  func resize() {
    guard !updating else { return }
    invalidateIntrinsicContentSize()
    #if os(macOS)
      needsLayout = true
    #else
      setNeedsLayout()
    #endif
    sizeChanged?()
  }

  private var padding: CGFloat {
    guard presentation != nil else { return 0 }
    return context.compact ? AuthMetrics.compactPadding : AuthMetrics.cardPadding
  }

  private func documentSize(_ width: CGFloat) -> CGSize {
    let inset = padding
    let column = max(0, min(preferredWidth, width - 2 * inset))
    var height = 2 * inset
    for (index, row) in rows.enumerated() {
      if index > 0 { height += row.gap }
      height += ceil(row.height(column))
    }
    return CGSize(width: column, height: height)
  }

  /// Measures the screen, including the insets of its presentation.
  public func sizeThatFits(width: CGFloat?) -> CGSize {
    let natural = preferredWidth + 2 * padding
    let proposed = width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? natural
    let fitted = presentation == .window ? proposed : min(natural, proposed)
    return CGSize(width: fitted, height: documentSize(fitted).height)
  }

  public override var intrinsicContentSize: CGSize {
    sizeThatFits(width: bounds.width > 0 ? bounds.width : nil)
  }

  #if os(macOS)
    public override var isFlipped: Bool { true }
    public override func layout() {
      super.layout()
      scroll.frame = bounds
      arrange(scroll.contentSize)
    }
  #else
    var cancelKey: (() -> Void)?
    var primaryKey: (() -> Void)?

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

    public override func layoutSubviews() {
      super.layoutSubviews()
      let keyboard = keyboardLayoutGuide.layoutFrame
      var viewport = bounds
      if !keyboard.isEmpty, keyboard.intersects(bounds) {
        viewport.size.height = max(1, keyboard.minY - bounds.minY)
      }
      scroll.frame = viewport
      arrange(viewport.size)
      if let field = activeField, field.isFirstResponder {
        let frame = field.convert(field.bounds, to: scroll).insetBy(dx: 0, dy: -16)
        scroll.scrollRectToVisible(frame, animated: false)
      }
    }
  #endif

  private func arrange(_ viewport: CGSize) {
    guard viewport.width > 0 else { return }
    if fillsWindow, let panel = rows.first?.view {
      document.frame = CGRect(origin: .zero, size: viewport)
      panel.frame = document.bounds
      #if os(iOS)
        scroll.contentSize = viewport
        scroll.isScrollEnabled = false
      #endif
      return
    }
    let measured = documentSize(viewport.width)
    let height = max(viewport.height, measured.height)
    let size = CGSize(width: viewport.width, height: height)
    if document.frame.size != size { document.frame = CGRect(origin: .zero, size: size) }
    #if os(iOS)
      if scroll.contentSize != size { scroll.contentSize = size }
      scroll.isScrollEnabled = height > viewport.height
    #endif
    var top = padding + floor((height - measured.height) / 2)
    for (index, row) in rows.enumerated() {
      if index > 0 { top += row.gap }
      let frame = CGRect(
        x: floor((viewport.width - measured.width) / 2), y: top,
        width: measured.width, height: ceil(row.height(measured.width)))
      if row.view.frame != frame { row.view.frame = frame }
      top = frame.maxY
    }
  }
}
