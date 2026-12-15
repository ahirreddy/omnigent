import Observation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A component catalog, pages and flows with shared preview and export settings.
public struct GalleryCatalogView {
  private let options: GalleryLaunchOptions

  /// Opens the catalog at the specified entry when one is supplied.
  public init(initialEntryID: String? = nil) {
    var options = GalleryLaunchOptions()
    options.entryID = initialEntryID
    self.init(options: options)
  }

  /// Configures the catalog with its launch and preview options.
  public init(options: GalleryLaunchOptions) { self.options = options }

  /// Builds the catalog browser and the selected preview.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    CatalogBrowser(options: options, in: context)
  }

  /// Updates the mounted browser with the current launch options and appearance.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? CatalogBrowser)?.update(options: options, in: context)
  }
}

@Observable final class CatalogSession {
  let options: GalleryLaunchOptions
  let settings = CatalogSettings()
  var selection: String?
  var search = ""
  var collapsed: Set<String> = []
  var step: String?
  var live = false
  var entry: CatalogEntry? { selection.flatMap(GalleryCatalog.entry) }
  var results: [CatalogEntry] { GalleryCatalog.search(GalleryCatalog.entries, query: search) }

  init(options: GalleryLaunchOptions) {
    self.options = options
    selection =
      options.entryID.flatMap(GalleryCatalog.entry)?.id ?? GalleryCatalog.entries.first?.id
    step = options.stateID
    if let screen = options.device.flatMap(CatalogScreen.init(id:)) {
      settings.device = screen.device
      settings.isLandscape = screen.isLandscape
      settings.isUnfolded = screen.isUnfolded
    }
    settings.showsFrame = options.frames
  }

  func choose(_ entry: CatalogEntry) {
    guard entry.id != selection else { return }
    selection = entry.id
    step = entry.state(options.stateID)?.id
    live = false
  }
}

private final class CatalogBrowser: NativeLayoutView {
  private var session: CatalogSession
  private var inspectorModel: CatalogInspector
  private var context: NativeViewContext
  private let sidebar = NativeSlot()
  private let inspector = NativeSlot()
  private let main = NativeSlot()
  private var showsSidebar = true
  private var showsInspector = true

