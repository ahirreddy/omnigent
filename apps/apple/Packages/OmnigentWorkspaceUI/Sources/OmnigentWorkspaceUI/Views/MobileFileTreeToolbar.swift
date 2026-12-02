#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileFileTreeToolbar: UIViewRepresentable {
    let model: FileTreeModel
    let root: String
    let showsFilters: Bool
    let folderMenu: FileTreeFolderMenu
    let folderDraft: String?
    let isRefreshing: Bool
    let refresh: () -> Void
    let openFolder: (String) -> Void
    let cancelFolder: () -> Void

    func makeUIView(context: Context) -> MobileFileTreeControls { MobileFileTreeControls() }

    func updateUIView(_ view: MobileFileTreeControls, context: Context) {
      view.show(self, direction: context.environment.layoutDirection)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, uiView: MobileFileTreeControls, context: Context
    ) -> CGSize? {
      let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 300
      return CGSize(
        width: width,
        height: uiView.height(
          width: width, root: !root.isEmpty, folder: folderDraft != nil, filters: showsFilters,
          folderMenu: folderMenu.isAvailable))
    }
  }

  final class MobileFileTreeControls: UIView, UITextFieldDelegate {
    let rootLabel = UILabel()
    let search = UITextField()
    let include = UITextField()
    let exclude = UITextField()
    let path = UITextField()
    let filters = UIButton(type: .system)
    let order = MobileFileTreeMenuButton()
    let hiddenFiles = UIButton(type: .system)
    let refresh = UIButton(type: .system)
    let folder = MobileFileTreeMenuButton()
    let open = UIButton(type: .system)
    let cancel = UIButton(type: .system)
    private var content: MobileFileTreeToolbar?
    private var focusFolder = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      rootLabel.font = .preferredFont(forTextStyle: .caption1)
      rootLabel.adjustsFontForContentSizeCategory = true
      rootLabel.lineBreakMode = .byTruncatingHead
      rootLabel.accessibilityIdentifier = "workspace.tree.root"
      addSubview(rootLabel)
      field(search, "workspace.tree.filter", String(localized: "Find files by name"))
      field(
        include, "workspace.tree.include", String(localized: "Files to include, e.g. src/**, *.ts"))
      field(
        exclude, "workspace.tree.exclude", String(localized: "Files to exclude, e.g. **/test/**"))
      field(path, "workspace.tree.folderPath", String(localized: "Folder path"))
      search.returnKeyType = .search
      path.returnKeyType = .go
      button(
        filters, "searchFilters", String(localized: "Search filters"),
        "line.3.horizontal.decrease.circle")
      button(order, "sort", String(localized: "Sort files"), "arrow.up.arrow.down")
      button(hiddenFiles, "hidden", String(localized: "Show hidden files"), "eye")
      button(refresh, "refresh", String(localized: "Refresh files"), "arrow.clockwise")
      button(folder, "folder", String(localized: "Folder actions"), "folder")
      filters.setImage(
        UIImage(systemName: "line.3.horizontal.decrease.circle.fill"), for: .selected)
      hiddenFiles.setImage(UIImage(systemName: "eye.slash"), for: .selected)
      for (button, title) in [
        (open, String(localized: "Open")), (cancel, String(localized: "Cancel")),
      ] {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .preferredFont(forTextStyle: .callout)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        connect(button)
        addSubview(button)
      }
      order.commands = { [weak self] in
        guard let model = self?.content?.model else { return [] }
        return FileTreeSort.allCases.map { sort in
          FileTreeToolbarCommand(
            title: sort.title, symbol: sort.symbol, selected: sort == model.sort
          ) { model.sort = sort }
        }
      }
      folder.commands = { [weak self] in self?.content?.folderMenu.items ?? [] }
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(metricsChanged))
    }
    @objc private func metricsChanged() {
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }
    required init?(coder: NSCoder) { nil }

    private func field(_ field: UITextField, _ id: String, _ placeholder: String) {
      field.borderStyle = .roundedRect
      field.placeholder = placeholder
      field.font = .preferredFont(forTextStyle: .body)
      field.adjustsFontForContentSizeCategory = true
      field.autocorrectionType = .no
      field.autocapitalizationType = .none
      field.accessibilityIdentifier = id
      field.accessibilityLabel = placeholder
      field.delegate = self
      field.addTarget(self, action: #selector(edited(_:)), for: .editingChanged)
      addSubview(field)
    }
    private func button(_ button: UIButton, _ id: String, _ name: String, _ symbol: String) {
      button.accessibilityIdentifier = "workspace.tree." + id
      button.accessibilityLabel = name
      button.setImage(UIImage(systemName: symbol), for: .normal)
      if !(button is MobileFileTreeMenuButton) {
        connect(button)
      }
      addSubview(button)
    }

    private func connect(_ button: UIButton) {
      button.addTarget(self, action: #selector(pressed(_:)), for: .primaryActionTriggered)
      button.accessibilityActivateBlock = { [weak button] in
        guard let button, button.isEnabled, !button.isHidden else { return false }
        button.performPrimaryAction()
        return true
      }
    }

    func show(_ next: MobileFileTreeToolbar, direction: LayoutDirection) {
      let hadFolder = content?.folderDraft != nil
      content = next
      let model = next.model
      let uiDirection: UISemanticContentAttribute =
        direction == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      let entering = next.folderDraft != nil
      let hasMenu = next.folderMenu.isAvailable
      let layoutChanged =
        semanticContentAttribute != uiDirection || rootLabel.isHidden != next.root.isEmpty
        || folder.isHidden == hasMenu || path.isHidden == entering
        || include.isHidden == next.showsFilters
      if semanticContentAttribute != uiDirection { semanticContentAttribute = uiDirection }
      if rootLabel.text != next.root { rootLabel.text = next.root }
      rootLabel.isHidden = next.root.isEmpty
      folder.isHidden = !hasMenu
      for field in [include, exclude] {
        if !next.showsFilters && field.isFirstResponder { field.resignFirstResponder() }
        field.isHidden = !next.showsFilters
      }
      showFolder(next.folderDraft, wasShowing: hadFolder)
      for (field, value) in [
        (search, model.filter), (include, model.include), (exclude, model.exclude),
      ] {
        if field.text != value && field.markedTextRange == nil { field.text = value }
      }
      filters.isSelected = next.showsFilters
      filters.accessibilityValue =
        next.showsFilters ? String(localized: "On") : String(localized: "Off")
      hiddenFiles.isSelected = model.showsHidden
      hiddenFiles.accessibilityLabel =
        model.showsHidden
        ? String(localized: "Hide hidden files") : String(localized: "Show hidden files")
      order.accessibilityLabel = String(localized: "Sort files: \(model.sort.title)")
      refresh.isEnabled = !next.isRefreshing
      if layoutChanged {
        accessibilityElements = [
          rootLabel, search, filters, order, hiddenFiles, refresh, folder, path, open, cancel,
          include, exclude,
        ]
        .filter { !$0.isHidden }
        invalidateIntrinsicContentSize()
        setNeedsLayout()
      }
    }

    private func showFolder(_ draft: String?, wasShowing: Bool) {
      let entering = draft != nil
      for view in [path, open, cancel] { view.isHidden = !entering }
      if entering && !wasShowing {
        path.text = draft
        focusFolder = true
        requestFolderFocus()
      } else if !entering {
        focusFolder = false
        if path.isFirstResponder { path.resignFirstResponder() }
      }
    }

    @objc private func edited(_ field: UITextField) {
      guard let model = content?.model else { return }
      let text = field.text ?? ""
      switch field {
      case search: model.filter = text
      case include: model.include = text
      case exclude: model.exclude = text
      default: break
      }
    }
    @objc private func pressed(_ button: UIButton) {
      guard let content else { return }
      switch button {
      case filters: content.model.showsSearchFilters.toggle()
      case hiddenFiles: content.model.showsHidden.toggle()
      case refresh:
        if refresh.isEnabled {
          refresh.isEnabled = false
          content.refresh()
        }
      case open: content.openFolder(path.text ?? "")
      case cancel: content.cancelFolder()
      default: break
      }
    }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      if textField === search, let model = content?.model { Task { await model.searchNow() } }
      if textField === path { content?.openFolder(path.text ?? "") }
      textField.resignFirstResponder()
      return false
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil { requestFolderFocus() }
    }
    private func requestFolderFocus() {
      guard focusFolder, window != nil else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self, focusFolder, !path.isHidden, window != nil else { return }
        focusFolder = false
        path.becomeFirstResponder()
      }
    }
  }
#endif
