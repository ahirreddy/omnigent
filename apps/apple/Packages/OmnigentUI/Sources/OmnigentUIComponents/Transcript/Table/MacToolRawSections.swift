import OmnigentPlatform

#if os(macOS)
  import AppKit

  /// Raw call and result sections keep their own selectable views as streamed sections change.
  final class MacToolRawSections: NSView {
    private enum Key: Hashable {
      case part(result: Bool, id: String, occurrence: Int)
      case remainder(result: Bool)
      case missing
    }
    private var sections: [Key: RawSection] = [:]
    private var order: [Key] = []
    override var isFlipped: Bool { true }

    func show(_ entry: ToolEntry, includesInput: Bool, style: MacToolDetailStyle) {
      let input = includesInput ? entry.call.map { ($0.id, entry.rawInputSections) } : nil
      let result = entry.result.flatMap { row in
        row.activity == nil ? nil : (row.id, entry.rawResultSections)
      }
      show(
        input: input, result: result, missing: entry.call != nil && !entry.isRunning, style: style)
    }

    func show(_ parts: [DetailSection], row: String, style: MacToolDetailStyle) {
      show(input: (row, parts), result: nil, missing: false, style: style)
    }

    private func show(
      input: (row: String, parts: [DetailSection])?,
      result: (row: String, parts: [DetailSection])?, missing: Bool, style: MacToolDetailStyle
    ) {
      var next: [Key] = []
      func section(_ key: Key) -> RawSection {
        next.append(key)
        if let view = sections[key] { return view }
        let view = RawSection()
        sections[key] = view
        addSubview(view)
        return view
      }
      func append(_ parts: [DetailSection], row: String, result: Bool) {
        var counts: [String: Int] = [:]
        for part in parts.prefix(DetailSectionsView.defaultLimit) {
          let index = counts[part.id, default: 0]
          counts[part.id] = index + 1
          let view = section(.part(result: result, id: part.id, occurrence: index))
          view.show(part, row: row, style: style)
        }
        let more = parts.count - DetailSectionsView.defaultLimit
        if more > 0 {
          section(.remainder(result: result)).notice(
            String(localized: "\(more) more sections are available in the web app."), style: style)
        }
      }
      if let input { append(input.parts, row: input.row, result: false) }
      if let result {
        append(result.parts, row: result.row, result: true)
      } else if missing {
        section(.missing).notice(String(localized: "No output recorded."), style: style)
      }
      let retained = Set(next)
      for key in order where !retained.contains(key) {
        sections.removeValue(forKey: key)?.removeFromSuperview()
      }
      order = next
    }

    func place(width: CGFloat) -> CGFloat {
      var top: CGFloat = 0
      for key in order {
        guard let view = sections[key] else { continue }
        if top > 0 { top += Theme.Spacing.medium }
        let height = view.place(width: width)
        view.frame = CGRect(x: 0, y: top, width: width, height: height)
        top += height
      }
      return top
    }
  }

  private final class RawSection: NSView {
    private let heading = NSTextField(wrappingLabelWithString: "")
    private var copySection: MacToolCopyButton?
    private var bodyView: NSView?
    private var content: DetailSection?
    private var diff: DiffSummary?
    private var rightToLeft = false
    override var isFlipped: Bool { true }

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(heading)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func use<View: NSView>(_ make: () -> View) -> View {
      if let existing = bodyView as? View { return existing }
      bodyView?.removeFromSuperview()
      let view = make()
      addSubview(view)
      bodyView = view
      return view
    }

    func show(_ part: DetailSection, row: String, style: MacToolDetailStyle) {
      rightToLeft = style.values.layoutDirection == .rightToLeft
      if content?.text != part.text || content?.isCode != part.isCode {
        diff = part.isCode ? DiffSummary.parse(part.text) : nil
      }
      content = part
      heading.isHidden = false
      style.label(
        heading, part.title.uppercased(with: style.values.locale),
        font: style.values.font(.caption1, weight: .semibold),
        secondary: true)
      setAccessibilityIdentifier("activity-detail-\(row)-\(part.id)")
      if !part.isCode {
        let copy = copySection ?? MacToolCopyButton()
        if copySection == nil {
          copySection = copy
          addSubview(copy)
        }
        copy.show(label: String(localized: "Copy \(part.title)"), enabled: style.values.isEnabled) {
          part.text
        }
        showText(part.text, style: style, notice: false)
      } else if let diff {
        removeCopy()
        use { MacToolDiffPanel() }.show(DiffView(diff: diff), environment: style.values)
      } else {
        removeCopy()
        use { MacToolFieldValue() }.show(
          .code(part.text), style: style, maxLines: 30, language: nil)
      }
    }

    func notice(_ message: String, style: MacToolDetailStyle) {
      heading.isHidden = true
      showText(message, style: style, notice: true)
    }

    private func showText(_ text: String, style: MacToolDetailStyle, notice: Bool) {
      let field = use { NSTextField(wrappingLabelWithString: "") }
      field.isSelectable = !notice
      style.label(
        field, text, font: style.values.font(notice ? .caption1 : .callout), secondary: notice)
    }

    private func removeCopy() {
      copySection?.removeFromSuperview()
      copySection = nil
    }

    func place(width: CGFloat) -> CGFloat {
      var top: CGFloat = 0
      if !heading.isHidden {
        let buttonWidth = copySection == nil ? 0 : min(width, Theme.Control.target)
        let labelWidth = max(
          0, width - buttonWidth - (copySection == nil ? 0 : Theme.Spacing.small))
        let labelHeight = MacToolDetailStyle.height(heading, width: labelWidth)
        let header = max(labelHeight, buttonWidth)
        heading.frame = CGRect(
          x: rightToLeft ? width - labelWidth : 0, y: (header - labelHeight) / 2, width: labelWidth,
          height: labelHeight)
        copySection?.frame = CGRect(
          x: rightToLeft ? 0 : width - buttonWidth, y: (header - buttonWidth) / 2,
          width: buttonWidth, height: buttonWidth)
        top = header + Theme.Spacing.extraSmall
      }
      let height: CGFloat =
        switch bodyView {
        case let panel as MacToolDiffPanel: panel.height(for: width)
        case let value as MacToolFieldValue: value.height(at: width)
        case let field as NSTextField: MacToolDetailStyle.height(field, width: width)
        default: 0
        }
      bodyView?.frame = CGRect(x: 0, y: top, width: width, height: height)
      return top + height
    }
  }
#endif
