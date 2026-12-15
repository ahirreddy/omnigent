import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias SidebarBarBase = NSView
#else
  import UIKit
  typealias SidebarBarBase = UIView
#endif

final class SidebarBarFace: SidebarBarBase {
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
  #if os(macOS)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let note = NSTextField(wrappingLabelWithString: "")
    private let icon = NSImageView()
    private let spinner = NSProgressIndicator()
    override var isFlipped: Bool { true }
  #else
    private let message = UITextView()
    private let note = UILabel()
    private let icon = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.setAccessibilityElement(false)
      icon.setAccessibilityElement(false)
      setAccessibilityRole(.group)
      setAccessibilityElement(true)
    #else
      message.isEditable = false
      message.isScrollEnabled = false
      message.backgroundColor = .clear
      message.textContainerInset = .zero
      message.textContainer.lineFragmentPadding = 0
      message.textContainer.lineBreakMode = .byTruncatingTail
      message.accessibilityTraits = .staticText
      note.numberOfLines = 0
      icon.contentMode = .scaleAspectFit
      spinner.isAccessibilityElement = false
      icon.isAccessibilityElement = false
      isAccessibilityElement = false
    #endif
    for view in [message, note, icon, spinner] as [SidebarBarBase] { addSubview(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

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
    updateSpinner()
    let color = kind == .error ? Theme.failure : Theme.secondary
    #if os(macOS)
      setAccessibilityIdentifier(kind.rawValue)
      icon.image = kind.symbol.flatMap {
        NSImage(systemSymbolName: $0, accessibilityDescription: nil)
      }
      icon.contentTintColor = color.resolve(in: environment)
      needsLayout = true
    #else
      accessibilityIdentifier = kind.rawValue
      icon.image = kind.symbol.flatMap { UIImage(systemName: $0) }
      icon.tintColor = color.resolve(in: environment)
      setNeedsLayout()
    #endif
    invalidateIntrinsicContentSize()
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
        attributes: [
          .font: font,
          .foregroundColor: color, .paragraphStyle: paragraph,
        ])
    }
    let secondary = kind == .offline || kind == .refreshing
    let color = secondary ? Theme.secondary : ThemeColor.primary
    let title = label(
      bar.message, font: style, color: color.resolve(in: environment))
    detail = bar.note.map {
      label($0, font: environment.font(.caption1), color: Theme.warning.resolve(in: environment))
    }
    note.isHidden = detail == nil
    message.isSelectable = kind == .error
    #if os(macOS)
      message.maximumNumberOfLines = lines
      if text != title { message.attributedStringValue = title }
      note.attributedStringValue = detail ?? NSAttributedString(string: "")
      note.setAccessibilityIdentifier(detail == nil ? nil : "undo-note")
    #else
      message.textContainer.maximumNumberOfLines = lines
      if text != title { message.attributedText = title }
      note.attributedText = detail
      note.accessibilityIdentifier = detail == nil ? nil : "undo-note"
    #endif
    text = title
  }

  #if os(macOS)
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateSpinner()
    }
    private func updateSpinner() {
      if kind == .refreshing, unsafe window != nil {
        spinner.startAnimation(nil)
      } else {
        spinner.stopAnimation(nil)
      }
    }
    override func layout() {
      super.layout()
      _ = measure(width: bounds.width, place: true)
    }
  #else
    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateSpinner()
    }
    private func updateSpinner() {
      if kind == .refreshing, window != nil {
        spinner.startAnimating()
      } else {
        spinner.stopAnimating()
      }
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      _ = measure(width: bounds.width, place: true)
    }
  #endif
}

extension SidebarBarFace {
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
      let head: SidebarBarBase = leading ?? (kind == .refreshing ? spinner : icon)
      head.frame = rect(0, (line - prefix) / 2, prefix, prefix, in: width)
      message.frame = rect(start, top, span, title, in: width)
      note.frame = rect(start, top + title + 2, span, footnote, in: width)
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
        button.frame = rect(offset, origin, min(width, size.width), size.height, in: width)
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
  )
    -> CGRect
  {
    CGRect(x: rtl ? width - start - span : start, y: floor(top), width: span, height: height)
  }
}
