#if os(macOS)
  import AppKit
  import OmnigentPlatform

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
