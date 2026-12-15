#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// A file comment or a request that has not received its decision details yet.
  final class MacInboxTextCell: MacInboxDetailCell {
    private final class Content: NSView {
      override var isFlipped: Bool { true }
    }

    private struct TextStyle: Equatable {
      let label: NSFont
      let callout: NSFont
      let code: NSFont
      let locale: Locale
      let alignment: NSTextAlignment

      init(_ environment: NativeViewContext) {
        let context = environment
        label = Theme.Typography.label
        callout = context.font(.callout)
        code = Theme.Typography.code
        locale = environment.locale
        alignment = environment.layoutDirection == .rightToLeft ? .right : .left
      }
    }

    private let content = Content()
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let anchor = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private lazy var height = content.heightAnchor.constraint(equalToConstant: 1)
    private var style: TextStyle?
    private var measuredWidth: CGFloat?

    override init(frame: NSRect) {
      super.init(frame: frame)
      installContent([content], stretching: content)
      content.setAccessibilityElement(true)
      content.setAccessibilityRole(.group)
      for field in [heading, anchor, message] {
        field.isSelectable = false
        content.addSubview(field)
      }
      anchor.textColor = .secondaryLabelColor
      anchor.maximumNumberOfLines = 1
      anchor.lineBreakMode = .byTruncatingTail
      height.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: InboxRow, environment: NativeViewContext, width: CGFloat) {
      let previous = row?.item
      let item = next.item
      showDetail(next, enabled: environment.isEnabled)
      let appearance = TextStyle(environment)
      if previous?.id != item.id || previous?.comment != item.comment
        || previous?.isUnresolved != item.isUnresolved || style != appearance
      {
        if previous?.id != item.id || previous?.comment?.body != item.comment?.body {
          message.abortEditing()
        }
        style = appearance
        measuredWidth = nil
        setAccessibilityIdentifier("inbox-detail-\(item.id)")
        userInterfaceLayoutDirection =
          environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        display(item, style: appearance)
      }
      measure(width)
    }

    private func display(_ item: InboxItem, style: TextStyle) {
      let comment = item.isUnresolved ? nil : item.comment
      content.setAccessibilityIdentifier(comment == nil ? nil : "inbox-comment-\(item.id)")
      heading.isHidden = comment == nil
      anchor.isHidden = comment?.anchor == nil
      for field in [heading, anchor, message] { field.alignment = style.alignment }
      if let comment {
        heading.attributedStringValue = title(comment, style: style)
        anchor.font = style.code
        anchor.stringValue = comment.anchor?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        message.font = style.label
        message.textColor = .labelColor
        message.isSelectable = true
        if message.stringValue != comment.body { message.stringValue = comment.body }
      } else {
        message.isSelectable = false
        message.font = style.callout
        message.textColor = .secondaryLabelColor
        message.stringValue = String(
          localized: "Open the session to review this request. Details are not available yet.",
          locale: style.locale)
      }
    }

    private func title(_ comment: InboxComment, style: TextStyle) -> NSAttributedString {
      var options = AttributedString.LocalizationOptions()
      options.applyReplacementIndexAttribute = true
      let text = AttributedString(
        localized: "\(comment.author) commented on \(comment.path)",
        options: options, locale: style.locale)
      let result = NSMutableAttributedString()
      for run in text.runs {
        let color = run.replacementIndex == 1 ? NSColor.labelColor : .secondaryLabelColor
        let font = run.replacementIndex == 2 ? style.code : style.callout
        result.append(
          NSAttributedString(
            string: String(text[run.range].characters),
            attributes: [.font: font, .foregroundColor: color]))
      }
      return result
    }

    func measure(_ width: CGFloat) {
      guard width > 1, width != measuredWidth else { return }
      measuredWidth = width
      let inner = max(1, width - 2 * Theme.Spacing.medium)
      let area = NSRect(x: 0, y: 0, width: inner, height: .greatestFiniteMagnitude)
      var top: CGFloat = 0
      for field in [heading, anchor, message] where !field.isHidden {
        if top > 0 { top += Theme.Spacing.extraSmall }
        let size = field.cell?.cellSize(forBounds: area) ?? field.intrinsicContentSize
        field.frame = NSRect(x: 0, y: top, width: inner, height: ceil(size.height))
        top += field.frame.height
      }
      if height.constant != top { height.constant = top }
    }
  }
#endif
