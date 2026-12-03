#if os(macOS)
  import AppKit
  import Observation
  import SwiftUI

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
      _ = withObservationTracking {
        environment.toolCodeWraps
      } onChange: { [weak self] in
        Task { @MainActor [weak self] in
          self?.observeWrap()
          if unsafe self?.superview != nil { self?.refresh() }
        }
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
      let values = environment.values ?? EnvironmentValues()
      let wrap = Binding(
        get: { [environment] in environment.toolCodeWraps },
        set: { [environment] value in
          environment.toolCodeWraps = value
          environment.saveToolCodeWrap(value)
        })
      renderedWrap = wrap.wrappedValue
      let style = MacToolDetailStyle(values, wrap: wrap)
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
          font: .caption.weight(.semibold), secondary: true)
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
      let cards: any TranscriptTableAccessorySurface
      if let existing = fileCards, renderer.accepts(existing) {
        cards = existing
      } else {
        fileCards?.removeFromSuperview()
        cards = renderer.make(style: textStyle)
        fileCards = cards
        addSubview(cards)
        cards.sizeChanged = { [weak self] in
          guard let self else { return }
          let previous = idealHeight
          place()
          if idealHeight != previous { sizeChanged?() }
        }
      }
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
#endif
