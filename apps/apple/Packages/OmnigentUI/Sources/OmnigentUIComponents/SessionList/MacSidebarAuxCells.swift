import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class SidebarHiddenBadgeView: NativeLayoutView {
  let activity = SidebarActivityView()
  private let observation = SidebarHiddenActivity()
  private var key: String?
  private var pendingHidden: SidebarHiddenMarker?
  private var environment = NativeViewContext()
  var onMarkerChange: ((SidebarMarker?) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(activity)
    isHidden = true
    attachmentDidChange = { [weak self] attached in
      if attached { self?.observe() } else { self?.observation.cancel() }
    }
  }

  func show(key: String, hidden: SidebarHiddenMarker?, in environment: NativeViewContext) {
    if self.key != key {
      observation.cancel()
      render(nil)
    }
    (self.key, self.environment, pendingHidden) = (key, environment, hidden)
    if isAttachedToWindow { observe() } else if hidden == nil { render(nil) }
  }

  func startIfNeeded() { observation.startIfNeeded() }

  func clear() {
    observation.cancel()
    (key, pendingHidden) = (nil, nil)
    render(nil)
  }

  private func observe() { observation.show(pendingHidden) { [weak self] in self?.render($0) } }

  private func render(_ marker: SidebarMarker?) {
    if let marker { activity.show(marker, in: environment, help: marker.defaultHelp) }
    isHidden = marker == nil
    configureAccessibility(
      label: marker?.accessibilityText, role: .staticText, isElement: marker != nil)
    setToolTip(marker?.defaultHelp)
    onMarkerChange?(marker)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    isHidden ? .zero : activity.idealSize
  }
  override func arrange(in rect: CGRect) { activity.place(in: rect) }
}

final class SidebarMoreView: NativeLayoutView {
  let button = ContentButton(frame: .zero)
  private let name = NativeLabel("", lines: 1)
  private let activity = SidebarActivityView()
  private var source: SidebarProjectMore?
  private var environment = NativeViewContext()
  private var marker: SidebarMarker?
  var horizontalInset: CGFloat = SidebarBoxMetrics.contentInset

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      (button.title, button.isBordered) = ("", false)
    #else
      (button.isPointerInteractionEnabled, name.isUserInteractionEnabled) = (true, false)
      activity.isUserInteractionEnabled = false
    #endif
    button.bindSelfAction(#selector(loadMore), press: true)
    for view in [name, activity] as [NativeView] {
      view.configureAccessibility(isElement: false)
      addSubview(view)
    }
    addSubview(button)
    configureAccessibility(isElement: false)
    #if os(macOS)
      setAccessibleElements([button])
    #endif
  }

  func show(
    _ next: SidebarProjectMore, environment: NativeViewContext, fontSize: CGFloat? = nil,
    resetMarker: Bool
  ) {
    if resetMarker { marker = nil }
    (source, self.environment) = (next, environment)
    let enabled = !next.isWaiting && environment.isEnabled
    (name.value, name.font, button.isEnabled) = (
      next.title, fontSize.map { .systemFont(ofSize: $0) } ?? environment.font(.body), enabled
    )
    #if os(macOS)
      name.textColor = enabled ? .secondaryLabelColor : .disabledControlTextColor
    #else
      (name.textColor, name.alpha) = (.secondaryLabel, enabled ? 1 : 0.5)
    #endif
    button.identify("project-show-more-\(next.projectID)")
    showMarker(marker)
  }

  func showMarker(_ next: SidebarMarker?) {
    guard let source else { return }
    marker = next
    let help: String? =
      if case .needsYou(let count) = next { NeedsYouCapsule.help(requests: count) } else { nil }
    if let next { activity.show(next, in: environment, help: help) }
    button.setToolTip(help)
    activity.isHidden = next == nil
    let label = [source.title, next?.accessibilityText].compactMap { $0 }.joined(separator: ", ")
    button.configureAccessibility(
      id: "project-show-more-\(source.projectID)", label: label, role: .button)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let (mark, nameSize) = (activity.isHidden ? .zero : activity.idealSize, name.contentSizeThatFits())
    let width =
      2 * horizontalInset + SessionFamilyMetrics.folderNoteIndent + ceil(nameSize.width) + 4
      + mark.width
    return CGSize(
      width: limit.width ?? width,
      height: max(Theme.Control.sidebarRow, ceil(nameSize.height), mark.height))
  }

