#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)

  /// An expanded mixed Worked fold shares the same tool members and disclosures as the chat.
  final class TranscriptWorkedContent: LoopingPlatformView {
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

    private let style: TranscriptNativeTextStyle
    private let disclosures: TranscriptDisclosures
    #if os(macOS)
      private let rule = TranscriptTableRuleView()
      override var isFlipped: Bool { true }
    #else
      private let rule = UIView()
    #endif
    private var id: String?
    private var version = -1
    private var steps: [(id: String, step: Step)] = []
    private var views: [String: LoopingPlatformView] = [:]
    private var updating = false
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?

    init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      self.disclosures = disclosures
      super.init(frame: .zero)
      #if os(macOS)
        rule.setAccessibilityElement(false)
      #else
        rule.isAccessibilityElement = false
        rule.backgroundColor = .separator
      #endif
      addSubview(rule)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// An unfamiliar item keeps the complete WorkedFoldItems renderer, with all its actions.
    func show(
      _ items: [TranscriptItem], id: String, version: Int, width: CGFloat, rightToLeft: Bool = false
    ) -> Bool {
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
      var ordered: [LoopingPlatformView] = []
      for (id, step) in steps {
        let prior = remaining.removeValue(forKey: id)
        let (view, height) = render(
          step, keeping: prior, version: version, width: contentWidth, rightToLeft: rightToLeft)
        if prior !== view {
          prior?.removeFromSuperview()
          addSubview(view)
          views[id] = view
        }
        if !ordered.isEmpty { top += Theme.Spacing.medium }
        ordered.append(view)
        view.frame = CGRect(x: rightToLeft ? 0 : inset, y: top, width: contentWidth, height: height)
        top += height
      }
      for (id, view) in remaining {
        view.removeFromSuperview()
        views.removeValue(forKey: id)
      }
      let line = min(1, width)
      rule.frame = CGRect(x: rightToLeft ? width - line : 0, y: 0, width: line, height: top)
      height = top
      #if os(macOS)
        setAccessibilityChildrenInNavigationOrder(ordered)
      #else
        accessibilityElements = ordered
      #endif
      return true
    }

    private func render(
      _ step: Step, keeping prior: LoopingPlatformView?, version: Int, width: CGFloat,
      rightToLeft: Bool
    ) -> (
      LoopingPlatformView, CGFloat
    ) {
      switch step {
      case .thought(let row):
        #if os(macOS)
          let view =
            prior as? MacWorkedReasoning
            ?? MacWorkedReasoning(style: style, disclosures: disclosures)
          view.changed = { [weak self] in self?.childResized() }
          view.show(row, width: width)
        #else
          let view =
            prior as? MobileReasoningFold
            ?? MobileReasoningFold(style: style, disclosures: disclosures, showsLeadingRule: false)
          view.changed = { [weak self] in self?.childResized() }
          view.show(row, width: width, rightToLeft: rightToLeft)
        #endif
        return (view, view.height)
      case .summary(let row):
        let view =
          prior as? TranscriptToolSummaryCell
          ?? TranscriptToolSummaryCell(
            style: style, disclosures: disclosures, inWorkedFold: true)
        #if os(macOS)
          view.idealSizeChanged = { [weak self] _ in self?.childResized() }
        #else
          view.sizeChanged = { [weak self] _ in self?.childResized() }
        #endif
        view.show(row, version: version, width: width)
        return (view, view.idealHeight)
      case .tool(let member):
        let card = member.card(
          keeping: prior as? any TranscriptGroupCard, style: style, disclosures: disclosures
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
