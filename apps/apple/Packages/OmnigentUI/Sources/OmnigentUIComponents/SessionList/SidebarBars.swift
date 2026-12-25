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
    (self.kind, self.message, self.note, self.controls) = (kind, message, note, controls)
  }

  init(_ kind: Kind, message: String, retry: (@MainActor () -> Void)?) {
    let id = kind == .offline ? "sidebar-offline-retry" : "session-list-retry"
    self.init(
      kind, message: message,
      controls: retry.map { [.init(id: id, title: String(localized: "Retry"), run: $0)] } ?? [])
  }

  func makeView(in context: NativeViewContext = .init()) -> SidebarBarView {
    let view = SidebarBarView(frame: .zero)
    view.show(self, in: context)
    return view
  }
}

final class SidebarBarView: NativeLayoutView {
  private let face = SidebarBarFace(frame: .zero)
  private var backdrop: ThemeBackdrop?
  private var inset: CGFloat = 0
  private var padding = ContentInsets.zero
  private let undoShortcut = SidebarUndoShortcut()

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] _ in if let self { undoShortcut.sync(in: self) } }
  }

  func show(_ bar: SidebarNativeBar, in context: NativeViewContext) {
    let floating = bar.kind == .bulk || bar.kind == .undo
    (inset, padding) = (
      floating ? Theme.Spacing.small : 0,
      ContentInsets(
        horizontal: Theme.Spacing.medium,
        vertical: floating ? Theme.Spacing.small : Theme.Spacing.medium)
    )
    let (style, radius): (ThemeBackdrop.Style, CGFloat) = (
      floating ? .glass() : .bar, floating ? Theme.Radius.medium : 0
    )
    if let backdrop {
      backdrop.configure(style, in: context, radius: radius)
    } else {
      let background = ThemeBackdrop(style, in: context, radius: radius)
      backdrop = background
      addSubview(background)
      addSubview(face)
    }
    face.show(bar, environment: context)
    undoShortcut.update(
      context.isEnabled ? bar.controls.first(where: { $0.id == "undo-action" })?.run : nil,
      in: self)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let content = face.size(width: limit.width.map { max(0, $0 - 2 * inset - padding.horizontal) })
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
  private let message = NativeSelectableText()
  private let note = NativeLabel("", lines: 0)
  private let icon = NativeIcon()
  private let spinner = NativeSpinner(size: .small, spinning: false)

  override init(frame: CGRect) {
    super.init(frame: frame)
    spinner.configureAccessibility(isElement: false)
    #if os(macOS)
      configureAccessibility(role: .group, isElement: true)
    #else
      (
        isAccessibilityElement, message.textView.textContainer.lineBreakMode,
        message.textView.accessibilityTraits
      ) = (false, .byTruncatingTail, .staticText)
    #endif
    for view in [message, note, icon, spinner] as [NativeView] { addSubview(view) }
  }

  func show(_ bar: SidebarNativeBar, environment: NativeViewContext) {
    let next = Appearance(
      kind: bar.kind, title: bar.message, note: bar.note, direction: environment.layoutDirection,
      size: environment.dynamicTypeSize, weight: environment.legibilityWeight,
      colors: [ThemeColor.primary, Theme.secondary, Theme.warning, Theme.failure, Theme.accent].map
      { $0.resolve(in: environment) })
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
    (rendered, kind, rtl) = (next, bar.kind, environment.layoutDirection == .rightToLeft)
    updateText(bar, environment: environment)
    (icon.isHidden, spinner.isHidden, spinner.isSpinning) = (
      kind.symbol == nil, kind != .refreshing, kind == .refreshing
    )
    identify(kind.rawValue)
    icon.show(
      symbol: kind.symbol,
      tintColor: (kind == .error ? Theme.failure : Theme.secondary).resolve(in: environment))
    invalidateMeasurement()
  }

  private func updateText(_ bar: SidebarNativeBar, environment: NativeViewContext) {
    let (style, maxLines): (PlatformFont, Int) =
      switch kind {
      case .bulk: (environment.font(.callout, weight: .medium), 1)
      case .undo: (environment.font(.callout), 0)
      case .refreshing: (environment.font(.caption1), 2)
      case .offline, .error: (environment.font(.caption1), 3)
      }
    lines = maxLines
    func label(_ value: String, font: PlatformFont, color: PlatformColor) -> NSAttributedString {
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = rtl ? .right : .left
      return NSAttributedString(
        string: value,
        attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }
    let title = label(
      bar.message, font: style,
      color: (kind == .offline || kind == .refreshing ? Theme.secondary : ThemeColor.primary)
        .resolve(in: environment))
    detail = bar.note.map {
      label($0, font: environment.font(.caption1), color: Theme.warning.resolve(in: environment))
    }
    (note.isHidden, note.attributedText) = (detail == nil, detail)
    message.showBarMessage(title, changed: text != title, lines: lines, selectable: kind == .error)
    text = title
    note.identify(detail == nil ? nil : "undo-note")
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(width: limit.width) }
  override func arrange(in rect: CGRect) { _ = measure(width: rect.width, place: true) }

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
    let below =
      !rest.isEmpty && required + start + min(text.size().width, kind == .bulk ? width : 96) > width
    let span = max(1, width - start - (below ? 0 : required))
    let (title, footnote) = (
      height(text, width: span, lines: lines), detail.map { height($0, width: span, lines: 0) } ?? 0
    )
    let textHeight = title + (footnote > 0 ? footnote + 2 : 0)
    let line = max(prefix, textHeight, below ? 0 : rest.map(\.measuredSize.height).max() ?? 0)
    let top = floor((line - textHeight) / 2)
    func rect(_ xPos: CGFloat, _ yPos: CGFloat, _ rectWidth: CGFloat, _ rectHeight: CGFloat)
      -> CGRect
    { CGRect(x: rtl ? width - xPos - rectWidth : xPos, y: floor(yPos), width: rectWidth, height: rectHeight) }
    if place {
      let head: NativeView = leading ?? (kind == .refreshing ? spinner : icon)
      head.place(in: rect(0, (line - prefix) / 2, prefix, prefix))
      message.place(in: rect(start, top, span, title))
      note.place(in: rect(start, top + title + 2, span, footnote))
    }
    var (bottom, offset, rowTop) = (line, below ? 0 : width - required + gap, below ? line + gap : 0)
    for button in rest {
      let size = button.measuredSize
      if below && offset > 0 && offset + size.width > width { (rowTop, offset) = (bottom + gap, 0) }
      let origin = below ? rowTop : (line - size.height) / 2
      if place { button.place(in: rect(offset, origin, min(width, size.width), size.height)) }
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
}

final class SidebarBarButton: ContentButton {
  private var command: SidebarBarAction?
  private(set) var measuredSize = CGSize.zero

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      (cell, isBordered, bezelStyle) = (AccessibleCell(textCell: ""), false, .regularSquare)
    #else
      isPointerInteractionEnabled = true
    #endif
    bindSelfAction(#selector(press), press: true)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  func update(_ next: SidebarBarAction, environment: NativeViewContext, redraw: Bool) -> Bool {
    let previous = command
    command = next
    let enabled = next.enabled && environment.isEnabled
    if isEnabled != enabled { isEnabled = enabled }
    let sameMenu =
      previous?.choices.elementsEqual(next.choices) { $0.id == $1.id && $0.title == $1.title }
      == true
    if !redraw, sameMenu, previous?.id == next.id, previous?.title == next.title,
      previous?.symbol == next.symbol, previous?.hint == next.hint
    { return false }
    let font = environment.font(.callout, weight: next.id == "undo-action" ? .semibold : nil)
    let side = max(Theme.Control.target, ceil(font.pointSize * 1.5))
    measuredSize =
      next.symbol != nil
      ? CGSize(width: side, height: side)
      : CGSize(
        width: max(
          side,
          ceil(NSAttributedString(string: next.title, attributes: [.font: font]).size().width)
            + Theme.Spacing.small), height: side)
    let tint = (next.id == "undo-dismiss" ? Theme.secondary : Theme.accent).resolve(in: environment)
    setToolTip(next.hint ?? next.title)
    configureAccessibility(id: next.id, label: next.title, help: next.hint, role: .button)
    #if os(macOS)
      if previous?.id != next.id { cancelPress() }
      (self.font, contentTintColor, imagePosition, title, keyEquivalent, keyEquivalentModifierMask) =
        (
          font, tint, next.symbol == nil ? .noImage : .imageOnly,
          next.symbol == nil ? next.title : "", next.id == "undo-action" ? "z" : "", .command
        )
      image = next.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      setAccessibilityRole(next.choices.isEmpty ? .button : .popUpButton)
    #else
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
    #endif
    return true
  }

  private func menuItems(for choices: [SidebarBarAction.Choice]) -> [NativeMenuItem] {
    choices.map { choice in
      NativeMenuItem(title: choice.title, separatorBefore: choice.id == nil) { [weak self] in
        if self?.isEnabled == true { choice.run() }
      }
    }
  }

  @objc private func press() {
    guard isEnabled, let command else { return }
    #if os(macOS)
      if !command.choices.isEmpty {
        NativeMenu.makeNSMenu(menuItems(for: command.choices)).popUp(
          positioning: nil, at: CGPoint(x: 0, y: bounds.maxY), in: self)
        return
      }
    #endif
    command.run?()
  }

  #if os(iOS)
    override func accessibilityActivate() -> Bool {
      guard showsMenuAsPrimaryAction else { return super.accessibilityActivate() }
      guard isEnabled, window != nil, menu != nil else { return false }
      performPrimaryAction()
      return true
    }
  #endif
}

extension NativeSelectableText {
  fileprivate func showBarMessage(
    _ text: NSAttributedString, changed: Bool, lines: Int, selectable: Bool
  ) {
    #if os(macOS)
      (textField.isSelectable, textField.maximumNumberOfLines) = (selectable, lines)
      if changed { textField.attributedStringValue = text }
    #else
      (textView.isSelectable, textView.textContainer.maximumNumberOfLines) = (selectable, lines)
      if changed { textView.attributedText = text }
    #endif
  }
}

#if os(macOS)
  private final class SidebarUndoShortcut {
    func update(_ action: (() -> Void)?, in view: NativeView) {}
    func sync(in view: NativeView) {}
    func perform() -> Bool { false }
  }

  struct SidebarSearchBox: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = NativeSearchField
    @NativeValue var text: String
    func makeControl(context: Context) -> NativeSearchField {
      let field = NativeSearchField(
        String(localized: "Search sessions", locale: context.environment.locale))
      field.searchField.controlSize = .large
      return field
    }
    func refresh(_ field: NativeSearchField, context: Context) {
      let binding = $text
      field.onChange = { binding.wrappedValue = $0 }
      if field.value != text { field.value = text }
    }
    func measure(_ proposal: ControlSizeLimit, control field: NativeSearchField, context: Context)
      -> CGSize?
    {
      let size = field.searchField.intrinsicContentSize
      return CGSize(width: proposal.width ?? max(0, size.width), height: size.height)
    }
  }
#else
  private final class SidebarUndoShortcut {
    private var undo: (() -> Void)?
    private let shortcut = UIKeyCommand(
      input: "z", modifierFlags: .command, action: #selector(UIViewController.undoSidebarAction(_:))
    )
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
    @objc fileprivate func undoSidebarAction(_ sender: UIKeyCommand) {
      func findBanner(_ view: UIView) -> Bool {
        guard !view.isHidden, view.alpha > 0 else { return false }
        return (view as? SidebarBarView)?.performUndo() == true
          || view.subviews.contains(where: findBanner)
      }
      _ = findBanner(view)
    }
  }
#endif
