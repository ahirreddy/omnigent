#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Search and actions stay on screen while the collection scrolls or the keyboard opens.
  final class MobileTabOverviewBars {
    private let header = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let footer = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let add = TouchPrimaryActionButton(type: .system)
    private let done = TouchPrimaryActionButton(type: .system)
    private let count = UILabel()
    private var field: UISearchTextField?
    private var empty: UIContentUnavailableView?
    private var grid: UIView?
    private var reopen: (() -> Void)?
    private var locale: Locale?

    struct Actions {
      let newTab: () -> Void
      let done: () -> Void
      let reopen: () -> Void
    }

    func install(in view: UIView, collection: UIView, search: UISearchTextField, actions: Actions) {
      reopen = actions.reopen
      field = search
      grid = collection
      for child in [collection, header, footer] {
        child.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child)
      }
      for bar in [header, footer] { bar.cornerConfiguration = .capsule() }
      search.backgroundColor = .clear
      header.contentView.addSubview(search)
      search.translatesAutoresizingMaskIntoConstraints = false
      for child in [add, count, done] {
        child.translatesAutoresizingMaskIntoConstraints = false
        footer.contentView.addSubview(child)
      }
      add.setImage(UIImage(systemName: "plus"), for: .normal)
      add.setPreferredSymbolConfiguration(
        UIImage.SymbolConfiguration(textStyle: .title3), forImageIn: .normal)
      add.accessibilityIdentifier = "tab-overview-new"
      add.addAction(UIAction { _ in actions.newTab() }, for: .primaryActionTriggered)
      count.font = .preferredFont(forTextStyle: .headline)
      count.adjustsFontForContentSizeCategory = true
      count.textAlignment = .center
      count.lineBreakMode = .byTruncatingTail
      done.titleLabel?.font = .preferredFont(forTextStyle: .headline)
      done.titleLabel?.adjustsFontForContentSizeCategory = true
      done.accessibilityIdentifier = "tab-overview-done"
      done.addAction(UIAction { _ in actions.done() }, for: .primaryActionTriggered)
      layout(in: view, collection: collection, search: search)
    }

    private func layout(in view: UIView, collection: UIView, search: UISearchTextField) {
      let safe = view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        header.topAnchor.constraint(equalTo: search.topAnchor, constant: -4),
        header.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
        header.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
        search.topAnchor.constraint(equalTo: safe.topAnchor, constant: Theme.Spacing.small),
        search.leadingAnchor.constraint(
          equalTo: safe.leadingAnchor, constant: TabGridLayout.spacing),
        search.trailingAnchor.constraint(
          equalTo: safe.trailingAnchor, constant: -TabGridLayout.spacing),
        search.heightAnchor.constraint(equalToConstant: 36),
        header.bottomAnchor.constraint(equalTo: search.bottomAnchor, constant: 4),
        collection.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
        collection.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
        collection.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
        collection.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -4),
        footer.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
        footer.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
        footer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -6),
        footer.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
        count.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        count.topAnchor.constraint(equalTo: footer.topAnchor, constant: 8),
        done.heightAnchor.constraint(lessThanOrEqualTo: footer.heightAnchor),
        add.heightAnchor.constraint(lessThanOrEqualTo: footer.heightAnchor),
        count.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
        count.leadingAnchor.constraint(greaterThanOrEqualTo: add.trailingAnchor, constant: 4),
        count.trailingAnchor.constraint(lessThanOrEqualTo: done.leadingAnchor, constant: -4),
        add.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 6),
        add.centerYAnchor.constraint(equalTo: count.centerYAnchor),
        add.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        add.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        done.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -12),
        done.centerYAnchor.constraint(equalTo: count.centerYAnchor),
        done.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        done.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      ])
    }

    func update(
      query: String, total: Int, matches: Int, canReopen: Bool, environment: NativeViewContext
    ) {
      let locale = environment.locale
      let enabled = environment.isEnabled
      let languageChanged = self.locale != locale
      self.locale = locale
      if languageChanged {
        add.accessibilityLabel = String(localized: "New Tab", locale: locale)
        done.setTitle(String(localized: "Done", locale: locale), for: .normal)
        field?.placeholder = String(localized: "Search tabs", locale: locale)
      }
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      let label =
        trimmed.isEmpty
        ? (total == 1
          ? String(localized: "1 Tab", locale: locale)
          : String(localized: "\(total) Tabs", locale: locale))
        : String(localized: "\(matches) of \(total) Tabs", locale: locale)
      if label != count.text { count.text = label }
      field?.isEnabled = enabled
      add.isEnabled = enabled
      done.isEnabled = enabled
      if (add.menu != nil) != canReopen || (languageChanged && canReopen) {
        add.menu =
          canReopen
          ? UIMenu(children: [
            UIAction(
              title: String(localized: "Reopen Closed Tab", locale: locale),
              image: UIImage(systemName: "arrow.uturn.backward")
            ) { [weak self] _ in self?.reopen?() }
          ]) : nil
      }
      updateEmpty(query: query, show: !query.isEmpty && matches == 0, locale: locale)
    }

    private func updateEmpty(query: String, show: Bool, locale: Locale) {
      guard show, let grid, let container = grid.superview else {
        empty?.removeFromSuperview()
        empty = nil
        return
      }
      var configuration = UIContentUnavailableConfiguration.search()
      configuration.text = String(localized: "No Results for “\(query)”", locale: locale)
      if let empty {
        empty.configuration = configuration
      } else {
        let placeholder = UIContentUnavailableView(configuration: configuration)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        container.insertSubview(placeholder, aboveSubview: grid)
        NSLayoutConstraint.activate([
          placeholder.topAnchor.constraint(equalTo: grid.topAnchor),
          placeholder.bottomAnchor.constraint(equalTo: grid.bottomAnchor),
          placeholder.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
          placeholder.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
        ])
        empty = placeholder
      }
    }
  }
#endif
