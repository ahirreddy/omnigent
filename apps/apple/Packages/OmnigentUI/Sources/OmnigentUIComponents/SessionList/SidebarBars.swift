import CoreGraphics
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct SidebarBarAction {
  struct Choice {
    let id: String?
    let title: String
    let run: () -> Void
  }

  let id: String
  let title: String
  var symbol: String?
  var enabled = true
  var hint: String?
  var choices: [Choice] = []
  var run: (() -> Void)?
}

struct SidebarNativeBar {
  enum Kind: String {
    case bulk = "bulk-action-bar"
    case undo = "undo-banner"
    case offline = "sidebar-offline"
    case refreshing = "sidebar-refreshing"
    case error = "session-list-error"

    var symbol: String? {
      switch self {
      case .offline: "wifi.slash"
      case .error: "exclamationmark.triangle.fill"
      default: nil
      }
    }
  }

  let kind: Kind
  let message: String
  let note: String?
  let controls: [SidebarBarAction]

  init(_ kind: Kind, message: String, note: String? = nil, controls: [SidebarBarAction] = []) {
    self.kind = kind
    self.message = message
    self.note = note
    self.controls = controls
  }

  init(_ kind: Kind, message: String, retry: (@MainActor () -> Void)?) {
    let identifier = kind == .offline ? "sidebar-offline-retry" : "session-list-retry"
    let controls = retry.map { action in
      [SidebarBarAction(id: identifier, title: String(localized: "Retry"), run: action)]
    }
    self.init(kind, message: message, controls: controls ?? [])
  }

  func makeView(in context: NativeViewContext = .init()) -> SidebarBarView {
    let view = SidebarBarView(frame: .zero)
    view.show(self, in: context)
    return view
  }
}

/// Keeps the buttons and their keyboard equivalents mounted as the selection changes.
final class SidebarBarView: NativeLayoutView {
  private let face = SidebarBarFace(frame: .zero)
  private var backdrop: ThemeBackdrop?
  private var inset: CGFloat = 0
  private var padding = ContentInsets.zero
  private let undoShortcut = SidebarUndoShortcut()

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] _ in
      guard let self else { return }
      self.undoShortcut.sync(in: self)
    }
  }

  func show(_ bar: SidebarNativeBar, in context: NativeViewContext) {
    let floating = bar.kind == .bulk || bar.kind == .undo
    inset = floating ? Theme.Spacing.small : 0
    padding = ContentInsets(
      horizontal: Theme.Spacing.medium,
      vertical: floating ? Theme.Spacing.small : Theme.Spacing.medium)
    let style: ThemeBackdrop.Style = floating ? .glass() : .bar
    let radius = floating ? Theme.Radius.medium : 0
    if let backdrop {
      backdrop.configure(style, in: context, radius: radius)
    } else {
      let background = ThemeBackdrop(style, in: context, radius: radius)
      backdrop = background
      addSubview(background)
      addSubview(face)
    }
    face.show(bar, environment: context)
    let undoAction =
      context.isEnabled ? bar.controls.first(where: { $0.id == "undo-action" })?.run : nil
    undoShortcut.update(undoAction, in: self)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width.map { max(0, $0 - 2 * inset - padding.horizontal) }
    let content = face.size(width: width)
    return CGSize(
      width: limit.width ?? content.width + padding.horizontal + 2 * inset,
      height: content.height + padding.vertical + 2 * inset)
  }

  override func arrange(in rect: CGRect) {
    let frame = ContentInsets(inset).inset(rect, rtl: false)
    backdrop?.place(in: frame)
    face.place(in: padding.inset(frame, rtl: false))
  }

  fileprivate func performUndo() -> Bool { undoShortcut.perform() }
}

// MARK: - SidebarBarFace

final class SidebarBarFace: NativeLayoutView {
  private struct Appearance: Equatable {
    let kind: SidebarNativeBar.Kind
    let title: String
    let note: String?
    let direction: InterfaceDirection
    let size: InterfaceTextSize
    let weight: InterfaceTextWeight?
    let colors: [PlatformColor]
  }

  private var rendered: Appearance?
  private let gap = Theme.Spacing.small
  private var kind = SidebarNativeBar.Kind.bulk
  private var rtl = false
  private var buttons: [SidebarBarButton] = []
  private var text = NSAttributedString(string: "")
  private var detail: NSAttributedString?
  private var lines = 0
  private let message = SidebarBarMessageView()
  private let note = NativeLabel("", lines: 0)
  private let icon = NativeIcon()
  private let spinner = NativeSpinner(size: .small, spinning: false)

  override init(frame: CGRect) {
    super.init(frame: frame)
    spinner.configureAccessibility(isElement: false)
    configureRootAccessibility()
    for view in [message, note, icon, spinner] as [NativeView] { addSubview(view) }
  }

