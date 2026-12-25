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
  let (kind, message, note, controls): (Kind, String, String?, [SidebarBarAction])
  init(_ kind: Kind, message: String, note: String? = nil, controls: [SidebarBarAction] = []) {
    (self.kind, self.message, self.note, self.controls) = (kind, message, note, controls)
  }
  init(_ kind: Kind, message: String, retry: (@MainActor () -> Void)?) {
    let id = kind == .offline ? "sidebar-offline-retry" : "session-list-retry"
    let ctrls = retry.map { [SidebarBarAction(id: id, title: sloc("Retry"), run: $0)] } ?? []
    self.init(kind, message: message, controls: ctrls)
  }
  func makeView(in ctx: NativeViewContext = .init()) -> SidebarBarView {
    let view = SidebarBarView()
    view.show(self, in: ctx)
    return view
  }
}
final class SidebarBarView: NativeLayoutView {
  private struct Appearance: Equatable {
    let (kind, title, note, env, colors):
      (
        SidebarNativeBar.Kind, String, String?, SidebarTextEnv, [PlatformColor]
      )
  }
  private let backdrop = ThemeBackdrop(.bar, in: .init())
  private var (inset, padding): (CGFloat, ContentInsets) = (0, .zero)
  private var (rendered, kind): (Appearance?, SidebarNativeBar.Kind) = (nil, .bulk)
  private var (rtl, lines) = (false, 0)
  private var (buttons, text) = ([SidebarBarButton](), NSAttributedString(string: ""))
  private var detail: NSAttributedString?
  private let (message, note) = (NativeSelectableText(), NativeLabel("", lines: 0))
  private let (icon, spinner) = (NativeIcon(), NativeSpinner(size: .small, spinning: false))
  private let undoShortcut = SidebarUndoShortcut()
  override init(frame: CGRect) {
    super.init(frame: frame)
    spinner.configureAccessibility(isElement: false)
    #if os(macOS)
      configureAccessibility(role: .group, isElement: true)
    #else
      isAccessibilityElement = false
      message.textView.textContainer.lineBreakMode = .byTruncatingTail
      message.textView.accessibilityTraits = .staticText
    #endif
    addSubviews([backdrop, message, note, icon, spinner])
    attachmentDidChange = { [weak self] _ in if let self { undoShortcut.sync(in: self) } }
  }
  func show(_ bar: SidebarNativeBar, in ctx: NativeViewContext) {
    let float = bar.kind == .bulk || bar.kind == .undo
    let vert = float ? Space.small : Space.medium
    inset = float ? Space.small : 0
    padding = ContentInsets(horizontal: Space.medium, vertical: vert)
    backdrop.configure(float ? .glass() : .bar, in: ctx, radius: float ? Theme.Radius.medium : 0)
    let undo = ctx.isEnabled ? bar.controls.first { $0.id == "undo-action" }?.run : nil
    undoShortcut.update(undo, in: self)
    let palette = [ThemeColor.primary, Theme.secondary, Theme.warning, Theme.failure, Theme.accent]
    let next = Appearance(
      kind: bar.kind, title: bar.message, note: bar.note, env: SidebarTextEnv(ctx),
      colors: palette.map(ctx.tint))
    let redraw = next != rendered
    var changed = buttons.count != bar.controls.count
    while buttons.count > bar.controls.count {
      let retired = buttons.removeLast()
      retired.isEnabled = false
      retired.removeFromSuperview()
    }
    for (idx, cmd) in bar.controls.enumerated() {
      if idx == buttons.count {
        let btn = SidebarBarButton()
        buttons.append(btn)
        addSubview(btn)
      }
      if buttons[idx].update(cmd, env: ctx, redraw: redraw) { changed = true }
    }
    guard redraw || changed else { return }
    (rendered, kind, rtl) = (next, bar.kind, ctx.isRightToLeft)
    updateText(bar, in: ctx)
    (icon.isHidden, spinner.isHidden) = (kind.symbol == nil, kind != .refreshing)
    spinner.isSpinning = kind == .refreshing
    identify(kind.rawValue)
    let tint = ctx.tint(kind == .error ? Theme.failure : Theme.secondary)
    icon.show(symbol: kind.symbol, tintColor: tint)
    invalidateMeasurement()
  }
  private func updateText(_ bar: SidebarNativeBar, in ctx: NativeViewContext) {
    let (style, maxLines): (PlatformFont, Int) =
      switch kind {
      case .bulk: (ctx.font(.callout, weight: .medium), 1)
      case .undo: (ctx.font(.callout), 0)
      case .refreshing: (ctx.font(.caption1), 2)
      case .offline, .error: (ctx.font(.caption1), 3)
      }
    lines = maxLines
    let para = NSMutableParagraphStyle()
    para.alignment = rtl ? .right : .left
    func attr(_ val: String, _ font: PlatformFont, _ color: PlatformColor) -> NSAttributedString {
      .init(string: val, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para])
    }
    let ink = (kind == .offline || kind == .refreshing ? Theme.secondary : ThemeColor.primary)
    let title = attr(bar.message, style, ctx.tint(ink))
    detail = bar.note.map { attr($0, ctx.font(.caption1), ctx.tint(Theme.warning)) }
    (note.isHidden, note.attributedText) = (detail == nil, detail)
    message.showBarMessage(title, changed: text != title, lines: lines, selectable: kind == .error)
    text = title
    note.identify(detail == nil ? nil : "undo-note")
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let padH = padding.horizontal + 2 * inset
    let span = limit.width.flatMap { $0.isFinite ? max(0, $0 - padH) : nil }
    let width = max(1, span ?? 280)
    let totalH = measure(in: CGRect(x: 0, y: 0, width: width, height: 0), place: false)
    return CGSize(width: limit.width ?? width + padH, height: totalH + padding.vertical + 2 * inset)
  }
  override func arrange(in rect: CGRect) {
    let frame = ContentInsets(inset).inset(rect, rtl: false)
    backdrop.place(in: frame)
    _ = measure(in: padding.inset(frame, rtl: false), place: true)
  }
  private func measure(in area: CGRect, place: Bool) -> CGFloat {
    let (gap, width) = (Space.small, max(1, area.width))
    let leading = kind == .bulk ? buttons.first : nil
    let rest = buttons.dropFirst(leading == nil ? 0 : 1)
    let prefix = leading?.measuredSize.width ?? (kind.symbol != nil || kind == .refreshing ? 18 : 0)
    let start = prefix > 0 ? prefix + gap : 0
    let req = rest.reduce(CGFloat(0)) { $0 + gap + $1.measuredSize.width }
    let below =
      !rest.isEmpty && req + start + min(text.size().width, kind == .bulk ? width : 96) > width
    let span = max(1, width - start - (below ? 0 : req))
    let titleH = height(text, width: span, lines: lines)
    let noteH = detail.map { height($0, width: span, lines: 0) } ?? 0
    let textH = titleH + (noteH > 0 ? noteH + 2 : 0)
    let line = max(prefix, textH, below ? 0 : rest.map(\.measuredSize.height).max() ?? 0)
    let top = floor((line - textH) / 2)
    func box(_ xPos: CGFloat, _ yPos: CGFloat, _ wide: CGFloat, _ tall: CGFloat) -> CGRect {
      CGRect(
        x: area.minX + (rtl ? width - xPos - wide : xPos), y: area.minY + floor(yPos),
        width: wide, height: tall)
    }
    if place {
      let head: NativeView = leading ?? (kind == .refreshing ? spinner : icon)
      head.place(in: box(0, (line - prefix) / 2, prefix, prefix))
      message.place(in: box(start, top, span, titleH))
      note.place(in: box(start, top + titleH + 2, span, noteH))
    }
    var (bottom, offset, rowTop) = (line, below ? 0 : width - req + gap, below ? line + gap : 0)
    for button in rest {
      let size = button.measuredSize
      if below && offset > 0 && offset + size.width > width { (rowTop, offset) = (bottom + gap, 0) }
      let origin = below ? rowTop : (line - size.height) / 2
      if place { button.place(in: box(offset, origin, min(width, size.width), size.height)) }
      offset += size.width + gap
      bottom = max(bottom, origin + size.height)
    }
    return ceil(bottom)
  }
  private func height(_ str: NSAttributedString, width: CGFloat, lines: Int) -> CGFloat {
    let limit = CGSize(width: width, height: .greatestFiniteMagnitude)
    let rect = str.boundingRect(
      with: limit, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    return ceil(lines > 0 ? min(rect.height, str.size().height * CGFloat(lines)) : rect.height)
  }
  fileprivate func performUndo() -> Bool { undoShortcut.perform() }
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
  func update(_ next: SidebarBarAction, env: NativeViewContext, redraw: Bool) -> Bool {
    let prev = command
    command = next
    let enabled = next.enabled && env.isEnabled
    if isEnabled != enabled { isEnabled = enabled }
    let same =
      prev?.choices.elementsEqual(next.choices) { $0.id == $1.id && $0.title == $1.title } == true
    if !redraw, same, prev?.id == next.id, prev?.title == next.title,
      prev?.symbol == next.symbol, prev?.hint == next.hint
    {
      return false
    }
    let font = env.font(.callout, weight: next.id == "undo-action" ? .semibold : nil)
    let side = max(Theme.Control.target, ceil(font.pointSize * 1.5))
    let titleW = ceil(
      NSAttributedString(string: next.title, attributes: [.font: font]).size().width)
    let width = next.symbol != nil ? side : max(side, titleW + Space.small)
    measuredSize = CGSize(width: width, height: side)
    let tint = env.tint(next.id == "undo-dismiss" ? Theme.secondary : Theme.accent)
    setToolTip(next.hint ?? next.title)
    configureAccessibility(id: next.id, label: next.title, help: next.hint, role: .button)
    #if os(macOS)
      if prev?.id != next.id { cancelPress() }
      let hasSym = next.symbol != nil
      (self.font, contentTintColor) = (font, tint)
      (imagePosition, title) = (hasSym ? .imageOnly : .noImage, hasSym ? "" : next.title)
      (keyEquivalent, keyEquivalentModifierMask) = (next.id == "undo-action" ? "z" : "", .command)
      image = next.symbol.flatMap { .sym($0) }
      setAccessibilityRole(next.choices.isEmpty ? .button : .popUpButton)
    #else
      tintColor = tint
      setImage(next.symbol.flatMap(NativeImage.sym), for: .normal)
      setTitle(next.symbol == nil ? next.title : nil, for: .normal)
      setTitleColor(tint, for: .normal)
      (titleLabel?.font, titleLabel?.adjustsFontForContentSizeCategory) = (font, true)
      if !same {
        showsMenuAsPrimaryAction = !next.choices.isEmpty
        menu = next.choices.isEmpty ? nil : NativeMenu.makeUIMenu(menuItems(for: next.choices))
      }
    #endif
    return true
  }
  private func menuItems(for choices: [SidebarBarAction.Choice]) -> [NativeMenuItem] {
    choices.map { item in
      NativeMenuItem(title: item.title, separatorBefore: item.id == nil) { [weak self] in
        if self?.isEnabled == true { item.run() }
      }
    }
  }
  @objc private func press() {
    guard isEnabled, let command else { return }
    #if os(macOS)
      if !command.choices.isEmpty {
        popUpSidebarMenu(NativeMenu.makeNSMenu(menuItems(for: command.choices)))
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
    typealias Control = NativeSearchField
    typealias Coordinator = Void
    @NativeValue var text: String
    func makeControl(context: Context) -> NativeSearchField {
      let field = NativeSearchField(context.environment.loc("Search sessions"))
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
    private weak var owner: UIViewController?
    func update(_ action: (() -> Void)?, in view: NativeView) {
      undo = action
      sync(in: view)
    }
    func sync(in view: NativeView) {
      let next = undo == nil ? nil : view.window?.rootViewController
      guard next !== owner else { return }
      owner?.removeKeyCommand(shortcut)
      next?.addKeyCommand(shortcut)
      owner = next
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
