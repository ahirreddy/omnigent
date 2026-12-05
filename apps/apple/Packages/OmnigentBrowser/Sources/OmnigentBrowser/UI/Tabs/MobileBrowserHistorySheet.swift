#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileBrowserHistorySheet: UIViewControllerRepresentable {
    let store: BrowserHistoryStore
    let open: (URL, Bool) -> Void
    let clearData: (() -> Void)?
    let dismiss: () -> Void

    func makeUIViewController(context: Context) -> MobileHistoryController {
      MobileHistoryController(sheet: self)
    }

    func updateUIViewController(_ controller: MobileHistoryController, context: Context) {
      controller.update(self, environment: context.environment)
    }
  }

  final class MobileHistoryController: UIViewController, UITextFieldDelegate {
    private var sheet: MobileBrowserHistorySheet
    private let search = UISearchTextField()
    private let table = MobileHistoryTable()
    private let remove = UIButton(type: .system)
    private let clear = UIButton(type: .system)
    private let done = UIButton(type: .system)
    private let heading = UILabel()
    private let error = UILabel()
    private let footer = UIStackView()
    private let content = UIStackView()
    private var keyboardBound: NSLayoutConstraint?
    private var calendar = Calendar.current
    private var locale = Locale.current

    init(sheet: MobileBrowserHistorySheet) {
      self.sheet = sheet
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemGroupedBackground
      view.accessibilityIdentifier = "browser.history"
      heading.font = .preferredFont(forTextStyle: .title2)
      heading.adjustsFontForContentSizeCategory = true
      heading.accessibilityTraits.insert(.header)
      search.accessibilityIdentifier = "browser.history.search"
      search.delegate = self
      search.clearButtonMode = .whileEditing
      search.autocorrectionType = .no
      search.addTarget(self, action: #selector(changeQuery), for: .editingChanged)
      configure(done) { [weak self] in self?.sheet.dismiss() }
      configure(clear) { [weak self] in self?.sheet.clearData?() }
      clear.accessibilityIdentifier = "browser.history.clear"
      configure(remove) { [weak self] in self?.removeSelected() }
      remove.isEnabled = false
      table.selectionChanged = { [weak self] selected in self?.remove.isEnabled = !selected.isEmpty
      }
      table.performAction = { [weak self] action, id in self?.perform(action, id: id) ?? false }
      error.numberOfLines = 0
      error.font = .preferredFont(forTextStyle: .caption1)
      error.adjustsFontForContentSizeCategory = true
      error.textColor = .systemRed
      addKeyCommand(UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(finish)))
      installLayout()
    }

    private func installLayout() {
      footer.addArrangedSubview(remove)
      footer.addArrangedSubview(clear)
      footer.spacing = 8
      let title = UIStackView(arrangedSubviews: [heading, done])
      title.alignment = .center
      title.spacing = 8
      done.setContentHuggingPriority(.required, for: .horizontal)
      let header = UIStackView(arrangedSubviews: [title, search])
      header.axis = .vertical
      header.spacing = 4
      let bottom = UIStackView(arrangedSubviews: [error, footer])
      bottom.axis = .vertical
      for stack in [header, bottom] {
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 4, leading: 16, bottom: 4, trailing: 16)
      }
      for item in [header, table, bottom] { content.addArrangedSubview(item) }
      content.axis = .vertical
      content.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(content)
      let safe = view.safeAreaLayoutGuide
      let bottomAnchor = content.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
      bottomAnchor.priority = .defaultHigh
      NSLayoutConstraint.activate([
        content.topAnchor.constraint(equalTo: safe.topAnchor),
        bottomAnchor,
        content.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
        content.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
        search.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      ])

    }

    private func configure(_ button: UIButton, action: @escaping () -> Void) {
      button.titleLabel?.font = .preferredFont(forTextStyle: .body)
      button.titleLabel?.adjustsFontForContentSizeCategory = true
      button.titleLabel?.numberOfLines = 0
      button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }

    override func viewWillLayoutSubviews() {
      super.viewWillLayoutSubviews()
      let width = view.safeAreaLayoutGuide.layoutFrame.width - 32
      let fitting =
        [remove, clear].filter { !$0.isHidden }.reduce(CGFloat.zero) {
          $0 + $1.intrinsicContentSize.width
        } + footer.spacing
      footer.axis = fitting > width ? .vertical : .horizontal
      footer.distribution = footer.axis == .vertical ? .fill : .equalSpacing
    }

    func update(_ next: MobileBrowserHistorySheet, environment: EnvironmentValues) {
      loadViewIfNeeded()
      let profileChanged = sheet.store !== next.store
      sheet = next
      if profileChanged {
        search.text = ""
        table.clearSelection()
      }
      var grouping = environment.calendar
      grouping.timeZone = environment.timeZone
      clear.isHidden = next.clearData == nil
      guard
        profileChanged || heading.text == nil || calendar != grouping
          || locale != environment.locale
      else { return }
      calendar = grouping
      locale = environment.locale
      heading.text = String(localized: "History", locale: locale)
      search.placeholder = String(localized: "Search history", locale: locale)
      done.setTitle(String(localized: "Done", locale: locale), for: .normal)
      remove.setTitle(String(localized: "Remove Selected", locale: locale), for: .normal)
      clear.setTitle(String(localized: "Clear Browsing Data…", locale: locale), for: .normal)
      view.setNeedsLayout()
      setNeedsUpdateProperties()
    }

    override func updateProperties() {
      super.updateProperties()
      let store = sheet.store
      let query = search.text ?? ""
      let visits = store.visits(matching: query)
      table.update(visits, calendar: calendar, locale: locale)
      if visits.isEmpty {
        var empty = UIContentUnavailableConfiguration.empty()
        empty.image = UIImage(systemName: "clock.arrow.circlepath")
        empty.text =
          query.isEmpty
          ? String(localized: "No History", locale: locale)
          : String(localized: "No Matches", locale: locale)
        if let placeholder = table.backgroundView as? UIContentUnavailableView {
          placeholder.configuration = empty
        } else {
          table.backgroundView = UIContentUnavailableView(configuration: empty)
        }
      } else {
        table.backgroundView = nil
      }
      error.text = store.lastError?.localizedDescription
      error.isHidden = error.text == nil
    }

    @objc private func changeQuery() { setNeedsUpdateProperties() }

    func textFieldDidBeginEditing(_ textField: UITextField) {
      // Attaching a keyboard guide loads the keyboard services on first use.
      if keyboardBound == nil {
        keyboardBound = content.bottomAnchor.constraint(
          lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor)
        keyboardBound?.isActive = true
      }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      textField.resignFirstResponder()
      return true
    }

    @objc private func finish() {
      if search.isFirstResponder { search.resignFirstResponder() } else { sheet.dismiss() }
    }

    private func removeSelected() {
      sheet.store.remove(visitIDs: table.selection)
      table.clearSelection()
    }

    private func perform(_ action: HistoryVisitAction, id: UUID) -> Bool {
      guard let visit = sheet.store.visits.first(where: { $0.id == id }) else { return false }
      switch action {
      case .open, .newTab:
        sheet.open(visit.url, action == .newTab)
        if action == .open { sheet.dismiss() }
      case .remove:
        sheet.store.remove(visitIDs: [id])
      }
      return true
    }
  }
#endif
