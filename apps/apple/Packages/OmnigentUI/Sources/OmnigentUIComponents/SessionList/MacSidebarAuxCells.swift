import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
nonisolated extension Locale {
  func loc(_ key: String.LocalizationValue) -> String { String(localized: key, locale: self) }
  func locRes(_ res: LocalizedStringResource) -> String {
    var copy = res
    copy.locale = self
    return String(localized: copy)
  }
  func locText(_ text: String) -> String { String(localized: .init(text), locale: self) }
  func locKey(_ key: String) -> String { locRes(LocalizedStringResource(stringLiteral: key)) }
}
extension CGRect {
  func hSlot(_ xPos: CGFloat, _ wide: CGFloat, _ tall: CGFloat, rtl: Bool) -> CGRect {
    horizontalSlot(xPos, width: wide, height: tall, rtl: rtl)
  }
}
struct SidebarTextEnv: Equatable {
  let (locale, enabled, rtl): (Locale, Bool, Bool)
  let (size, weight, scheme): (InterfaceTextSize, InterfaceTextWeight?, InterfaceScheme)
  let (contrast, scale): (InterfaceContrast, CGFloat)
  var bold: Bool { weight == .bold }
  init(_ env: NativeViewContext) {
    (locale, enabled, rtl) = (env.locale, env.isEnabled, env.isRightToLeft)
    (size, weight, scheme) = (env.dynamicTypeSize, env.legibilityWeight, env.colorScheme)
    (contrast, scale) = (env.colorSchemeContrast, env.displayScale)
  }
}
final class SidebarHiddenBadgeView: NativeLayoutView {
  let activity = SidebarActivityView()
  private let observation = SidebarHiddenActivity()
  private var (key, pendingHidden): (String?, SidebarHiddenMarker?) = (nil, nil)
  private var env = NativeViewContext()
  var onMarkerChange: ((SidebarMarker?) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(activity)
    isHidden = true
    attachmentDidChange = { [weak self] in $0 ? self?.observe() : self?.observation.cancel() }
  }
  func show(key: String, hidden: SidebarHiddenMarker?, in env: NativeViewContext) {
    if self.key != key {
      observation.cancel()
      render(nil)
    }
    (self.key, self.env, pendingHidden) = (key, env, hidden)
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
    if let marker { activity.show(marker, in: env, help: marker.defaultHelp) }
    isHidden = marker == nil
    let label = marker?.accessibilityText
    configureAccessibility(label: label, role: .staticText, isElement: !isHidden)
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
  private let (name, activity) = (NativeLabel("", lines: 1), SidebarActivityView())
  private var (source, marker): (SidebarProjectMore?, SidebarMarker?) = (nil, nil)
  private var env = NativeViewContext()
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
    name.configureAccessibility(isElement: false)
    activity.configureAccessibility(isElement: false)
    addSubviews([name, activity, button])
    configureAccessibility(isElement: false)
    #if os(macOS)
      setAccessibleElements([button])
    #endif
  }
  func show(
    _ next: SidebarProjectMore, env: NativeViewContext, fontSize: CGFloat? = nil, resetMarker: Bool
  ) {
    if resetMarker { marker = nil }
    (source, self.env) = (next, env)
    let enabled = !next.isWaiting && env.isEnabled
    name.font = fontSize.map { .systemFont(ofSize: $0) } ?? env.font(.body)
    (name.value, button.isEnabled) = (next.title, enabled)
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
    var help: String?
    if case .needsYou(let num) = next { help = NeedsYouCapsule.help(requests: num) }
    if let next { activity.show(next, in: env, help: help) }
    button.setToolTip(help)
    activity.isHidden = next == nil
    let label = [source.title, next?.accessibilityText].compactMap(\.self).joined(separator: ", ")
    let id = "project-show-more-\(source.projectID)"
    button.configureAccessibility(id: id, label: label, role: .button)
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let mark = activity.isHidden ? CGSize.zero : activity.idealSize
    let text = name.contentSizeThatFits()
    let indent = 2 * horizontalInset + SessionFamilyMetrics.folderNoteIndent
    let wide = indent + ceil(text.width) + 4 + mark.width
    let tall = max(Theme.Control.sidebarRow, ceil(text.height), mark.height)
    return CGSize(width: limit.width ?? wide, height: tall)
  }
  override func arrange(in rect: CGRect) {
    let (trail, rtl) = (horizontalInset, env.isRightToLeft)
    let lead = trail + SessionFamilyMetrics.folderNoteIndent
    let mark = activity.isHidden ? CGSize.zero : activity.idealSize
    name.align(rtl ? .right : .left)
    let avail = max(0, rect.width - lead - trail - mark.width - (mark.width > 0 ? 4 : 0))
    let slot = rect.hSlot(lead, avail, ceil(name.contentSizeThatFits().height), rtl: rtl)
    #if os(macOS)
      name.frame = name.frame(forAlignmentRect: slot)
    #else
      name.place(in: slot)
    #endif
    let actX = rect.width - trail - mark.width
    activity.place(in: rect.hSlot(actX, mark.width, mark.height, rtl: rtl))
    button.place(in: rect)
  }
  @objc private func loadMore() { if button.isEnabled { source?.more() } }
}
final class SidebarPagingView: NativeLayoutView {
  private let (search, more) = (ContentButton(frame: .zero), ContentButton(frame: .zero))
  #if os(macOS)
    private let spinner = NativeSpinner(size: .small, spinning: false)
  #endif
  private struct Appearance: Equatable {
    let (search, loading): (Bool, Bool)
    let (title, loaded, fontSize, env): (String?, Int?, CGFloat, SidebarTextEnv)
  }
  private var rendered: Appearance?
  private var commands = SidebarPagingCommands()
  private let paging = SidebarPagingTracker()
  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      (search.title, search.imagePosition) = (sloc("Search all sessions"), .imageLeading)
      (search.bezelStyle, search.image) = (.rounded, .sym("magnifyingglass"))
      (more.isBordered, more.contentTintColor) = (false, .secondaryLabelColor)
      spinner.configureAccessibility(isElement: false)
      addSubviews([search, more, spinner])
    #else
      let icon = NativeImage.sym("magnifyingglass")
      search.configuration = .sidebarPlain(
        image: icon, padding: Space.small, lineBreak: .byWordWrapping)
      search.contentHorizontalAlignment = .leading
      more.configuration = .sidebarPlain(color: .secondaryLabel, lineBreak: .byWordWrapping)
      for btn in [search, more] {
        btn.isPointerInteractionEnabled = true
        btn.titleLabel?.adjustsFontForContentSizeCategory = true
        addSubview(btn)
      }
    #endif
    search.identify("sidebar-search-all")
    more.identify("sidebar-load-more")
    search.bindSelfAction(#selector(runSearch), press: true)
    more.bindSelfAction(#selector(loadMore), press: true)
    configureAccessibility(isElement: false)
  }
  @discardableResult func show(
    _ next: SidebarPagingCommands, env: NativeViewContext, fontSize: CGFloat? = nil
  ) -> Bool {
    let prev = commands.nextPage
    commands = next
    let moved = paging.transition(from: prev, to: next.nextPage)
    let page = next.nextPage
    let size = fontSize ?? env.font(.body).pointSize
    let app = Appearance(
      search: next.search != nil, loading: page?.isLoading == true, title: page?.title,
      loaded: page?.loaded, fontSize: size, env: SidebarTextEnv(env))
    guard rendered != app else { return moved }
    rendered = app
    (search.isHidden, more.isHidden) = (next.search == nil, page == nil)
    (search.isEnabled, more.isEnabled) = (env.isEnabled, env.isEnabled && page?.isLoading == false)
    let searchTitle = env.loc("Search all sessions")
    let moreTitle = page.map { $0.isLoading ? env.loc("Loading…") : $0.title }
    if let page {
      let (lbl, val) = (page.accessibilityLabel, page.accessibilityValue)
      more.configureAccessibility(id: "sidebar-load-more", label: lbl, value: val)
    }
    #if os(macOS)
      search.title = searchTitle
      search.imagePosition = app.env.rtl ? .imageRight : .imageLeft
      spinner.isSpinning = app.loading
      let font = NSFont.sidebar(app.fontSize, bold: app.env.bold)
      if search.font != font { search.font = font }
      if more.font != font { more.font = font }
      if let moreTitle { more.title = moreTitle }
      setAccessibleElements([search, more].filter { !$0.isHidden })
    #else
      (search.configuration?.title, more.configuration?.title) = (searchTitle, moreTitle)
      more.configuration?.showsActivityIndicator = app.loading
      let tint = env.tint(Theme.accent)
      if tintColor != tint { tintColor = tint }
    #endif
    invalidateMeasurement()
    return true
  }
  func triggerAutoLoad(isReady: @escaping @MainActor () -> Bool) {
    let latest: @MainActor () -> SidebarNextPage? = { [weak self] in self?.commands.nextPage }
    paging.triggerAutoLoad(for: commands.nextPage, isReady: isReady, latest: latest)
  }
  func reset(clearState: Bool = false) {
    paging.reset()
    if clearState { (commands, rendered) = (SidebarPagingCommands(), nil) }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    #if os(macOS)
      let searchH = search.isHidden ? 0 : search.intrinsicContentSize.height
      let moreH = more.isHidden ? 0 : more.intrinsicContentSize.height
      return CGSize(width: limit.width ?? 0, height: max(Theme.Control.sidebarRow, searchH + moreH))
    #else
      let width = limit.width ?? 280
      let fit = CGSize(width: max(1, width - 2 * Space.medium), height: .greatestFiniteMagnitude)
      func row(_ btn: ContentButton) -> CGFloat {
        btn.isHidden ? 0 : max(Theme.Control.target, btn.sizeThatFits(fit).height)
      }
      return CGSize(width: width, height: row(search) + row(more) + 2 * Space.extraSmall)
    #endif
  }
  override func arrange(in rect: CGRect) {
    let (inset, span) = (Space.medium, max(0, rect.width - 2 * Space.medium))
    #if os(macOS)
      let rtl = rendered?.env.rtl == true
      let searchH = search.isHidden ? 0 : search.intrinsicContentSize.height
      let searchW = min(span, search.intrinsicContentSize.width)
      let searchX = rtl ? rect.maxX - inset - searchW : rect.minX + inset
      let searchY = rect.minY + (more.isHidden ? (rect.height - searchH) / 2 : 0)
      search.place(x: searchX, y: searchY, width: searchW, height: searchH)
      more.place(
        x: rect.minX + inset, y: rect.minY + searchH, width: span,
        height: max(0, rect.height - searchH))
      let diam = spinner.intrinsicContentSize.height
      let dist = ceil(more.attributedTitle.size().width / 2) + Space.small
      let spinX = rtl ? more.frame.midX + dist : more.frame.midX - dist - diam
      spinner.place(x: spinX, y: more.frame.midY - diam / 2, width: diam, height: diam)
    #else
      let top = rect.minY + Space.extraSmall
      let fit = CGSize(width: max(1, span), height: .greatestFiniteMagnitude)
      let searchH = search.isHidden ? 0 : max(Theme.Control.target, search.sizeThatFits(fit).height)
      search.place(x: rect.minX + inset, y: top, width: span, height: searchH)
      let moreH = more.isHidden ? 0 : max(0, rect.maxY - Space.extraSmall - top - searchH)
      more.place(x: rect.minX + inset, y: top + searchH, width: span, height: moreH)
    #endif
  }
  @objc private func runSearch() { if search.isEnabled { commands.search?() } }
  @objc private func loadMore() { if more.isEnabled { paging.loadManually(commands.nextPage) } }
}
#if os(macOS)
  extension NSFont {
    static func sidebar(_ size: CGFloat, bold: Bool = false) -> NSFont {
      .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    }
  }
  final class MacSidebarMoreCell: MacSidebarCell {
    private let moreView = SidebarMoreView()
    var observation = MacSidebarProjectActivity()
    private var source: SidebarProjectMore?
    override var isFlipped: Bool { true }
    override func setup() {
      addSubview(moreView)
      configureAccessibility(isElement: false)
      setAccessibleElements([moreView.button])
    }
    func show(_ next: SidebarProjectMore, env: NativeViewContext, fontSize: CGFloat) {
      let changed = source?.projectID != next.projectID
      if changed { observation.end(source?.projectID, in: self) }
      source = next
      moreView.show(next, env: env, fontSize: fontSize, resetMarker: changed)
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
      if let ctx = NSGraphicsContext.current?.cgContext {
        SidebarBoxPart.bottom.draw(in: bounds, context: ctx)
      }
    }
  }
  final class MacSidebarNoticeCell: MacSidebarCell {
    enum Notice: Equatable {
      case noProjects, noSessions, loadingSessions
      case composing(String, SidebarBoxPart)
    }
    private struct Style: Equatable {
      let (notice, fontSize, bold, rtl): (Notice, CGFloat, Bool, Bool)
    }
    private let label = NativeLabel("", secondary: true, lines: 1)
    private var (draft, progress): (NativeIcon?, NativeSpinner?) = (nil, nil)
    private var (highlight, rendered): (MacSidebarRowHighlight?, Style?) = (nil, nil)
    override var isFlipped: Bool { true }
    override func setup() {
      addSubview(label)
      configureAccessibility(isElement: false)
    }
    func show(_ notice: Notice, env: NativeViewContext, fontSize: CGFloat) {
      let bold = env.legibilityWeight == .bold
      let next = Style(notice: notice, fontSize: fontSize, bold: bold, rtl: env.isRightToLeft)
      var paint: MacSidebarRowHighlight?
      if case .composing = notice { paint = .init(selected: true, hovered: false, in: env) }
      if highlight != paint { (highlight, needsDisplay) = (paint, true) }
      guard rendered != next else { return }
      rendered = next
      draft?.isHidden = true
      label.textColor = .secondaryLabelColor
      label.identify(nil)
      label.setAccessibilitySelected(false)
      if notice == .loadingSessions {
        let ind = ensure(&progress) {
          let spin = NativeSpinner(size: .small, spinning: true)
          spin.identify(nil, label: sloc("Loading sessions"))
          return spin
        }
        (label.isHidden, ind.isHidden, ind.isSpinning) = (true, false, true)
        setAccessibleElements([ind])
      } else {
        progress?.isSpinning = false
        progress?.isHidden = true
        label.isHidden = false
        let font = NSFont.sidebar(fontSize, bold: next.bold)
        if case .composing(let proj, _) = notice {
          let icon = ensure(&draft) { NativeIcon(symbol: "plus.bubble", tintColor: .labelColor) }
          (icon.isHidden, label.textColor, label.value) = (false, .labelColor, sloc("New session"))
          label.font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
          label.configureAccessibility(id: "sidebar-project-new-session-\(proj)", selected: true)
        } else {
          let msg: String.LocalizationValue = notice == .noProjects ? "No projects" : "No sessions"
          (label.value, label.font) = (sloc(msg), font)
        }
        label.align(next.rtl ? .right : .left)
        setAccessibleElements([label])
      }
      invalidateIntrinsicContentSize()
      (needsLayout, needsDisplay) = (true, true)
    }
    override var intrinsicContentSize: NSSize {
      let loading = rendered?.notice == .loadingSessions
      let tall = loading ? progress?.intrinsicContentSize.height : label.intrinsicContentSize.height
      return NSSize(
        width: NSView.noIntrinsicMetric, height: max(Theme.Control.sidebarRow, tall ?? 0))
    }
    override func layout() {
      super.layout()
      guard let rendered else { return }
      let (rtl, isEmpty) = (rendered.rtl, rendered.notice == .noProjects)
      let trail = isEmpty ? Space.medium : SidebarBoxMetrics.contentInset
      var lead = isEmpty ? trail : trail + SessionFamilyMetrics.folderNoteIndent
      if let draft, !draft.isHidden {
        let size = SessionFamilyMetrics.markWidth
        draft.frame = bounds.hSlot(lead, size, size, rtl: rtl)
        lead += size + Space.small
      }
      if rendered.notice == .loadingSessions, let progress {
        let size = progress.intrinsicContentSize
        progress.place(in: bounds.hSlot(lead, size.width, size.height, rtl: rtl))
      } else {
        let tall = ceil(label.intrinsicContentSize.height)
        label.frame = bounds.hSlot(lead, max(0, bounds.width - lead - trail), tall, rtl: rtl)
      }
    }
    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let rendered, rendered.notice != .noProjects,
        let ctx = NSGraphicsContext.current?.cgContext
      else { return }
      if case .composing(_, let box) = rendered.notice {
        box.draw(in: bounds, context: ctx)
        highlight?.draw(in: bounds, box: box, indent: 0)
      } else {
        SidebarBoxPart.bottom.draw(in: bounds, context: ctx)
      }
    }
  }
  final class MacSidebarPagingCell: MacSidebarCell {
    private let pagingView = SidebarPagingView()
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
      .init(width: NSView.noIntrinsicMetric, height: pagingView.preferredSize(in: .init()).height)
    }
    override func setup() {
      addSubview(pagingView)
      configureAccessibility(isElement: false)
    }
    func show(_ next: SidebarPagingCommands, env: NativeViewContext, fontSize: CGFloat) {
      guard pagingView.show(next, env: env, fontSize: fontSize) else { return }
      invalidateIntrinsicContentSize()
      (needsLayout, needsDisplay) = (true, true)
    }
    override func layout() {
      super.layout()
      pagingView.frame = bounds
    }
    override func viewWillDraw() {
      super.viewWillDraw()
      if !visibleRect.isEmpty {
        pagingView.triggerAutoLoad { [weak self] in
          guard let self else { return false }
          return unsafe window != nil && !visibleRect.isEmpty
        }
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
  final class MacSidebarPlaceholderCell: MacSidebarCell {
    struct Source {
      enum Message: Equatable {
        case pagesFailure(String)
        case empty(SidebarEmptyState.Content)
      }
      let message: Message
      var action: (@MainActor () -> Void)?
      static func empty(
        _ content: SidebarEmptyState.Content, setQuickFilter: (@MainActor (SessionFilter?) -> Void)?
      ) -> Self? {
        guard content != .nothing else { return nil }
        var act: (@MainActor () -> Void)?
        if case .filteredOut = content, let set = setQuickFilter { act = { set(nil) } }
        return Self(message: .empty(content), action: act)
      }
    }
    private struct Appearance: Equatable {
      let (message, hasAction, env): (Source.Message, Bool, SidebarTextEnv)
    }
    private let (icon, title) = (NativeIcon(), NSTextField(wrappingLabelWithString: ""))
    private let (detail, button) = (NSTextField(wrappingLabelWithString: ""), NSButton())
    private let spinner = NativeSpinner(size: .regular, spinning: false)
    private var (rendered, action): (Appearance?, (@MainActor () -> Void)?) = (nil, nil)
    override func setup() {
      setContentHuggingPriority(.defaultHigh, for: .vertical)
      (detail.textColor, detail.alignment) = (.secondaryLabelColor, .center)
      (button.bezelStyle, button.target, button.action) = (.rounded, self, #selector(press))
      addSubviews([icon, title, detail, button, spinner])
    }
    @discardableResult func show(_ source: Source, env: NativeViewContext) -> Bool {
      action = source.action
      let next = Appearance(message: source.message, hasAction: action != nil, env: .init(env))
      guard rendered != next else { return false }
      rendered = next
      applyDirection(env)
      let loading = next.message == .empty(.loading)
      button.userInterfaceLayoutDirection = userInterfaceLayoutDirection
      (button.isHidden, button.isEnabled) = (!next.hasAction, next.env.enabled && next.hasAction)
      (title.textColor, title.maximumNumberOfLines) = (.secondaryLabelColor, 0)
      (title.alignment, icon.isHidden) = (next.env.rtl ? .right : .left, true)
      (detail.isHidden, spinner.isHidden) = (true, !loading)
      (spinner.isSpinning, toolTip) = (loading, nil)
      title.setAccessibilityElement(!loading)
      setAccessibilityIdentifier("")
      func setBtn(
        _ id: String, _ txt: String, _ border: Bool, _ tint: NSColor?,
        _ size: NSControl.ControlSize, _ font: NSFont?
      ) {
        (button.isBordered, button.contentTintColor, button.controlSize) = (border, tint, size)
        (button.font, button.title) = (font, txt)
        button.identify(id)
      }
      func center(_ text: String, _ hint: String?, _ sym: String) {
        (title.stringValue, title.font) = (text, env.font(.title2, weight: .bold))
        (title.alignment, title.textColor, icon.isHidden) = (.center, .labelColor, false)
        if let hint {
          (detail.stringValue, detail.font, detail.isHidden) = (hint, env.font(.body), false)
        }
        icon.show(symbol: sym, pointSize: env.font(.largeTitle).pointSize * 1.5)
      }
      switch next.message {
      case .pagesFailure(let failure):
        setAccessibilityIdentifier("sidebar-pages-failure")
        (toolTip, icon.isHidden, title.maximumNumberOfLines) = (failure, false, 2)
        title.stringValue = SidebarNavigationItem.pagesFailureText
        title.font = env.font(.caption1)
        icon.show(symbol: "exclamationmark.circle", pointSize: env.font(.body).pointSize)
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .small))
        setBtn("sidebar-pages-retry", env.loc("Retry"), true, nil, .small, font)
      case .empty(.filteredOut(let text)):
        (title.stringValue, title.font) = (text, env.font(.callout))
        setBtn(
          "sidebar-clear-filter", env.loc("Show All Sessions"), false, .linkColor, .regular,
          title.font)
      case .empty(.loading):
        (title.stringValue, title.font) = (env.loc("Loading sessions…"), env.font(.body))
        spinner.setAccessibilityLabel(title.stringValue)
      case .empty(.noMatches(let query)):
        let hint = env.loc("Check the spelling or try a new search.")
        center(env.loc("No Results for “\(query)”"), hint, "magnifyingglass")
      case .empty(.empty(let text)): center(text, nil, "bubble.left.and.bubble.right")
      case .empty(.nothing): break
      }
      configureAccessibility(help: toolTip, role: .group, isElement: toolTip != nil)
      setAccessibleElements(
        (loading ? [spinner] : [title, detail, button]).filter { !$0.isHidden })
      invalidateIntrinsicContentSize()
      needsLayout = true
      return bounds.height != intrinsicContentSize.height
    }
    override func prepareForReuse() {
      super.prepareForReuse()
      (action, rendered, spinner.isSpinning) = (nil, nil, false)
    }
    @objc private func press() { if button.isEnabled { action?() } }
    override var isFlipped: Bool { true }
    override func setFrameSize(_ newSize: NSSize) {
      let changed = newSize.width != bounds.width
      super.setFrameSize(newSize)
      if changed { invalidateIntrinsicContentSize() }
    }
    override var intrinsicContentSize: NSSize {
      .init(width: NSView.noIntrinsicMetric, height: measure(place: false))
    }
    override func layout() {
      super.layout()
      _ = measure(place: true)
    }
    private func measure(place: Bool) -> CGFloat {
      guard let rendered else { return Theme.Control.sidebarRow }
      let (gap, inset) = (Space.small, Space.medium)
      let width = max(0, bounds.width - 2 * inset)
      func labelSz(_ label: NSTextField, _ limit: CGFloat) -> NSSize {
        let box = NSRect(x: 0, y: 0, width: max(1, limit), height: .greatestFiniteMagnitude)
        let tall = ceil(label.cell?.cellSize(forBounds: box).height ?? 0)
        return NSSize(width: max(0, limit), height: tall)
      }
      func put(_ view: NSView, _ lead: CGFloat, _ top: CGFloat, _ size: NSSize) {
        guard place else { return }
        let xPos = rendered.env.rtl ? bounds.width - lead - size.width : lead
        view.frame = NSRect(x: floor(xPos), y: floor(top), width: size.width, height: size.height)
      }
      var btnSz = button.isHidden ? .zero : button.intrinsicContentSize
      let img = icon.intrinsicContentSize
      switch rendered.message {
      case .pagesFailure:
        let avail = width - img.width - gap
        btnSz.width = min(btnSz.width, max(0, avail - gap))
        let txt = labelSz(title, avail - (button.isHidden ? 0 : btnSz.width + gap))
        let tall = max(Theme.Control.sidebarRow, txt.height, img.height, btnSz.height)
        put(icon, inset, (tall - img.height) / 2, img)
        put(title, inset + img.width + gap, (tall - txt.height) / 2, txt)
        put(button, inset + width - btnSz.width, (tall - btnSz.height) / 2, btnSz)
        return tall
      case .empty(.filteredOut):
        let txt = labelSz(title, width - 2 * gap)
        btnSz.width = min(btnSz.width, txt.width)
        let tall = txt.height + (button.isHidden ? 0 : gap + btnSz.height)
        let top = max(0, (Theme.Control.sidebarRow - tall) / 2)
        put(title, inset + gap, top, txt)
        put(button, inset + gap, top + txt.height + gap, btnSz)
        return max(Theme.Control.sidebarRow, tall)
      case .empty(.loading):
        let (txt, spin) = (labelSz(title, width), spinner.intrinsicContentSize)
        let top = spin.height + Space.extraSmall
        let spinX = inset + (min(width, title.intrinsicContentSize.width) - spin.width) / 2
        put(spinner, spinX, 0, spin)
        put(title, inset, top, txt)
        return top + txt.height
      case .empty(.noMatches), .empty(.empty):
        let (txt, hint) = (labelSz(title, width), detail.isHidden ? .zero : labelSz(detail, width))
        let total = img.height + gap + txt.height + (detail.isHidden ? 0 : gap + hint.height)
        let tall = max(detail.isHidden ? 150 : 173, total + 2 * inset)
        let top = (tall - total) / 2
        put(icon, (bounds.width - img.width) / 2, top, img)
        put(title, inset, top + img.height + gap, txt)
        put(detail, inset, top + img.height + gap * 2 + txt.height, hint)
        return tall
      case .empty(.nothing): return Theme.Control.sidebarRow
      }
    }
  }
#endif
