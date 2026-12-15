#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// The expanded Fields and Raw pages of ordinary calls in the connected transcript.
  final class MobileToolDetails: UIView {
    private enum Key: Hashable {
      case patch, input, result
      case raw(result: Bool, id: MobileToolDetailSection.ID)
      case missing
    }
    private let picker = UISegmentedControl(items: [
      String(localized: "Fields"), String(localized: "Raw"),
    ])
    private var sections: [Key: MobileToolDetailSection] = [:]
    private var order: [Key] = []
    private enum Page { case fields, raw }
    private var pageKeys: [Page: [Key]] = [:]
    private var entry: ToolEntry?
    private var found: (summary: DiffSummary, isInput: Bool)?
    private var fields: [ToolField] = []
    private var files: [Attachment] = []
    private var fileCards: TranscriptCollectionFileCards?
    private var output: ToolFieldOutput?
    private let style: TranscriptCollectionTextStyle
    private let disclosures: TranscriptDisclosures
    private var styleSerial = -1
    private var lastWidth: CGFloat = 0
    var sizeChanged: (() -> Void)?
    private(set) var idealHeight: CGFloat = 0

    init(style: TranscriptCollectionTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      self.disclosures = disclosures
      super.init(frame: .zero)
      picker.accessibilityLabel = String(localized: "Tool call view")
      picker.addTarget(self, action: #selector(choosePage), for: .valueChanged)
      addSubview(picker)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: ToolEntry, diff: (summary: DiffSummary, isInput: Bool)?, width: CGFloat) {
      let raw = disclosures.madeChoice("tool-raw-\(next.id)") == true
      if entry == next, styleSerial == style.serial, (picker.selectedSegmentIndex == 1) == raw {
        if lastWidth != width { place(width: width) }
        return
      }
      if entry?.id != next.id {
        for section in sections.values { section.removeFromSuperview() }
        sections.removeAll()
        order.removeAll()
        pageKeys.removeAll()
      }
      let hadFields = !fields.isEmpty
      if entry?.call != next.call || found?.isInput != diff?.isInput {
        fields = diff?.isInput == true ? [] : next.inputFields
      }
      found = diff
      if fields.isEmpty {
        output = nil
      } else if !hadFields || entry?.result != next.result {
        output = next.outputToCopy.map(ToolFieldOutput.init)
      }
      if entry != next { updateFiles(next.attachments) }
      entry = next
      styleSerial = style.serial
      semanticContentAttribute =
        style.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      picker.selectedSegmentIndex = raw ? 1 : 0
      render(next, raw: raw)
      place(width: width)
    }

    @objc private func choosePage() {
      guard let entry else { return }
      let raw = picker.selectedSegmentIndex == 1
      disclosures.choice("tool-raw-\(entry.id)").isExpanded = raw
      disclosures.changed()
      render(entry, raw: raw)
      place(width: lastWidth)
      sizeChanged?()
    }

    private func render(_ entry: ToolEntry, raw: Bool) {
      picker.isHidden = fields.isEmpty
      let oldOrder = order
      let page: Page = fields.isEmpty || raw ? .raw : .fields
      order.removeAll(keepingCapacity: true)
      if let found { add(.patch, nil, .diff(found.summary)) }
      if page == .raw { renderRaw(entry) } else { renderFields() }
      let visible = Set(order)
      for key in oldOrder where !visible.contains(key) { sections[key]?.removeFromSuperview() }
      for key in pageKeys[page] ?? [] where !visible.contains(key) {
        sections.removeValue(forKey: key)
      }
      pageKeys[page] = order
      accessibilityElements =
        (picker.isHidden ? [] : [picker as UIView]) + order.compactMap { sections[$0] }
        + [fileCards].compactMap { $0 }
    }

    private func add(
      _ key: Key, _ title: String?, _ value: MobileToolDetailValue.Content
    ) {
      section(for: key).show(title: title, value: value, copy: nil, id: nil, style: style)
    }

    private func section(for key: Key) -> MobileToolDetailSection {
      let section: MobileToolDetailSection
      if let existing = sections[key] {
        section = existing
      } else {
        section = MobileToolDetailSection()
        sections[key] = section
      }
      if section.superview == nil { addSubview(section) }
      order.append(key)
      return section
    }

    private func renderFields() {
      add(.input, String(localized: "Input"), .grid(fields))
      if let output {
        let content: MobileToolDetailValue.Content
        switch output {
        case .grid(let fields): content = .grid(fields)
        case .empty: content = .notice(String(localized: "No output"))
        case .text(let text): content = .text(text)
        case .code(let text): content = .code(text, language: nil, lines: 30)
        }
        add(.result, String(localized: "Result"), content)
      }
    }

    private func renderRaw(_ entry: ToolEntry) {
      if found?.isInput != true, let call = entry.call, call.activity != nil {
        append(entry.rawInputSections, row: call.id, isResult: false)
      }
      if let result = entry.result, result.activity != nil {
        append(entry.rawResultSections, row: result.id, isResult: true)
      } else if entry.call != nil, !entry.isRunning {
        add(.missing, nil, .notice(String(localized: "No output recorded."), caption: true))
      }
    }

    private func append(_ parts: [DetailSection], row: String, isResult: Bool) {
      MobileToolDetailSection.Item.forEach(parts, row: row) { id, item in
        section(for: .raw(result: isResult, id: id)).show(item, style: style)
      }
    }

    private func place(width: CGFloat) {
      lastWidth = width
      let inset = Theme.Spacing.medium
      let content = max(1, width - 2 * inset)
      var top = Theme.Spacing.tiny
      if !picker.isHidden {
        let size = picker.sizeThatFits(CGSize(width: content, height: .greatestFiniteMagnitude))
        let pickerWidth = min(content, ceil(size.width))
        picker.frame = CGRect(
          x: style.layoutDirection == .rightToLeft ? inset : width - inset - pickerWidth,
          y: top, width: pickerWidth, height: ceil(size.height))
        top += picker.frame.height + Theme.Spacing.medium
      }
      for (index, key) in order.enumerated() {
        guard let section = sections[key] else { continue }
        if index > 0 {
          top +=
            picker.selectedSegmentIndex == 1 || fields.isEmpty
            ? Theme.Spacing.medium : Theme.Spacing.small
        }
        let height = section.place(width: content)
        section.frame = CGRect(x: inset, y: top, width: content, height: height)
        top += height
      }
      if fileCards != nil {
        if !order.isEmpty || !picker.isHidden { top += Theme.Spacing.medium }
        top += placeFiles(width: content, inset: inset, top: top)
      }
      idealHeight = ceil(top + inset)
    }
  }

  extension MobileToolDetails: UIContextMenuInteractionDelegate {
    private func updateFiles(_ next: [Attachment]) {
      guard files != next else { return }
      files = next
      if files.isEmpty {
        fileCards?.retire()
        fileCards?.removeFromSuperview()
        fileCards = nil
      } else if fileCards == nil {
        let cards = TranscriptCollectionFileCards()
        cards.sizeChanged = { [weak self] in
          guard let self else { return }
          place(width: lastWidth)
          sizeChanged?()
        }
        cards.addInteraction(UIContextMenuInteraction(delegate: self))
        addSubview(cards)
        fileCards = cards
      }
    }

    private func placeFiles(width: CGFloat, inset: CGFloat, top: CGFloat) -> CGFloat {
      guard let fileCards else { return 0 }
      let size = fileCards.show(files, width: width, style: style)
      let left = style.layoutDirection == .rightToLeft ? inset + width - size.width : inset
      fileCards.frame = CGRect(origin: CGPoint(x: left, y: top), size: size)
      return size.height
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let fileCards, interaction.view === fileCards, let menu = fileCards.menu(at: location)
      else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }
  }

  /// One raw tool or inspector detail with a selectable value and a heading.
  final class MobileToolDetailSection: UIView {
    nonisolated enum ID: Hashable {
      case part(String, occurrence: Int)
      case remainder
    }

    enum Item: Equatable {
      case detail(row: String, part: DetailSection)
      case remainder(Int)

      static func forEach(_ parts: [DetailSection], row: String, visit: (ID, Self) -> Void) {
        var counts: [String: Int] = [:]
        for part in parts.prefix(DetailSectionsView.defaultLimit) {
          let index = counts[part.id, default: 0]
          counts[part.id] = index + 1
          visit(.part(part.id, occurrence: index), .detail(row: row, part: part))
        }
        let more = parts.count - DetailSectionsView.defaultLimit
        if more > 0 { visit(.remainder, .remainder(more)) }
      }
    }

    private let titleLabel = UILabel()
    private let value = MobileToolDetailValue()
    private var copyButton: MobileToolCopyButton?
    private var copyText: String?

    override init(frame: CGRect) {
      super.init(frame: frame)
      titleLabel.textColor = .secondaryLabel
      titleLabel.numberOfLines = 0
      addSubview(titleLabel)
      addSubview(value)
      accessibilityContainerType = .semanticGroup
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ item: Item, style: TranscriptCollectionTextStyle) {
      switch item {
      case .detail(let row, let part):
        let content: MobileToolDetailValue.Content
        if !part.isCode {
          content = .text(part.text)
        } else if let diff = DiffSummary.parse(part.text) {
          content = .diff(diff)
        } else {
          content = .code(part.text, language: nil, lines: 30)
        }
        show(
          title: part.title, value: content, copy: part.isCode ? nil : part.text,
          id: "activity-detail-\(row)-\(part.id)", style: style)
      case .remainder(let more):
        let notice = String(localized: "\(more) more sections are available in the web app.")
        show(title: nil, value: .notice(notice, caption: true), copy: nil, id: nil, style: style)
      }
    }

    fileprivate func show(
      title: String?, value content: MobileToolDetailValue.Content, copy: String?, id: String?,
      style: TranscriptCollectionTextStyle
    ) {
      titleLabel.text = title?.uppercased(with: style.locale)
      titleLabel.isHidden = title == nil
      titleLabel.font = .systemFont(ofSize: style.captionFont.pointSize, weight: .semibold)
      accessibilityIdentifier = id
      if let copy, let title {
        let button = copyButton ?? MobileToolCopyButton(type: .system)
        if copyButton == nil {
          addSubview(button)
          copyButton = button
        }
        button.show(label: String(localized: "Copy \(title)"), sourceChanged: copyText != copy) {
          copy
        }
        copyText = copy
      } else {
        copyButton?.removeFromSuperview()
        copyButton = nil
        copyText = nil
      }
      value.show(content, style: style)
      accessibilityElements = [titleLabel.isHidden ? nil : titleLabel, copyButton, value].compactMap
      { $0 }
    }

    func place(width: CGFloat) -> CGFloat {
      let button = copyButton == nil ? 0 : Theme.Control.target
      let labelWidth = max(1, width - button)
      let labelHeight =
        titleLabel.isHidden
        ? 0
        : ceil(
          titleLabel.sizeThatFits(CGSize(width: labelWidth, height: .greatestFiniteMagnitude))
            .height)
      let heading = max(button, labelHeight)
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      titleLabel.frame = CGRect(
        x: rtl ? button : 0, y: (heading - labelHeight) / 2, width: labelWidth, height: labelHeight)
      copyButton?.frame = CGRect(x: rtl ? 0 : width - button, y: 0, width: button, height: button)
      let top = heading > 0 ? heading + Theme.Spacing.extraSmall : 0
      let height = value.place(width: width)
      value.frame = CGRect(x: 0, y: top, width: width, height: height)
      return top + height
    }
  }
#endif
