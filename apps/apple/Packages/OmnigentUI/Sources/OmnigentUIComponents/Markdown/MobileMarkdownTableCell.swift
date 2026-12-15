#if os(iOS)
  import UIKit

  extension MobileMarkdownTable {
    final class Cell: UILabel {
      private var selection: MessageTextSelectionView?
      private var link: URL?
      private var richText: NSAttributedString?
      weak var scroll: SelectionScroll?

      override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = true
        isAccessibilityElement = true
        accessibilityRespondsToUserInteraction = true
        accessibilityCustomActions = [
          UIAccessibilityCustomAction(name: "Select Text") { [weak self] _ in
            self?.selectForAccessibility() ?? false
          }
        ]
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override var canBecomeFocused: Bool { true }
      override var canBecomeFirstResponder: Bool { true }

      func show(
        _ value: AttributedString, heading: Bool, alignment: MarkdownAlignment,
        style: MessageTextStyle
      ) {
        let wasLinked = link != nil
        link = value.link
        let title = String(value.characters)
        font = .systemFont(
          ofSize: style.ramp.body, weight: style.ramp.weight(heading ? .semibold : .regular))
        textAlignment = alignment == .center ? .center : alignment == .trailing ? .right : .left
        if link != nil {
          textColor = style.link
          attributedText = NSAttributedString(
            string: title,
            attributes: [
              .font: font as UIFont, .foregroundColor: textColor as UIColor,
              .underlineStyle: (value.underlineStyle == nil ? 0 : NSUnderlineStyle.single.rawValue),
            ])
        } else {
          if wasLinked { attributedText = nil }
          text = title
          textColor = .label
        }
        accessibilityLabel = title
        accessibilityTraits = link == nil ? .staticText : .link
        if heading { accessibilityTraits.insert(.header) }
        if let selection { configure(selection, replacingLink: wasLinked) }
      }

      func showRichText(_ text: NSAttributedString, link: URL?, heading: Bool) {
        self.link = link
        numberOfLines = 0
        if richText != text {
          richText = text
          attributedText = text
        }
        accessibilityLabel = text.string
        accessibilityTraits = link == nil ? .staticText : .link
        if heading { accessibilityTraits.insert(.header) }
        if let selection { configure(selection) }
      }

      private var textFrame: CGRect {
        if richText != nil { return bounds }
        let height = ceil(font.lineHeight)
        return CGRect(
          x: MessageTextMetrics.large, y: (bounds.height - height) / 2,
          width: max(0, bounds.width - MessageTableColumns.spacing), height: height)
      }

      func containsLink(at point: CGPoint) -> Bool {
        link != nil && textRect(forBounds: textFrame, limitedToNumberOfLines: 1).contains(point)
      }

      func openLink() -> Bool {
        guard let link, let action = scroll?.openURL else { return false }
        action(link)
        return true
      }

      override func drawText(in rect: CGRect) {
        if selection == nil { super.drawText(in: textFrame) }
      }

      override func layoutSubviews() {
        super.layoutSubviews()
        selection?.frame = textFrame
      }

      func selectWord(at point: CGPoint) {
        let field = selectable()
        field.layoutIfNeeded()
        let location = convert(point, to: field)
        guard field.becomeFirstResponder(), field.selectWord(at: location) else { return }
        let menu =
          field.interactions.compactMap { $0 as? UIEditMenuInteraction }
          .first { $0.delegate == nil } ?? UIEditMenuInteraction(delegate: nil)
        if menu.view == nil { field.addInteraction(menu) }
        menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: location))
      }

      override func accessibilityActivate() -> Bool { openLink() || selectForAccessibility() }

      private func selectForAccessibility() -> Bool {
        let selected = selectText()
        if selected {
          unsafe UIAccessibility.post(notification: .layoutChanged, argument: selection)
        }
        return selected
      }

      override var keyCommands: [UIKeyCommand] {
        if selection?.isFirstResponder == true {
          let all = UIKeyCommand(
            input: "a", modifierFlags: .command, action: #selector(selectFromKeyboard))
          all.wantsPriorityOverSystemBehavior = true
          return [all]
        }
        return [
          UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(activateFromKeyboard))
        ]
      }

      override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: {
          $0.type == .select || $0.key?.keyCode == .keyboardReturnOrEnter
        }) {
          activateFromKeyboard()
        } else {
          super.pressesEnded(presses, with: event)
        }
      }

      @objc private func activateFromKeyboard() { if !openLink() { _ = selectText() } }

      @objc private func selectFromKeyboard() { _ = selectText() }

      private func selectText() -> Bool {
        let field = selectable()
        guard field.becomeFirstResponder() else { return false }
        field.selectAll(nil)
        return true
      }

      private func selectable() -> MessageTextSelectionView {
        if let selection { return selection }
        scroll?.selecting(self)
        let field = MessageTextSelectionView(usingTextLayoutManager: false)
        field.isScrollEnabled = false
        field.isEditable = false
        field.isSelectable = true
        field.isAccessibilityElement = true
        field.backgroundColor = .clear
        field.textContainerInset = .zero
        field.textContainer.lineFragmentPadding = 0
        configure(field)
        field.frame = textFrame
        addSubview(field)
        field.resigned = { [weak self] in self?.endSelection() }
        selection = field
        setNeedsDisplay()
        isAccessibilityElement = false
        accessibilityElements = [field]
        return field
      }

      private func configure(_ field: UITextView, replacingLink: Bool = false) {
        if richText != nil || link != nil || replacingLink {
          let displayed = richText ?? attributedText ?? NSAttributedString(string: text ?? "")
          if field.attributedText != displayed {
            let range = field.selectedRange
            field.attributedText = displayed
            if NSMaxRange(range) <= displayed.length { field.selectedRange = range }
          }
        } else if field.text != text {
          field.text = text
        }
        if richText == nil {
          if field.font != font { field.font = font }
          field.textAlignment = textAlignment
          field.textColor = textColor
        }
        field.accessibilityLabel = text
        field.accessibilityTraits = accessibilityTraits.subtracting(.link).union(.staticText)
      }

      func endSelection() {
        guard let field = selection else { return }
        selection = nil
        field.resigned = nil
        if field.isFirstResponder { field.resignFirstResponder() }
        field.removeFromSuperview()
        setNeedsDisplay()
        accessibilityElements = nil
        isAccessibilityElement = true
      }
    }
  }
#endif