  func show(_ bar: SidebarNativeBar, environment: NativeViewContext) {
    let next = Appearance(
      kind: bar.kind, title: bar.message, note: bar.note, direction: environment.layoutDirection,
      size: environment.dynamicTypeSize, weight: environment.legibilityWeight,
      colors: [ThemeColor.primary, Theme.secondary, Theme.warning, Theme.failure, Theme.accent]
        .map { $0.resolve(in: environment) })
    let redraw = next != rendered
    var changed = buttons.count != bar.controls.count
    while buttons.count > bar.controls.count {
      let retired = buttons.removeLast()
      retired.isEnabled = false
      retired.removeFromSuperview()
    }
    for (index, command) in bar.controls.enumerated() {
      if index == buttons.count {
        let button = SidebarBarButton(frame: .zero)
        buttons.append(button)
        addSubview(button)
      }
      if buttons[index].update(command, environment: environment, redraw: redraw) { changed = true }
    }
    guard redraw || changed else { return }
    rendered = next
    kind = bar.kind
    rtl = environment.layoutDirection == .rightToLeft
    updateText(bar, environment: environment)
    icon.isHidden = kind.symbol == nil
    spinner.isHidden = kind != .refreshing
    spinner.isSpinning = kind == .refreshing
    let color = kind == .error ? Theme.failure : Theme.secondary
    identify(kind.rawValue)
    icon.show(symbol: kind.symbol, tintColor: color.resolve(in: environment))
    invalidateMeasurement()
  }

