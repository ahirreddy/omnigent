#if os(iOS)
  import SwiftUI
  import UIKit

  /// A turn’s work in the collection transcript. Only an open fold displays its details.
  final class TranscriptCollectionFoldView: UIView, TranscriptCollectionFlashRow {
    let style: TranscriptCollectionTextStyle
    private let disclosures: TranscriptDisclosures
    let button = UIButton(configuration: .plain())
    private let tooltip = UIToolTipInteraction()
    private let rule = UIView()
    private let details = TranscriptCollectionHostedContent()
    private var mixed: TranscriptWorkedContent?
    private var reasoning: MobileReasoningFold?
    private var toolItems: TranscriptTableFoldToolGroup?
    private var toolRow: TranscriptTableRow?
    private var items: [TranscriptItem] = []
    private var decorations: [String: MessageDecoration] = [:]
    private var title = ""
    private var expanded = false
    private var styleSerial = -1
    private var rtl = false
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .native(.worked) }
    var rowView: UIView { self }
    var sizeChanged: ((TranscriptCollectionFoldView) -> Void)?
    var flashView: UIView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect {
      CGRect(x: rule.frame.minX, y: 0, width: rule.frame.width, height: contentHeight)
        .insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }

    init(style: TranscriptCollectionTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      self.disclosures = disclosures
      super.init(frame: .zero)
      button.addInteraction(tooltip)
      button.addTarget(self, action: #selector(toggle), for: .primaryActionTriggered)
      button.isPointerInteractionEnabled = true
      addSubview(button)
      rule.backgroundColor = .separator
      addSubview(rule)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard case .segment(let entry) = row.content,
        case .worked(_, _, let items, let live) = entry.segment
      else { return }
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let open = disclosures.madeChoice(WorkedFold.disclosureKey(items: items)) ?? live
      let rtl = style.environment.values?.layoutDirection == .rightToLeft
      guard shown != next || styleSerial != style.serial || expanded != open || self.rtl != rtl
      else {
        if expanded, toolItems != nil || mixed != nil { placeDetails() }
        return
      }
      if row.id != shown?.id || version != shown?.version {
        if row.id != shown?.id {
          removeToolItems()
          removeMixed()
          removeReasoning()
        }
        self.items = items
        toolRow = TranscriptTableRow.toolGroup(in: items)
        decorations = entry.decorations
        title = WorkedFold.title(items: items)
        tooltip.defaultToolTip = entry.duration.map(TurnElapsed.worked)
        button.accessibilityIdentifier = "worked-fold-\(items.first?.id ?? "empty")"
      }
      shown = next
      styleSerial = style.serial
      self.rtl = rtl
      expanded = open
      render()
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
    }

    @objc private func toggle() {
      expanded.toggle()
      disclosures.choice(WorkedFold.disclosureKey(items: items)).isExpanded = expanded
      render()
      sizeChanged?(self)
    }

    private func render() {
      guard let shown else { return }
      let metrics = style.metrics(width: shown.width)
      let width = metrics.columnWidth
      button.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      var label = AttributedString(title)
      label.font = UIFont.systemFont(ofSize: style.ramp.body)
      var config = UIButton.Configuration.plain()
      config.attributedTitle = label
      config.image = UIImage(systemName: expanded ? "chevron.down" : "chevron.forward")
      config.imagePlacement = .trailing
      config.imagePadding = Theme.Spacing.small
      config.preferredSymbolConfigurationForImage =
        UIImage.SymbolConfiguration(pointSize: style.captionFont.pointSize, weight: .semibold)
      config.contentInsets = .zero
      config.baseForegroundColor = .secondaryLabel
      button.configuration = config
      button.accessibilityLabel = title
      button.accessibilityValue =
        expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      let size = button.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      let buttonWidth = min(width, max(44, ceil(size.width)))
      button.frame = CGRect(
        x: metrics.columnX + (rtl ? width - buttonWidth : 0), y: 0, width: buttonWidth,
        height: max(44, ceil(size.height + 2 * Theme.Spacing.extraSmall)))
      rule.frame = CGRect(
        x: metrics.columnX, y: button.frame.maxY + Theme.Spacing.small, width: width,
        height: 1 / max(1, style.scale))
      showDetails(width: width, id: shown.id)
      placeDetails(refreshMixed: false)
    }

    private func showDetails(width: CGFloat, id: String) {
      guard expanded else {
        removeReasoning()
        details.close()
        // A visible fold may reopen immediately; discard its parked cards when it leaves the viewport.
        if window == nil {
          removeToolItems()
          removeMixed()
        } else {
          toolItems?.removeFromSuperview()
          mixed?.removeFromSuperview()
        }
        return
      }
      if items.count == 1, case .activity(let row) = items[0],
        row.activity?.kind == .reasoning
      {
        removeMixed()
        showReasoning(row, width: width)
      } else if toolRow != nil {
        removeMixed()
        removeReasoning()
        details.close()
        if toolItems == nil {
          let view = TranscriptTableFoldToolGroup(style: style, disclosures: disclosures)
          view.group.sizeChanged = { [weak self] _ in
            guard let self else { return }
            let previous = contentHeight
            placeDetails()
            if contentHeight != previous { sizeChanged?(self) }
          }
          toolItems = view
        }
        if let toolItems, toolItems.superview == nil { addSubview(toolItems) }
      } else {
        removeReasoning()
        removeToolItems()
        if showMixed(width: width, id: id) { return }
        removeMixed()
        let content = TranscriptTableFoldItemsRoot(
          id: id, items: items, decorations: decorations,
          width: width, environment: style.environment)
        details.show(content, in: self, width: width) { [weak self] in
          guard let self else { return }
          self.placeDetails()
          self.sizeChanged?(self)
        }
      }
    }

    private func showMixed(width: CGFloat, id: String) -> Bool {
      guard items.count > 1, let shown else { return false }
      let view = mixed ?? TranscriptWorkedContent(style: style, disclosures: disclosures)
      guard view.show(items, id: id, version: shown.version, width: width, rightToLeft: rtl) else {
        return false
      }
      details.close()
      if mixed == nil {
        mixed = view
        view.changed = { [weak self] in
          guard let self else { return }
          let previous = mixed?.frame.height
          placeDetails()
          if previous != mixed?.height { sizeChanged?(self) }
        }
      }
      if view.superview == nil { addSubview(view) }
      return true
    }

    private func showReasoning(_ row: Row, width: CGFloat) {
      details.close()
      removeToolItems()
      let thought = reasoning ?? MobileReasoningFold(style: style, disclosures: disclosures)
      if reasoning == nil {
        reasoning = thought
        addSubview(thought)
        thought.changed = { [weak self] in
          guard let self else { return }
          self.placeDetails()
          self.sizeChanged?(self)
        }
      }
      thought.show(row, width: width, rightToLeft: rtl)
    }

    private var detailsTop: CGFloat { rule.frame.maxY + (expanded ? Theme.Spacing.small : 0) }
    private var contentHeight: CGFloat {
      detailsTop
        + (expanded
          ? reasoning?.height ?? mixed?.height ?? toolItems?.frame.height ?? details.height : 0)
    }

    private func removeReasoning() {
      reasoning?.removeFromSuperview()
      reasoning = nil
    }

    private func removeMixed() {
      mixed?.changed = nil
      mixed?.removeFromSuperview()
      mixed = nil
    }

    private func removeToolItems() {
      toolItems?.group.sizeChanged = nil
      toolItems?.removeFromSuperview()
      toolItems = nil
    }

    private func placeDetails(refreshMixed: Bool = true) {
      let origin = CGPoint(x: rule.frame.minX, y: detailsTop)
      if expanded, let reasoning {
        reasoning.frame = CGRect(
          origin: origin, size: CGSize(width: rule.frame.width, height: reasoning.height))
      } else if expanded, let mixed, let shown {
        if refreshMixed {
          _ = mixed.show(
            items, id: shown.id, version: shown.version, width: rule.frame.width, rightToLeft: rtl)
        }
        mixed.frame = CGRect(
          origin: origin, size: CGSize(width: rule.frame.width, height: mixed.height))
      } else if expanded, let toolItems, let toolRow, let shown {
        toolItems.show(toolRow, version: shown.version, width: rule.frame.width, rightToLeft: rtl)
        toolItems.frame = CGRect(
          origin: origin, size: CGSize(width: rule.frame.width, height: toolItems.group.idealHeight)
        )
      } else {
        details.place(at: origin, width: rule.frame.width)
      }
      if flashingRowID != nil { flashView?.frame = flashFrame }
    }

    func idealHeight(at width: CGFloat) -> CGFloat { ceil(contentHeight + Theme.Spacing.row) }
    func didLeaveScreen() {
      if !expanded {
        removeToolItems()
        removeMixed()
      }
      endFlash()
    }
  }
#endif
