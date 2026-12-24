#if os(macOS) || os(iOS)
  import OmnigentPlatform
#endif

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)
  final class TranscriptRoutingCard: LoopingPlatformView, TranscriptGroupCard {
    let style: TranscriptNativeTextStyle
    let face = TranscriptRoutingFace(frame: .zero)
    private let disclosures: TranscriptDisclosures
    private let grouped: Bool
    private var key = ""
    private var content: Content?
    private var styleSerial = -1
    private(set) var shown: TranscriptTableShown?
    private(set) var memberExpanded = false
    private(set) var idealHeight: CGFloat = 0
    var memberHeight: CGFloat { idealHeight }
    var kind: TranscriptTableCellKind? { .smartRouting }
    var memberSizeChanged: (() -> Void)?
    var flashView: LoopingPlatformView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect { face.frame }
    #if os(macOS)
      private typealias RawPanel = MacCodeBlock.Panel
      private var observingWrap = false
      var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
      override var isFlipped: Bool { true }
    #else
      private typealias RawPanel = MobileBoundedCodeBlock.Panel
      var sizeChanged: ((any TranscriptCollectionRowView) -> Void)?
    #endif
    private var raw: RawPanel?

    private struct Content: Equatable {
      let arguments: String?
      let output: String?
      let judging: Bool
    }

    init(
      style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, grouped: Bool = false
    ) {
      self.style = style
      self.disclosures = disclosures
      self.grouped = grouped
      super.init(frame: .zero)
      addSubview(face)
      face.toggleRaw = { [weak self] in self?.toggle() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      if let member = row.toolMember {
        show(member, as: .init(id: row.id, version: version, width: width))
      }
    }

    func show(_ member: TranscriptToolMember, as next: TranscriptTableShown) {
      guard case .routing(let entry, let call) = member else { return }
      let choice = disclosures.madeChoice(member.disclosureKey) ?? false
      guard shown != next || choice != memberExpanded || style.serial != styleSerial else { return }
      let nextContent = Content(
        arguments: call.detail("arguments"), output: entry.outputToCopy, judging: entry.isRunning)
      let rebind = shown?.id != next.id
      let update = rebind || nextContent != content || style.serial != styleSerial
      if rebind, shown != nil {
        raw?.removeFromSuperview()
        raw = nil
        face.clearSelection()
      }
      shown = next
      key = member.disclosureKey
      styleSerial = style.serial
      content = nextContent
      memberExpanded = choice
      if update {
        face.show(
          .read(arguments: nextContent.arguments, output: nextContent.output),
          judging: nextContent.judging, output: nextContent.output, style: style)
      }
      render(updateRaw: update)
      if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
    }

    private func toggle() {
      guard content?.output != nil else { return }
      memberExpanded.toggle()
      disclosures.choice(key).isExpanded = memberExpanded
      render(updateRaw: false)
      notifySize()
    }

    private func render(updateRaw: Bool) {
      face.showDisclosure(memberExpanded)
      if memberExpanded, let output = content?.output {
        let panel = raw ?? RawPanel()
        if updateRaw || raw == nil {
          #if os(macOS)
            let environment = style.environment
            let details = MacToolDetailStyle(
              environment.values ?? NativeViewContext(), wrap: environment.toolCodeWrapBinding)
            details.showCode(output, language: "json", maxLines: 30, in: panel)
            observeWrap()
          #else
            style.showCode(output, language: "json", maxLines: 30, in: panel)
          #endif
          raw = panel
        }
        if !face.subviews.contains(panel) { face.addSubview(panel) }
      } else {
        raw?.removeFromSuperview()
        if updateRaw { raw = nil }
      }
      place()
    }

    #if os(macOS)
      private func observeWrap() {
        guard !observingWrap else { return }
        observingWrap = true
        style.environment.onNextCodeWrapChange { [weak self] in
          guard let self else { return }
          self.observingWrap = false
          guard self.memberExpanded else {
            self.raw = nil
            return
          }
          guard self.raw != nil else { return }
          let previous = self.idealHeight
          self.render(updateRaw: true)
          if self.idealHeight != previous { self.notifySize() }
        }
      }
    #endif

    #if os(macOS)
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if !memberExpanded, unsafe window == nil { raw = nil }
      }
    #endif

    private func place() {
      guard let shown else { return }
      let metrics = style.toolCardMetrics(width: shown.width, grouped: grouped)
      let width = metrics.columnWidth
      var bottom = face.fit(width: width)
      if memberExpanded, content?.output != nil {
        let inset = Theme.Spacing.small
        let inner = max(0, width - 2 * inset)
        let height = raw?.height(for: inner) ?? 0
        raw?.frame = CGRect(x: inset, y: bottom, width: inner, height: height)
        bottom += height + inset
      }
      face.frame = CGRect(x: metrics.columnX, y: 0, width: width, height: ceil(bottom))
      idealHeight = face.frame.height + (grouped ? 0 : Theme.Spacing.row)
    }

    private func notifySize() {
      memberSizeChanged?()
      #if os(macOS)
        idealSizeChanged?(self)
      #else
        sizeChanged?(self)
      #endif
    }
  }