  override func arrange(in rect: CGRect) {
    let (trailing, rtl) = (horizontalInset, environment.layoutDirection == .rightToLeft)
    let leading = trailing + SessionFamilyMetrics.folderNoteIndent
    let mark = activity.isHidden ? CGSize.zero : activity.idealSize
    name.align(rtl ? .right : .left)
    let slot = rect.horizontalSlot(
      leading, width: max(0, rect.width - leading - trailing - mark.width - (mark.width > 0 ? 4 : 0)),
      height: ceil(name.contentSizeThatFits().height), rtl: rtl)
    #if os(macOS)
      name.frame = name.frame(forAlignmentRect: slot)
    #else
      name.place(in: slot)
    #endif
    activity.place(
      in: rect.horizontalSlot(
        rect.width - trailing - mark.width, width: mark.width, height: mark.height, rtl: rtl))
    button.place(in: rect)
  }

  @objc private func loadMore() { if button.isEnabled { source?.more() } }
}

final class SidebarPagingView: NativeLayoutView {
  private let search = ContentButton(frame: .zero)
  private let more = ContentButton(frame: .zero)
  #if os(macOS)
    private let spinner = NativeSpinner(size: .small, spinning: false)
  #endif
  private struct Appearance: Equatable {
    let search: Bool
    let title: String?
    let loaded: Int?
    let loading: Bool
    let enabled: Bool
    let size: CGFloat
    let bold: Bool
    let direction: InterfaceDirection
    let locale: Locale
  }
  private var rendered: Appearance?
  private var commands = SidebarPagingCommands()
  private let paging = SidebarPagingTracker()

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      (search.title, search.imagePosition, search.bezelStyle) = (
        String(localized: "Search all sessions"), .imageLeading, .rounded
      )
      search.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
      (more.isBordered, more.contentTintColor) = (false, .secondaryLabelColor)
      spinner.configureAccessibility(isElement: false)
      for view in [search, more, spinner] as [NativeView] { addSubview(view) }
    #else
      var searchStyle = UIButton.Configuration.plain()
      (searchStyle.image, searchStyle.imagePadding, searchStyle.titleLineBreakMode) = (
        UIImage(systemName: "magnifyingglass"), Theme.Spacing.small, .byWordWrapping
      )
      (search.configuration, search.contentHorizontalAlignment) = (searchStyle, .leading)
      var moreStyle = UIButton.Configuration.plain()
      (moreStyle.baseForegroundColor, moreStyle.titleLineBreakMode) = (
        .secondaryLabel, .byWordWrapping
      )
      more.configuration = moreStyle
      for button in [search, more] {
        button.isPointerInteractionEnabled = true
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        addSubview(button)
      }
    #endif
    search.identify("sidebar-search-all")
    more.identify("sidebar-load-more")
    search.bindSelfAction(#selector(runSearch), press: true)
    more.bindSelfAction(#selector(loadMore), press: true)
    configureAccessibility(isElement: false)
  }

  @discardableResult
  func show(_ next: SidebarPagingCommands, environment: NativeViewContext, fontSize: CGFloat? = nil)
    -> Bool
  {
    let previous = commands.nextPage
    commands = next
    let transitioned = paging.transition(from: previous, to: next.nextPage)
    let page = next.nextPage
    let appearance = Appearance(
      search: next.search != nil, title: page?.title, loaded: page?.loaded,
      loading: page?.isLoading == true, enabled: environment.isEnabled,
      size: fontSize ?? environment.font(.body).pointSize,
      bold: environment.legibilityWeight == .bold, direction: environment.layoutDirection,
      locale: environment.locale)
    guard rendered != appearance else { return transitioned }
    rendered = appearance
    (search.isHidden, more.isHidden, search.isEnabled, more.isEnabled) = (
      next.search == nil, page == nil, environment.isEnabled,
      environment.isEnabled && page?.isLoading == false
    )
    let searchTitle = String(localized: "Search all sessions", locale: appearance.locale)
    let moreTitle =
      page.map { $0.isLoading ? String(localized: "Loading…", locale: appearance.locale) : $0.title }
    if let page {
      more.configureAccessibility(
        id: "sidebar-load-more", label: page.accessibilityLabel, value: page.accessibilityValue)
    }
    #if os(macOS)
      (search.title, search.imagePosition, spinner.isSpinning) = (
        searchTitle, appearance.direction == .rightToLeft ? .imageRight : .imageLeft,
        appearance.loading
      )
      let font = NSFont.systemFont(
        ofSize: appearance.size, weight: appearance.bold ? .semibold : .regular)
      if search.font != font { search.font = font }
      if more.font != font { more.font = font }
      if let moreTitle { more.title = moreTitle }
      setAccessibleElements([search, more].filter { !$0.isHidden })
    #else
      search.configuration?.title = searchTitle
      more.configuration?.title = moreTitle
      more.configuration?.showsActivityIndicator = appearance.loading
      let tint = Theme.accent.resolve(in: environment)
      if tintColor != tint { tintColor = tint }
    #endif
    invalidateMeasurement()
    return true
  }

  func triggerAutoLoad(isReady: @escaping @MainActor () -> Bool) {
    paging.triggerAutoLoad(
      for: commands.nextPage, isReady: isReady, latest: { [weak self] in self?.commands.nextPage })
  }

  func reset(clearState: Bool = false) {
    paging.reset()
    if clearState { (commands, rendered) = (SidebarPagingCommands(), nil) }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    #if os(macOS)
      let height =
        (search.isHidden ? 0 : search.intrinsicContentSize.height)
        + (more.isHidden ? 0 : more.intrinsicContentSize.height)
      return CGSize(width: limit.width ?? 0, height: max(Theme.Control.sidebarRow, height))
    #else
      let width = limit.width ?? 280
      let fit = CGSize(
        width: max(1, width - 2 * Theme.Spacing.medium), height: .greatestFiniteMagnitude)
      let row = { (button: ContentButton) in
        button.isHidden ? 0 : max(Theme.Control.target, button.sizeThatFits(fit).height)
      }
      return CGSize(width: width, height: row(search) + row(more) + 2 * Theme.Spacing.extraSmall)
    #endif
  }

  override func arrange(in rect: CGRect) {
    let inset = Theme.Spacing.medium
    let span = max(0, rect.width - 2 * inset)
    #if os(macOS)
      let rtl = rendered?.direction == .rightToLeft
      let searchHeight = search.isHidden ? 0 : search.intrinsicContentSize.height
      let searchWidth = min(span, search.intrinsicContentSize.width)
      search.place(
        x: rtl ? rect.maxX - inset - searchWidth : rect.minX + inset,
        y: rect.minY + (more.isHidden ? (rect.height - searchHeight) / 2 : 0),
        width: searchWidth, height: searchHeight)
      more.place(
        x: rect.minX + inset, y: rect.minY + searchHeight, width: span,
        height: max(0, rect.height - searchHeight))
      let diameter = spinner.intrinsicContentSize.height
      let distance = ceil(more.attributedTitle.size().width / 2) + Theme.Spacing.small
      spinner.place(
        x: rtl ? more.frame.midX + distance : more.frame.midX - distance - diameter,
        y: more.frame.midY - diameter / 2, width: diameter, height: diameter)
    #else
      let top = rect.minY + Theme.Spacing.extraSmall
      let fit = CGSize(width: max(1, span), height: .greatestFiniteMagnitude)
      let searchHeight =
        search.isHidden ? 0 : max(Theme.Control.target, search.sizeThatFits(fit).height)
      search.place(x: rect.minX + inset, y: top, width: span, height: searchHeight)
      more.place(
        x: rect.minX + inset, y: top + searchHeight, width: span,
        height: more.isHidden ? 0 : max(0, rect.maxY - Theme.Spacing.extraSmall - top - searchHeight))
    #endif
  }

  @objc private func runSearch() { if search.isEnabled { commands.search?() } }
  @objc private func loadMore() { if more.isEnabled { paging.loadManually(commands.nextPage) } }
}

#if os(macOS)
  final class MacSidebarMoreCell: NSTableCellView {
    private let moreView = SidebarMoreView(frame: .zero)
    private var observation = MacSidebarProjectActivity()
    private var source: SidebarProjectMore?
    override var isFlipped: Bool { true }

