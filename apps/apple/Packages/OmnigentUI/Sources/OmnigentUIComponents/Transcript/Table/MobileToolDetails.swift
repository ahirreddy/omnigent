#if os(iOS)
  import OmnigentPlatform
  import SwiftUI
  import UIKit

  /// The expanded Fields and Raw pages of ordinary calls in the connected transcript.
  final class MobileToolDetails: UIView {
    private enum Key: Hashable {
      case input, result
      case part(result: Bool, id: String, occurrence: Int)
      case remainder(result: Bool)
      case missing
    }
    private let picker = UISegmentedControl(items: [
      String(localized: "Fields"), String(localized: "Raw"),
    ])
    private var sections: [Key: Section] = [:]
    private var order: [Key] = []
    private enum Page { case fields, raw }
    private var pageKeys: [Page: [Key]] = [:]
    private var entry: ToolEntry?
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

    static func supports(_ entry: ToolEntry) -> Bool {
      guard !entry.attachments.contains(where: { $0.previewableImage != nil }) else { return false }
      return ![entry.rawInputSections, entry.rawResultSections].contains { parts in
        parts.prefix(DetailSectionsView.defaultLimit).contains {
          $0.isCode && DiffSummary.parse($0.text) != nil
        }
      }
    }

    func show(_ next: ToolEntry, width: CGFloat) {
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
      if entry?.call != next.call { fields = next.inputFields }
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
      _ key: Key, _ title: String?, _ value: MobileToolDetailValue.Content, copy: String? = nil,
      id: String? = nil
    ) {
      let section: Section
      if let existing = sections[key] {
        section = existing
      } else {
        section = Section()
        sections[key] = section
      }
      if section.superview == nil { addSubview(section) }
      order.append(key)
      section.show(title: title, value: value, copy: copy, id: id, style: style)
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
      if let call = entry.call, call.activity != nil {
        append(entry.rawInputSections, row: call.id, isResult: false)
      }
      if let result = entry.result, result.activity != nil {
        append(entry.rawResultSections, row: result.id, isResult: true)
      } else if entry.call != nil, !entry.isRunning {
        add(.missing, nil, .notice(String(localized: "No output recorded."), caption: true))
      }
    }

    private func append(_ parts: [DetailSection], row: String, isResult: Bool) {
      var counts: [String: Int] = [:]
      for part in parts.prefix(DetailSectionsView.defaultLimit) {
        let index = counts[part.id, default: 0]
        counts[part.id] = index + 1
        let content: MobileToolDetailValue.Content =
          part.isCode
          ? .code(part.text, language: nil, lines: 30) : .text(part.text)
        add(
          .part(result: isResult, id: part.id, occurrence: index), part.title, content,
          copy: part.isCode ? nil : part.text, id: "activity-detail-\(row)-\(part.id)")
      }
      let more = parts.count - DetailSectionsView.defaultLimit
      if more > 0 {
        add(
          .remainder(result: isResult), nil,
          .notice(
            String(localized: "\(more) more sections are available in the web app."),
            caption: true))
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

  private final class Section: UIView {
    private let titleLabel = UILabel()
    private let value = MobileToolDetailValue()
    private var copyButton: UIButton?
    private var copyText: String?
    private var copyLabel = ""
    private var confirmation: Task<Void, Never>?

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

    func show(
      title: String?, value content: MobileToolDetailValue.Content, copy: String?, id: String?,
      style: TranscriptCollectionTextStyle
    ) {
      titleLabel.text = title?.uppercased(with: style.locale)
      titleLabel.isHidden = title == nil
      titleLabel.font = .systemFont(ofSize: style.captionFont.pointSize, weight: .semibold)
      accessibilityIdentifier = id
      if let copy, let title {
        if copyButton == nil {
          let button = TouchPrimaryActionButton(type: .system)
          button.addTarget(self, action: #selector(copyValue), for: .primaryActionTriggered)
          addSubview(button)
          copyButton = button
        }
        let label = String(localized: "Copy \(title)")
        if copyText != copy || copyLabel != label {
          copyText = copy
          copyLabel = label
          confirmation?.cancel()
          showCopied(false)
        }
      } else {
        confirmation?.cancel()
        copyButton?.removeFromSuperview()
        copyButton = nil
        copyText = nil
      }
      value.show(content, style: style)
      accessibilityElements = [titleLabel.isHidden ? nil : titleLabel, copyButton, value].compactMap
      { $0 }
    }

    @objc private func copyValue() {
      guard let copyText else { return }
      Pasteboard.copy(copyText)
      showCopied(true)
      confirmation?.cancel()
      confirmation = Task { [weak self] in
        do { try await Task.sleep(for: Theme.Timing.pause(.seconds(1.5))) } catch { return }
        self?.showCopied(false)
      }
    }
    private func showCopied(_ copied: Bool) {
      copyButton?.accessibilityLabel = copied ? String(localized: "Copied") : copyLabel
      copyButton?.setImage(UIImage(systemName: copied ? "checkmark" : "doc.on.doc"), for: .normal)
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
