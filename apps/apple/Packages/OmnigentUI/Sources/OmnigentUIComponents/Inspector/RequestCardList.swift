import Foundation
import OmnigentPlatform

/// Editing a local comment should survive inserting replies farther up the thread.
final class RequestCardList<Card: NativeView>: NativeSlot {
  private let stack = NativeStack(spacing: Theme.Spacing.small)
  private var ids: [String] = []
  private var cards: [String: Card] = [:]

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = stack
  }

  func show<Model: Identifiable>(_ models: [Model], make: () -> Card, update: (Card, Model) -> Void)
  where Model.ID == String {
    let next = models.map(\.id)
    if ids != next {
      ids = next
      let keep = Set(next)
      cards = cards.filter { keep.contains($0.key) }
      stack.reset()
      for id in next {
        let card = cards[id] ?? make()
        cards[id] = card
        stack.append(card)
      }
    }
    for model in models {
      if let card = cards[model.id] { update(card, model) }
    }
  }
}