    static func reusing(in table: NSTableView) -> MacSidebarMoreCell {
      let cell: MacSidebarMoreCell = table.reuseCell("sidebar-project-more")
      if let table = table as? MacSidebarListView { cell.observation = table.projectActivity }
      return cell
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(moreView)
      configureAccessibility(isElement: false)
      setAccessibleElements([moreView.button])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(_ next: SidebarProjectMore, environment: NativeViewContext, fontSize: CGFloat) {
      let changed = source?.projectID != next.projectID
      if changed { observation.end(source?.projectID, in: self) }
      source = next
      moreView.show(next, environment: environment, fontSize: fontSize, resetMarker: changed)
      if unsafe window != nil { observe() }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil { observation.end(source?.projectID, in: self) } else { observe() }
    }

    private func observe() {
      observation.show(source?.marker, projectID: source?.projectID, in: self) { [weak self] in
        self?.moreView.showMarker($0)
      }
    }

    override func layout() {
      super.layout()
      observation.startIfNeeded(source?.projectID, in: self)
      moreView.frame = bounds
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if let context = NSGraphicsContext.current?.cgContext {
        SidebarBoxPart.bottom.draw(in: bounds, context: context)
      }
    }
  }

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
    private let label = NativeLabel("", secondary: true, lines: 1)
    private var draft: NativeIcon?
    private var highlight: MacSidebarRowHighlight?
    private var rendered: Appearance?
    private var progress: NativeSpinner?
    override var isFlipped: Bool { true }

