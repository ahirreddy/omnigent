import Foundation

extension TabActions {
  func newTabEntries(store: UserDefaults, locale: Locale) -> (() -> [TabMenuEntry])? {
    guard let options = newTabMenu?(), options.actions.offersLaunchers(in: options.state) else {
      return nil
    }
    return {
      options.menuEntries(preferred: PreferredTerminal.stored(in: store), locale: locale) {
        store.set($0, forKey: PreferredTerminal.key)
      }
    }
  }
}
