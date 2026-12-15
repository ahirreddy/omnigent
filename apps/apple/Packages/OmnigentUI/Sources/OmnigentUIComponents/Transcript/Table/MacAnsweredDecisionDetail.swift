#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Literal answers use selectable AppKit fields. Only an opened plan or tagged answer needs rich content.
  final class MacAnsweredDecisionDetail: NSView {
    private let environment: TranscriptTableEnvironment
    private let folds: TranscriptTableFolds
    private let label = RoutingText.paragraph()
    private let value = RoutingText.paragraph()
    private var disclosure: MacPressButton?
    private var rich: TranscriptTablePieceView<RichDetail>?
    private var detail: DetailSection?
    private var rowID = ""
    private var tagged = false
    private var presentedWidth: CGFloat?
    private var isOpen: Bool { folds.isExpanded(disclosureKey, isLive: false) }
    private var disclosureKey: String { "answered-plan-\(rowID)" }
    var sizeChanged: (() -> Void)?
    override var isFlipped: Bool { true }

    init(environment: TranscriptTableEnvironment, folds: TranscriptTableFolds) {
      self.environment = environment
      self.folds = folds
      super.init(frame: .zero)
      addSubview(label)
      addSubview(value)
      label.font = .preferredFont(forTextStyle: .caption1)
      value.font = .preferredFont(forTextStyle: .callout)
      value.textColor = .labelColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ detail: DetailSection, rowID: String, reusing: Bool, restyle: Bool) {
      guard self.detail != detail || self.rowID != rowID || !reusing || restyle else { return }
      if self.rowID != rowID || self.detail?.id != detail.id {
        label.abortEditing()
        value.abortEditing()
      }
      if !reusing || self.detail != detail {
        rich?.removeFromSuperview()
        rich = nil
      }
      presentedWidth = nil
      self.rowID = rowID
      self.detail = detail
      let plan = detail.id == "plan"
      tagged =
        detail.id.hasPrefix("question-")
        && AnswerSessionTag.splitSubmitted(detail.text).contains { part in
          if case .session = part { return true }
          return false
        }
      if plan {
        let button = disclosure ?? makeDisclosure()
        disclosure = button
        button.title = detail.title
        button.isEnabled = environment.values?.isEnabled ?? true
        button.setAccessibilityLabel(detail.title)
        button.setAccessibilityIdentifier(disclosureKey)
        updateDisclosure()
        if unsafe button.superview == nil { addSubview(button) }
      } else {
        disclosure?.removeFromSuperview()
        disclosure = nil
      }
      label.isHidden = plan
      value.isHidden = plan || tagged
      if !plan, label.stringValue != detail.title { label.stringValue = detail.title }
      if !value.isHidden, value.stringValue != detail.text { value.stringValue = detail.text }
    }

    private func makeDisclosure() -> MacPressButton {
      let button = MacPressButton(frame: .zero)
      button.cell = MacPressButton.AccessibleCell(textCell: "")
      button.isBordered = false
      button.imagePosition = .imageLeading
      button.alignment = .left
      button.font = NSFont.preferredFont(forTextStyle: .body)
      button.setAccessibilityRole(.disclosureTriangle)
      button.target = self
      button.action = #selector(toggle)
      return button
    }

    private func updateDisclosure() {
      guard let button = disclosure else { return }
      button.image = NSImage(
        systemSymbolName: isOpen ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
      button.setAccessibilityExpanded(isOpen)
      button.cell?.setAccessibilityExpanded(isOpen)
    }

    @objc private func toggle() {
      folds.setExpanded(!isOpen, for: disclosureKey)
      updateDisclosure()
      presentedWidth = nil
      if !isOpen {
        rich?.removeFromSuperview()
        rich = nil
      }
      sizeChanged?()
    }

    func fit(width: CGFloat) -> CGFloat {
      guard let detail else { return 0 }
      if let disclosure {
        let padding = Theme.Spacing.extraSmall
        let height = ceil(disclosure.intrinsicContentSize.height)
        disclosure.frame = CGRect(
          x: 0, y: padding, width: min(width, disclosure.intrinsicContentSize.width), height: height
        )
        let bottom = height + 2 * padding
        guard isOpen else { return bottom }
        let indent = min(width, Theme.Spacing.medium)
        return richBottom(
          detail, leading: indent, top: bottom + Theme.Spacing.tiny, width: width - indent)
      }
      let height = label.contentSizeThatFits(width: width).height
      label.place(in: CGRect(x: 0, y: 0, width: width, height: height))
      let top = height + Theme.Spacing.small
      if tagged { return richBottom(detail, leading: 0, top: top, width: width) }
      let answerHeight = value.contentSizeThatFits(width: width).height
      value.place(in: CGRect(x: 0, y: top, width: width, height: answerHeight))
      return top + answerHeight
    }

    private func richBottom(_ detail: DetailSection, leading: CGFloat, top: CGFloat, width: CGFloat)
      -> CGFloat
    {
      let root = RichDetail(detail: detail, width: width, environment: environment)
      let piece: TranscriptTablePieceView<RichDetail>
      if let rich {
        piece = rich
      } else {
        piece = TranscriptTablePieceView(rootView: root)
        rich = piece
        addSubview(piece)
        piece.sizeChanged = { [weak self] in self?.sizeChanged?() }
      }
      if presentedWidth != width { piece.present(root) }
      presentedWidth = width
      let height = ceil(piece.idealSize.height)
      piece.frame = CGRect(x: leading, y: top, width: width, height: height)
      return top + height
    }

    private struct RichDetail: TranscriptTablePieceContent {
      let detail: DetailSection
      let width: CGFloat
      let environment: TranscriptTableEnvironment
      func makeView(reusing previous: NativeView?) -> NativeView {
        let context = environment.values ?? NativeViewContext()
        if detail.id == "plan" { return MarkdownView(detail.text).reusing(previous, in: context) }
        return SubmittedAnswerText(values: [detail.text]).makeView(in: context)
      }
    }
  }
#endif
