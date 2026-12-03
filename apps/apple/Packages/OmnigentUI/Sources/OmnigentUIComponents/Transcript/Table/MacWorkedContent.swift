#if os(macOS)
  import AppKit

  /// An expanded mixed Worked fold shares the same tool members and disclosures as the chat.
  final class MacWorkedContent: NSView {
    private enum Step {
      case thought(Row)
      case summary(TranscriptTableRow)
      case tool(TranscriptToolMember)

      init?(_ item: TranscriptItem) {
        if case .activity(let row) = item, row.activity?.kind == .reasoning {
          self = .thought(row)
          return
        }
        let row = TranscriptTableRow(
          .segment(.init(segment: .item(item), decorations: [:], duration: nil)))
        if row.toolGroup != nil {
          self = .summary(row)
        } else if let tool = row.toolMember {
          self = .tool(tool)
        } else {
          return nil
        }
      }
    }

    private let style: TranscriptTableTextStyle
    private let folds: TranscriptTableFolds
    private let rule = TranscriptTableRuleView()
    private var id: String?
    private var version = -1
    private var steps: [(id: String, step: Step)] = []
    private var views: [String: NSView] = [:]
    private var updating = false
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.style = style
      self.folds = folds
      super.init(frame: .zero)
      rule.setAccessibilityElement(false)
      addSubview(rule)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// An unfamiliar item keeps the complete WorkedFoldItems renderer, with all its actions.
    func show(_ items: [TranscriptItem], id: String, version: Int, width: CGFloat) -> Bool {
      if self.id != id || self.version != version {
        let next = items.compactMap { item in Step(item).map { (item.id, $0) } }
        guard next.count == items.count else { return false }
        steps = next
        self.id = id
        self.version = version
      }
      updating = true
      defer { updating = false }
      let inset = min(width, Theme.Spacing.medium)
      let contentWidth = max(0, width - inset)
      var top: CGFloat = 0
      var remaining = views
      var ordered: [NSView] = []
      for (id, step) in steps {
        let prior = remaining.removeValue(forKey: id)
        let (view, height) = render(step, keeping: prior, version: version, width: contentWidth)
        if prior !== view {
          prior?.removeFromSuperview()
          addSubview(view)
          views[id] = view
        }
        if !ordered.isEmpty { top += Theme.Spacing.medium }
        ordered.append(view)
        view.frame = CGRect(x: inset, y: top, width: contentWidth, height: height)
        top += height
      }
      for (id, view) in remaining {
        view.removeFromSuperview()
        views.removeValue(forKey: id)
      }
      rule.frame = CGRect(x: 0, y: 0, width: min(1, width), height: top)
      height = top
      setAccessibilityChildrenInNavigationOrder(ordered)
      return true
    }

    private func render(_ step: Step, keeping prior: NSView?, version: Int, width: CGFloat) -> (
      NSView, CGFloat
    ) {
      switch step {
      case .thought(let row):
        let view =
          prior as? MacWorkedReasoning
          ?? MacWorkedReasoning(style: style, disclosures: folds.disclosures)
        view.changed = { [weak self] in self?.childResized() }
        view.show(row, width: width)
        return (view, view.height)
      case .summary(let row):
        let view =
          prior as? TranscriptToolSummaryCell
          ?? TranscriptToolSummaryCell(
            style: style, disclosures: folds.disclosures, inWorkedFold: true)
        view.idealSizeChanged = { [weak self] _ in self?.childResized() }
        view.show(row, version: version, width: width)
        return (view, view.idealHeight)
      case .tool(let member):
        let card = member.card(
          keeping: prior as? any TranscriptGroupCard, style: style, disclosures: folds.disclosures
        ) { [weak self] in
          self?.childResized()
        }
        card.show(member, as: .init(id: member.id, version: version, width: width))
        return (card, card.memberHeight)
      }
    }

    private func childResized() {
      if !updating { changed?() }
    }
  }
#endif