    static func reusing(in table: NSTableView) -> MacSidebarNoticeCell {
      table.reuseCell("sidebar-notice")
    }

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      addSubview(label)
      configureAccessibility(isElement: false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(_ notice: Notice, environment: NativeViewContext, fontSize: CGFloat) {
      let next = Appearance(
        notice: notice, fontSize: fontSize, bold: environment.legibilityWeight == .bold,
        direction: environment.layoutDirection)
      let paint: MacSidebarRowHighlight? =
        if case .composing = notice {
          MacSidebarRowHighlight(selected: true, hovered: false, in: environment)
        } else { nil }
      if highlight != paint { (highlight, needsDisplay) = (paint, true) }
      guard rendered != next else { return }
      rendered = next
      draft?.isHidden = true
      label.identify(nil)
      label.setAccessibilitySelected(false)
      label.textColor = .secondaryLabelColor
      if notice == .loadingSessions {
        let indicator = progress ?? NativeSpinner(size: .small, spinning: true)
        if progress == nil {
          indicator.identify(nil, label: String(localized: "Loading sessions"))
          addSubview(indicator)
          progress = indicator
        }
        (label.isHidden, indicator.isHidden, indicator.isSpinning) = (true, false, true)
        setAccessibleElements([indicator])
      } else {
        progress?.isSpinning = false
        progress?.isHidden = true
        label.isHidden = false
        let font = NSFont.systemFont(ofSize: fontSize, weight: next.bold ? .semibold : .regular)
        if case .composing(let project, _) = notice {
          let icon = draft ?? NativeIcon(symbol: "plus.bubble", tintColor: .labelColor)
          if draft == nil {
            addSubview(icon)
            draft = icon
          }
          icon.isHidden = false
          (label.font, label.textColor, label.value) = (
            NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask), .labelColor,
            String(localized: "New session")
          )
          label.configureAccessibility(id: "sidebar-project-new-session-\(project)", selected: true)
        } else {
          (label.value, label.font) = (
            String(localized: notice == .noProjects ? "No projects" : "No sessions"), font
          )
        }
        label.align(next.direction == .rightToLeft ? .right : .left)
        setAccessibleElements([label])
      }
      invalidateIntrinsicContentSize()
      (needsLayout, needsDisplay) = (true, true)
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
        draft.frame = bounds.horizontalSlot(leading, width: size, height: size, rtl: rtl)
        leading += size + Theme.Spacing.small
      }
      if rendered.notice == .loadingSessions, let progress {
        let size = progress.intrinsicContentSize
        progress.place(
          in: bounds.horizontalSlot(leading, width: size.width, height: size.height, rtl: rtl))
      } else {
        label.frame = bounds.horizontalSlot(
          leading, width: max(0, bounds.width - leading - trailing),
          height: ceil(label.intrinsicContentSize.height), rtl: rtl)
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let rendered, rendered.notice != .noProjects,
        let context = NSGraphicsContext.current?.cgContext
      else { return }
      if case .composing(_, let box) = rendered.notice {
        box.draw(in: bounds, context: context)
        highlight?.draw(in: bounds, box: box, indent: 0)
      } else {
        SidebarBoxPart.bottom.draw(in: bounds, context: context)
      }
    }
  }

