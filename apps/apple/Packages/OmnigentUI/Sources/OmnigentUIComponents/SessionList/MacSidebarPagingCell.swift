#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// The scoped server search and paging actions at the end of the sessions table.
  final class MacSidebarPagingCell: NSTableCellView {
    private let search = NSButton()
    private let more = NSButton()
    private let spinner = NSProgressIndicator()
    private struct Appearance: Equatable {
      let search: Bool
      let title: String?
      let loaded: Int?
      let loading: Bool
      let enabled: Bool
      let size: CGFloat
      let bold: Bool
      let direction: InterfaceDirection
    }

    private var rendered: Appearance?
    private var commands = SidebarPagingCommands()
    private var appeared = false
    private var shouldContinue = false
    private var lastRead: Int?
    private var request: Task<Void, Never>?

    static func reusing(in table: NSTableView) -> MacSidebarPagingCell {
      let id = NSUserInterfaceItemIdentifier("sidebar-paging")
      let cell =
        table.makeView(withIdentifier: id, owner: nil) as? MacSidebarPagingCell
        ?? MacSidebarPagingCell()
      cell.identifier = id
      return cell
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      search.title = String(localized: "Search all sessions")
      search.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
      search.imagePosition = .imageLeading
      search.bezelStyle = .rounded
      search.setAccessibilityIdentifier("sidebar-search-all")
      search.target = self
      search.action = #selector(runSearch)
      more.isBordered = false
      more.contentTintColor = .secondaryLabelColor
      more.setAccessibilityIdentifier("sidebar-load-more")
      more.target = self
      more.action = #selector(loadMore)
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isDisplayedWhenStopped = false
      spinner.setAccessibilityElement(false)
      for view in [search, more, spinner] as [NSView] { addSubview(view) }
      setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
      let height =
        (search.isHidden ? 0 : search.intrinsicContentSize.height)
        + (more.isHidden ? 0 : more.intrinsicContentSize.height)
      return NSSize(width: NSView.noIntrinsicMetric, height: max(Theme.Control.sidebarRow, height))
    }

    func show(_ next: SidebarPagingCommands, environment: NativeViewContext, fontSize: CGFloat) {
      let previous = commands.nextPage
      commands = next
      if next.nextPage == nil || (previous != nil && previous?.scope != next.nextPage?.scope) {
        resetAppearance()
        if next.nextPage != nil { needsDisplay = true }
      }
      if let page = next.nextPage,
        page.shouldContinue(wasLoading: previous?.isLoading == true, lastRead: lastRead)
      {
        shouldContinue = true
      }
      let appearance = Appearance(
        search: next.search != nil, title: next.nextPage?.title, loaded: next.nextPage?.loaded,
        loading: next.nextPage?.isLoading == true, enabled: environment.isEnabled, size: fontSize,
        bold: environment.legibilityWeight == .bold, direction: environment.layoutDirection)
      guard rendered != appearance else { return }
      rendered = appearance
      search.imagePosition = appearance.direction == .rightToLeft ? .imageRight : .imageLeft
      search.isHidden = next.search == nil
      more.isHidden = next.nextPage == nil
      search.isEnabled = environment.isEnabled
      let font = NSFont.systemFont(
        ofSize: fontSize, weight: environment.legibilityWeight == .bold ? .semibold : .regular)
      if search.font != font { search.font = font }
      if more.font != font { more.font = font }
      if let page = next.nextPage {
        more.title = page.isLoading ? String(localized: "Loading…") : page.title
        more.isEnabled = environment.isEnabled && !page.isLoading
        more.setAccessibilityLabel(page.accessibilityLabel)
        more.setAccessibilityValue(page.accessibilityValue)
      }
      updateSpinner()
      setAccessibilityChildren([search, more].filter { !$0.isHidden })
      invalidateIntrinsicContentSize()
      needsLayout = true
      needsDisplay = true
    }

    override func layout() {
      super.layout()
      let inset = Theme.Spacing.medium
      let searchHeight = search.isHidden ? 0 : search.intrinsicContentSize.height
      let searchWidth = min(max(0, bounds.width - 2 * inset), search.intrinsicContentSize.width)
      let rtl = rendered?.direction == .rightToLeft
      let searchY = more.isHidden ? (bounds.height - searchHeight) / 2 : 0
      search.frame = CGRect(
        x: rtl ? bounds.width - inset - searchWidth : inset, y: searchY, width: searchWidth,
        height: searchHeight)
      more.frame = CGRect(
        x: inset, y: searchHeight, width: max(0, bounds.width - 2 * inset),
        height: max(0, bounds.height - searchHeight))
      let diameter = spinner.intrinsicContentSize.height
      let distance = ceil(more.attributedTitle.size().width / 2) + Theme.Spacing.small
      spinner.frame = CGRect(
        x: rtl ? more.frame.midX + distance : more.frame.midX - distance - diameter,
        y: more.frame.midY - diameter / 2, width: diameter, height: diameter)
    }

    override func viewWillDraw() {
      super.viewWillDraw()
      guard !visibleRect.isEmpty, let page = commands.nextPage, !appeared || shouldContinue else {
        return
      }
      appeared = true
      shouldContinue = false
      guard !page.isLoading, request == nil else { return }
      request = Task { @MainActor [weak self] in
        guard !Task.isCancelled, let self else { return }
        request = nil
        guard unsafe window != nil, !visibleRect.isEmpty, let page = commands.nextPage,
          page.takeAutomaticRead()
        else { return }
        lastRead = page.loaded
        page.load()
      }
    }

    private func updateSpinner() {
      if unsafe window != nil && rendered?.loading == true {
        spinner.startAnimation(nil)
      } else {
        spinner.stopAnimation(nil)
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateSpinner()
      if unsafe window == nil { resetAppearance() }
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      resetAppearance()
      commands = SidebarPagingCommands()
      rendered = nil
    }

    private func resetAppearance() {
      request?.cancel()
      request = nil
      appeared = false
      shouldContinue = false
      lastRead = nil
    }

    @objc private func runSearch() { commands.search?() }

    @objc private func loadMore() {
      guard let page = commands.nextPage, more.isEnabled else { return }
      request?.cancel()
      request = nil
      lastRead = page.loaded
      page.load()
    }
  }

  extension MacSidebarTable.Coordinator {
    func pagingCell(for item: MacSidebarTable.Row, in tableView: NSTableView) -> NSTableCellView? {
      if let paging = item.paging {
        let cell = MacSidebarPagingCell.reusing(in: tableView)
        cell.show(paging, environment: environment, fontSize: navigationFonts.body)
        return cell
      }
      if let more = item.more {
        let cell = MacSidebarMoreCell.reusing(in: tableView)
        cell.show(more, environment: environment, fontSize: navigationFonts.body)
        return cell
      }
      return nil
    }
  }
#endif
