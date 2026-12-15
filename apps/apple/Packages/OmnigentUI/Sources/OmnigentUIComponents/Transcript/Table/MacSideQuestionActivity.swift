import OmnigentPlatform

#if os(macOS)
  import AppKit
  import Observation

  /// A side question stays visible as work folds around it. Its answer uses the delivery card's
  /// selectable Markdown runs, with a separate renderer for rich embeds.
  final class MacSideQuestionActivity: NSView, MacActivityDisclosure {
    private let style: TranscriptTableTextStyle
    private let symbol = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let question = NSTextField(wrappingLabelWithString: "")
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let openTab = MacPressButton(frame: .zero)
    private var answer: MacSentMessageBody?
    private var rich: TranscriptTablePieceView<RichAnswer>?
    private var row: Row?
    private var width: CGFloat = 0
    private var serial = -1
    private var observing = false
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle) {
      self.style = style
      super.init(frame: .zero)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      symbol.setAccessibilityElement(false)
      symbol.contentTintColor = .secondaryLabelColor
      title.textColor = .secondaryLabelColor
      title.isSelectable = false
      question.isSelectable = true
      summary.isSelectable = false
      summary.textColor = .secondaryLabelColor
      openTab.cell = MacPressButton.AccessibleCell()
      openTab.isBordered = false
      openTab.image = NSImage(
        systemSymbolName: "rectangle.portrait.and.arrow.right", accessibilityDescription: nil)
      openTab.imagePosition = .imageOnly
      openTab.contentTintColor = .controlAccentColor
      openTab.target = self
      openTab.action = #selector(open)
      for view in [symbol, title, openTab, question, summary] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private var inset: CGFloat { min(Theme.Spacing.medium, width / 5) }
    private var inner: CGFloat { width - 2 * inset }

    func show(_ row: Row, width: CGFloat) {
      guard let activity = row.activity, let values = style.environment.values else { return }
      let hidden = values.conversationActions.openSideChat == nil
      let refresh = self.row != row || serial != style.serial || openTab.isHidden != hidden
      guard refresh || width != self.width else { return }
      if self.row?.id != row.id {
        question.abortEditing()
        openTab.cancelPress()
        clearAnswer()
      }
      self.row = row
      self.width = width
      serial = style.serial
      let source = activity.detail("answer")
      if refresh {
        setAccessibilityIdentifier("sidechat-\(row.id)")
        configureHeader(row, values: values, hidden: hidden)
        let prompt = activity.detail("question")
        question.isHidden = prompt == nil
        if question.stringValue != prompt { question.stringValue = prompt ?? "" }
        question.font =
          Theme.Typography.label
        summary.isHidden = source != nil || activity.summary.isEmpty
        summary.stringValue = summary.isHidden ? "" : activity.summary
        summary.font = values.font(.callout)
        for label in [title, question, summary] {
          label.alignment = values.layoutDirection == .rightToLeft ? .right : .left
        }
      }
      if let source { showAnswer(source) } else { clearAnswer() }
      place()
      needsDisplay = true
    }

    private func configureHeader(_ row: Row, values: NativeViewContext, hidden: Bool) {
      let font =
        values.font(.caption1, weight: .semibold)
      title.font = font
      title.stringValue = String(localized: "Side question", locale: values.locale)
      symbol.image = NSImage(
        systemSymbolName: ActivityKind.sidechat.systemImage, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .semibold))
      openTab.isHidden = hidden
      openTab.isEnabled = !hidden && values.isEnabled
      openTab.toolTip = String(
        localized: "Open this side question in its own tab", locale: values.locale)
      openTab.setAccessibilityIdentifier("sidechat-open-tab-\(row.id)")
      openTab.setAccessibilityLabel(String(localized: "Open in Tab", locale: values.locale))
      openTab.setAccessibilityHelp(openTab.toolTip)
    }

    @objc private func open() {
      guard openTab.isEnabled, let row else { return }
      style.environment.values?.conversationActions.openSideChat?(row)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      observeHost()
    }

    private func observeHost() {
      guard !observing, unsafe window != nil else { return }
      observing = true
      let hidden = withObservationTracking {
        style.environment.values?.conversationActions.openSideChat == nil
      } onChange: { [weak self] in
        Task { @MainActor in
          guard let self else { return }
          self.observing = false
          self.observeHost()
        }
      }
      if let row, hidden != openTab.isHidden {
        let previous = height
        show(row, width: width)
        if height != previous { changed?() }
      }
    }

    private func showAnswer(_ source: String) {
      if inner >= MessageTextContentView.minimumWidth,
        let split = MacSentMessageBody.split(for: source, style: style)
      {
        if rich != nil { clearAnswer() }
        let body = answer ?? MacSentMessageBody(frame: .zero)
        if answer == nil {
          answer = body
          body.sizeChanged = { [weak self] in self?.resized() }
          addSubview(body)
        }
        body.show(source, pieces: split.pieces, style: style, width: inner)
      } else {
        if answer != nil { clearAnswer() }
        let root = RichAnswer(source: source, width: inner, environment: style.environment)
        let host = rich ?? TranscriptTablePieceView(rootView: root)
        if rich == nil {
          rich = host
          host.sizeChanged = { [weak self] in self?.resized() }
          addSubview(host)
          host.present(root)
        } else if host.rootView.source != source || host.rootView.width != inner {
          host.present(root)
        }
      }
    }

    private func clearAnswer() {
      answer?.close()
      answer?.removeFromSuperview()
      answer = nil
      rich?.sizeChanged = nil
      rich?.removeFromSuperview()
      rich = nil
    }

    private func resized() {
      let previous = height
      place()
      if height != previous { changed?() }
    }

    private func place() {
      let rtl = style.environment.values?.layoutDirection == .rightToLeft
      let gap = min(Theme.Spacing.small, inner / 8)
      let side = min(symbol.intrinsicContentSize.width, inner / 5)
      let action = openTab.isHidden ? 0 : min(Theme.Control.target, inner / 3)
      let available = inner - side - gap - action
      let labelHeight = MacToolDetailStyle.height(title, width: available)
      let header = max(labelHeight, symbol.intrinsicContentSize.height, action)
      symbol.frame = CGRect(
        x: rtl ? width - inset - side : inset, y: inset, width: side, height: header)
      title.frame = CGRect(
        x: inset + (rtl ? action : side + gap),
        y: inset + floor((header - labelHeight) / 2), width: available, height: labelHeight)
      openTab.frame = CGRect(
        x: rtl ? inset : width - inset - action, y: inset,
        width: action, height: header)
      var top = inset + header
      for label in [question, summary] where !label.isHidden {
        label.frame = CGRect(
          x: inset, y: top + Theme.Spacing.small, width: inner,
          height: MacToolDetailStyle.height(label, width: inner))
        top = label.frame.maxY
      }
      if let view: NSView = answer ?? (rich as NSView?) {
        let size = answer?.fit(width: inner) ?? rich?.idealHeight ?? 0
        view.frame = CGRect(x: inset, y: top + Theme.Spacing.small, width: inner, height: size)
        top = view.frame.maxY
      }
      height = ceil(top + inset)
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let values = style.environment.values else { return }
      let thickness = values.colorSchemeContrast == .increased ? 1.5 : 0.5
      let shape = NSBezierPath(
        roundedRect: bounds.insetBy(dx: thickness / 2, dy: thickness / 2),
        xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium)
      ThemeColor.surface.resolve(in: values).setFill()
      shape.fill()
      let border = ThemeColor.border.resolve(in: values)
      border.setStroke()
      shape.lineWidth = thickness
      shape.stroke()
      border.setFill()
      let line = min(3, width)
      CGRect(
        x: values.layoutDirection == .rightToLeft ? width - line : 0,
        y: 0, width: line, height: bounds.height
      ).fill()
    }

    private struct RichAnswer: TranscriptTablePieceContent {
      let source: String
      let width: CGFloat
      let environment: TranscriptTableEnvironment

      func makeView(reusing previous: NativeView?) -> NativeView {
        let context = environment.values ?? NativeViewContext()
        return MarkdownView(source).reusing(previous, in: context)
      }
    }
  }
#endif
