#if os(iOS)
  import UIKit

  final class TurnRailMobileTick: UIButton {
    private let mark = UIView()
    private(set) var key: TurnRailMobileTicks.Key?
    private var turn: TranscriptTurn?
    private var showsHover = false
    private var active = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      // The document exposes stable accessibility elements even when these buttons are reused.
      isAccessibilityElement = false
      mark.isUserInteractionEnabled = false
      mark.layer.cornerRadius = 1
      addSubview(mark)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ turn: TranscriptTurn, key: TurnRailMobileTicks.Key, content: TurnRailContent,
      enabled: Bool, reduceMotion: Bool
    ) {
      let active = key.id == content.markedID
      let hovered = key.id == content.hoveredID
      let sameTurn = self.key == key
      guard
        !sameTurn || self.turn != turn || self.active != active || self.showsHover != hovered
          || isEnabled != enabled
      else { return }
      self.key = key
      self.active = active
      if self.turn != turn {
        self.turn = turn
        accessibilityIdentifier = TurnRailContent.identifier(turn.id)
        accessibilityLabel = TurnRailContent.label(turn.text)
      }
      if isEnabled != enabled { isEnabled = enabled }
      mark.backgroundColor =
        enabled && (active || hovered) ? .label : UIColor.secondaryLabel.withAlphaComponent(0.4)
      guard self.showsHover != hovered else { return }
      self.showsHover = hovered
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

    func retire() {
      key = nil
      isEnabled = false
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      placeMark()
    }

    private func placeMark() {
      let width = showsHover ? TurnRail.tickWidth : TurnRail.restingTickWidth
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      mark.frame = CGRect(
        x: rtl ? bounds.maxX - width : 0, y: bounds.midY - 1, width: width, height: 2)
    }
  }

  final class TurnRailMobileElement: UIAccessibilityElement {
    let key: TurnRailMobileTicks.Key
    private(set) weak var document: TurnRailMobileTicks?

    init(key: TurnRailMobileTicks.Key, document: TurnRailMobileTicks) {
      self.key = key
      self.document = document
      super.init(accessibilityContainer: document)
      isAccessibilityElement = true
      accessibilityIdentifier = TurnRailContent.identifier(key.id)
    }

    override var accessibilityLabel: String? {
      get {
        guard let document, let index = document.index(of: key), let content = document.content
        else { return nil }
        return TurnRailContent.label(content.turns[index].text)
      }
      set { super.accessibilityLabel = newValue }
    }

    override var accessibilityTraits: UIAccessibilityTraits {
      get {
        var traits: UIAccessibilityTraits = [.button]
        if document?.content?.markedID == key.id { traits.insert(.selected) }
        if document?.buttonsEnabled != true { traits.insert(.notEnabled) }
        return traits
      }
      set { super.accessibilityTraits = newValue }
    }

    override var accessibilityFrameInContainerSpace: CGRect {
      get {
        guard let document, let index = document.index(of: key) else { return .null }
        return document.rect(at: index)
      }
      set { super.accessibilityFrameInContainerSpace = newValue }
    }

    override func accessibilityActivate() -> Bool { document?.activate(key) == true }

    override func accessibilityElementDidBecomeFocused() {
      super.accessibilityElementDidBecomeFocused()
      guard let document, let scroll = document.superview as? UIScrollView,
        let index = document.index(of: key)
      else { return }
      scroll.scrollRectToVisible(document.rect(at: index), animated: false)
    }
  }
#endif
