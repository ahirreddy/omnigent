#if os(macOS)
  import AppKit
  typealias TranscriptToolChildCard = TranscriptTableShellCell
#elseif os(iOS)
  import UIKit
  typealias TranscriptToolChildCard = TranscriptCollectionShellView
#endif

#if os(macOS) || os(iOS)
  import SwiftUI

  @MainActor
  protocol TranscriptGroupCard: LoopingPlatformView {
    var shown: TranscriptTableShown? { get }
    var memberExpanded: Bool { get }
    var memberHeight: CGFloat { get }
    func show(_ member: TranscriptToolMember, as next: TranscriptTableShown)
  }

  extension TranscriptToolChildCard: TranscriptGroupCard {
    var memberExpanded: Bool { header.expanded }
    var memberHeight: CGFloat {
      #if os(macOS)
        idealHeight
      #else
        idealHeight(at: shown?.width ?? 0)
      #endif
    }
    func show(_ member: TranscriptToolMember, as next: TranscriptTableShown) {
      if case .execution(let entry) = member { show(entry, as: next) }
    }
  }

  /// The expanded body of a tool group. Ordinary members share the standalone native tool cards.
  final class TranscriptToolGroupChildren: LoopingPlatformView {
    private let style: TranscriptNativeTextStyle
    private let disclosures: TranscriptDisclosures
    private var group: TranscriptTableShown?
    private var entries: [ToolEntry] = []
    private var members: [TranscriptToolMember] = []
    private var width: CGFloat = 0
    private var updating = false
    private(set) var cards: [any TranscriptGroupCard] = []
    private(set) var idealHeight: CGFloat = 0
    var sizeChanged: (() -> Void)?
    #if os(macOS)
      private let divider = NSBox()
      private var rich: TranscriptTablePieceView<TranscriptToolSummaryDetails>?
      override var isFlipped: Bool { true }
    #else
      private let divider = UIView()
      private let rich = TranscriptCollectionDisclosureContent()
    #endif

    init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      self.disclosures = disclosures
      super.init(frame: .zero)
      #if os(macOS)
        divider.boxType = .separator
        divider.setAccessibilityElement(false)
      #else
        divider.backgroundColor = .separator
      #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ entries: [ToolEntry], group next: TranscriptTableShown, width: CGFloat) {
      updating = true
      if group?.id != next.id || group?.version != next.version {
        members = entries.compactMap(TranscriptToolMember.init)
        if members.count != entries.count { members = [] }
      }
      self.width = width
      group = next
      self.entries = entries
      if !members.isEmpty {
        #if os(macOS)
          rich?.sizeChanged = nil
          rich?.removeFromSuperview()
          rich = nil
        #else
          rich.close()
        #endif
        if !subviews.contains(divider) { addSubview(divider) }
        showCards(version: next.version)
      } else {
        for card in cards { card.removeFromSuperview() }
        setCards([])
        divider.removeFromSuperview()
        showRich()
      }
      updating = false
      place()
    }

    private func showCards(version: Int) {
      var existing = Dictionary(
        cards.map { ($0.shown?.id, $0) }, uniquingKeysWith: { first, _ in first })
      var next: [any TranscriptGroupCard] = []
      for member in members {
        let prior = existing.removeValue(forKey: member.id)
        let card: any TranscriptGroupCard
        switch member {
        case .execution:
          #if os(macOS)
            let tool =
              prior as? TranscriptToolChildCard
              ?? TranscriptToolChildCard(
                style: style, folds: .init(disclosures: disclosures), grouped: true)
            tool.idealSizeChanged = { [weak self] _ in self?.resized() }
          #else
            let tool =
              prior as? TranscriptToolChildCard
              ?? TranscriptToolChildCard(style: style, disclosures: disclosures, grouped: true)
            tool.sizeChanged = { [weak self] _ in self?.resized() }
          #endif
          card = tool
        case .outbound:
          let sent =
            prior as? TranscriptSentMessageCell
            ?? TranscriptSentMessageCell(style: style, disclosures: disclosures, grouped: true)
          sent.memberSizeChanged = { [weak self] in self?.resized() }
          card = sent
        }
        card.show(member, as: .init(id: member.id, version: version, width: cardWidth))
        if prior !== card {
          prior?.removeFromSuperview()
          addSubview(card)
        }
        next.append(card)
      }
      for card in existing.values { card.removeFromSuperview() }
      setCards(next)
    }

    private func setCards(_ next: [any TranscriptGroupCard]) {
      guard !next.elementsEqual(cards, by: { $0 === $1 }) else { return }
      cards = next
      #if os(macOS)
        setAccessibilityChildrenInNavigationOrder(next.isEmpty ? nil : next)
      #else
        accessibilityElements = next.isEmpty ? nil : next
      #endif
    }

    /// A sizing cell may have last measured these cards before the visible cell opened one.
    func refreshDisclosures() {
      guard !updating else { return }
      updating = true
      var changed = false
      for (member, card) in zip(members, cards) {
        let open = disclosures.madeChoice(member.disclosureKey) ?? false
        guard open != card.memberExpanded, let shown = card.shown else { continue }
        card.show(member, as: shown)
        changed = true
      }
      updating = false
      if changed { resized() }
    }

    private func showRich() {
      let root = TranscriptToolSummaryDetails(
        entries: entries, width: width, environment: style.environment, disclosures: disclosures)
      #if os(macOS)
        let host = rich ?? TranscriptTablePieceView(rootView: root)
        if rich == nil {
          rich = host
          host.configure()
          host.sizeChanged = { [weak self] in self?.resized() }
          addSubview(host)
        }
        host.present(root)
      #else
        rich.show(root, in: self, width: width) { [weak self] in self?.resized() }
      #endif
    }

    private var cardWidth: CGFloat { max(0, width - Theme.Spacing.large) }

    private func place() {
      if !members.isEmpty {
        let values = style.environment.values
        let rtl = values?.layoutDirection == .rightToLeft
        let thickness = 1 / max(1, values?.displayScale ?? 1)
        let dividerIndent = min(width, Theme.Spacing.section)
        divider.frame = CGRect(
          x: rtl ? 0 : dividerIndent, y: 0, width: width - dividerIndent, height: thickness)
        var top = thickness
        for card in cards {
          let height = card.memberHeight
          card.frame = CGRect(
            x: rtl ? 0 : width - cardWidth, y: top, width: cardWidth, height: height)
          top += height
        }
        idealHeight = top
      } else {
        #if os(macOS)
          idealHeight = rich?.idealHeight ?? 0
          rich?.frame = CGRect(x: 0, y: 0, width: width, height: idealHeight)
        #else
          idealHeight = rich.height
          rich.place(at: .zero, width: width)
        #endif
      }
    }

    private func resized() {
      guard !updating else { return }
      let previous = idealHeight
      place()
      if idealHeight != previous { sizeChanged?() }
    }
  }
#endif
