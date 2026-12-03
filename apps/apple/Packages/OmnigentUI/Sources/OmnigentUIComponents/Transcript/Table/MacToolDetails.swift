#if os(macOS)
  import AppKit
  import Observation
  import SwiftUI

  /// The expanded body of a tool execution. The field editor and output stay mounted across updates.
  final class MacToolDetails: NSView {
    private let environment: TranscriptTableEnvironment
    private let disclosures: TranscriptDisclosures
    let picker = NSSegmentedControl(
      labels: [String(localized: "Fields"), String(localized: "Raw")], trackingMode: .selectOne,
      target: nil, action: nil)
    private var entry: ToolEntry?
    private var input: [ToolField] = []
    private var result: ToolFieldOutput?
    private var sections: [Section] = []
    private var rich: TranscriptTablePieceView<MacToolRawBody>?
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
      case input, result, missing
      case raw(String, String)
    }
    override var isFlipped: Bool { true }

    init(environment: TranscriptTableEnvironment, disclosures: TranscriptDisclosures) {
      self.environment = environment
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

    func show(_ next: ToolEntry, width: CGFloat, styleSerial: Int) {
      let raw = disclosures.madeChoice("tool-raw-\(next.id)") == true
      if next == entry, self.styleSerial == styleSerial,
        renderedWrap == environment.toolCodeWraps, (picker.selectedSegment == 1) == raw
      {
        guard self.width != width else { return }
        self.width = width
        if rich != nil { showRich(next) }
        place()
        return
      }
      self.styleSerial = styleSerial
      if entry?.id != next.id {
        clearSections()
        closeRich()
      }
      if entry?.call != next.call { input = next.inputFields }
      if entry?.result != next.result { result = next.outputToCopy.map(ToolFieldOutput.init) }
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
      picker.isHidden = input.isEmpty
      picker.isEnabled = values.isEnabled
      picker.selectedSegment = raw ? 1 : 0
      if !input.isEmpty, !raw {
        closeRich()
        showFields(style)
      } else {
        showRaw(entry, style: style)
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
        font: section.key == .missing ? .caption : .callout, secondary: secondary,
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

    private func showRaw(_ entry: ToolEntry, style: MacToolDetailStyle) {
      let groups = [
        (entry.call?.id ?? entry.id, entry.rawInputSections),
        (entry.result?.id ?? entry.id, entry.rawResultSections),
      ]
      let items = groups.flatMap { id, parts in parts.map { (Key.raw(id, $0.id), $0) } }
      let keys = items.map(\.0)
      // Prose has a copy control and diffs have a dedicated viewer in the shared section renderer.
      guard groups.allSatisfy({ $0.1.count <= DetailSectionsView.defaultLimit }),
        Set(keys).count == keys.count,
        items.allSatisfy({ $0.1.isCode && DiffSummary.parse($0.1.text) == nil })
      else {
        clearSections()
        showRich(entry)
        return
      }
      closeRich()
      let missing = entry.result?.activity == nil && entry.call != nil && !entry.isRunning
      setSections(keys + (missing ? [.missing] : []))
      for (section, item) in zip(sections, items) {
        configure(section, title: item.1.title, value: .code(item.1.text), style: style)
        if case .raw(let row, let part) = section.key {
          section.setAccessibilityIdentifier("activity-detail-\(row)-\(part)")
        }
      }
      if missing, let last = sections.last {
        configure(
          last, title: nil, value: .scalar(String(localized: "No output recorded.")),
          style: style, secondary: true)
      }
    }

    private func closeRich() {
      rich?.sizeChanged = nil
      rich?.removeFromSuperview()
      rich = nil
    }

    private func showRich(_ entry: ToolEntry) {
      let body = MacToolRawBody(entry: entry, environment: environment, width: innerWidth)
      let view = rich ?? TranscriptTablePieceView(rootView: body)
      if rich == nil {
        view.configure()
        rich = view
        addSubview(view)
        view.sizeChanged = { [weak self] in
          guard let self else { return }
          let previous = idealHeight
          place()
          if previous != idealHeight { sizeChanged?() }
        }
      }
      view.present(body)
    }

  }

  extension MacToolDetails {
    private var innerWidth: CGFloat { max(0, width - 2 * Theme.Spacing.medium) }

    private func place() {
      let left = Theme.Spacing.medium
      let inner = innerWidth
      var top = Theme.Spacing.tiny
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
        let fields = section.key == .input || section.key == .result
        if index > 0 { top += fields ? Theme.Spacing.small : Theme.Spacing.medium }
        var offset: CGFloat = 0
        if !section.heading.isHidden {
          let height = MacToolDetailStyle.height(section.heading, width: inner)
          section.heading.frame = CGRect(x: 0, y: 0, width: inner, height: height)
          offset = height + (fields ? Theme.Spacing.small : Theme.Spacing.extraSmall)
        }
        let height = section.value.height(at: inner)
        section.value.frame = CGRect(x: 0, y: offset, width: inner, height: height)
        section.frame = CGRect(x: left, y: top, width: inner, height: offset + height)
        top += section.frame.height
      }
      if let rich {
        rich.frame = CGRect(x: left, y: top, width: inner, height: rich.idealHeight)
        top += rich.frame.height
      }
      idealHeight = ceil(top + Theme.Spacing.medium)
    }
  }
  private struct MacToolRawBody: View {
    let entry: ToolEntry
    let environment: TranscriptTableEnvironment
    let width: CGFloat
    var body: some View {
      VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
        ToolRawSections(entry: entry, showsInput: true)
      }
      .frame(width: width, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .transformEnvironment(\.self) { own in
        if let values = environment.values { own = values }
      }
    }
  }

#endif
