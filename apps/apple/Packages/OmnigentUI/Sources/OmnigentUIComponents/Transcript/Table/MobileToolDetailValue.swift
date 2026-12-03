#if os(iOS)
  import SwiftUI
  import UIKit

  extension TranscriptCollectionTextStyle {
    func showCode(
      _ source: String, language: String?, maxLines: Int, in panel: MobileBoundedCodeBlock.Panel
    ) {
      let values = environment.values ?? EnvironmentValues()
      let font = MessageCodeFont()
      panel.semanticContentAttribute =
        values.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      panel.isUserInteractionEnabled = values.isEnabled
      panel.show(
        MobileBoundedCodeBlock(
          code: source, language: language, maxLines: maxLines,
          wraps: Binding(get: { self.wrapsCode }, set: { self.setCodeWrap($0) }),
          isOpen: values.markdownBlockIsOpen, codeFont: font),
        style: MessageTextStyle(environment: values, code: font))
    }
  }

  /// The selectable text, grid or bounded code shown for one input or result.
  final class MobileToolDetailValue: UIView {
    enum Content: Equatable {
      case text(String)
      case diff(DiffSummary)
      case notice(String, caption: Bool = false)
      case null
      case grid([ToolField])
      case code(String, language: String?, lines: Int)
    }

    private var content: Content?
    private var bodyView: UIView?
    private var styleSerial = -1
    private var measuredWidth: CGFloat?

    func show(_ next: Content, style: TranscriptCollectionTextStyle) {
      guard content != next || styleSerial != style.serial else { return }
      measuredWidth = nil
      styleSerial = style.serial
      switch next {
      case .text(let value):
        showText(value, style: style)
      case .notice, .null:
        showNotice(next, style: style)
      case .diff(let diff):
        guard let values = style.environment.values else { return }
        let panel: MobileToolDiffPanel = use { MobileToolDiffPanel() }
        panel.show(DiffView(diff: diff), in: values)
      case .grid(let fields):
        let grid: MobileToolFieldGrid = use { MobileToolFieldGrid() }
        grid.show(fields, style: style)
      case .code(let source, let language, let lines):
        let panel: MobileBoundedCodeBlock.Panel = use { MobileBoundedCodeBlock.Panel() }
        style.showCode(source, language: language, maxLines: lines, in: panel)
      }
      content = next
    }

    private func showNotice(_ next: Content, style: TranscriptCollectionTextStyle) {
      let label: UILabel = use { UILabel() }
      label.numberOfLines = 0
      label.font = .preferredFont(forTextStyle: .callout, compatibleWith: traits(style))
      label.textColor = .secondaryLabel
      switch next {
      case .notice(let value, let caption):
        if caption { label.font = style.captionFont }
        label.text = value
      default:
        label.font = .monospacedSystemFont(ofSize: label.font.pointSize, weight: .regular)
        label.text = "null"
      }
    }

    private func showText(_ value: String, style: TranscriptCollectionTextStyle) {
      let text: UITextView = use {
        let view = UITextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        return view
      }
      text.font = .preferredFont(forTextStyle: .callout, compatibleWith: traits(style))
      text.textColor = .label
      if text.text != value {
        let selection = text.selectedRange
        text.text = value
        if selection.location != NSNotFound, NSMaxRange(selection) <= value.utf16.count {
          text.selectedRange = selection
        }
      }
    }

    private func use<View: UIView>(_ make: () -> View) -> View {
      if let view = bodyView as? View { return view }
      bodyView?.removeFromSuperview()
      let view = make()
      addSubview(view)
      bodyView = view
      return view
    }

    func place(width: CGFloat) -> CGFloat {
      guard let bodyView else { return 0 }
      let width = max(1, width)
      if measuredWidth == width { return bodyView.frame.height }
      measuredWidth = width
      let height: CGFloat
      if let grid = bodyView as? MobileToolFieldGrid {
        height = grid.place(width: width)
      } else if let diff = bodyView as? MobileToolDiffPanel {
        height = diff.size(fitting: width).height
      } else if let panel = bodyView as? MobileBoundedCodeBlock.Panel {
        height = panel.height(for: width)
      } else {
        height = ceil(
          bodyView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
      }
      bodyView.frame = CGRect(x: 0, y: 0, width: width, height: height)
      return height
    }

    private func traits(_ style: TranscriptCollectionTextStyle) -> UITraitCollection {
      guard let values = style.environment.values else { return traitCollection }
      return UITraitCollection(
        preferredContentSizeCategory: UIContentSizeCategory(values.dynamicTypeSize))
    }
  }

  private final class MobileToolFieldGrid: UIView {
    private final class Row {
      let key = UILabel()
      let value = MobileToolDetailValue()
    }
    private var rows: [String: Row] = [:]
    private var order: [String] = []

    func show(_ fields: [ToolField], style: TranscriptCollectionTextStyle) {
      let next = fields.map(\.key)
      if order != next {
        let keep = Set(next)
        for key in order where !keep.contains(key) {
          if let row = rows.removeValue(forKey: key) {
            row.key.removeFromSuperview()
            row.value.removeFromSuperview()
          }
        }
        order = next
      }
      for field in fields {
        let row: Row
        if let existing = rows[field.key] {
          row = existing
        } else {
          row = Row()
          row.key.text = field.key
          row.key.textColor = .secondaryLabel
          row.key.numberOfLines = 0
          addSubview(row.key)
          addSubview(row.value)
          rows[field.key] = row
        }
        row.key.font = .monospacedSystemFont(ofSize: style.captionFont.pointSize, weight: .regular)
        let content: MobileToolDetailValue.Content
        switch field.value {
        case .scalar(let value): content = .text(value.isEmpty ? "\u{201C}\u{201D}" : value)
        case .empty: content = .null
        case .fields(let children): content = .grid(children)
        case .code(let code): content = .code(code, language: "json", lines: 12)
        }
        row.value.show(content, style: style)
      }
      accessibilityElements = fields.flatMap { field -> [UIView] in
        guard let row = rows[field.key] else { return [] }
        return [row.key, row.value]
      }
    }

    func place(width: CGFloat) -> CGFloat {
      let wide = rows.values.map { $0.key.intrinsicContentSize.width }.max() ?? 0
      let keys = min(ceil(wide), floor(max(1, width - Theme.Spacing.medium) * 0.45))
      let column = max(1, width - keys - Theme.Spacing.medium)
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      var top: CGFloat = 0
      for id in order {
        guard let row = rows[id] else { continue }
        if top > 0 { top += 6 }
        let keyHeight = ceil(
          row.key.sizeThatFits(CGSize(width: keys, height: .greatestFiniteMagnitude)).height)
        let valueHeight = row.value.place(width: column)
        row.key.frame = CGRect(x: rtl ? width - keys : 0, y: top, width: keys, height: keyHeight)
        row.value.frame = CGRect(
          x: rtl ? 0 : keys + Theme.Spacing.medium, y: top, width: column, height: valueHeight)
        top += max(keyHeight, valueHeight)
      }
      return top
    }
  }
#endif
