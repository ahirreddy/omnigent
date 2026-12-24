#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// Full-width Show more button below the loaded portion of an expanded project.
  final class MacSidebarMoreCell: NSTableCellView {
    let button = NSButton()
    private let name = NSTextField(labelWithString: "")
    private let activity = SidebarActivityView()
    private var observation = MacSidebarProjectActivity()
    private var source: SidebarProjectMore?
    private var environment = NativeViewContext()
    private var marker: SidebarMarker?

    override var isFlipped: Bool { true }

    static func reusing(in table: NSTableView) -> MacSidebarMoreCell {
      let cell: MacSidebarMoreCell = table.reuseCell("sidebar-project-more")
      if let table = table as? MacSidebarListView { cell.observation = table.projectActivity }
      return cell
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      button.title = ""
      button.isBordered = false
      button.target = self
      button.action = #selector(loadMore)
      name.lineBreakMode = .byTruncatingTail
      for view in [name, activity] as [NSView] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      addSubview(button)
      setAccessibilityElement(false)
      setAccessibilityChildren([button])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: SidebarProjectMore, environment: NativeViewContext, fontSize: CGFloat) {
      if source?.projectID != next.projectID {
        observation.end(source?.projectID, in: self)
        marker = nil
      }
      source = next
      self.environment = environment
      name.stringValue = next.title
      name.font = .systemFont(ofSize: fontSize)
      button.isEnabled = !next.isWaiting && environment.isEnabled
      name.textColor = button.isEnabled ? .secondaryLabelColor : .disabledControlTextColor
      button.setAccessibilityIdentifier("project-show-more-\(next.projectID)")
      showMarker(marker)
      if unsafe window != nil { observe() }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil { observation.end(source?.projectID, in: self) } else { observe() }
    }

    private func observe() {
      observation.show(source?.marker, projectID: source?.projectID, in: self) { [weak self] in
        self?.showMarker($0)
      }
    }

    private func showMarker(_ next: SidebarMarker?) {
      guard let source else { return }
      marker = next
      if let next {
        let help: String? =
          if case .needsYou(let count) = next { NeedsYouCapsule.help(requests: count) } else { nil }
        activity.show(next, in: environment, help: help)
        button.toolTip = help
      } else {
        button.toolTip = nil
      }
      activity.isHidden = next == nil
      button.setAccessibilityLabel(
        [source.title, next?.accessibilityText].compactMap { $0 }.joined(separator: ", "))
      needsLayout = true
    }

    override func layout() {
      super.layout()
      observation.startIfNeeded(source?.projectID, in: self)
      let trailing = SidebarBoxMetrics.contentInset
      let leading = trailing + SessionFamilyMetrics.folderNoteIndent
      let mark = activity.isHidden ? CGSize.zero : activity.idealSize
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      name.alignment = rtl ? .right : .left
      let height = ceil(name.intrinsicContentSize.height)
      let text = CGRect(
        x: rtl ? trailing + mark.width : leading, y: (bounds.height - height) / 2,
        width: max(0, bounds.width - leading - trailing - mark.width), height: height)
      name.frame = name.frame(forAlignmentRect: text)
      activity.frame = CGRect(
        x: rtl ? trailing : bounds.width - trailing - mark.width,
        y: (bounds.height - mark.height) / 2, width: mark.width, height: mark.height)
      button.frame = bounds
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if let context = NSGraphicsContext.current?.cgContext {
        SidebarBoxPart.bottom.draw(in: bounds, context: context)
      }
    }

    @objc private func loadMore() {
      guard button.isEnabled else { return }
      source?.more()
    }
  }

  // MARK: - MacSidebarNoticeCell

  /// Project list notices and the selected draft within a folder.
  final class MacSidebarNoticeCell: NSTableCellView {
    enum Notice: Equatable {
      case noProjects, noSessions, loadingSessions
      case composing(String, SidebarBoxPart)
    }

    private struct Appearance: Equatable {
      let notice: Notice
      let fontSize: CGFloat
      let bold: Bool
      let direction: InterfaceDirection
    }

    private let label = NSTextField(labelWithString: "")
    private var draft: NativeIcon?
    private var highlight: MacSidebarRowHighlight?
    override var isFlipped: Bool { true }
    private var rendered: Appearance?
    private var progress: NativeSpinner?

    static func reusing(in table: NSTableView) -> MacSidebarNoticeCell {
      table.reuseCell("sidebar-notice")
    }

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      label.textColor = .secondaryLabelColor
      label.lineBreakMode = .byTruncatingTail
      addSubview(label)
      setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    func show(_ notice: Notice, environment: NativeViewContext, fontSize: CGFloat) {
      let next = Appearance(
        notice: notice, fontSize: fontSize, bold: environment.legibilityWeight == .bold,
        direction: environment.layoutDirection)
      if case .composing = notice {
        let paint = MacSidebarRowHighlight(selected: true, hovered: false, in: environment)
        if highlight != paint {
          highlight = paint
          needsDisplay = true
        }
      } else {
        highlight = nil
      }
      guard rendered != next else { return }
      rendered = next
      draft?.isHidden = true
      label.setAccessibilityIdentifier(nil)
      label.setAccessibilitySelected(false)
      label.textColor = .secondaryLabelColor
      if notice == .loadingSessions {
        if progress == nil {
          let indicator = NativeSpinner(size: .small, spinning: true)
          indicator.identify(nil, label: String(localized: "Loading sessions"))
          addSubview(indicator)
          progress = indicator
        }
        label.isHidden = true
        progress?.isHidden = false
        progress?.isSpinning = true
        if let progress { setAccessibilityChildren([progress]) }
      } else {
        progress?.isSpinning = false
        progress?.isHidden = true
        label.isHidden = false
        let font = NSFont.systemFont(ofSize: fontSize, weight: next.bold ? .semibold : .regular)
        if case .composing(let project, _) = notice {
          showDraft(project, font: font)
        } else {
          label.stringValue =
            notice == .noProjects
            ? String(localized: "No projects") : String(localized: "No sessions")
          label.font = font
        }
        label.alignment = next.direction == .rightToLeft ? .right : .left
        setAccessibilityChildren([label])
      }
      invalidateIntrinsicContentSize()
      needsLayout = true
      needsDisplay = true
    }

    private func showDraft(_ project: String, font: NSFont) {
      if draft == nil {
        let icon = NativeIcon(symbol: "plus.bubble", tintColor: .labelColor)
        addSubview(icon)
        draft = icon
      }
      draft?.isHidden = false
      label.font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
      label.textColor = .labelColor
      label.stringValue = String(localized: "New session")
      label.setAccessibilityIdentifier("sidebar-project-new-session-\(project)")
      label.setAccessibilitySelected(true)
    }

    override var intrinsicContentSize: NSSize {
      let height =
        rendered?.notice == .loadingSessions
        ? progress?.intrinsicContentSize.height : label.intrinsicContentSize.height
      return NSSize(
        width: NSView.noIntrinsicMetric, height: max(Theme.Control.sidebarRow, height ?? 0))
    }

    override func layout() {
      super.layout()
      guard let rendered else { return }
      let rtl = rendered.direction == .rightToLeft
      let trailing =
        rendered.notice == .noProjects ? Theme.Spacing.medium : SidebarBoxMetrics.contentInset
      var leading =
        rendered.notice == .noProjects ? trailing : trailing + SessionFamilyMetrics.folderNoteIndent
      if let draft, !draft.isHidden {
        let size = SessionFamilyMetrics.markWidth
        draft.frame = CGRect(
          x: rtl ? bounds.width - leading - size : leading, y: bounds.midY - size / 2,
          width: size, height: size)
        leading += size + Theme.Spacing.small
      }
      if rendered.notice == .loadingSessions, let progress {
        let size = progress.intrinsicContentSize
        progress.place(
          x: rtl ? bounds.width - leading - size.width : leading,
          y: floor((bounds.height - size.height) / 2), width: size.width, height: size.height)
      } else {
        let height = ceil(label.intrinsicContentSize.height)
        label.frame = CGRect(
          x: rtl ? trailing : leading, y: floor((bounds.height - height) / 2),
          width: max(0, bounds.width - leading - trailing), height: height)
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if let rendered, rendered.notice != .noProjects,
        let context = NSGraphicsContext.current?.cgContext
      {
        if case .composing(_, let box) = rendered.notice {
          box.draw(in: bounds, context: context)
          highlight?.draw(in: bounds, box: box, indent: 0)
        } else {
          SidebarBoxPart.bottom.draw(in: bounds, context: context)
        }
      }
    }
  }

  // MARK: - MacSidebarPagingCell

  /// Scoped server search and paging actions at the end of the sessions table.
  final class MacSidebarPagingCell: NSTableCellView {
    private let search = NSButton()
    private let more = NSButton()
    private let spinner = NativeSpinner(size: .small, spinning: false)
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
    private let paging = SidebarPagingTracker()

    static func reusing(in table: NSTableView) -> MacSidebarPagingCell {
      table.reuseCell("sidebar-paging")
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
      spinner.configureAccessibility(isElement: false)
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
      if paging.transition(from: previous, to: next.nextPage) { needsDisplay = true }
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
      spinner.isSpinning = appearance.loading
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
      spinner.place(
        x: rtl ? more.frame.midX + distance : more.frame.midX - distance - diameter,
        y: more.frame.midY - diameter / 2, width: diameter, height: diameter)
    }

    override func viewWillDraw() {
      super.viewWillDraw()
      guard !visibleRect.isEmpty else { return }
      paging.triggerAutoLoad(
        for: commands.nextPage,
        isReady: { [weak self] in
          guard let self else { return false }
          return unsafe window != nil && !visibleRect.isEmpty
        },
        latest: { [weak self] in self?.commands.nextPage })
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil { paging.reset() }
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      paging.reset()
      commands = SidebarPagingCommands()
      rendered = nil
    }

    @objc private func runSearch() { commands.search?() }

    @objc private func loadMore() {
      guard more.isEnabled else { return }
      paging.loadManually(commands.nextPage)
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

  // MARK: - MacSidebarPlaceholderCell

  struct MacSidebarPlaceholder {
    enum Message: Equatable {
      case pagesFailure(String)
      case filteredOut(String)
      case loading
      case noMatches(String)
      case empty(String)
    }

    let message: Message
    var action: (@MainActor () -> Void)?

    init(failure: String, retry: (@MainActor () -> Void)?) {
      message = .pagesFailure(failure)
      action = retry
    }

    init?(
      _ empty: SidebarEmptyState.Content,
      setQuickFilter: (@MainActor (SessionFilter?) -> Void)?
    ) {
      switch empty {
      case .filteredOut(let title):
        message = .filteredOut(title)
        if let setQuickFilter { action = { setQuickFilter(nil) } }
      case .loading: message = .loading
      case .noMatches(let query): message = .noMatches(query)
      case .empty(let title): message = .empty(title)
      case .nothing: return nil
      }
    }
  }

  /// Nonselectable rows with their own optional action, independent of the table selection.
  final class MacSidebarPlaceholderCell: NSTableCellView {
    private struct Appearance: Equatable {
      let message: MacSidebarPlaceholder.Message
      let hasAction: Bool
      let enabled: Bool
      let rtl: Bool
      let locale: Locale
      let size: InterfaceTextSize
      let weight: InterfaceTextWeight?
    }

    private let icon = NativeIcon()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton()
    private let spinner = NativeSpinner(size: .regular, spinning: false)
    private var rendered: Appearance?
    private var action: (@MainActor () -> Void)?

    static func reusing(in table: NSTableView) -> MacSidebarPlaceholderCell {
      table.reuseCell("sidebar-placeholder")
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      // A compact filter message can replace a tall search result in the same automatic row.
      setContentHuggingPriority(.defaultHigh, for: .vertical)
      detail.textColor = .secondaryLabelColor
      detail.alignment = .center
      button.target = self
      button.action = #selector(press)
      button.bezelStyle = .rounded
      for view in [icon, title, detail, button, spinner] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @discardableResult
    func show(_ source: MacSidebarPlaceholder, environment: NativeViewContext) -> Bool {
      action = source.action
      let next = Appearance(
        message: source.message, hasAction: action != nil, enabled: environment.isEnabled,
        rtl: environment.layoutDirection == .rightToLeft, locale: environment.locale,
        size: environment.dynamicTypeSize, weight: environment.legibilityWeight)
      guard rendered != next else { return false }
      rendered = next
      userInterfaceLayoutDirection = next.rtl ? .rightToLeft : .leftToRight
      button.userInterfaceLayoutDirection = userInterfaceLayoutDirection
      button.isEnabled = next.enabled && next.hasAction
      button.isHidden = !next.hasAction
      title.textColor = .secondaryLabelColor
      title.maximumNumberOfLines = 0
      title.alignment = next.rtl ? .right : .left
      icon.isHidden = true
      detail.isHidden = true
      spinner.isHidden = next.message != .loading
      title.setAccessibilityElement(spinner.isHidden)
      toolTip = nil
      setAccessibilityIdentifier("")
      configure(next, in: environment)
      setAccessibilityElement(toolTip != nil)
      setAccessibilityRole(.group)
      setAccessibilityHelp(toolTip)
      spinner.isSpinning = next.message == .loading
      let children: [NSView] = spinner.isHidden ? [title, detail, button] : [spinner]
      setAccessibilityChildren(children.filter { !$0.isHidden })
      invalidateIntrinsicContentSize()
      needsLayout = true
      return bounds.height != intrinsicContentSize.height
    }

    private func configure(_ next: Appearance, in environment: NativeViewContext) {
      switch next.message {
      case .pagesFailure(let failure):
        setAccessibilityIdentifier("sidebar-pages-failure")
        toolTip = failure
        symbol("exclamationmark.circle", size: environment.font(.body).pointSize)
        title.stringValue = SidebarNavigationItem.pagesFailureText
        title.font = environment.font(.caption1)
        title.maximumNumberOfLines = 2
        button.isBordered = true
        button.contentTintColor = nil
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        button.title = String(localized: "Retry", locale: next.locale)
        button.setAccessibilityIdentifier("sidebar-pages-retry")
      case .filteredOut(let text):
        title.stringValue = text
        title.font = environment.font(.callout)
        button.isBordered = false
        button.contentTintColor = .linkColor
        button.controlSize = .regular
        button.font = title.font
        button.title = String(localized: "Show All Sessions", locale: next.locale)
        button.setAccessibilityIdentifier("sidebar-clear-filter")
      case .loading:
        title.stringValue = String(localized: "Loading sessions…", locale: next.locale)
        title.font = environment.font(.body)
        spinner.setAccessibilityLabel(title.stringValue)
      case .noMatches, .empty:
        title.font = environment.font(.title2, weight: .bold)
        title.alignment = .center
        title.textColor = .labelColor
        if case .noMatches(let query) = next.message {
          title.stringValue = String(localized: "No Results for “\(query)”", locale: next.locale)
          detail.stringValue = String(
            localized: "Check the spelling or try a new search.", locale: next.locale)
          detail.font = environment.font(.body)
          detail.isHidden = false
        } else if case .empty(let text) = next.message {
          title.stringValue = text
        }
        symbol(
          detail.isHidden ? "bubble.left.and.bubble.right" : "magnifyingglass",
          size: environment.font(.largeTitle).pointSize * 1.5)
      }
    }

    private func symbol(_ name: String, size: CGFloat) {
      icon.show(symbol: name, pointSize: size)
      icon.isHidden = false
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      action = nil
      rendered = nil
      spinner.isSpinning = false
    }

    @objc private func press() {
      if button.isEnabled { action?() }
    }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
      let changed = newSize.width != bounds.width
      super.setFrameSize(newSize)
      if changed { invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: NSSize {
      NSSize(width: NSView.noIntrinsicMetric, height: measure(place: false))
    }

    override func layout() {
      super.layout()
      _ = measure(place: true)
    }

    private func size(_ label: NSTextField, _ width: CGFloat) -> NSSize {
      let rect = NSRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)
      let height = label.cell?.cellSize(forBounds: rect).height ?? 0
      return NSSize(width: max(0, width), height: ceil(height))
    }

    private func measure(place: Bool) -> CGFloat {
      guard let rendered else { return Theme.Control.sidebarRow }
      let gap = Theme.Spacing.small
      let inset = Theme.Spacing.medium
      let width = max(0, bounds.width - 2 * inset)
      func placeView(_ view: NSView, _ leading: CGFloat, _ top: CGFloat, _ size: NSSize) {
        guard place else { return }
        let left = rendered.rtl ? bounds.width - leading - size.width : leading
        view.frame = NSRect(origin: NSPoint(x: floor(left), y: floor(top)), size: size)
      }
      var buttonSize = button.isHidden ? .zero : button.intrinsicContentSize
      let image = icon.intrinsicContentSize
      switch rendered.message {
      case .pagesFailure:
        let available = width - image.width - gap
        buttonSize.width = min(buttonSize.width, max(0, available - gap))
        let text = size(title, available - (button.isHidden ? 0 : buttonSize.width + gap))
        let height = max(Theme.Control.sidebarRow, text.height, image.height, buttonSize.height)
        placeView(icon, inset, (height - image.height) / 2, image)
        placeView(title, inset + image.width + gap, (height - text.height) / 2, text)
        placeView(
          button, inset + width - buttonSize.width, (height - buttonSize.height) / 2, buttonSize)
        return height
      case .filteredOut:
        let text = size(title, width - 2 * gap)
        buttonSize.width = min(buttonSize.width, text.width)
        let height = text.height + (button.isHidden ? 0 : gap + buttonSize.height)
        let top = max(0, (Theme.Control.sidebarRow - height) / 2)
        placeView(title, inset + gap, top, text)
        placeView(button, inset + gap, top + text.height + gap, buttonSize)
        return max(Theme.Control.sidebarRow, height)
      case .loading:
        let text = size(title, width)
        let caption = min(width, title.intrinsicContentSize.width)
        let spinSize = spinner.intrinsicContentSize
        placeView(spinner, inset + (caption - spinSize.width) / 2, 0, spinSize)
        let top = spinSize.height + Theme.Spacing.extraSmall
        placeView(title, inset, top, text)
        return top + text.height
      case .noMatches, .empty:
        let text = size(title, width)
        let hint = detail.isHidden ? .zero : size(detail, width)
        let total = image.height + gap + text.height + (detail.isHidden ? 0 : gap + hint.height)
        // Match the system unavailable view at standard type sizes, allowing longer text to grow.
        let height = max(detail.isHidden ? 150 : 173, total + 2 * inset)
        let top = (height - total) / 2
        placeView(icon, (bounds.width - image.width) / 2, top, image)
        placeView(title, inset, top + image.height + gap, text)
        placeView(detail, inset, top + image.height + gap * 2 + text.height, hint)
        return height
      }
    }
  }
#endif
