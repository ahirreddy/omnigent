#if os(iOS)
  import UIKit

  extension MobileRewindList.Controller: UISearchResultsUpdating, UISearchBarDelegate {
    func installNavigation() {
      definesPresentationContext = true
      let search = UISearchController(searchResultsController: nil)
      search.obscuresBackgroundDuringPresentation = false
      search.searchResultsUpdater = self
      search.searchBar.delegate = self
      navigationItem.searchController = search
      navigationItem.preferredSearchBarPlacement = .stacked
      navigationItem.hidesSearchBarWhenScrolling = false
      navigationItem.largeTitleDisplayMode = .never
      navigationItem.leftBarButtonItem = UIBarButtonItem(
        systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.cancel() })
    }

    func updateNavigation(locale: Locale, enabled: Bool) {
      navigationItem.title = String(localized: "Rewind conversation", locale: locale)
      navigationItem.searchController?.searchBar.placeholder = String(
        localized: "Rewind to a prompt\u{2026}", locale: locale)
      navigationItem.searchController?.searchBar.searchTextField.isEnabled = enabled
      navigationItem.leftBarButtonItem?.isEnabled = enabled
    }

    func updateSearchResults(for searchController: UISearchController) {
      search(searchController.searchBar.text ?? "")
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
      submitSearch()
    }
  }
#endif