  final class MacSidebarPagingCell: NSTableCellView {
    private let pagingView = SidebarPagingView(frame: .zero)
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
      NSSize(width: NSView.noIntrinsicMetric, height: pagingView.preferredSize(in: .init()).height)
    }
    static func reusing(in table: NSTableView) -> MacSidebarPagingCell {
      table.reuseCell("sidebar-paging")
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(pagingView)
      configureAccessibility(isElement: false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(_ next: SidebarPagingCommands, environment: NativeViewContext, fontSize: CGFloat) {
      if pagingView.show(next, environment: environment, fontSize: fontSize) {
        invalidateIntrinsicContentSize()
        (needsLayout, needsDisplay) = (true, true)
      }
    }

    override func layout() {
      super.layout()
      pagingView.frame = bounds
    }

    override func viewWillDraw() {
      super.viewWillDraw()
      guard !visibleRect.isEmpty else { return }
      pagingView.triggerAutoLoad { [weak self] in
        guard let self else { return false }
        return unsafe window != nil && !visibleRect.isEmpty
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil { pagingView.reset() }
    }
    override func prepareForReuse() {
      super.prepareForReuse()
      pagingView.reset(clearState: true)
    }
  }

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
      _ empty: SidebarEmptyState.Content, setQuickFilter: (@MainActor (SessionFilter?) -> Void)?
    ) {
      switch empty {
      case .filteredOut(let title):
        message = .filteredOut(title)
        if let set = setQuickFilter { action = { set(nil) } }
      case .loading: message = .loading
      case .noMatches(let query): message = .noMatches(query)
      case .empty(let title): message = .empty(title)
      case .nothing: return nil
      }
    }
  }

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
      setContentHuggingPriority(.defaultHigh, for: .vertical)
      (detail.textColor, detail.alignment, button.bezelStyle, button.target, button.action) = (
        .secondaryLabelColor, .center, .rounded, self, #selector(press)
      )
      for view in [icon, title, detail, button, spinner] as [NSView] { addSubview(view) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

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
      (
        button.userInterfaceLayoutDirection, button.isEnabled, button.isHidden,
        title.textColor, title.maximumNumberOfLines, title.alignment,
        icon.isHidden, detail.isHidden, spinner.isHidden, toolTip
      ) = (
        userInterfaceLayoutDirection, next.enabled && next.hasAction, !next.hasAction,
        .secondaryLabelColor, 0, next.rtl ? .right : .left,
        true, true, next.message != .loading, nil
      )
      title.setAccessibilityElement(spinner.isHidden)
      setAccessibilityIdentifier("")
      configure(next, in: environment)
      configureAccessibility(help: toolTip, role: .group, isElement: toolTip != nil)
      spinner.isSpinning = next.message == .loading
      setAccessibleElements(
        (spinner.isHidden ? [title, detail, button] : [spinner]).filter { !$0.isHidden })
      invalidateIntrinsicContentSize()
      needsLayout = true
      return bounds.height != intrinsicContentSize.height
    }

