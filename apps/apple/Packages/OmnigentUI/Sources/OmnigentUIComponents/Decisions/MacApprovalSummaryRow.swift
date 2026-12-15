#if os(macOS)
  import AppKit
  import OmnigentPlatform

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
#endif
