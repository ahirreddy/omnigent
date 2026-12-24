#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// The full-width button below the loaded portion of an expanded project.
  final class MacSidebarMoreCell: NSTableCellView {
    let button = NSButton()
    private let name = NSTextField(labelWithString: "")
    private let activity = MacSidebarSessionActivity()
    private var observation = MacSidebarProjectActivity()
    private var source: SidebarProjectMore?
    private var environment = NativeViewContext()
    private var marker: SidebarMarker?

    override var isFlipped: Bool { true }

    static func reusing(in table: NSTableView) -> MacSidebarMoreCell {
      let id = NSUserInterfaceItemIdentifier("sidebar-project-more")
      let cell =
        table.makeView(withIdentifier: id, owner: nil) as? MacSidebarMoreCell
        ?? MacSidebarMoreCell()
      cell.identifier = id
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
        let help =
          if case .needsYou(let count) = next { NeedsYouCapsule.help(requests: count) } else { "" }
        activity.show(next, appearance: .init(next, in: environment), help: help)
        button.toolTip = help.isEmpty ? nil : help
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
    private var draft: NSImageView?
    private var highlight: MacSidebarRowHighlight?
    override var isFlipped: Bool { true }
    private var rendered: Appearance?
    private var progress: NSProgressIndicator?

    static func reusing(in table: NSTableView) -> MacSidebarNoticeCell {
      let id = NSUserInterfaceItemIdentifier("sidebar-notice")
      let cell =
        table.makeView(withIdentifier: id, owner: nil) as? MacSidebarNoticeCell
        ?? MacSidebarNoticeCell()
      cell.identifier = id
      return cell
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
          let indicator = NSProgressIndicator()
          indicator.style = .spinning
          indicator.controlSize = .small
          indicator.setAccessibilityLabel(String(localized: "Loading sessions"))
          indicator.sizeToFit()
          addSubview(indicator)
          progress = indicator
        }
        label.isHidden = true
        progress?.isHidden = false
        if let progress { setAccessibilityChildren([progress]) }
      } else {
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
      updateProgress()
      invalidateIntrinsicContentSize()
      needsLayout = true
      needsDisplay = true
    }

    private func showDraft(_ project: String, font: NSFont) {
      if draft == nil {
        let icon = NSImageView()
        icon.setAccessibilityElement(false)
        icon.image = NSImage(systemSymbolName: "plus.bubble", accessibilityDescription: nil)
        icon.contentTintColor = .labelColor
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
        ? progress?.frame.height : label.intrinsicContentSize.height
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
        progress.setFrameOrigin(
          NSPoint(
            x: rtl ? bounds.width - leading - progress.frame.width : leading,
            y: floor((bounds.height - progress.frame.height) / 2)))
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

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateProgress()
    }

    private func updateProgress() {
      if unsafe window != nil && rendered?.notice == .loadingSessions {
        progress?.startAnimation(nil)
      } else {
        progress?.stopAnimation(nil)
      }
    }
  }

  // MARK: - MacSidebarPagingCell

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