    private func configure(_ next: Appearance, in environment: NativeViewContext) {
      switch next.message {
      case .pagesFailure(let failure):
        setAccessibilityIdentifier("sidebar-pages-failure")
        (toolTip, icon.isHidden, title.stringValue, title.font, title.maximumNumberOfLines) = (
          failure, false, SidebarNavigationItem.pagesFailureText, environment.font(.caption1), 2
        )
        icon.show(symbol: "exclamationmark.circle", pointSize: environment.font(.body).pointSize)
        (button.isBordered, button.contentTintColor, button.controlSize, button.font, button.title) =
          (
            true, nil, .small, .systemFont(ofSize: NSFont.systemFontSize(for: .small)),
            String(localized: "Retry", locale: next.locale)
          )
        button.identify("sidebar-pages-retry")
      case .filteredOut(let text):
        (title.stringValue, title.font) = (text, environment.font(.callout))
        (button.isBordered, button.contentTintColor, button.controlSize, button.font, button.title) =
          (
            false, .linkColor, .regular, title.font,
            String(localized: "Show All Sessions", locale: next.locale)
          )
        button.identify("sidebar-clear-filter")
      case .loading:
        (title.stringValue, title.font) = (
          String(localized: "Loading sessions…", locale: next.locale), environment.font(.body)
        )
        spinner.setAccessibilityLabel(title.stringValue)
      case .noMatches, .empty:
        (title.font, title.alignment, title.textColor, icon.isHidden) = (
          environment.font(.title2, weight: .bold), .center, .labelColor, false
        )
        if case .noMatches(let query) = next.message {
          (title.stringValue, detail.stringValue, detail.font, detail.isHidden) = (
            String(localized: "No Results for “\(query)”", locale: next.locale),
            String(localized: "Check the spelling or try a new search.", locale: next.locale),
            environment.font(.body), false
          )
        } else if case .empty(let text) = next.message {
          title.stringValue = text
        }
        icon.show(
          symbol: detail.isHidden ? "bubble.left.and.bubble.right" : "magnifyingglass",
          pointSize: environment.font(.largeTitle).pointSize * 1.5)
      }
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      action = nil
      (rendered, spinner.isSpinning) = (nil, false)
    }
    @objc private func press() { if button.isEnabled { action?() } }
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

    private func measure(place: Bool) -> CGFloat {
      guard let rendered else { return Theme.Control.sidebarRow }
      let (gap, inset, width) = (
        Theme.Spacing.small, Theme.Spacing.medium, max(0, bounds.width - 2 * Theme.Spacing.medium)
      )
      func labelSize(_ label: NSTextField, _ limit: CGFloat) -> NSSize {
        let height =
          label.cell?.cellSize(
            forBounds: NSRect(x: 0, y: 0, width: max(1, limit), height: .greatestFiniteMagnitude)
          ).height ?? 0
        return NSSize(width: max(0, limit), height: ceil(height))
      }
      func put(_ view: NSView, _ leading: CGFloat, _ top: CGFloat, _ size: NSSize) {
        guard place else { return }
        view.frame = NSRect(
          x: floor(rendered.rtl ? bounds.width - leading - size.width : leading), y: floor(top),
          width: size.width, height: size.height)
      }
      var buttonSize = button.isHidden ? .zero : button.intrinsicContentSize
      let image = icon.intrinsicContentSize
      switch rendered.message {
      case .pagesFailure:
        let available = width - image.width - gap
        buttonSize.width = min(buttonSize.width, max(0, available - gap))
        let text = labelSize(title, available - (button.isHidden ? 0 : buttonSize.width + gap))
        let height = max(Theme.Control.sidebarRow, text.height, image.height, buttonSize.height)
        put(icon, inset, (height - image.height) / 2, image)
        put(title, inset + image.width + gap, (height - text.height) / 2, text)
        put(button, inset + width - buttonSize.width, (height - buttonSize.height) / 2, buttonSize)
        return height
      case .filteredOut:
        let text = labelSize(title, width - 2 * gap)
        buttonSize.width = min(buttonSize.width, text.width)
        let height = text.height + (button.isHidden ? 0 : gap + buttonSize.height)
        let top = max(0, (Theme.Control.sidebarRow - height) / 2)
        put(title, inset + gap, top, text)
        put(button, inset + gap, top + text.height + gap, buttonSize)
        return max(Theme.Control.sidebarRow, height)
      case .loading:
        let (text, spin) = (labelSize(title, width), spinner.intrinsicContentSize)
        let top = spin.height + Theme.Spacing.extraSmall
        put(spinner, inset + (min(width, title.intrinsicContentSize.width) - spin.width) / 2, 0, spin)
        put(title, inset, top, text)
        return top + text.height
      case .noMatches, .empty:
        let (text, hint) = (labelSize(title, width), detail.isHidden ? .zero : labelSize(detail, width))
        let total = image.height + gap + text.height + (detail.isHidden ? 0 : gap + hint.height)
        let height = max(detail.isHidden ? 150 : 173, total + 2 * inset)
        let top = (height - total) / 2
        put(icon, (bounds.width - image.width) / 2, top, image)
        put(title, inset, top + image.height + gap, text)
        put(detail, inset, top + image.height + gap * 2 + text.height, hint)
        return height
      }
    }
  }
#endif
