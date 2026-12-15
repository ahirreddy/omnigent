import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Each path component opens a tree with that item selected beside its siblings.
final class WorkspaceFileBreadcrumbs: WorkspaceSurface {
  private let strip = WorkspaceStrip(frame: .zero)
  private let popover = WorkspacePopover()
  private var reveal: Task<Void, Never>?
  private var items: [(String, WorkspaceButton)] = []
  private var components: [NativeView] = []
  private var browser: WorkspaceBrowserModel?
  private var path = ""

  static func segments(_ path: String) -> [String] {
    var prefix = path.hasPrefix("/") ? "/" : ""
    return path.split(separator: "/").map { name in
      prefix = prefix.isEmpty || prefix == "/" ? prefix + name : "\(prefix)/\(name)"
      return prefix
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(strip)
    strip.alignsToEnd = true
    identify("workspace.breadcrumbs", label: "File path")
    #if os(macOS)
      strip.scroll.hasHorizontalScroller = false
    #else
      strip.scroll.showsHorizontalScrollIndicator = false
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func attached(_ visible: Bool) {
    if !visible { popover.close() }
  }

  func show(_ model: WorkspaceBrowserModel, path: String, context: NativeViewContext) {
    use(context)
    strip.use(context)
    if browser !== model || self.path != path {
      popover.close()
      browser = model
      self.path = path
      for view in components { view.removeFromSuperview() }
      components = []
      items = []
      for segment in Self.segments(path) { add(segment) }
    }
    for (segment, button) in items {
      button.isEnabled = context.isEnabled
      #if os(macOS)
        let menu = NSMenu()
        for command in commands(segment) {
          menu.addItem(WorkspaceMenuItem(title: command.title, perform: command.perform))
        }
        button.menu = menu
      #endif
    }
    invalidateIntrinsicContentSize()
  }

  private func add(_ segment: String) {
    if segment.contains("/") {
      let chevron = WorkspaceSymbol()
      chevron.show(symbol: "chevron.forward")
      strip.document.addSubview(chevron)
      components.append(chevron)
    }
    let name = WorkspacePaths.name(of: segment)
    let button = WorkspaceButton(name, id: "workspace.breadcrumb." + segment)
    button.invoke = { [weak self, weak button] in
      guard let button else { return }
      self?.open(segment, from: button)
    }
    let help = "Show items beside " + name
    #if os(macOS)
      button.toolTip = help
      button.isBordered = false
      button.font = .preferredFont(forTextStyle: .caption1)
      button.contentTintColor = .secondaryLabelColor
    #else
      button.accessibilityHint = help
      button.configuration?.contentInsets = .zero
      button.configuration?.titleTextAttributesTransformer =
        UIConfigurationTextAttributesTransformer { input in
          var attributes = input
          attributes.font = .preferredFont(forTextStyle: .caption1)
          return attributes
        }
      button.addInteraction(UIContextMenuInteraction(delegate: self))
    #endif
    items.append((segment, button))
    components.append(button)
    strip.document.addSubview(button)
  }

  private func commands(_ segment: String) -> [WorkspaceCommand] {
    let title = segment.hasPrefix("/") ? "Copy Path" : "Copy Relative Path"
    var commands = [WorkspaceCommand(title: title) { WorkspacePlatform.copy(segment) }]
    if let browser, segment != path && segment != browser.tree.root {
      commands.append(
        WorkspaceCommand(title: "Show Folder as Tree Root") {
          Task { await browser.tree.showFolder(segment) }
        })
    }
    return commands
  }

  private func open(_ segment: String, from button: WorkspaceButton) {
    guard let browser else { return }
    let tree = FileTreeModel(source: browser.source, root: WorkspacePaths.directory(of: segment))
    let menu = FileTreeView(
      model: tree, source: browser.source, actions: .none
    ) { [weak self] entry in
      self?.popover.close()
      Task { await browser.chooseFile(entry.path) }
    }
    popover.present(
      menu.makeView(in: context), size: CGSize(width: 320, height: 360),
      from: button
    ) { [weak self] in
      self?.reveal?.cancel()
      self?.reveal = nil
    }
    reveal = Task { await tree.reveal(segment) }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = components.reduce(CGFloat(0)) { $0 + itemWidth($1) + 3 }
    let height = items.map { $0.1.intrinsicContentSize.height }.max() ?? 0
    return CGSize(width: max(0, width - 3), height: max(16, ceil(height)))
  }

  private func itemWidth(_ view: NativeView) -> CGFloat {
    view is WorkspaceButton ? ceil(view.intrinsicContentSize.width) : 9
  }

  override func placeContents() {
    strip.documentWidth = max(bounds.width, intrinsicContentSize.width)
    strip.place(in: bounds)
    var left: CGFloat = 0
    for view in components {
      let width = itemWidth(view)
      view.place(
        x: rtl ? strip.documentWidth - left - width : left,
        y: 0, width: width, height: bounds.height)
      left += width + 3
    }
  }
}

#if os(iOS)
  extension WorkspaceFileBreadcrumbs: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction,
      configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let (segment, _) = items.first(where: { $0.1 === interaction.view }) else { return nil }
      let actions = commands(segment)
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        UIMenu(
          children: actions.map { command in
            UIAction(title: command.title) { _ in command.perform() }
          })
      }
    }
  }
#endif