  private func updateText(_ bar: SidebarNativeBar, environment: NativeViewContext) {
    let style: PlatformFont
    switch kind {
    case .bulk:
      style = environment.font(.callout, weight: .medium)
      lines = 1
    case .undo:
      style = environment.font(.callout)
      lines = 0
    case .refreshing:
      style = environment.font(.caption1)
      lines = 2
    case .offline, .error:
      style = environment.font(.caption1)
      lines = 3
    }
    func label(_ value: String, font: PlatformFont, color: PlatformColor) -> NSAttributedString {
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = rtl ? .right : .left
      return NSAttributedString(
        string: value,
        attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }
    let secondary = kind == .offline || kind == .refreshing
    let color = secondary ? Theme.secondary : ThemeColor.primary
    let title = label(bar.message, font: style, color: color.resolve(in: environment))
    detail = bar.note.map {
      label($0, font: environment.font(.caption1), color: Theme.warning.resolve(in: environment))
    }
    note.isHidden = detail == nil
    message.show(title, changed: text != title, lines: lines, selectable: kind == .error)
    note.attributedText = detail
    note.identify(detail == nil ? nil : "undo-note")
    text = title
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    size(width: limit.width)
  }

  override func arrange(in rect: CGRect) {
    _ = measure(width: rect.width, place: true)
  }

  func size(width proposed: CGFloat?) -> CGSize {
    let width = max(1, proposed.flatMap { $0.isFinite ? $0 : nil } ?? 280)
    return CGSize(width: width, height: measure(width: width, place: false))
  }

  private func measure(width: CGFloat, place: Bool) -> CGFloat {
    let leading = kind == .bulk ? buttons.first : nil
    let rest = buttons.dropFirst(leading == nil ? 0 : 1)
    let prefix = leading?.measuredSize.width ?? (kind.symbol != nil || kind == .refreshing ? 18 : 0)
    let start = prefix > 0 ? prefix + gap : 0
    let required = rest.reduce(CGFloat(0)) { $0 + gap + $1.measuredSize.width }
    let preferred = min(text.size().width, kind == .bulk ? width : 96)
    let below = !rest.isEmpty && required + start + preferred > width
    let span = max(1, width - start - (below ? 0 : required))
    let title = height(text, width: span, lines: lines)
    let footnote = detail.map { height($0, width: span, lines: 0) } ?? 0
    let textHeight = title + (footnote > 0 ? footnote + 2 : 0)
    let controls = below ? 0 : rest.map(\.measuredSize.height).max() ?? 0
    let line = max(prefix, textHeight, controls)
    let top = floor((line - textHeight) / 2)
    if place {
      let head: NativeView = leading ?? (kind == .refreshing ? spinner : icon)
      head.place(in: rect(0, (line - prefix) / 2, prefix, prefix, in: width))
      message.place(in: rect(start, top, span, title, in: width))
      note.place(in: rect(start, top + title + 2, span, footnote, in: width))
    }
    var bottom = line
    var offset = below ? 0 : width - required + gap
    var rowTop = below ? line + gap : 0
    for button in rest {
      let size = button.measuredSize
      if below && offset > 0 && offset + size.width > width {
        rowTop = bottom + gap
        offset = 0
      }
      let origin = below ? rowTop : (line - size.height) / 2
      if place {
        button.place(in: rect(offset, origin, min(width, size.width), size.height, in: width))
      }
      offset += size.width + gap
      bottom = max(bottom, origin + size.height)
    }
    return ceil(bottom)
  }

  private func height(_ string: NSAttributedString, width: CGFloat, lines: Int) -> CGFloat {
    let bounds = string.boundingRect(
      with: CGSize(width: width, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    return ceil(
      lines > 0 ? min(bounds.height, string.size().height * CGFloat(lines)) : bounds.height)
  }

  private func rect(
    _ start: CGFloat, _ top: CGFloat, _ span: CGFloat, _ height: CGFloat, in width: CGFloat
  ) -> CGRect {
    CGRect(x: rtl ? width - start - span : start, y: floor(top), width: span, height: height)
  }
}

// MARK: - SidebarBarButton

final class SidebarBarButton: ContentButton {
  private var command: SidebarBarAction?
  private(set) var measuredSize = CGSize.zero

  override init(frame: CGRect) {
    super.init(frame: frame)
    configurePlatform()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func update(_ next: SidebarBarAction, environment: NativeViewContext, redraw: Bool) -> Bool {
    let previous = command
    command = next
    let enabled = next.enabled && environment.isEnabled
    if isEnabled != enabled { isEnabled = enabled }
    let sameMenu =
      previous?.choices.elementsEqual(next.choices) {
        $0.id == $1.id && $0.title == $1.title
      } == true
    if !redraw, sameMenu, previous?.id == next.id, previous?.title == next.title,
      previous?.symbol == next.symbol, previous?.hint == next.hint
    {
      return false
    }
    let font = environment.font(.callout, weight: next.id == "undo-action" ? .semibold : nil)
    measuredSize = size(for: next, font: font)
    let tint =
      next.id == "undo-dismiss"
      ? Theme.secondary.resolve(in: environment)
      : Theme.accent.resolve(in: environment)
    setToolTip(next.hint ?? next.title)
    configureAccessibility(id: next.id, label: next.title, help: next.hint, role: .button)
    applyPlatformStyle(
      next, previousID: previous?.id, font: font, tint: tint, sameMenu: sameMenu)
    return true
  }

  private func size(for action: SidebarBarAction, font: PlatformFont) -> CGSize {
    let side = max(Theme.Control.target, ceil(font.pointSize * 1.5))
    guard action.symbol == nil else { return CGSize(width: side, height: side) }
    let width = NSAttributedString(string: action.title, attributes: [.font: font]).size().width
    return CGSize(width: max(side, ceil(width) + Theme.Spacing.small), height: side)
  }

  fileprivate func menuItems(for choices: [SidebarBarAction.Choice]) -> [NativeMenuItem] {
    choices.map { choice in
      NativeMenuItem(title: choice.title, separatorBefore: choice.id == nil) { [weak self] in
        guard self?.isEnabled == true else { return }
        choice.run()
      }
    }
  }

  @objc fileprivate func press() {
    guard isEnabled, let command else { return }
    if openPlatformMenu(command.choices) { return }
    command.run?()
  }
}

// MARK: - Platform Implementations

#if os(macOS)
  private final class SidebarUndoShortcut {
    func update(_ action: (() -> Void)?, in view: NativeView) {}
    func sync(in view: NativeView) {}
    func perform() -> Bool { false }
  }

  private final class SidebarBarMessageView: NativeLayoutView {
    private let field = NSTextField(wrappingLabelWithString: "")

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(field)
    }

    func show(_ text: NSAttributedString, changed: Bool, lines: Int, selectable: Bool) {
      field.isSelectable = selectable
      field.maximumNumberOfLines = lines
      if changed { field.attributedStringValue = text }
    }
  }

  extension SidebarBarFace {
    fileprivate func configureRootAccessibility() {
      setAccessibilityRole(.group)
      setAccessibilityElement(true)
    }
  }

  extension SidebarBarButton {
    fileprivate func configurePlatform() {
      cell = AccessibleCell(textCell: "")
      target = self
      action = #selector(press)
      isBordered = false
      bezelStyle = .regularSquare
    }

    fileprivate func applyPlatformStyle(
      _ next: SidebarBarAction, previousID: String?, font: NSFont, tint: NSColor, sameMenu: Bool
    ) {
      if previousID != next.id { cancelPress() }
      self.font = font
      contentTintColor = tint
      image = next.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      imagePosition = next.symbol == nil ? .noImage : .imageOnly
      title = next.symbol == nil ? next.title : ""
      keyEquivalent = next.id == "undo-action" ? "z" : ""
      keyEquivalentModifierMask = .command
      setAccessibilityRole(next.choices.isEmpty ? .button : .popUpButton)
    }

    fileprivate func openPlatformMenu(_ choices: [SidebarBarAction.Choice]) -> Bool {
      guard !choices.isEmpty else { return false }
      let menu = NativeMenu.makeNSMenu(menuItems(for: choices))
      menu.popUp(positioning: nil, at: CGPoint(x: 0, y: bounds.maxY), in: self)
      return true
    }
  }

  struct SidebarSearchBox: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = NativeSearchField
    @NativeValue var text: String

    func makeControl(context: Context) -> NativeSearchField {
      let prompt = String(localized: "Search sessions", locale: context.environment.locale)
      let field = NativeSearchField(prompt)
      field.searchField.controlSize = .large
      return field
    }

    func refresh(_ field: NativeSearchField, context: Context) {
      let binding = $text
      field.onChange = { binding.wrappedValue = $0 }
      if field.value != text { field.value = text }
    }

    func measure(
      _ proposal: ControlSizeLimit, control field: NativeSearchField, context: Context
    ) -> CGSize? {
      let size = field.searchField.intrinsicContentSize
      return CGSize(width: proposal.width ?? max(0, size.width), height: size.height)
    }
  }
#else
  private final class SidebarUndoShortcut {
    private var undo: (() -> Void)?
    private let shortcut = UIKeyCommand(
      input: "z", modifierFlags: .command,
      action: #selector(UIViewController.undoSidebarAction(_:)))
    private weak var registeredController: UIViewController?

    func update(_ action: (() -> Void)?, in view: NativeView) {
      undo = action
      sync(in: view)
    }

    func sync(in view: NativeView) {
      let next = undo == nil ? nil : view.window?.rootViewController
      guard next !== registeredController else { return }
      registeredController?.removeKeyCommand(shortcut)
      next?.addKeyCommand(shortcut)
      registeredController = next
    }

    func perform() -> Bool {
      guard let undo else { return false }
      undo()
      return true
    }
  }

  extension UIViewController {
    /// ⌘Z is offered to the window only while an undo banner is attached.
    @objc fileprivate func undoSidebarAction(_ sender: UIKeyCommand) {
      func findBanner(_ view: UIView) -> Bool {
        guard !view.isHidden, view.alpha > 0 else { return false }
        if let banner = view as? SidebarBarView, banner.performUndo() { return true }
        return view.subviews.contains(where: findBanner)
      }
      _ = findBanner(view)
    }
  }

  private final class SidebarBarMessageView: NativeLayoutView {
    private let field = UITextView()

    override init(frame: CGRect) {
      super.init(frame: frame)
      field.isEditable = false
      field.isScrollEnabled = false
      field.backgroundColor = .clear
      field.textContainerInset = .zero
      field.textContainer.lineFragmentPadding = 0
      field.textContainer.lineBreakMode = .byTruncatingTail
      field.accessibilityTraits = .staticText
      addSubview(field)
    }

    func show(_ text: NSAttributedString, changed: Bool, lines: Int, selectable: Bool) {
      field.isSelectable = selectable
      field.textContainer.maximumNumberOfLines = lines
      if changed { field.attributedText = text }
    }
  }

  extension SidebarBarFace {
    fileprivate func configureRootAccessibility() {
      isAccessibilityElement = false
    }
  }

  extension SidebarBarButton {
    fileprivate func configurePlatform() {
      isPointerInteractionEnabled = true
      addTarget(self, action: #selector(press), for: .primaryActionTriggered)
    }

    fileprivate func applyPlatformStyle(
      _ next: SidebarBarAction, previousID: String?, font: UIFont, tint: UIColor, sameMenu: Bool
    ) {
      tintColor = tint
      setImage(next.symbol.flatMap { UIImage(systemName: $0) }, for: .normal)
      setTitle(next.symbol == nil ? next.title : nil, for: .normal)
      setTitleColor(tint, for: .normal)
      titleLabel?.font = font
      titleLabel?.adjustsFontForContentSizeCategory = true
      if !sameMenu {
        showsMenuAsPrimaryAction = !next.choices.isEmpty
        menu = next.choices.isEmpty ? nil : NativeMenu.makeUIMenu(menuItems(for: next.choices))
      }
    }

    fileprivate func openPlatformMenu(_ choices: [SidebarBarAction.Choice]) -> Bool { false }

    override func accessibilityActivate() -> Bool {
      guard showsMenuAsPrimaryAction else { return super.accessibilityActivate() }
      guard isEnabled, window != nil, menu != nil else { return false }
      performPrimaryAction()
      return true
    }
  }
#endif
