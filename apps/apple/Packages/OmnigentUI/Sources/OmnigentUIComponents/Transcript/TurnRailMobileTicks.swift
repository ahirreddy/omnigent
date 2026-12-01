#if os(iOS)
  import UIKit

  final class TurnRailMobileTicks: UIView {
    struct Key: Hashable {
      let id: String
      let occurrence: Int
    }

    private(set) var content: TurnRailContent?
    private(set) var buttonsEnabled = true
    private var reduceMotion = false
    private var repeats: [Int: Key] = [:]
    private var repeatIndices: [Key: Int] = [:]
    private var buttons: [Key: TurnRailMobileTick] = [:]
    private var spare: [TurnRailMobileTick] = []
    private var accessible: [Key: TurnRailMobileElement] = [:]
    private var drawnRange: Range<Int>?
    private var lastRTL = false
    private static let overscan = 4

    override init(frame: CGRect) {
      super.init(frame: frame)
      isAccessibilityElement = false
      accessibilityContainerType = .list
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: TurnRailContent, enabled: Bool, reduceMotion: Bool) {
      let changed = next.turns != content?.turns
      if changed || next.markedID != content?.markedID || next.hoveredID != content?.hoveredID
        || enabled != buttonsEnabled || reduceMotion != self.reduceMotion
      {
        drawnRange = nil
      }
      content = next
      buttonsEnabled = enabled
      self.reduceMotion = reduceMotion
      if changed {
        indexRepeatedTurns(in: next)
        if !accessible.isEmpty { accessible = accessible.filter { index(of: $0.key) != nil } }
      }
    }

    private func indexRepeatedTurns(in content: TurnRailContent) {
      repeats.removeAll(keepingCapacity: true)
      repeatIndices.removeAll(keepingCapacity: true)
      guard content.indices.count != content.turns.count else { return }
      var counts: [String: Int] = [:]
      for (index, turn) in content.turns.enumerated() where content.indices[turn.id] != index {
        counts[turn.id, default: 0] += 1
        let key = Key(id: turn.id, occurrence: counts[turn.id, default: 0])
        repeats[index] = key
        repeatIndices[key] = index
      }
    }

    private func key(at index: Int, in content: TurnRailContent) -> Key {
      repeats[index] ?? Key(id: content.turns[index].id, occurrence: 0)
    }

    func index(of key: Key) -> Int? {
      key.occurrence == 0 ? content?.indices[key.id] : repeatIndices[key]
    }

    func rect(at index: Int) -> CGRect {
      CGRect(
        x: effectiveUserInterfaceLayoutDirection == .rightToLeft ? 0 : Theme.Spacing.small,
        y: TurnRail.fade + CGFloat(index) * TurnRail.pitch, width: TurnRail.tickWidth,
        height: TurnRail.pitch)
    }

    func tile(in viewport: CGRect) {
      guard let content else { return }
      let range = TurnRailContent.visibleRange(
        in: viewport.offsetBy(dx: 0, dy: -TurnRail.fade), count: content.turns.count,
        overscan: Self.overscan)
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      guard drawnRange != range || lastRTL != rtl else { return }
      drawnRange = range
      lastRTL = rtl
      let visible = Set(range.map { key(at: $0, in: content) })
      for key in buttons.keys.filter({ !visible.contains($0) }) {
        guard let button = buttons[key] else { continue }
        if button.isFocused, let index = index(of: key) {
          button.frame = rect(at: index)
          button.show(
            content.turns[index], key: key, content: content, enabled: buttonsEnabled,
            reduceMotion: reduceMotion)
          continue
        }
        buttons.removeValue(forKey: key)
        button.retire()
        button.removeFromSuperview()
        if spare.count < visible.count { spare.append(button) }
      }
      for index in range {
        let key = key(at: index, in: content)
        let button = buttons[key] ?? spare.popLast() ?? makeButton()
        if button.superview == nil {
          addSubview(button)
          buttons[key] = button
        }
        let frame = rect(at: index)
        if button.frame != frame { button.frame = frame }
        button.show(
          content.turns[index], key: key, content: content, enabled: buttonsEnabled,
          reduceMotion: reduceMotion)
      }
    }

    private func makeButton() -> TurnRailMobileTick {
      let button = TurnRailMobileTick(frame: .zero)
      button.addTarget(self, action: #selector(press(_:)), for: .primaryActionTriggered)
      return button
    }

    @objc private func press(_ sender: TurnRailMobileTick) {
      if let key = sender.key { _ = activate(key) }
    }

    func activate(_ key: Key) -> Bool {
      guard buttonsEnabled, index(of: key) != nil, let content else { return false }
      content.jump(key.id)
      return true
    }

    override func accessibilityElementCount() -> Int { content?.turns.count ?? 0 }

    override func accessibilityElement(at index: Int) -> Any? {
      guard let content, content.turns.indices.contains(index) else { return nil }
      let key = key(at: index, in: content)
      if let element = accessible[key] { return element }
      let element = TurnRailMobileElement(key: key, document: self)
      accessible[key] = element
      return element
    }

    override func index(ofAccessibilityElement element: Any) -> Int {
      guard let element = element as? TurnRailMobileElement, element.document === self else {
        return NSNotFound
      }
      return index(of: element.key) ?? NSNotFound
    }
  }
#endif
