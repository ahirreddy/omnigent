#if os(iOS)
  import SwiftUI
  import UIKit

  struct TurnRailNativeViewport: UIViewRepresentable {
    let content: TurnRailContent

    func makeUIView(context: Context) -> TurnRailMobileScroll { TurnRailMobileScroll() }

    func updateUIView(_ view: TurnRailMobileScroll, context: Context) {
      view.show(
        content, enabled: context.environment.isEnabled,
        reduceMotion: context.environment.accessibilityReduceMotion)
    }
  }

  final class TurnRailMobileScroll: UIView, UICollectionViewDelegate {
    private nonisolated struct Item: Hashable, Sendable {
      let id: String
      let occurrence: Int
    }

    private typealias Registration = UICollectionView.CellRegistration<TurnRailMobileCell, Item>
    private typealias Source = UICollectionViewDiffableDataSource<Int, Item>

    private let collection: UICollectionView
    private let fade = TurnRailFade()
    private var content: TurnRailContent?
    private var follow = TurnRailFollow()
    private var buttonsEnabled = true
    private var reduceMotion = false
    private var positioning = false
    private lazy var registration = Registration { [weak self] cell, path, item in
      self?.show(cell, at: path, id: item.id)
    }
    private lazy var source = Source(collectionView: collection) { [weak self] list, path, item in
      guard let self else { return nil }
      return list.dequeueConfiguredReusableCell(using: registration, for: path, item: item)
    }
    private var lastOffset: CGFloat = 0

    init() {
      let size = NSCollectionLayoutSize(
        widthDimension: .absolute(TurnRail.tickWidth), heightDimension: .absolute(TurnRail.pitch))
      let item = NSCollectionLayoutItem(layoutSize: size)
      let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [item])
      let section = NSCollectionLayoutSection(group: group)
      section.contentInsets = .init(
        top: TurnRail.fade, leading: Theme.Spacing.small, bottom: TurnRail.fade, trailing: 0)
      collection = UICollectionView(
        frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout(section: section))
      super.init(frame: .zero)
      collection.backgroundColor = .clear
      collection.contentInsetAdjustmentBehavior = .never
      collection.showsVerticalScrollIndicator = false
      collection.showsHorizontalScrollIndicator = false
      collection.scrollsToTop = false
      collection.alwaysBounceVertical = true
      collection.allowsSelection = false
      collection.delegate = self
      addSubview(collection)
      layer.mask = fade.layer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: TurnRailContent, enabled: Bool, reduceMotion: Bool) {
      let previous = content
      let reloaded = previous?.turns != next.turns
      let refreshAll = reloaded || enabled != buttonsEnabled || reduceMotion != self.reduceMotion
      let marksChanged =
        previous?.markedID != next.markedID || previous?.hoveredID != next.hoveredID
      let offset = collection.contentOffset.y
      content = next
      buttonsEnabled = enabled
      self.reduceMotion = reduceMotion
      if reloaded {
        var seen: [String: Int] = [:]
        let identifiers = next.turns.map { turn in
          let occurrence = seen[turn.id, default: 0]
          seen[turn.id] = occurrence + 1
          return Item(id: turn.id, occurrence: occurrence)
        }
        if source.snapshot().itemIdentifiers != identifiers {
          var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
          snapshot.appendSections([0])
          snapshot.appendItems(identifiers)
          positioning = true
          source.apply(snapshot, animatingDifferences: false)
          positioning = false
        }
      }
      if refreshAll || marksChanged {
        let affected = Set(
          [previous?.markedID, previous?.hoveredID, next.markedID, next.hoveredID].compactMap { $0 }
        )
        for case let cell as TurnRailMobileCell in collection.visibleCells {
          if let path = collection.indexPath(for: cell),
            let id = source.itemIdentifier(for: path)?.id,
            refreshAll || affected.contains(id)
          {
            show(cell, at: path, id: id)
          }
        }
      }
      positionContent(from: offset)
    }

    private func show(_ cell: TurnRailMobileCell, at path: IndexPath, id: String) {
      guard let content, content.turns.indices.contains(path.item) else { return }
      let turn = content.turns[path.item]
      guard turn.id == id else { return }
      cell.reduceMotion = reduceMotion
      cell.show(
        turn, active: turn.id == content.markedID, hovered: turn.id == content.hoveredID,
        enabled: buttonsEnabled)
      cell.jump = { [weak self] id in
        guard let self, buttonsEnabled, let latest = self.content, latest.indices[id] != nil else {
          return
        }
        latest.jump(id)
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if collection.frame != bounds { collection.frame = bounds }
      fade.fit(bounds)
      positionContent(from: collection.contentOffset.y)
    }

    private func positionContent(from offset: CGFloat) {
      guard !positioning, let content, !collection.bounds.isEmpty,
        let target = follow.target(
          for: content, offset: offset, height: collection.bounds.height,
          scrolling: collection.isTracking || collection.isDragging || collection.isDecelerating)
      else { return }
      positioning = true
      collection.layoutIfNeeded()
      collection.setContentOffset(CGPoint(x: 0, y: target), animated: false)
      positioning = false
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      let offset = scrollView.contentOffset.y
      guard offset != lastOffset else { return }
      lastOffset = offset
      content?.offsetChanged(offset)
      if !positioning, scrollView.isTracking || scrollView.isDragging, offset < 40 {
        content?.loadOlder()
      }
    }
  }

  final class TurnRailMobileCell: UICollectionViewCell {
    private let button = UIButton(type: .custom)
    private let mark = UIView()
    var jump: ((String) -> Void)?
    var reduceMotion = false
    private var turn: TranscriptTurn?
    private var hovered = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      button.addTarget(self, action: #selector(press), for: .primaryActionTriggered)
      mark.isUserInteractionEnabled = false
      mark.layer.cornerRadius = 1
      button.addSubview(mark)
      contentView.addSubview(button)
      isAccessibilityElement = false
      accessibilityElements = [button]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ turn: TranscriptTurn, active: Bool, hovered: Bool, enabled: Bool) {
      let sameTurn = self.turn?.id == turn.id
      if self.turn != turn {
        self.turn = turn
        button.accessibilityIdentifier = TurnRailContent.identifier(turn.id)
        button.accessibilityLabel = TurnRailContent.label(turn.text)
      }
      button.isEnabled = enabled
      button.accessibilityTraits = active ? [.button, .selected] : [.button]
      if !enabled { button.accessibilityTraits.insert(.notEnabled) }
      mark.backgroundColor =
        enabled && (active || hovered) ? .label : UIColor.secondaryLabel.withAlphaComponent(0.4)
      guard self.hovered != hovered else { return }
      self.hovered = hovered
      if sameTurn, Theme.Motion.isEnabled, !reduceMotion {
        UIView.animate(
          withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]
        ) {
          self.placeMark()
        }
      } else {
        mark.layer.removeAllAnimations()
        placeMark()
      }
    }

    @objc private func press() {
      if let turn, button.isEnabled { jump?(turn.id) }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      button.frame = contentView.bounds
      placeMark()
    }

    private func placeMark() {
      let width = hovered ? TurnRail.tickWidth : TurnRail.restingTickWidth
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      mark.frame = CGRect(
        x: rtl ? button.bounds.maxX - width : 0, y: button.bounds.midY - 1, width: width, height: 2)
    }
  }
#endif
