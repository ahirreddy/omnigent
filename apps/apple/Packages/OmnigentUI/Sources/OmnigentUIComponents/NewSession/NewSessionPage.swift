import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// New-session start page pairing the mascot hero, composer, and launch options.
public struct NewSessionPage {
  @NativeValue private var draft: String
  fileprivate let composer: ComposerViewState
  fileprivate let actions: ComposerActions
  fileprivate let (heading, subtitle): (String?, String?)
  fileprivate let importSessions: (@MainActor () -> Void)?
  fileprivate let (showsContextDetails, isFloating): (Bool, Bool)
  fileprivate let options: NewSessionOptions?
  fileprivate let optionActions: NewSessionOptionActions
  fileprivate let supplementary: NativeView?
  fileprivate let supplementaryShown: Bool
  fileprivate let focusComposerRevision: Int
  static let composerWidth = Theme.transcriptWidth + 2 * Theme.Spacing.extraLarge
  /// Default heading shown when server branding does not specify one.
  public static let defaultHeading = "What should we build?"
  /// Creates the new-session start page with composer and workspace options.
  public init(draft: NativeValue<String>, composer: ComposerViewState, actions: ComposerActions, heading: String? = nil, subtitle: String? = nil, importSessions: (@MainActor () -> Void)? = nil, showsContextDetails: Bool = false, options: NewSessionOptions? = nil, optionActions: NewSessionOptionActions = .init(), isFloating: Bool = false, supplementary: NativeView? = nil, supplementaryShown: Bool = false, focusComposerRevision: Int = 0) {
    (_draft, self.composer, self.actions, self.heading, self.subtitle) = (draft, composer, actions, heading, subtitle)
    (self.importSessions, self.showsContextDetails, self.options, self.optionActions, self.isFloating) = (
      importSessions, showsContextDetails, options, optionActions, isFloating)
    (self.supplementary, self.supplementaryShown, self.focusComposerRevision) = (
      supplementary, supplementaryShown, focusComposerRevision)
  }
  static func greeting(hour: Int) -> String { "Good \(hour < 12 ? "morning" : (hour < 17 ? "afternoon" : "evening")). \(defaultHeading)" }
  fileprivate func usesStartCard(in context: NativeViewContext) -> Bool { !isFloating && context.composerLayoutStyle == .card && !context.composerFillsWindow }
  /// Creates the session setup controls and draft editor.
  public func makeView(in context: NativeViewContext) -> NativeView { StartPage(self, in: context) }
  /// Updates available options and layout while retaining the draft editor.
  public func update(_ view: NativeView, in context: NativeViewContext) { (view as? StartPage)?.refresh(self, in: context) }
  fileprivate func editor(in context: NativeViewContext) -> ComposerView {
    var state = composer
    if context.composerFillsWindow { state.submitWithCommandReturn = true }
    var editor = ComposerView(draft: $draft, state: state, actions: actions, showsContextDetails: showsContextDetails)
    editor.isStartCard = usesStartCard(in: context)
    return editor
  }
  static func gaze(at location: CGPoint, in size: CGSize) -> CGSize {
    CGSize(width: (location.x / max(size.width, 1) - 0.5) * 2, height: (location.y / max(size.height, 1) - 0.5) * 2)
  }
}
private final class StartPage: NativeSlot {
  private let composer: NativeView
  private let (options, hero, supplementarySlot) = (NativeSlot(), StarterHeading(frame: .zero), NativeSlot())
  private let (column, optionColumn): (ContentColumn, ContentColumn)
  private let editor = NativeStack(.vertical, spacing: Theme.Spacing.small)
  private var (layout, home, scrollPane): (Layout?, ContentColumn?, NativeScrollPane?) = (nil, nil, nil)
  private var pageBackdrop: ThemeBackdrop?
  private var (showsSupplementary, lastFocusRevision) = (false, 0)
  private struct Layout: Equatable {
    let (floating, pinned, startCard, poweredBy, imports): (Bool, Bool, Bool, Bool, Bool)
  }
  init(_ model: NewSessionPage, in context: NativeViewContext) {
    composer = model.editor(in: context).makeView(in: context)
    (column, optionColumn) = (ContentColumn(composer, maximum: NewSessionPage.composerWidth), ContentColumn(options, maximum: Theme.transcriptWidth))
    super.init(frame: .zero)
    lastFocusRevision = model.focusComposerRevision
    refresh(model, in: context, initial: true)
  }
  private func refreshOptions(_ model: NewSessionPage, in context: NativeViewContext) {
    if let value = model.options {
      let bar = NewSessionOptionsBar(options: value, actions: model.optionActions, integrated: model.usesStartCard(in: context))
      if let view = options.content { bar.update(view, in: context) } else { options.content = bar.makeView(in: context) }
    } else {
      options.content = nil
    }
    optionColumn.isHidden = model.options == nil
  }
  func refresh(_ model: NewSessionPage, in context: NativeViewContext, initial: Bool = false) {
    let pinned = (context.layoutWidth == .compact || context.hasDeviceHinge) && context.composerLayoutStyle == .touch
    let startCard = model.usesStartCard(in: context)
    let fullWidth = startCard || pinned || context.hasDeviceHinge
    (column.maximum, optionColumn.maximum) = (fullWidth ? .greatestFiniteMagnitude : NewSessionPage.composerWidth, fullWidth ? .greatestFiniteMagnitude : Theme.transcriptWidth)
    optionColumn.insets = ContentInsets(horizontal: startCard ? Theme.Spacing.medium : (context.hasDeviceHinge ? Theme.Spacing.small : Theme.Spacing.extraLarge), vertical: 0)
    if !initial { model.editor(in: context).update(composer, in: context) }
    refreshOptions(model, in: context)
    if supplementarySlot.content !== model.supplementary { supplementarySlot.content = model.supplementary }
    let next = Layout(floating: model.isFloating, pinned: pinned, startCard: startCard, poweredBy: context.appBranding?.poweredBy == true, imports: model.importSessions != nil)
    if !model.isFloating { hero.show(model, in: context) }
    let supplementaryChanged = showsSupplementary != model.supplementaryShown
    showsSupplementary = model.supplementaryShown
    if next != layout {
      if layout?.startCard != startCard {
        editor.spacing = startCard ? 0 : Theme.Spacing.small
        editor.setViews(startCard ? [optionColumn, column] : [column, optionColumn])
      }
      (home, scrollPane, pageBackdrop, layout) = (nil, nil, nil, next)
      identify(model.isFloating ? "new-session-floating" : "new-session-page")
      if model.isFloating {
        content = editor
      } else {
        buildPage(model, layout: next, in: context)
      }
    } else {
      if !model.isFloating { pageBackdrop?.configure(.canvas, in: context) }
      if supplementaryChanged, let scrollPane {
        scrollPane.centersShortContent = !startCard || !showsSupplementary
        requestLayout()
      }
    }
    if model.focusComposerRevision != lastFocusRevision {
      lastFocusRevision = model.focusComposerRevision
      scrollPane?.move(to: 0)
      focusComposerInput()
    }
  }
  private func buildPage(_ model: NewSessionPage, layout next: Layout, in context: NativeViewContext) {
    let (pinned, startCard, page) = (next.pinned, next.startCard, NativeStack(.vertical))
    let backdrop = ThemeBackdrop(.canvas, in: context)
    (page.backdrop, pageBackdrop) = (backdrop, backdrop)
    let center = NativeStack(.vertical, spacing: startCard ? 32 : Theme.Spacing.extraLarge, insets: startCard ? .zero : .init(horizontal: 0, vertical: pinned ? Theme.Spacing.large : Theme.Spacing.section), alignment: .center, views: [hero])
    if !pinned { center.append(editor) }
    if let run = model.importSessions {
      center.append(ContentAction("Import your recent sessions", symbol: "square.and.arrow.down", in: context, action: run).named("new-session-import"))
    }
    let body: NativeView
    if startCard {
      let outer = NativeStack(.vertical, spacing: 0, alignment: .center, views: [center, supplementarySlot])
      if next.poweredBy { outer.append(PoweredByFooter().makeView(in: context)) }
      let column = ContentColumn(outer, maximum: 768)
      home = column
      body = column
    } else {
      if !pinned { center.append(supplementarySlot) }
      if next.poweredBy && !pinned { center.append(PoweredByFooter().makeView(in: context)) }
      body = center
    }
    let scroll = NativeScrollPane(content: body, centersShortContent: !startCard || !showsSupplementary)
    scrollPane = scroll
    #if os(iOS)
      scroll.scrollView.keyboardDismissMode = .interactive
    #endif
    page.append(scroll, share: 1)
    if pinned { page.append(editor) }
    content = page
  }
  private func focusComposerInput() {
    #if os(macOS)
      func findTextView(in view: NSView) -> NSTextView? {
        if let tv = view as? NSTextView, tv.isEditable { return tv }
        for child in view.subviews { if let found = findTextView(in: child) { return found } }
        return nil
      }
      if let tv = findTextView(in: composer), let win = unsafe tv.window {
        win.makeFirstResponder(tv)
        let end = (tv.string as NSString).length
        tv.setSelectedRange(NSRange(location: end, length: 0))
      }
    #else
      func findTextView(in view: UIView) -> UITextView? {
        if let tv = view as? UITextView, tv.isEditable { return tv }
        for child in view.subviews { if let found = findTextView(in: child) { return found } }
        return nil
      }
      findTextView(in: composer)?.becomeFirstResponder()
    #endif
  }
  override func arrange(in rect: CGRect) {
    if let home {
      let narrow = rect.width < 680
      let margin: CGFloat = narrow ? 20 : 40
      let top: CGFloat = showsSupplementary ? (narrow ? 40 : min(104, max(48, floor(rect.height * 0.1)))) : 40
      home.insets = .init(top: top, leading: margin, bottom: 40, trailing: margin)
    }
    super.arrange(in: rect)
  }
}
private final class StarterHeading: NativeSlot {
  private var (mascot, context, key): (NativeView?, NativeViewContext, Header?) = (nil, .init(), nil)
  private struct Header: Equatable {
    let heading: String
    let subtitle: String?
    let branding: AppBranding?
    let (startCard, compact, active, dark): (Bool, Bool, Bool, Bool)
    let pointSize: CGFloat
  }
  func show(_ model: NewSessionPage, in context: NativeViewContext) {
    self.context = context
    let startCard = model.usesStartCard(in: context)
    let heading = model.heading ?? (startCard ? NewSessionPage.greeting(hour: Calendar.current.component(.hour, from: Date())) : NewSessionPage.defaultHeading)
    let next = Header(heading: heading, subtitle: model.subtitle, branding: context.appBranding, startCard: startCard, compact: context.layoutWidth == .compact, active: context.isActiveTabPane, dark: context.isDark, pointSize: context.font(.body).pointSize)
    guard key != next else { return }
    key = next
    let view = NativeStack(.vertical, spacing: startCard ? Theme.Spacing.extraLarge : Theme.Spacing.large, insets: .init(horizontal: Theme.Spacing.extraLarge, vertical: 0), alignment: .center)
    let (mark, markSize) = (logo(next.branding), startCard ? 48 : Theme.Control.mascot)
    mark.fade(next.active ? 1 : 0)
    view.append(SizedContent(mark, width: markSize, height: markSize))
    if !next.heading.isEmpty {
      let font = startCard ? NativeFont.systemFont(ofSize: next.pointSize * (next.compact ? 1.65 : 2)) : context.font(next.compact ? .title2 : .largeTitle, weight: .medium)
      let label = contentLabel(next.heading, font: font)
      (label as? NativeLabel)?.align(.center)
      applyTitleKerning(label, font: font, startCard: startCard)
      label.configureAccessibility(role: .header)
      view.append(label)
    }
    if let subtitle = model.subtitle {
      let label = contentLabel(subtitle, font: context.font(.body), color: .secondaryText)
      (label as? NativeLabel)?.align(.center)
      view.append(label.named("new-session-subtitle"))
    }
    content = view
  }
  private func logo(_ branding: AppBranding?) -> NativeView {
    if let branding, let image = branding.logoImage {
      let logo = NativeIcon()
      logo.image = image
      logo.configureAccessibility(id: "new-session-logo", label: branding.name, isElement: true)
      mascot = nil
      return logo
    }
    let mascot = OttoView().makeView(in: context)
    self.mascot = mascot
    return mascot
  }
  #if os(macOS)
    private var tracking: NSTrackingArea?
    private func applyTitleKerning(_ heading: ContentLabel, font: NativeFont, startCard: Bool) {
      guard startCard else { return }
      let text = NSMutableAttributedString(attributedString: heading.attributedStringValue)
      text.addAttribute(.kern, value: -0.03 * font.pointSize, range: NSRange(location: 0, length: text.length))
      heading.attributedStringValue = text
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard tracking == nil else { return }
      let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }
    override func mouseMoved(with event: NSEvent) {
      guard let mascot, !context.accessibilityReduceMotion, context.isActiveTabPane else { return }
      OttoView(gaze: NewSessionPage.gaze(at: convert(event.locationInWindow, from: nil), in: bounds.size)).update(mascot, in: context)
    }
    override func mouseExited(with event: NSEvent) { if let mascot { OttoView().update(mascot, in: context) } }
  #else
    private func applyTitleKerning(_ heading: ContentLabel, font: NativeFont, startCard: Bool) {}
  #endif
}
/// Start-option callbacks; `nil` hides the corresponding control.
public struct NewSessionOptionActions {
  /// Chooses a folder by absolute path.
  public var selectFolder: (@MainActor (String) -> Void)?
  /// Reads a host directory for browsing (`nil` reads home).
  public var browse: (@MainActor (String?) async -> Result<FolderListing, FolderBrowseError>)?
  /// Chooses the repository worktree mode.
  public var selectWorktree: (@MainActor (NewSessionWorktreeChoice) -> Void)?
  /// Validates a new worktree branch name.
  public var isValidBranch: (@MainActor (String) -> Bool)?
  /// Sandbox repository editor callbacks.
  public var repositories: SandboxRepositoriesActions?
  /// Sandbox profile picker callbacks.
  public var profiles: SandboxProfilesActions?
  /// Opens the harness setup sheet from the not-ready notice.
  public var setUpHarness: (@MainActor () -> Void)?
  /// Opens Connect a Host from the no-host notice.
  public var connectHost: (@MainActor () -> Void)?
  /// Chooses the target project by name (`nil` for none).
  public var selectProject: (@MainActor (String?) -> Void)?
  /// Sets the optional initial session name.
  public var setName: (@MainActor (String) -> Void)?
  /// MCP launch services toggle and reload callbacks.
  public var mcpServices: McpLaunchActions?
  /// Creates the start-option callbacks; omit any callback to hide its control.
  public init(selectFolder: (@MainActor (String) -> Void)? = nil, browse: (@MainActor (String?) async -> Result<FolderListing, FolderBrowseError>)? = nil, selectWorktree: (@MainActor (NewSessionWorktreeChoice) -> Void)? = nil, isValidBranch: (@MainActor (String) -> Bool)? = nil, repositories: SandboxRepositoriesActions? = nil, profiles: SandboxProfilesActions? = nil, setUpHarness: (@MainActor () -> Void)? = nil) {
    (self.selectFolder, self.browse, self.selectWorktree, self.isValidBranch, self.repositories, self.profiles, self.setUpHarness) = (
      selectFolder, browse, selectWorktree, isValidBranch, repositories, profiles, setUpHarness)
  }
}
/// Centered placeholder notice shown before the new-session composer is ready.
public struct NewSessionNotice {
  private let (title, message, isWaiting): (String, String, Bool)
  private let action: (title: String, run: @MainActor () -> Void)?
  /// Creates a centered notice with optional loading indicator and action button.
  public init(title: String, message: String, isWaiting: Bool = false, action: (title: String, run: @MainActor () -> Void)? = nil) {
    (self.title, self.message, self.isWaiting, self.action) = (title, message, isWaiting, action)
  }
  /// Builds the centered notice view.
  public func makeView(in ctx: NativeViewContext) -> NativeView {
    let stack = vCol(Theme.Spacing.large, insets: .init(Theme.Spacing.extraLarge), alignment: .center, [])
    stack.backdrop = ThemeBackdrop(.canvas, in: ctx)
    stack.appendSpace()
    stack.append(ctx.formHeading(title))
    if isWaiting {
      stack.append(LoadingCaptionView(title: message).named("new-session-notice"))
    } else {
      let label = ctx.muted(message, style: .body)
      (label as? NativeLabel)?.align(.center)
      stack.append(label.named("new-session-notice"))
    }
    if let action { stack.append(ContentAction(action.title, in: ctx, action: action.run).named("new-session-notice-action")) }
    stack.appendSpace()
    return stack
  }
}
func newSessionProjectMenu(project: String?, projects: [String], select: @escaping @MainActor (String?) -> Void, in context: NativeViewContext) -> NativeView {
  let menu = contentMenu(project ?? "No project", symbol: "rectangle.stack", iconOnly: false, sectionTitle: "Projects", in: context) {
    var items: [TabMenuEntry] = [.item("No Project") { select(nil) }]
    if !projects.isEmpty { items.append(.divider) }
    return items + projects.map { name in .item(name, symbol: project == name ? "checkmark" : nil) { select(name) } }
  }
  menu.explain("Work in a project: the session is filed there from the start")
  menu.describeContent("Project, \(project ?? "none")")
  return menu.named("new-session-project")
}
#if os(macOS)
  final class NewSessionSurface: NSView {
    enum Part { case workspace, prompt }
    private let part: Part
    private var contrast: ThemeContrast.Key?
    private var (focused, fill, stroke) = (false, NSColor.clear, NSColor.clear)
    private var (lineWidth, pixel): (CGFloat, CGFloat) = (1, 1)
    private var edge: NSGradient?
    init(_ part: Part, in context: NativeViewContext, focused: Bool = false) {
      self.part = part
      super.init(frame: .zero)
      setAccessibilityElement(false)
      configure(in: context, focused: focused)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    nonisolated override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func configure(in context: NativeViewContext, focused: Bool = false) {
      let palette = context.omnigentTheme.palette(for: context.colorScheme)
      let (dark, increased) = (context.isDark, context.colorSchemeContrast == .increased)
      let next = ThemeContrast.Key(palette: palette, dark: dark, increased: increased)
      let pixel = 1 / max(1, context.displayScale)
      guard contrast != next || self.focused != focused || self.pixel != pixel else { return }
      (contrast, self.focused, self.pixel) = (next, focused, pixel)
      let canvas = (palette.canvas ?? NativeColor.windowBackground).resolved(in: context)
      let foreground = NSColor.primaryText.resolved(in: context)
      let tint = part == .workspace ? (dark ? 0.03 : 0.04) : (dark ? 0.05 : 0)
      let opacity: CGFloat = increased ? 0.5 : (dark ? 0.08 : 0.12) + (focused ? 0.04 : 0)
      (fill, stroke, lineWidth) = (SRGB(canvas).mixed(with: SRGB(foreground), by: tint).color, foreground.withAlphaComponent(opacity), increased ? 1.5 : 1)
      if part == .prompt {
        let accent = ThemeContrast.roles(next).primaryFill.color
        let (fade, color) = (accent.withAlphaComponent(0), accent.withAlphaComponent(focused ? (dark ? 0.65 : 0.72) : (dark ? 0.25 : 0.6)))
        edge = NSGradient(colors: [fade, color, color, color, color, color, fade])
      }
      needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
      let radius = Theme.Radius.large
      var frame = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
      guard !frame.isEmpty else { return }
      if part == .workspace {
        NSBezierPath(rect: bounds).addClip()
        frame.size.height += radius + lineWidth
      }
      let shape = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
      fill.setFill()
      shape.fill()
      stroke.setStroke()
      shape.lineWidth = lineWidth
      shape.stroke()
      if let edge, bounds.width > 2 * radius {
        edge.draw(in: NSRect(x: radius, y: bounds.maxY - pixel, width: bounds.width - 2 * radius, height: pixel), angle: 0)
      }
    }
  }
#endif
