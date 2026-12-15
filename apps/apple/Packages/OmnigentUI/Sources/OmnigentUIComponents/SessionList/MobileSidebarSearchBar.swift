#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobileSidebarSearchBar: NativeControlConfiguration {
    let text: String
    let relay: SearchTextRelay

    func makeCoordinator() -> Coordinator { Coordinator(relay) }

    typealias Control = UISearchBar
    func makeControl(context: Context) -> UISearchBar {
      let bar = UISearchBar()
      bar.searchBarStyle = .minimal
      bar.autocapitalizationType = .none
      bar.autocorrectionType = .no
      bar.searchTextField.adjustsFontForContentSizeCategory = true
      bar.searchTextField.accessibilityIdentifier = "sidebar-session-search"
      bar.delegate = context.coordinator
      return bar
    }

    func measure(_ proposal: ControlSizeLimit, control bar: UISearchBar, context: Context)
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      let size = bar.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      return CGSize(width: width, height: max(Theme.Control.target, size.height))
    }

    func refresh(_ bar: UISearchBar, context: Context) {
      let environment = context.environment
      let field = bar.searchTextField
      let prompt = String(localized: "Search sessions", locale: environment.locale)
      let direction: UISemanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      if bar.semanticContentAttribute != direction { bar.semanticContentAttribute = direction }
      let size = environment.dynamicTypeSize.category
      if bar.traitCollection.preferredContentSizeCategory != size {
        bar.traitOverrides.preferredContentSizeCategory = size
      }
      if bar.placeholder != prompt {
        bar.placeholder = prompt
        field.accessibilityLabel = prompt
      }
      if field.isEnabled != environment.isEnabled { field.isEnabled = environment.isEnabled }
      if bar.text != text, field.markedTextRange == nil { bar.text = text }
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
      private let relay: SearchTextRelay

      init(_ relay: SearchTextRelay) { self.relay = relay }

      func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        if relay.latest.wrappedValue != searchText { relay.latest.wrappedValue = searchText }
      }

      func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
        searchBar.setShowsCancelButton(true, animated: true)
      }

      func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
        searchBar.setShowsCancelButton(false, animated: true)
      }

      func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        let field = searchBar.searchTextField
        if field.markedTextRange != nil {
          field.unmarkText()
        } else {
          field.resignFirstResponder()
        }
      }

      func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        searchBar.text = ""
        self.searchBar(searchBar, textDidChange: "")
        searchBar.searchTextField.resignFirstResponder()
      }
    }
  }
#endif
