#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// The expanded body of a tool execution. The field editor and output stay mounted across updates.
  final class MacToolDetails: NSView {
    private let textStyle: TranscriptTableTextStyle
    private var environment: TranscriptTableEnvironment { textStyle.environment }
    private let disclosures: TranscriptDisclosures
    let picker = NSSegmentedControl(
      labels: [String(localized: "Fields"), String(localized: "Raw")], trackingMode: .selectOne,
      target: nil, action: nil)
    private var entry: ToolEntry?
    private var input: [ToolField] = []
    private var result: ToolFieldOutput?
    private var sections: [Section] = []
    private var rawSections: MacToolRawSections?
    private var attachments: TranscriptTableAccessory?
    private var fileCards: (any TranscriptTableAccessorySurface)?
    private var preview: MacToolDiffPanel?
    private var found: (summary: DiffSummary, isInput: Bool)?
    private var isPlacing = false
    private var width: CGFloat = 0
    private var styleSerial = -1
    private var renderedWrap = true
    private(set) var idealHeight: CGFloat = 0
    var sizeChanged: (() -> Void)?

    private final class Section: NSView {
      let key: Key
      let heading = NSTextField(wrappingLabelWithString: "")
      let value = MacToolFieldValue()
      override var isFlipped: Bool { true }

      init(key: Key) {
        self.key = key
        super.init(frame: .zero)
        addSubview(heading)
        addSubview(value)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    }
    private enum Key: Hashable {
      case input, result
    }
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      textStyle = style
      self.disclosures = disclosures
      super.init(frame: .zero)
      picker.controlSize = .small
      picker.target = self
      picker.action = #selector(changePresentation)
      picker.setAccessibilityLabel(String(localized: "Tool call view"))
      addSubview(picker)
      observeWrap()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ next: ToolEntry, diff: (summary: DiffSummary, isInput: Bool)? = nil, width: CGFloat,
      styleSerial: Int
    ) {
      let raw = disclosures.madeChoice("tool-raw-\(next.id)") == true
      if next == entry, self.styleSerial == styleSerial,
        renderedWrap == environment.toolCodeWraps, (picker.selectedSegment == 1) == raw
      {
        guard self.width != width else { return }
        self.width = width
        place()
        return
      }
      self.styleSerial = styleSerial
      if entry?.id != next.id {
        clearSections()
        closeRaw()
        preview?.removeFromSuperview()
        preview = nil
      }
      let hadFields = !input.isEmpty
      if entry?.call != next.call || found?.isInput != diff?.isInput {
        input = diff?.isInput == true ? [] : next.inputFields
      }
      let files = next.attachments
      attachments = files.isEmpty ? nil : .attachments(files)
      found = diff
      if input.isEmpty {
        result = nil
      } else if !hadFields || entry?.result != next.result {
        result = next.outputToCopy.map(ToolFieldOutput.init)
      }
      entry = next
      self.width = width
      render()
    }

    private func observeWrap() {
      environment.onNextCodeWrapChange { [weak self] in
        self?.observeWrap()
        if unsafe self?.superview != nil { self?.refresh() }
      }
    }

    @objc private func changePresentation() {
      guard let entry else { return }
      disclosures.choice("tool-raw-\(entry.id)").isExpanded = picker.selectedSegment == 1
      refresh()
      disclosures.changed()
    }

    private func refresh() {
      let previous = idealHeight
      render()
      if idealHeight != previous { sizeChanged?() }
    }

    private func render() {
      guard let entry else { return }
      let raw = disclosures.madeChoice("tool-raw-\(entry.id)") == true
      let values = environment.values ?? NativeViewContext()
      renderedWrap = environment.toolCodeWraps
      let style = MacToolDetailStyle(values, wrap: environment.toolCodeWrapBinding)
      if let found {
        let panel = preview ?? MacToolDiffPanel()
        if preview == nil {
          preview = panel
          addSubview(panel)
        }
        panel.show(DiffView(diff: found.summary), environment: values)
      } else {
        preview?.removeFromSuperview()
        preview = nil
      }
      picker.isHidden = input.isEmpty
      picker.isEnabled = values.isEnabled
      picker.selectedSegment = raw ? 1 : 0
      if !input.isEmpty, !raw {
        closeRaw()
        showFields(style)
      } else {
        clearSections()
        let body = rawSections ?? MacToolRawSections()
        if rawSections == nil {
          rawSections = body
          addSubview(body)
        }
        body.show(entry, includesInput: found?.isInput != true, style: style)
      }
      place()
    }

    private func clearSections() {
      for section in sections {
        section.removeFromSuperview()
      }
      sections.removeAll()
    }

    private func setSections(_ keys: [Key]) {
      if sections.map(\.key) == keys { return }
      let previous = Dictionary(uniqueKeysWithValues: sections.map { ($0.key, $0) })
      let next = Set(keys)
      for section in sections where !next.contains(section.key) {
        section.removeFromSuperview()
      }
      sections = keys.map { key in
        if let existing = previous[key] { return existing }
        let section = Section(key: key)
        addSubview(section)
        return section
      }
    }

    private func configure(
      _ section: Section, title: String?, value: ToolFieldValue,
      style: MacToolDetailStyle, secondary: Bool = false
    ) {
      section.heading.isHidden = title == nil
      if let title {
        style.label(
          section.heading, title.uppercased(with: style.values.locale),
          font: style.values.font(.caption1, weight: .semibold), secondary: true)
      }
      section.value.show(
        value, style: style, maxLines: 30, language: nil,
        secondary: secondary,
        selectable: !secondary)
    }

    private func showFields(_ style: MacToolDetailStyle) {
      setSections(result == nil ? [.input] : [.input, .result])
      configure(sections[0], title: String(localized: "Input"), value: .fields(input), style: style)
      guard let result else { return }
      let title = String(localized: "Result")
      switch result {
      case .grid(let fields):
        configure(sections[1], title: title, value: .fields(fields), style: style)
      case .text(let text): configure(sections[1], title: title, value: .scalar(text), style: style)
      case .code(let code): configure(sections[1], title: title, value: .code(code), style: style)
      case .empty:
        configure(
          sections[1], title: title, value: .scalar(String(localized: "No output")),
          style: style, secondary: true)
      }
    }

    private func closeRaw() {
      rawSections?.removeFromSuperview()
      rawSections = nil
    }

  }

  extension MacToolDetails {
    private func attachmentCards(width: CGFloat) -> (any TranscriptTableAccessorySurface)? {
      guard let attachments, let entry else {
        fileCards?.removeFromSuperview()
        fileCards = nil
        return nil
      }
      let renderer = TranscriptTableAccessoryRenderer(attachments, style: textStyle, width: width)
      let cards = renderer.surface(keeping: fileCards, in: self, style: textStyle) { [weak self] in
        guard let self else { return }
        let previous = idealHeight
        place()
        if idealHeight != previous { sizeChanged?() }
      }
      fileCards = cards
      cards.show(attachments, rowID: entry.id, width: width)
      return cards
    }

    private var innerWidth: CGFloat { max(0, width - 2 * Theme.Spacing.medium) }

    private func place() {
      guard !isPlacing else { return }
      isPlacing = true
      defer { isPlacing = false }
      let left = Theme.Spacing.medium
      let inner = innerWidth
      let rawHeight = rawSections?.place(width: inner) ?? 0
      var top = Theme.Spacing.tiny
      if let preview {
        let height = preview.height(for: inner)
        preview.frame = CGRect(x: left, y: top, width: inner, height: height)
        top += height
        if !picker.isHidden || rawHeight > 0 { top += Theme.Spacing.medium }
      }
      if !picker.isHidden {
        let natural = picker.intrinsicContentSize
        let controlWidth = min(inner, natural.width)
        picker.frame = CGRect(
          x: environment.values?.layoutDirection == .rightToLeft
            ? left : left + inner - controlWidth,
          y: top, width: controlWidth,
          height: natural.height)
        top = picker.frame.maxY + Theme.Spacing.medium
      }
      for (index, section) in sections.enumerated() {
        if index > 0 { top += Theme.Spacing.small }
        var offset: CGFloat = 0
        if !section.heading.isHidden {
          let height = MacToolDetailStyle.height(section.heading, width: inner)
          section.heading.frame = CGRect(x: 0, y: 0, width: inner, height: height)
          offset = height + Theme.Spacing.small
        }
        let height = section.value.height(at: inner)
        section.value.frame = CGRect(x: 0, y: offset, width: inner, height: height)
        section.frame = CGRect(x: left, y: top, width: inner, height: offset + height)
        top += section.frame.height
      }
      if let rawSections {
        rawSections.frame = CGRect(x: left, y: top, width: inner, height: rawHeight)
        top += rawHeight
      }
      if let cards = attachmentCards(width: inner) {
        if top > Theme.Spacing.tiny { top += Theme.Spacing.medium }
        cards.frame = CGRect(origin: CGPoint(x: left, y: top), size: cards.idealSize)
        top = cards.frame.maxY
      }
      idealHeight = ceil(top + Theme.Spacing.medium)
    }
  }

  // MARK: - MacToolFieldValue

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

  // MARK: - MacToolRawSections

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