  init(options: GalleryLaunchOptions, in context: NativeViewContext) {
    let session = CatalogSession(options: options)
    self.session = session
    inspectorModel = CatalogInspector(session: session)
    self.context = context
    super.init(frame: .zero)
    identify("gallery")
    for pane in [sidebar, main, inspector] { addSubview(pane) }
    update(options: options, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func update(options: GalleryLaunchOptions, in context: NativeViewContext) {
    if options != session.options {
      session = CatalogSession(options: options)
      inspectorModel = CatalogInspector(session: session)
    }
    self.context = context
    self.context.presentationAnchor = self
    sidebar.content = CatalogSidebar(session: session).makeView(in: self.context)
    inspector.content = inspectorModel.makeView(in: self.context)
    let column = NativeStack()
    column.append(toolbar())
    column.append(contentDivider())
    column.append(CatalogEntryDetail(session: session, in: self.context), share: 1)
    main.content = column
  }

  private func toolbar() -> NativeView {
    let bar = NativeStack(.horizontal, spacing: 8, insets: .init(horizontal: 12, vertical: 6))
    let list = ContentAction("Gallery", symbol: "sidebar.left", in: context) { [weak self] in
      self?.toggleSidebar()
    }
    bar.append(list)
    bar.appendSpace()
    #if os(macOS)
      let title = "Open in Window"
      let symbol = "macwindow.badge.plus"
    #else
      let title = "Full Screen"
      let symbol = "arrow.up.left.and.arrow.down.right"
    #endif
    let open = ContentAction(title, symbol: symbol, iconOnly: true, in: context) { [weak self] in
      guard let self else { return }
      self.session.openState(in: self.context)
    }
    open.identify("gallery-open-full")
    open.explain("Show this state at full size with the window's own chrome")
    bar.append(open)
    let toggle = ContentAction(
      "Gallery Controls", symbol: "slider.horizontal.3", iconOnly: true, in: context
    ) { [weak self] in
      self?.toggleInspector()
    }
    toggle.identify("gallery-inspector-toggle")
    toggle.explain("Show or hide appearance, device and export controls")
    bar.append(toggle)
    return bar
  }

  private func toggleSidebar() {
    if bounds.width < 710 {
      context.presentSheet("Gallery") { [session] context in
        CatalogSidebar(session: session).makeView(in: context, afterSelection: context.dismiss)
      }
    } else {
      showsSidebar.toggle()
      requestLayout()
    }
  }

  private func toggleInspector() {
    if bounds.width < 990 {
      context.presentSheet("Gallery Controls") { [inspectorModel] in inspectorModel.makeView(in: $0)
      }
    } else {
      showsInspector.toggle()
      requestLayout()
    }
  }

  override func arrange(in rect: CGRect) {
    let left: CGFloat = showsSidebar && rect.width >= 710 ? 260 : 0
    let right: CGFloat = showsInspector && rect.width >= 990 ? 280 : 0
    sidebar.isHidden = left == 0
    inspector.isHidden = right == 0
    let rtl = isLayoutRightToLeft
    sidebar.place(in: CGRect(x: rtl ? rect.maxX - left : 0, y: 0, width: left, height: rect.height))
    main.place(
      in: CGRect(x: rtl ? right : left, y: 0, width: rect.width - left - right, height: rect.height)
    )
    inspector.place(
      in: CGRect(x: rtl ? 0 : rect.maxX - right, y: 0, width: right, height: rect.height))
  }
}

struct CatalogSidebar {
  let session: CatalogSession

  static func summary(_ entries: [CatalogEntry]) -> String {
    CatalogSection.allCases.map { section in
      "\(entries.count { $0.section == section }) \(section.title.lowercased())"
    }.joined(separator: ", ")
  }

  func makeView(in context: NativeViewContext, afterSelection: @escaping @MainActor () -> Void = {})
    -> NativeView
  {
    let search = NativeSlot()
    let text = NativeValue(get: { session.search }, set: { session.search = $0 })
    let field = SearchField(
      "Components, pages, flows", text: text, identifier: "gallery-search",
      submit: {
        guard let result = session.results.first else { return }
        session.choose(result)
        afterSelection()
      })
    search.mount(field, in: context)
    let column = NativeStack(
      spacing: 12, insets: .init(10), views: [context.formHeading("Gallery"), search])
    let items = ObservedContent { groups(in: context, afterSelection: afterSelection) }
    column.append(NativeScrollPane(content: items), share: 1)
    column.backdrop = ThemeBackdrop(.card(tint: .surface), in: context, radius: 0)
    return column
  }

  private func groups(
    in context: NativeViewContext, afterSelection: @escaping @MainActor () -> Void
  ) -> NativeView {
    let entries = session.results
    guard !entries.isEmpty else { return context.formDetail("No Results") }
    let sections = NativeStack(spacing: 12)
    for section in CatalogSection.allCases {
      let groups = GalleryCatalog.groups(entries, section: section)
      guard !groups.isEmpty else { continue }
      let count = groups.reduce(0) { $0 + $1.entries.count }
      sections.append(context.formHeading("\(section.title) · \(count)"))
      for group in groups {
        let key = "\(section.rawValue).\(group.area.rawValue)"
        let expanded = !session.search.isEmpty || !session.collapsed.contains(key)
        let toggle = ContentAction(
          group.area.title, symbol: expanded ? "chevron.down" : "chevron.forward", in: context
        ) {
          if expanded { session.collapsed.insert(key) } else { session.collapsed.remove(key) }
        }
        sections.append(toggle)
        if expanded {
          let rows = NativeStack(spacing: 3, insets: .init(leading: 16))
          for entry in group.entries {
            let action = ContentAction(entry.title, symbol: entry.systemImage, in: context) {
              session.choose(entry)
              afterSelection()
            }
            action.identify("gallery-entry-\(entry.id)")
            let selected = entry.id == session.selection
            #if os(macOS)
              action.alignment = .left
              action.state = selected ? .on : .off
            #else
              action.contentHorizontalAlignment = .leading
              action.isSelected = selected
            #endif
            let background = NativeStack(views: [action])
            if selected {
              background.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: 6)
            }
            rows.append(background)
          }
          sections.append(rows)
        }
      }
    }
    return sections
  }
}