#endif

#if os(macOS)
  extension TranscriptRoutingCard: TranscriptTableFlashCell {
    func settle() {}
  }
#elseif os(iOS)
  extension TranscriptRoutingCard: TranscriptCollectionFlashRow {
    var rowView: UIView { self }
    func idealHeight(at width: CGFloat) -> CGFloat { idealHeight }
    func didLeaveScreen() {
      if !memberExpanded { raw = nil }
      endFlash()
    }
  }
#endif

// MARK: - TranscriptRoutingFace

#if os(macOS) || os(iOS)
  /// The native controls shared by standalone routing cards and reopened tool groups.
  final class TranscriptRoutingFace: LoopingPlatformView {
    private let heading = RoutingText.label()
    private(set) var tasks: [TranscriptRoutingTask] = []
    private(set) var unavailable: RoutingParagraph?
    private var rtl = false
    private var lastTasks: [SmartRoutingPlan.Task] = []
    private var styleSerial = -1
    private var judging = false
    private var disclosureSymbol = ""
    var toggleRaw: (() -> Void)?
    #if os(macOS)
      private let icon = NSImageView()
      let toggle = MacPressButton(frame: .zero)
      private let progress = NSProgressIndicator()
      override var isFlipped: Bool { true }
    #else
      private let icon = UIImageView()
      let toggle = UIButton(type: .system)
      private let progress = UIActivityIndicatorView(style: .medium)
    #endif

    override init(frame: CGRect) {
      super.init(frame: frame)
      #if os(macOS)
        heading.maximumNumberOfLines = 0
        heading.lineBreakMode = .byWordWrapping
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("smart-routing-card")
        icon.image = NSImage(systemSymbolName: "brain", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        toggle.cell = MacPressButton.AccessibleCell()
        toggle.cell?.setAccessibilityIdentifier("smart-routing-raw")
        toggle.isBordered = false
        toggle.imagePosition = .imageOnly
        toggle.title = ""
        toggle.target = self
        toggle.action = #selector(disclose)
        toggle.setAccessibilityLabel("Show raw routing response")
        toggle.toolTip = "Show raw routing response"
        progress.style = .spinning
        progress.controlSize = .mini
        progress.isIndeterminate = true
        progress.setAccessibilityElement(false)
      #else
        heading.numberOfLines = 0
        heading.lineBreakMode = .byWordWrapping
        accessibilityIdentifier = "smart-routing-card"
        icon.image = UIImage(systemName: "brain")
        icon.contentMode = .scaleAspectFit
        icon.tintColor = .secondaryLabel
        toggle.accessibilityLabel = "Show raw routing response"
        toggle.addTarget(self, action: #selector(disclose), for: .primaryActionTriggered)
        progress.isAccessibilityElement = false
      #endif
      addSubview(icon)
      addSubview(heading)
      addSubview(progress)
      addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    @objc private func disclose() { toggleRaw?() }

    func clearSelection() {
      for task in tasks { task.removeFromSuperview() }
      tasks.removeAll()
      lastTasks.removeAll()
      unavailable?.removeFromSuperview()
      unavailable = nil
    }

    func show(
      _ plan: SmartRoutingPlan, judging: Bool, output: String?, style: TranscriptNativeTextStyle
    ) {
      let restyled = styleSerial != style.serial || self.judging != judging
      self.judging = judging
      styleSerial = style.serial
      let values = style.environment.values ?? NativeViewContext()
      rtl = values.layoutDirection == .rightToLeft
      let font = RoutingText.font(style)
      let header = NSMutableAttributedString(
        attributedString: RoutingText.fragment(
          "Smart routing", font: .systemFont(ofSize: font.pointSize, weight: .medium)))
      header.append(
        RoutingText.fragment("  " + plan.status(judging: judging), font: font, secondary: true))
      RoutingText.set(heading, header)
      #if os(macOS)
        let surface = layer
        if judging { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
      #else
        let surface: CALayer? = layer
        if judging { progress.startAnimating() } else { progress.stopAnimating() }
      #endif
      progress.isHidden = !judging
      toggle.isHidden = output == nil
      surface?.backgroundColor = ThemeColor.surface.resolve(in: values).cgColor
      surface?.borderColor = ThemeColor.border.resolve(in: values).cgColor
      surface?.cornerRadius = Theme.Radius.small
      surface?.borderWidth = values.colorSchemeContrast == .increased ? 1.5 : 0.5

      let displaysTasks = judging || plan.isSized
      let rows = displaysTasks ? plan.tasks : []
      while tasks.count > rows.count { tasks.removeLast().removeFromSuperview() }
      while tasks.count < rows.count {
        let row = TranscriptRoutingTask(frame: .zero)
        tasks.append(row)
        addSubview(row)
      }
      for index in rows.indices
      where restyled || index >= lastTasks.count || lastTasks[index] != rows[index] {
        tasks[index].show(rows[index], judging: judging, font: font)
      }
      lastTasks = rows
      if displaysTasks {
        unavailable?.removeFromSuperview()
        unavailable = nil
      } else {
        let text = unavailable ?? RoutingText.paragraph()
        if unavailable == nil {
          unavailable = text
          addSubview(text)
        }
        RoutingText.set(text, text: output ?? SmartRoutingPlan.missingDecision, font: font)
      }
    }

    func showDisclosure(_ expanded: Bool) {
      let symbol = expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right")
      guard symbol != disclosureSymbol else { return }
      disclosureSymbol = symbol
      let status = expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      #if os(macOS)
        toggle.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        toggle.setAccessibilityValue(status)
      #else
        toggle.setImage(UIImage(systemName: symbol), for: .normal)
        toggle.accessibilityValue = status
      #endif
    }

    func fit(width: CGFloat) -> CGFloat {
      let inset = min(width / 2, Theme.Spacing.small)
      let room = max(0, width - 2 * inset)
      let gap = Theme.Spacing.extraSmall
      let natural = heading.intrinsicContentSize
      let line = ceil(max(natural.height, Theme.Control.icon))
      let symbol = min(room, line)
      let trailing = toggle.isHidden ? 0 : min(room, line + 2 * gap)
      let spinner = progress.isHidden ? 0 : min(14, line)
      let text = min(ceil(natural.width), max(0, room - symbol - trailing - spinner - 2 * gap))
      var height = line
      if text > 0, text < natural.width {
        let size = CGSize(width: text, height: CGFloat.greatestFiniteMagnitude)
        #if os(macOS)
          height = max(
            line,
            ceil(heading.cell?.cellSize(forBounds: CGRect(origin: .zero, size: size)).height ?? 0))
        #else
          height = max(line, ceil(heading.sizeThatFits(size).height))
        #endif
      }
      var leading = inset
      func place(_ view: LoopingPlatformView, _ length: CGFloat) {
        view.frame = CGRect(
          x: rtl ? width - leading - length : leading, y: inset, width: length, height: height)
        leading += length + gap
      }
      place(icon, symbol)
      place(heading, text)
      if !progress.isHidden { place(progress, spinner) }
      toggle.frame = CGRect(
        x: rtl ? inset : width - inset - trailing, y: inset, width: trailing, height: height)
      var bottom = inset + height
      for row in tasks {
        row.frame = CGRect(
          x: inset, y: bottom + Theme.Spacing.small, width: room,
          height: row.fit(width: room, rtl: rtl))
        bottom = row.frame.maxY
      }
      if let unavailable {
        unavailable.frame = CGRect(
          x: inset, y: bottom + Theme.Spacing.small, width: room,
          height: RoutingText.height(unavailable, width: room))
        bottom = unavailable.frame.maxY
      }
      return bottom + Theme.Spacing.small
    }
  }
#endif

// MARK: - TranscriptRoutingText

#if os(macOS)
  typealias RoutingCaption = NSTextField
  typealias RoutingParagraph = NSTextField
  typealias RoutingFont = NSFont
#elseif os(iOS)
  typealias RoutingCaption = UILabel
  typealias RoutingParagraph = UITextView
  typealias RoutingFont = UIFont
#endif

#if os(macOS) || os(iOS)
  enum RoutingText {
    static func label() -> RoutingCaption {
      #if os(macOS)
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        return label
      #else
        return UILabel()
      #endif
    }

    static func set(_ label: RoutingCaption, _ text: NSAttributedString, spoken: String? = nil) {
      #if os(macOS)
        label.attributedStringValue = text
        label.setAccessibilityLabel(spoken)
      #else
        label.attributedText = text
        label.accessibilityLabel = spoken
      #endif
    }

    static func fragment(_ text: String, font: RoutingFont, secondary: Bool = false)
      -> NSAttributedString
    {
      #if os(macOS)
        let color = secondary ? NSColor.secondaryLabelColor : NSColor.labelColor
      #else
        let color = secondary ? UIColor.secondaryLabel : UIColor.label
      #endif
      return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    }

    static func font(_ style: TranscriptNativeTextStyle) -> RoutingFont {
      #if os(macOS)
        NSFont.preferredFont(forTextStyle: .callout)
      #else
        let traits = UITraitCollection(
          preferredContentSizeCategory: (style.environment.values?.dynamicTypeSize ?? .large)
            .category)
        return UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
      #endif
    }

    static func paragraph() -> RoutingParagraph {
      #if os(macOS)
        let view = NSTextField(wrappingLabelWithString: "")
        view.textColor = .secondaryLabelColor
      #else
        let view = UITextView()
        view.isScrollEnabled = false
        view.isEditable = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.backgroundColor = .clear
        view.textColor = .secondaryLabel
      #endif
      view.isSelectable = true
      return view
    }

    static func set(_ view: RoutingParagraph, text: String, font: RoutingFont) {
      view.font = font
      #if os(macOS)
        if view.stringValue != text { view.stringValue = text }
      #else
        if view.text != text { view.text = text }
      #endif
    }

    static func height(_ view: RoutingParagraph, width: CGFloat) -> CGFloat {
      let size = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
      #if os(macOS)
        return ceil(view.cell?.cellSize(forBounds: CGRect(origin: .zero, size: size)).height ?? 0)
      #else
        return ceil(view.sizeThatFits(size).height)
      #endif
    }
  }

  final class TranscriptRoutingTask: LoopingPlatformView {
    private let title = RoutingText.label()
    private let agent = RoutingText.label()
    private let model = RoutingText.label()
    private(set) var rationale: RoutingParagraph?
    private var badge = false
    #if os(macOS)
      override var isFlipped: Bool { true }
    #endif

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(title)
      addSubview(agent)
      addSubview(model)
      #if os(macOS)
        model.wantsLayer = true
        model.alignment = .center
      #else
        model.textAlignment = .center
        model.clipsToBounds = true
      #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ task: SmartRoutingPlan.Task, judging: Bool, font: RoutingFont) {
      RoutingText.set(
        title,
        RoutingText.fragment(
          task.title, font: .monospacedSystemFont(ofSize: font.pointSize, weight: .regular)))
      agent.isHidden = task.agent.isEmpty
      if !agent.isHidden {
        RoutingText.set(agent, RoutingText.fragment("→ \(task.agent)", font: font, secondary: true))
      }
      badge = task.model != nil
      let modelFont =
        badge
        ? RoutingFont.monospacedSystemFont(ofSize: max(9, font.pointSize * 0.76), weight: .medium)
        : font
      let label = task.model.map(SmartRoutingPlan.shortModelName) ?? (judging ? "Sizing…" : "—")
      RoutingText.set(
        model, RoutingText.fragment(label, font: modelFont, secondary: !badge),
        spoken: task.model)
      #if os(macOS)
        model.toolTip = task.model
        model.layer?.backgroundColor = badge ? NSColor.quaternaryLabelColor.cgColor : nil
      #else
        model.layer.backgroundColor =
          badge ? UIColor.quaternaryLabel.resolvedColor(with: traitCollection).cgColor : nil
      #endif
      if task.rationale.isEmpty {
        rationale?.removeFromSuperview()
        rationale = nil
      } else {
        let text = rationale ?? RoutingText.paragraph()
        if rationale == nil {
          rationale = text
          addSubview(text)
        }
        RoutingText.set(text, text: task.rationale, font: font)
      }
    }

    func fit(width: CGFloat, rtl: Bool) -> CGFloat {
      let height = ceil(
        max(title.intrinsicContentSize.height, model.intrinsicContentSize.height + (badge ? 4 : 0)))
      let badgeWidth = min(width * 0.5, ceil(model.intrinsicContentSize.width) + (badge ? 12 : 0))
      let room = max(0, width - badgeWidth - Theme.Spacing.small)
      let gap = agent.isHidden ? 0 : Theme.Spacing.small
      let agentWidth =
        agent.isHidden ? 0 : min(ceil(agent.intrinsicContentSize.width), max(0, (room - gap) / 2))
      let titleWidth = min(ceil(title.intrinsicContentSize.width), max(0, room - gap - agentWidth))
      title.frame = CGRect(x: rtl ? width - titleWidth : 0, y: 0, width: titleWidth, height: height)
      let leading = titleWidth + gap
      agent.frame = CGRect(
        x: rtl ? width - leading - agentWidth : leading, y: 0, width: agentWidth, height: height)
      model.frame = CGRect(x: rtl ? 0 : width - badgeWidth, y: 0, width: badgeWidth, height: height)
      #if os(macOS)
        model.layer?.cornerRadius = height / 2
      #else
        model.layer.cornerRadius = height / 2
      #endif
      guard let rationale else { return height }
      rationale.frame = CGRect(
        x: 0, y: height + 2, width: width, height: RoutingText.height(rationale, width: width))
      return rationale.frame.maxY
    }
  }
#endif
