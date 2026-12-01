import Observation
import QuartzCore
import SwiftUI

struct TurnRailContent {
  let turns: [TranscriptTurn]
  let indices: [String: Int]
  let activeID: String?
  let hoveredID: String?
  let jump: (String) -> Void
  let offsetChanged: (CGFloat) -> Void
  let loadOlder: () -> Void

  nonisolated static func identifier(_ id: String) -> String { "turn-rail-tick-\(id)" }
  nonisolated static func label(_ text: String) -> String {
    String(localized: "Jump to: \(text.prefix(80))")
  }

  @MainActor static func visibleRange(in viewport: CGRect, count: Int, overscan: Int) -> Range<Int>
  {
    let lower = max(0, min(count, Int(floor(viewport.minY / TurnRail.pitch)) - overscan))
    let upper = max(lower, min(count, Int(ceil(viewport.maxY / TurnRail.pitch)) + overscan))
    return lower..<upper
  }

  var documentHeight: CGFloat { 2 * TurnRail.fade + CGFloat(turns.count) * TurnRail.pitch }
  var markedID: String? { hoveredID == nil ? activeID : nil }
}

struct TurnRailFollow {
  private var firstID: String?
  private var activeID: String?
  private var activeIndex: Int?

  /// Follow a new active turn, or keep the reader's position when history is inserted above it.
  mutating func target(
    for content: TurnRailContent, offset: CGFloat, height: CGFloat, scrolling: Bool
  ) -> CGFloat? {
    guard height > 0 else { return nil }
    let index = content.activeID.flatMap { content.indices[$0] }
    defer {
      firstID = content.turns.first?.id
      activeID = content.activeID
      activeIndex = index
    }
    let changed = content.activeID != activeID || index != activeIndex
    if changed { LoopProbe.record("turn rail active", content.activeID ?? "none") }
    let prepended =
      firstID == content.turns.first?.id ? nil : firstID.flatMap { content.indices[$0] }
    let next: CGFloat
    if let index, changed,
      content.hoveredID == nil, !scrolling, content.activeID != activeID || prepended == nil
    {
      let center = TurnRail.fade + (CGFloat(index) + 0.5) * TurnRail.pitch
      next = center - height / 2
    } else if let prepended {
      next = offset + CGFloat(prepended) * TurnRail.pitch
    } else {
      return nil
    }
    let result = min(max(0, next), max(0, content.documentHeight - height))
    return result == offset ? nil : result
  }
}

@MainActor
final class TurnRailFade {
  let layer = CAGradientLayer()

  init() {
    let clear = CGColor(gray: 0, alpha: 0)
    let black = CGColor(gray: 0, alpha: 1)
    layer.colors = [clear, black, black, clear]
    layer.startPoint = CGPoint(x: 0.5, y: 0)
    layer.endPoint = CGPoint(x: 0.5, y: 1)
  }

  func fit(_ bounds: CGRect) {
    guard !bounds.isEmpty, layer.frame != bounds else { return }
    let fraction = Double(min(0.5, TurnRail.fade / bounds.height))
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.frame = bounds
    layer.locations = [0, .init(value: fraction), .init(value: 1 - fraction), 1]
    CATransaction.commit()
  }
}

/// Keeps the preview under a stationary pointer as the native viewport scrolls.
@MainActor
@Observable
final class TurnRailPointer {
  struct Hit: Equatable {
    let index: Int
    let centerY: CGFloat
  }

  private(set) var hit: Hit?
  @ObservationIgnored private var pointerY: CGFloat?
  @ObservationIgnored private var offset: CGFloat = 0
  @ObservationIgnored private var pending = false

  func move(to locationY: CGFloat?) {
    pointerY = locationY
    updateHit()
  }

  func scrolled(to offset: CGFloat) {
    self.offset = offset
    guard pointerY != nil, !pending else { return }
    pending = true
    // Native scrolling can also happen inside layout. Publish once after that pass.
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      pending = false
      updateHit()
    }
  }

  private func updateHit() {
    let next = pointerY.map { locationY in
      let index = Int(floor((locationY + offset - TurnRail.fade) / TurnRail.pitch))
      return Hit(
        index: index, centerY: TurnRail.fade + (CGFloat(index) + 0.5) * TurnRail.pitch - offset)
    }
    if hit != next { hit = next }
  }
}
