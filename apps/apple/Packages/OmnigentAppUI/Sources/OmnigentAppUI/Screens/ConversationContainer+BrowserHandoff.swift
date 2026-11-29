import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

extension ConversationContainer {
  var decisionBrowserAction: DecisionBrowserAction? {
    guard let open = tabRoutes?.openBrowserHandoff else { return nil }
    return DecisionBrowserAction { id in
      guard let card = conversation.decisions.cards.first(where: { $0.id == id }),
        let page = card.browserHandoff
      else { return }
      open(card.targetSessionId, page.tabId, page.remote)
    }
  }
}
