#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// The selected approval owns Command-Return. Its sibling controls only send their own actions.
  struct MacDecisionActionButton: NativeControlConfiguration {
    let title: String
    let enabled: Bool
    let shortcut: Bool
    let identifier: String
    let large: Bool
    let prominent: Bool
    var borderless = false
    var hint: String?
    let action: () -> Void

    typealias Coordinator = Void
    typealias Control = MacDecisionButton
    func makeControl(context: Context) -> MacDecisionButton {
      MacDecisionButton(frame: .zero)
    }

    func refresh(_ button: MacDecisionButton, context: Context) {
      configure(button, environment: context.environment)
    }

    func configure(_ button: MacDecisionButton, environment: NativeViewContext) {
      button.secondary = borderless
      button.onPress = { _ in action() }
      let size: NSControl.ControlSize = large ? .large : .regular
      let label = shortcut ? "\(title)  \u{2318}\u{21A9}" : title
      let key = shortcut ? "\r" : ""
      if button.controlSize != size { button.controlSize = size }
      button.identify(identifier, title: label)
      if button.keyEquivalent != key {
        button.keyEquivalent = key
        button.keyEquivalentModifierMask = .command
      }
      let tint = prominent ? Theme.accent.resolve(in: environment) : nil
      button.applyTint(tint, enabled: enabled && environment.isEnabled)
      if button.accessibilityHelp() != hint { button.setAccessibilityHelp(hint) }
      let help = shortcut ? "\(title) (Command-Return)" : title
      if button.toolTip != help { button.toolTip = help }
      if button.accessibilityLabel() != title { button.setAccessibilityLabel(title) }
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: MacDecisionButton, context: Context)
      -> CGSize?
    {
      idealSize(of: nsView)
    }

    func idealSize(of button: MacDecisionButton) -> CGSize {
      let size = button.intrinsicContentSize
      return CGSize(
        width: borderless ? size.width + 8 : max(80, size.width + 24),
        height: max(large ? 32 : 24, size.height + 6))
    }
  }

  final class MacDecisionButton: MacPressButton {
    var onPress: ((MacDecisionButton) -> Void)?
    override init(frame: CGRect) {
      super.init(frame: frame)
      setButtonType(.momentaryPushIn)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      isBordered = false
      bezelStyle = .regularSquare
      focusRingType = .exterior
      target = self
      action = #selector(press)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var secondary = false
    private var accent: NSColor?

    func identify(_ identifier: String?, title nextTitle: String) {
      guard accessibilityIdentifier() != identifier || title != nextTitle else { return }
      cancelPress()
      title = nextTitle
      setAccessibilityIdentifier(identifier)
    }

    func applyTint(_ tint: NSColor?, enabled: Bool) {
      guard tint != accent || isEnabled != enabled else { return }
      accent = tint
      isEnabled = enabled
      needsDisplay = true
      contentTintColor = tint == nil ? .labelColor : .white
    }

    override func draw(_ dirtyRect: NSRect) {
      if !secondary || isHighlighted {
        let fill = accent ?? NSColor.controlBackgroundColor
        fill.withAlphaComponent(isEnabled ? (isHighlighted ? 0.65 : 1) : 0.25).setFill()
        let outline = NSBezierPath(
          roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        outline.fill()
        if accent == nil, !secondary {
          NSColor.separatorColor.setStroke()
          outline.stroke()
        }
      }
      super.draw(dirtyRect)
    }

    @objc var drawnText: String { title }

    @objc private func press() {
      guard isEnabled else { return }
      onPress?(self)
    }
  }

  struct MacApprovalSummaryRow: NativeControlConfiguration {
    let row: DecisionSummaryRow
    let summary: DecisionSummary
    let codeFont: MessageCodeFont

    typealias Coordinator = Void
    typealias Control = MacApprovalSummaryView
    func makeControl(context: Context) -> MacApprovalSummaryView { MacApprovalSummaryView() }

    func refresh(_ view: MacApprovalSummaryView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacApprovalSummaryView, context: Context
    )
      -> CGSize?
    {
      nsView.size(for: proposal.width)
    }
  }

  /// Resizing repositions the same three controls so the focused action and shortcut stay together.
  final class MacApprovalSummaryView: NSView {
    private let lead = MacApprovalSummaryButton()
    private let reject = MacDecisionButton()
    private let approve = MacDecisionButton()
    private var rejectSize = CGSize.zero
    private var approveSize = CGSize.zero
    private var rtl = false
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      for control in [lead, reject, approve] { addSubview(control) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ request: MacApprovalSummaryRow, environment: NativeViewContext) {
      let row = request.row
      let prefix = environment.decisionIDPrefix
      let id = row.card.id
      let act = row.act
      rtl = environment.layoutDirection == .rightToLeft
      lead.show(row, summary: request.summary, codeFont: request.codeFont, environment: environment)
      let decline = MacDecisionActionButton(
        title: String(localized: "Reject"), enabled: row.canRespond, shortcut: false,
        identifier: "\(prefix)approval-decline-\(id)", large: false, prominent: false
      ) { act(.decline) }
      let owner = environment.decisionShortcutCardID
      let accept = MacDecisionActionButton(
        title: String(localized: "Approve"), enabled: row.canRespond,
        shortcut: owner == id && environment.decisionShortcutIsLive,
        identifier: "\(prefix)approval-approve-\(id)", large: false,
        prominent: owner == nil || owner == id
      ) { act(.approve) }
      decline.configure(reject, environment: environment)
      accept.configure(approve, environment: environment)
      rejectSize = decline.idealSize(of: reject)
      approveSize = accept.idealSize(of: approve)
      needsLayout = true
    }

    private struct Arrangement {
      let size: CGSize
      let lead: CGRect
      let reject: CGRect
      let approve: CGRect
    }

    private func arrangement(for proposed: CGFloat?) -> Arrangement {
      let gap = Theme.Spacing.small
      let actionsWidth = rejectSize.width + gap + approveSize.width
      let ideal = lead.idealSize
      let total = ideal.width + Theme.Spacing.medium + actionsWidth
      let width = max(0, proposed.flatMap { $0.isFinite ? $0 : nil } ?? total)
      let below = total > width
      let separate = actionsWidth > width
      let actionHeight = max(rejectSize.height, approveSize.height)
      let firstHeight = below ? ideal.height : max(ideal.height, actionHeight)
      let top = below ? firstHeight + gap : (firstHeight - actionHeight) / 2
      func frame(_ leading: CGFloat, _ top: CGFloat, _ size: CGSize) -> CGRect {
        CGRect(
          x: rtl ? width - leading - size.width : leading, y: top, width: size.width,
          height: size.height)
      }
      let titleWidth = below ? width : width - actionsWidth - Theme.Spacing.medium
      let endWidth = min(width, approveSize.width)
      let startWidth = min(width, rejectSize.width)
      let secondTop = separate ? top + actionHeight + gap : top
      return Arrangement(
        size: CGSize(width: width, height: max(firstHeight, secondTop + actionHeight)),
        lead: frame(
          0, (firstHeight - ideal.height) / 2, CGSize(width: titleWidth, height: ideal.height)),
        reject: frame(
          separate ? width - startWidth : width - actionsWidth, top,
          CGSize(width: startWidth, height: actionHeight)),
        approve: frame(width - endWidth, secondTop, CGSize(width: endWidth, height: actionHeight))
      )
    }

    func size(for width: CGFloat?) -> CGSize { arrangement(for: width).size }

    override func layout() {
      super.layout()
      let frames = arrangement(for: bounds.width)
      lead.frame = frames.lead
      reject.frame = frames.reject
      approve.frame = frames.approve
    }
  }

  final class MacApprovalSummaryButton: MacPressButton {
    private let glyphWidth: CGFloat = 18
    private var headline = NSAttributedString(string: "")
    private var subtitle: NSAttributedString?
    private var glyph: NSImage?
    private var headlineHeight: CGFloat = 0
    private var linesHeight: CGFloat = 0
    private(set) var idealSize = CGSize.zero
    private var open: (() -> Void)?
    private var rtl = false
    private var hoverColor = NSColor.clear
    private var selectionColor: NSColor?
    private var hovered = false

    override var isFlipped: Bool { true }
    @objc var drawnText: String {
      [headline.string, subtitle?.string].compactMap { $0 }.joined(separator: "\n")
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      target = self
      action = #selector(showRequest)
      setAccessibilityElement(true)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
          owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ row: DecisionSummaryRow, summary: DecisionSummary, codeFont: MessageCodeFont,
      environment: NativeViewContext
    ) {
      let action = row.showsActions ? "open" : "select"
      let identifier = "\(environment.decisionIDPrefix)decision-\(action)-\(row.card.id)"
      if accessibilityIdentifier() != identifier { cancelPress() }
      setAccessibilityIdentifier(identifier)
      setAccessibilityHelp(
        row.showsActions
          ? String(localized: "Shows the full request") : String(localized: "Selects this request"))
      setAccessibilitySelected(row.isSelected)
      selectionColor = row.isSelected ? ThemeColor.selection.resolve(in: environment) : nil
      open = row.open
      isEnabled = environment.isEnabled
      rtl = environment.layoutDirection == .rightToLeft
      configureText(row, summary: summary, codeFont: codeFont, environment: environment)
    }

    private func configureText(
      _ row: DecisionSummaryRow, summary: DecisionSummary, codeFont: MessageCodeFont,
      environment: NativeViewContext
    ) {
      let font = NSFont.systemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize,
        weight: environment.legibilityWeight == .bold ? .bold : .medium)
      let text = NSMutableAttributedString(
        string: summary.plain,
        attributes: [
          .font: font, .foregroundColor: NSColor.labelColor,
          .paragraphStyle: paragraph(.byTruncatingMiddle),
        ])
      if let code = summary.code {
        text.addAttribute(
          .font, value: codeFont.font(size: 12, weight: codeFont.isHeavier ? .medium : .regular),
          range: NSRange(location: text.length - code.utf16.count, length: code.utf16.count))
      }
      headline = text
      let state = DecisionStateGlyph(card: row.card, phase: row.phase)
      let tone = state.tint.resolve(in: environment)
      let configuration = NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: .semibold)
      glyph = NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(configuration.applying(.init(paletteColors: [tone])))
      let secondary = summary.subtitle(context: row.context, phase: row.phase)
      subtitle = secondary.map { line in
        let color: NSColor
        if case .failed = row.phase { color = tone } else { color = .secondaryLabelColor }
        return NSAttributedString(
          string: line,
          attributes: [
            .font: NSFont.preferredFont(forTextStyle: .caption1),
            .foregroundColor: color, .paragraphStyle: paragraph(.byTruncatingTail),
          ])
      }
      measureText()
      hoverColor = ThemeColor.hover.resolve(in: environment)
      setAccessibilityLabel(
        [summary.plain, secondary].compactMap { $0 }.joined(separator: ", "))
      needsDisplay = true
    }

    private func paragraph(_ lineBreak: NSLineBreakMode) -> NSParagraphStyle {
      let style = NSMutableParagraphStyle()
      style.alignment = rtl ? .right : .left
      style.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
      style.lineBreakMode = lineBreak
      return style
    }

    private func measureText() {
      let first = headline.size()
      let second = subtitle?.size()
      headlineHeight = ceil(first.height)
      linesHeight = headlineHeight + (second.map { Theme.Spacing.tiny + ceil($0.height) } ?? 0)
      idealSize = CGSize(
        width: glyphWidth + 2 * Theme.Spacing.extraSmall + Theme.Spacing.small
          + ceil(max(first.width, second?.width ?? 0)),
        height: max(Theme.Control.target, linesHeight))
    }

    override func draw(_ dirtyRect: NSRect) {
      if let fill = isEnabled && (hovered || isHighlighted) ? hoverColor : selectionColor {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
          .fill()
      }
      let inset = Theme.Spacing.extraSmall
      let textInset = inset + glyphWidth + Theme.Spacing.small
      let top = floor((bounds.height - linesHeight) / 2)
      let textLeft = rtl ? inset : textInset
      let width = max(0, bounds.width - textInset - inset)
      if let glyph {
        let left = rtl ? bounds.width - inset - glyphWidth : inset
        let size = glyph.size
        let rect = CGRect(
          x: left + (glyphWidth - size.width) / 2, y: top + (headlineHeight - size.height) / 2,
          width: size.width, height: size.height)
        glyph.draw(
          in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
          hints: nil)
      }
      headline.draw(in: CGRect(x: textLeft, y: top, width: width, height: headlineHeight))
      subtitle?.draw(
        in: CGRect(
          x: textLeft, y: top + headlineHeight + Theme.Spacing.tiny, width: width,
          height: linesHeight - headlineHeight - Theme.Spacing.tiny))
    }

    override func mouseEntered(with event: NSEvent) {
      hovered = true
      needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
      hovered = false
      needsDisplay = true
    }

    @objc private func showRequest() { open?() }
  }

  struct MacDecisionRequestList: NativeControlConfiguration {
    let rows: [DecisionSummaryRow]

    typealias Coordinator = Void
    typealias Control = InnerScrollView
    func makeControl(context: Context) -> InnerScrollView {
      let scroll = InnerScrollView()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = MacDecisionListDocument()
      return scroll
    }

    func refresh(_ scroll: InnerScrollView, context: Context) {
      guard let document = scroll.documentView as? MacDecisionListDocument else { return }
      document.apply(rows, environment: context.environment)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: InnerScrollView, context: Context)
      -> CGSize?
    {
      guard let document = nsView.documentView as? MacDecisionListDocument else { return nil }
      let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? document.idealWidth
      return CGSize(width: width, height: min(156, document.height(for: width)))
    }
  }

  /// Retain each request's button and first responder when an answer moves it down the list.
  private final class MacDecisionListDocument: NSView {
    private var cells: [String: MacDecisionRequestView] = [:]
    private var ordered: [MacDecisionRequestView] = []
    private let inset = Theme.Spacing.extraSmall
    private let gap = Theme.Spacing.tiny
    override var isFlipped: Bool { true }
    var idealWidth: CGFloat { (ordered.map(\.idealWidth).max() ?? 0) + inset * 2 }

    func apply(_ rows: [DecisionSummaryRow], environment: NativeViewContext) {
      let font = MessageCodeFont()
      var next: [String: MacDecisionRequestView] = [:]
      ordered = rows.map { row in
        let cell = cells[row.card.id] ?? MacDecisionRequestView()
        cell.show(row, codeFont: font, environment: environment)
        next[row.card.id] = cell
        return cell
      }
      cells = next
      if subviews != ordered { subviews = ordered }
      autoresizingMask = [.width]
      setFrameSize(CGSize(width: frame.width, height: height(for: frame.width)))
      needsLayout = true
    }

    func height(for width: CGFloat) -> CGFloat {
      let contentWidth = max(0, width - inset * 2)
      return inset * 2 + gap * CGFloat(max(0, ordered.count - 1))
        + ordered.reduce(0) { $0 + $1.height(for: contentWidth) + gap * 2 }
    }

    override func setFrameSize(_ size: NSSize) {
      super.setFrameSize(CGSize(width: size.width, height: height(for: size.width)))
    }

    override func layout() {
      super.layout()
      var top = inset + gap
      let width = max(0, bounds.width - inset * 2)
      for cell in ordered {
        let height = cell.height(for: width)
        cell.frame = CGRect(x: inset, y: top, width: width, height: height)
        top += height + gap * 3
      }
    }
  }

  private final class MacDecisionRequestView: NSView {
    let lead = MacApprovalSummaryButton()
    private var status: NSView?
    private var requester: NSView?
    private var openRequester: (() -> Void)?
    private var statusSize = CGSize.zero
    private var requesterSize = CGSize.zero
    private var rtl = false
    private let gap = Theme.Spacing.medium
    override var isFlipped: Bool { true }
    var idealWidth: CGFloat {
      max(requesterSize.width, lead.idealSize.width + (status == nil ? 0 : statusSize.width + gap))
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(lead)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: DecisionSummaryRow, codeFont: MessageCodeFont, environment: NativeViewContext)
    {
      rtl = environment.layoutDirection == .rightToLeft
      let prefix = environment.decisionIDPrefix
      setAccessibilityIdentifier("\(prefix)decision-row-\(row.card.id)")
      lead.show(
        row, summary: DecisionSummary(row.card), codeFont: codeFont, environment: environment)
      showStatus(row.phase)
      showRequester(row.card, environment: environment)
      setAccessibilityChildren([lead, status, requester].compactMap { $0 })
      needsLayout = true
    }

    private func caption(_ text: String, reusing view: NSView?) -> NSTextField {
      let field = view as? NSTextField ?? NSTextField(labelWithString: "")
      field.stringValue = text
      field.lineBreakMode = .byTruncatingTail
      field.font = .preferredFont(forTextStyle: .caption1)
      field.textColor = .secondaryLabelColor
      field.alignment = rtl ? .right : .left
      return field
    }

    private func replace(_ old: NSView?, with new: NSView?) {
      guard old !== new else { return }
      old?.removeFromSuperview()
      if let new { addSubview(new) }
    }

    private func showStatus(_ phase: DecisionPhase) {
      let next: NSView?
      switch phase {
      case .pending, .failed:
        next = nil
        statusSize = .zero
      case .answered(let text, _):
        let field = caption(text, reusing: status)
        statusSize = field.intrinsicContentSize
        next = field
      case .resolving:
        let spinner = status as? NSProgressIndicator ?? NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.setAccessibilityLabel(String(localized: "Sending your response"))
        spinner.sizeToFit()
        spinner.startAnimation(nil)
        statusSize = spinner.frame.size
        next = spinner
      }
      replace(status, with: next)
      status = next
    }

    private func showRequester(_ card: DecisionCard, environment: NativeViewContext) {
      let actions = environment.conversationActions
      let next: NSView?
      openRequester = nil
      if !card.isMirrored {
        next = nil
        requesterSize = .zero
      } else if let open = actions.openChild ?? actions.openSession {
        let id = card.targetSessionId
        openRequester = { open(id) }
        let button = requester as? MacPressButton ?? MacPressButton()
        button.isBordered = false
        button.title = DecisionRequesterLine.label(for: card)
        button.font = .preferredFont(forTextStyle: .caption1)
        button.alignment = rtl ? .right : .left
        button.contentTintColor = .controlAccentColor
        button.isEnabled = environment.isEnabled
        button.setAccessibilityRole(.link)
        button.setAccessibilityIdentifier(
          "\(environment.decisionIDPrefix)decision-requester-\(card.id)")
        button.target = self
        button.action = #selector(showSession)
        button.cell?.lineBreakMode = .byTruncatingTail
        requesterSize = button.intrinsicContentSize
        next = button
      } else {
        let field = caption(DecisionRequesterLine.label(for: card), reusing: requester)
        requesterSize = field.intrinsicContentSize
        next = field
      }
      replace(requester, with: next)
      requester = next
    }

    @objc private func showSession() { openRequester?() }

    private func stacked(at width: CGFloat) -> Bool {
      status != nil && lead.idealSize.width + gap + statusSize.width > width
    }

    private func summaryHeight(for width: CGFloat) -> CGFloat {
      stacked(at: width)
        ? lead.idealSize.height + Theme.Spacing.small + statusSize.height
        : max(lead.idealSize.height, statusSize.height)
    }

    func height(for width: CGFloat) -> CGFloat {
      summaryHeight(for: width) + (requester == nil ? 0 : Theme.Spacing.tiny + requesterSize.height)
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      let height = summaryHeight(for: width)
      let below = stacked(at: width)
      let statusWidth = min(width, statusSize.width)
      let leadWidth = status == nil || below ? width : max(0, width - statusWidth - gap)
      lead.frame = CGRect(
        x: rtl ? width - leadWidth : 0,
        y: below ? 0 : floor((height - lead.idealSize.height) / 2),
        width: leadWidth, height: lead.idealSize.height)
      status?.frame = CGRect(
        x: rtl ? 0 : width - statusWidth,
        y: below ? height - statusSize.height : floor((height - statusSize.height) / 2),
        width: statusWidth, height: statusSize.height)
      let linkWidth = min(width, requesterSize.width)
      requester?.frame = CGRect(
        x: rtl ? width - linkWidth : 0, y: height + Theme.Spacing.tiny,
        width: linkWidth, height: requesterSize.height)
    }
  }
#endif
