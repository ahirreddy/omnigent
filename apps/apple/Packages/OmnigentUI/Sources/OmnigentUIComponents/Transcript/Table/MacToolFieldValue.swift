import OmnigentPlatform

#if os(macOS)
  import AppKit
  import Observation

  extension TranscriptTableEnvironment {
    var toolCodeWrapBinding: NativeValue<Bool> {
      NativeValue(
        get: { self.toolCodeWraps },
        set: {
          self.toolCodeWraps = $0
          self.saveToolCodeWrap($0)
        })
    }

    func onNextCodeWrapChange(_ action: @escaping @MainActor @Sendable () -> Void) {
      _ = withObservationTracking {
        toolCodeWraps
      } onChange: {
        Task { @MainActor in action() }
      }
    }
  }

  /// The fonts and code controls for the currently expanded tool.
  struct MacToolDetailStyle {
    let values: NativeViewContext
    let wrap: NativeValue<Bool>
    let text: MessageTextStyle

    init(_ values: NativeViewContext, wrap: NativeValue<Bool>) {
      self.values = values
      self.wrap = wrap
      text = MessageTextStyle(environment: values, code: MessageCodeFont())
    }

    func showCode(
      _ code: String, language: String?, maxLines: Int, in panel: MacCodeBlock.Panel
    ) {
      let block = MacCodeBlock(
        code: code, language: language, maxLines: maxLines, wraps: wrap,
        isOpen: values.markdownBlockIsOpen, codeFont: text.code)
      panel.show(block, style: text, isEnabled: values.isEnabled, direction: values.layoutDirection)
    }

    func label(_ label: NSTextField, _ title: String, font: NSFont?, secondary: Bool) {
      if label.stringValue != title { label.stringValue = title }
      label.alignment = values.layoutDirection == .rightToLeft ? .right : .left
      label.font = font ?? values.font(.callout)
      label.textColor = secondary ? .secondaryLabelColor : .labelColor
    }

    static func height(_ label: NSTextField, width: CGFloat) -> CGFloat {
      let bounds = CGRect(x: 0, y: 0, width: max(1, width), height: CGFloat.greatestFiniteMagnitude)
      return ceil(
        label.cell?.cellSize(forBounds: bounds).height ?? label.intrinsicContentSize.height)
    }
  }

  /// An individual value keeps its native text selection when another field changes.
  final class MacToolFieldValue: NSView {
    private var content: NSView?

    private func use<View: NSView>(_ type: View.Type, make: () -> View) -> View {
      if let view = content as? View { return view }
      content?.removeFromSuperview()
      let view = make()
      addSubview(view)
      content = view
      return view
    }

    func show(
      _ value: ToolFieldValue, style: MacToolDetailStyle, maxLines: Int = 12,
      language: String? = "json", font: NSFont? = nil, secondary: Bool = false,
      selectable: Bool = true
    ) {
      switch value {
      case .empty, .scalar:
        let field = use(NSTextField.self) { NSTextField(wrappingLabelWithString: "") }
        field.lineBreakMode = .byWordWrapping
        field.isSelectable = selectable && value != .empty
        let title = value.text.isEmpty ? "“”" : value.text
        style.label(
          field, title,
          font: value == .empty
            ? .monospacedSystemFont(ofSize: style.values.font(.callout).pointSize, weight: .regular)
            : font,
          secondary: secondary || value == .empty)
      case .fields(let fields):
        use(MacToolFieldGrid.self) { MacToolFieldGrid() }.show(fields, style: style)
      case .code(let code):
        let panel = use(MacCodeBlock.Panel.self) { MacCodeBlock.Panel() }
        style.showCode(code, language: language, maxLines: maxLines, in: panel)
      }
    }

    func height(at width: CGFloat) -> CGFloat {
      switch content {
      case let field as NSTextField: MacToolDetailStyle.height(field, width: width)
      case let grid as MacToolFieldGrid: grid.place(width: width)
      case let code as MacCodeBlock.Panel: code.height(for: width)
      default: 0
      }
    }

    override func layout() {
      super.layout()
      if let content, content.frame != bounds { content.frame = bounds }
    }
  }

  /// A two-column native grid. Each nested object measures its own key column.
  private final class MacToolFieldGrid: NSView {
    private struct Row {
      let name = NSTextField(wrappingLabelWithString: "")
      let value = MacToolFieldValue()
    }
    private var rows: [String: Row] = [:]
    private var keys: [String] = []
    private var rightToLeft = false
    override var isFlipped: Bool { true }

    func show(_ fields: [ToolField], style: MacToolDetailStyle) {
      rightToLeft = style.values.layoutDirection == .rightToLeft
      let next = fields.map(\.key)
      if keys != next {
        let retained = Set(next)
        for key in keys where !retained.contains(key) {
          let row = rows.removeValue(forKey: key)
          row?.name.removeFromSuperview()
          row?.value.removeFromSuperview()
        }
        keys = next
      }
      for field in fields {
        let row: Row
        if let existing = rows[field.key] {
          row = existing
        } else {
          row = Row()
          rows[field.key] = row
          addSubview(row.name)
          addSubview(row.value)
        }
        style.label(
          row.name, field.key,
          font: .monospacedSystemFont(
            ofSize: style.values.font(.caption1).pointSize, weight: .regular), secondary: true)
        row.value.show(field.value, style: style)
      }
    }

    func place(width: CGFloat) -> CGFloat {
      let gap = Theme.Spacing.medium
      let widest = rows.values.map { $0.name.intrinsicContentSize.width }.max() ?? 0
      let keyWidth = min(ceil(widest), max(0, (width - gap) / 2))
      let valueWidth = max(0, width - keyWidth - gap)
      var top: CGFloat = 0
      for key in keys {
        guard let row = rows[key] else { continue }
        if top > 0 { top += 6 }
        let labelHeight = MacToolDetailStyle.height(row.name, width: keyWidth)
        let valueHeight = row.value.height(at: valueWidth)
        row.name.frame = CGRect(
          x: rightToLeft ? width - keyWidth : 0, y: top, width: keyWidth, height: labelHeight)
        row.value.frame = CGRect(
          x: rightToLeft ? 0 : keyWidth + gap, y: top, width: valueWidth, height: valueHeight)
        top += max(labelHeight, valueHeight)
      }
      return top
    }
  }
#endif
