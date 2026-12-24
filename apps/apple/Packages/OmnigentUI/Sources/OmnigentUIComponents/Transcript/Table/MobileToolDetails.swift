#if os(iOS)
  import OmnigentCoreFFI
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

  // MARK: - MobileToolDetailValue

  extension TranscriptCollectionTextStyle {
    func showCode(
      _ source: String, language: String?, maxLines: Int, in panel: MobileBoundedCodeBlock.Panel
    ) {
      let values = environment.values ?? NativeViewContext()
      let font = MessageCodeFont()
      panel.semanticContentAttribute =
        values.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      panel.isUserInteractionEnabled = values.isEnabled
      panel.show(
        MobileBoundedCodeBlock(
          code: source, language: language, maxLines: maxLines,
          wraps: NativeValue(get: { self.wrapsCode }, set: { self.setCodeWrap($0) }),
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
        preferredContentSizeCategory: values.dynamicTypeSize.category)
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

  // MARK: - MobileReasoningFold

  /// A thought inside an open Worked fold. Rich blocks keep their Markdown controls.
  final class MobileReasoningFold: UIView {
    private let style: TranscriptCollectionTextStyle
    private let showsLeadingRule: Bool
    private var leadingInset: CGFloat {
      showsLeadingRule ? min(currentWidth, Theme.Spacing.medium) : 0
    }
    private var state: TranscriptReasoningState
    private let rule = UIView()
    private let icon = UIImageView(image: UIImage(systemName: "brain"))
    private let title = UILabel()
    private let chevron = UIImageView()
    private let live = LoopingLayerHost()
    let toggle = TouchPrimaryActionButton(type: .custom)
    private let detail = TranscriptCollectionHostedContent()
    private let prose: TranscriptSecondaryProse
    private var row: Row? { state.row }
    private var detailSource: String?
    private var detailWidth: CGFloat?
    private var detailStreaming = false
    private var currentWidth: CGFloat = 0
    private var rtl = false
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?

    init(
      style: TranscriptCollectionTextStyle, disclosures: TranscriptDisclosures,
      showsLeadingRule: Bool = true
    ) {
      self.showsLeadingRule = showsLeadingRule
      self.style = style
      prose = TranscriptSecondaryProse(style: style)
      state = TranscriptReasoningState(disclosures: disclosures)
      super.init(frame: .zero)
      for view in [rule, icon, title, chevron, toggle] { addSubview(view) }
      for view in [rule, icon, title, chevron, live] { view.isAccessibilityElement = false }
      rule.isHidden = !showsLeadingRule
      rule.backgroundColor = .separator
      icon.tintColor = .secondaryLabel
      chevron.tintColor = .tertiaryLabel
      title.textColor = .secondaryLabel
      title.lineBreakMode = .byTruncatingTail
      toggle.isPointerInteractionEnabled = true
      toggle.addTarget(self, action: #selector(disclose), for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: Row, width: CGFloat, rightToLeft: Bool) {
      state.show(next)
      currentWidth = width
      rtl = rightToLeft
      render()
    }

    @objc private func disclose() {
      guard toggle.isEnabled else { return }
      state.toggle()
      render()
      changed?()
    }

    private func render() {
      guard let row, let activity = row.activity else { return }
      let values = style.environment.values ?? NativeViewContext()
      let source = ReasoningText.text(activity)
      let enabled = row.isStreaming || source != nil
      let open = enabled && state.isExpanded
      let font = configureHeader(
        row, activity: activity, values: values, enabled: enabled, open: open)
      let headerHeight = layoutHeader(font: font, streaming: row.isStreaming, enabled: enabled)
      let inset = Theme.Spacing.small
      let bodyX = leadingInset + Theme.Spacing.section
      let bodyWidth = max(0, currentWidth - bodyX - inset)
      let origin = rect(bodyX, headerHeight, bodyWidth, 0).origin
      let bodyHeight: CGFloat
      if let measured = prose.show(
        open ? source : nil, streaming: row.isStreaming, in: self, at: origin, width: bodyWidth)
      {
        if detailSource != nil {
          detail.close()
          detailSource = nil
        }
        bodyHeight = measured
      } else if open, let source {
        if source != detailSource || detailWidth != bodyWidth || detailStreaming != row.isStreaming
        {
          detailSource = source
          detailWidth = bodyWidth
          detailStreaming = row.isStreaming
          detail.show(
            TranscriptReasoningDetail(
              source: source, streaming: row.isStreaming, environment: style.environment,
              width: bodyWidth),
            in: self
          ) { [weak self] in
            guard let self else { return }
            self.render()
            self.changed?()
          }
        }
        detail.place(at: origin, width: bodyWidth)
        bodyHeight = detail.height
      } else {
        detail.close()
        detailSource = nil
        bodyHeight = 0
      }
      height = headerHeight + (open ? bodyHeight + inset : 0)
      rule.frame = rect(0, 0, min(1, currentWidth), height)
    }

    private func rect(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat)
      -> CGRect
    {
      CGRect(
        x: rtl ? currentWidth - leading - width : leading, y: top, width: width, height: height)
    }

    private func configureHeader(
      _ row: Row, activity: Activity, values: NativeViewContext, enabled: Bool, open: Bool
    ) -> UIFont {
      let preview = ReasoningText.preview(activity, isStreaming: row.isStreaming)
      let heading =
        preview ?? ReasoningRowView.title(isStreaming: row.isStreaming, duration: state.duration)
      let category = values.dynamicTypeSize.category
      let traits = UITraitCollection(preferredContentSizeCategory: category)
      let pointSize = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize
      let font = UIFont.systemFont(ofSize: pointSize, weight: .medium)
      let text = NSMutableAttributedString(string: "")
      if preview != nil {
        text.append(
          NSAttributedString(
            string: "Thinking: ",
            attributes: [.font: UIFont.systemFont(ofSize: pointSize, weight: .semibold)]))
      }
      text.append(NSAttributedString(string: heading, attributes: [.font: font]))
      title.attributedText = text
      title.numberOfLines = preview == nil ? 2 : 1
      title.textAlignment = rtl ? .right : .left
      toggle.isEnabled = enabled && values.isEnabled
      toggle.accessibilityLabel = text.string
      toggle.accessibilityValue =
        enabled ? (open ? String(localized: "Expanded") : String(localized: "Collapsed")) : nil
      toggle.accessibilityHint = enabled ? String(localized: "Shows details") : nil
      toggle.accessibilityTraits = enabled ? .button : .staticText
      toggle.accessibilityIdentifier = enabled ? "reasoning-toggle-\(row.id)" : nil
      accessibilityIdentifier = "reasoning-\(row.id)"
      if row.isStreaming {
        if live.superview == nil { insertSubview(live, belowSubview: toggle) }
        live.configure(
          shape: LiveIndicator.shape, motion: LiveIndicator.motion,
          colors: LoopingColors(.secondary, for: LiveIndicator.shape, in: values),
          isAnimating: !values.accessibilityReduceMotion && values.appearsActive
            && values.windowIsActive)
      } else {
        live.removeFromSuperview()
      }
      chevron.isHidden = !enabled
      let symbol = open ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right")
      chevron.image = UIImage(
        systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: style.captionFont))
      return font
    }

    private func layoutHeader(font: UIFont, streaming: Bool, enabled: Bool) -> CGFloat {
      let inset = Theme.Spacing.small
      let leading = leadingInset
      let iconWidth = Theme.Control.icon
      let textX = leading + 2 * inset + iconWidth
      let indicatorWidth = streaming ? LiveIndicator.size.width + inset : 0
      let chevronWidth = enabled ? ceil(style.captionFont.lineHeight) + inset : 0
      let textWidth = max(0, currentWidth - textX - indicatorWidth - chevronWidth - 2 * inset)
      let textHeight = ceil(
        title.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
      let headerHeight = max(iconWidth, textHeight) + 2 * inset
      icon.contentMode = .scaleAspectFit
      icon.frame = rect(
        leading + inset, inset, iconWidth, min(font.lineHeight, headerHeight - 2 * inset))
      title.frame = rect(textX, inset, textWidth, textHeight)
      let center = inset + font.lineHeight / 2
      live.frame = rect(
        currentWidth - inset - chevronWidth - LiveIndicator.size.width,
        center - LiveIndicator.size.height / 2,
        LiveIndicator.size.width, LiveIndicator.size.height)
      chevron.contentMode = .scaleAspectFit
      chevron.frame = rect(
        currentWidth - inset - style.captionFont.lineHeight,
        center - style.captionFont.lineHeight / 2,
        style.captionFont.lineHeight, style.captionFont.lineHeight)
      toggle.frame = rect(leading, 0, max(0, currentWidth - leading), headerHeight)
      return headerHeight
    }
  }
#endif
