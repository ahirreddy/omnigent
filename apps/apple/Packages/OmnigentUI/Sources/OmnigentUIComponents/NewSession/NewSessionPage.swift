import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The web's new-session page, in the detail column: Otto with tracking eyes, "What should we
/// work on?" (the empty conversation's heading too), and the composer in start mode with the
/// context tray (where it will run, the folder and worktree), the Host and approval-mode chips
/// and the agent, model and effort picker. On a phone the composer stays on the keyboard. An
/// unavailable destination shows in the context row before the first send. Start creates the
/// session and sends the first message immediately.
public struct NewSessionPage {
  @NativeValue private var draft: String
  fileprivate let composer: ComposerViewState
  fileprivate let actions: ComposerActions
  fileprivate let heading: String
  fileprivate let subtitle: String?
  fileprivate let importSessions: (@MainActor () -> Void)?
  fileprivate let showsContextDetails: Bool
  fileprivate let options: NewSessionOptions?
  fileprivate let optionActions: NewSessionOptionActions
  fileprivate let isFloating: Bool
  fileprivate let workflow: NewSessionWorkflowControls?

  /// Creates the page.
  /// - Parameters:
  ///   - draft: The first message.
  ///   - composer: The composer (purpose `.start`), with its tray, hosts and modes.
  ///   - actions: Composer actions; `send` starts the session.
  ///   - heading: The heading; servers and projects can replace it.
  ///   - subtitle: A line under the heading, such as the session a nested agent joins.
  ///   - importSessions: "Import your recent sessions", shown when the list is empty.
  ///   - showsContextDetails: Open the execution-context details (playground captures).
  ///   - options: The folder, worktree and repository chips under the composer.
  ///   - optionActions: Their actions.
  ///   - isFloating: Only the composer and its chips, floated over another page (a project's
  ///     board), without the heading.
  ///   - workflow: A saved workflow's run or planning chat: its review choice and Cancel.
  public init(
    draft: NativeValue<String>, composer: ComposerViewState, actions: ComposerActions,
    heading: String = Self.defaultHeading, subtitle: String? = nil,
    importSessions: (@MainActor () -> Void)? = nil, showsContextDetails: Bool = false,
    options: NewSessionOptions? = nil, optionActions: NewSessionOptionActions = .init(),
    isFloating: Bool = false, workflow: NewSessionWorkflowControls? = nil
  ) {
    self.isFloating = isFloating
    self.workflow = workflow
    self.options = options
    self.optionActions = optionActions
    _draft = draft
    self.composer = composer
    self.actions = actions
    self.heading = heading
    self.subtitle = subtitle
    self.importSessions = importSessions
    self.showsContextDetails = showsContextDetails
  }

  /// The composer's widest: the transcript's column plus the card's own margins.
  static let composerWidth = Theme.transcriptWidth + 2 * Theme.Spacing.extraLarge

  /// The web's new-session heading, when the server's branding sets none.
  public static let defaultHeading = "What should we build?"

  /// Creates the session setup controls and draft editor.
  public func makeView(in context: NativeViewContext) -> NativeView { StartPage(self, in: context) }

  /// Updates available options and layout while retaining the draft editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? StartPage)?.refresh(self, in: context)
  }

  fileprivate func editor(in context: NativeViewContext) -> ComposerView {
    var state = composer
    if context.composerFillsWindow { state.submitWithCommandReturn = true }
    return ComposerView(
      draft: $draft, state: state, actions: actions, showsContextDetails: showsContextDetails)
  }

  static func gaze(at location: CGPoint, in size: CGSize) -> CGSize {
    CGSize(
      width: (location.x / max(size.width, 1) - 0.5) * 2,
      height: (location.y / max(size.height, 1) - 0.5) * 2)
  }
}

private final class StartPage: NativeSlot {
  private let composer: NativeView
  private let options = NativeSlot(frame: .zero)
  private let hero = StarterHeading(frame: .zero)
  private let column: ContentColumn
  private let optionColumn: ContentColumn
  private let editor = NativeStack(.vertical, spacing: Theme.Spacing.small)
  private var layout: Layout?

  private struct Layout: Equatable {
    let floating: Bool
    let pinned: Bool
    let poweredBy: Bool
    let imports: Bool
  }

  init(_ model: NewSessionPage, in context: NativeViewContext) {
    composer = model.editor(in: context).makeView(in: context)
    column = ContentColumn(composer, maximum: NewSessionPage.composerWidth)
    optionColumn = ContentColumn(options, maximum: Theme.transcriptWidth)
    super.init(frame: .zero)
    editor.append(column)
    editor.append(optionColumn)
    refresh(model, in: context, initial: true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func refreshOptions(_ model: NewSessionPage, in context: NativeViewContext) {
    if let value = model.options {
      let bar = NewSessionOptionsBar(options: value, actions: model.optionActions)
      if let view = options.content {
        bar.update(view, in: context)
      } else {
        options.content = bar.makeView(in: context)
      }
    } else {
      options.content = nil
    }
    optionColumn.isHidden = model.options == nil
  }

  func refresh(_ model: NewSessionPage, in context: NativeViewContext, initial: Bool = false) {
    let pinned =
      (context.layoutWidth == .compact || context.hasDeviceHinge)
      && context.composerLayoutStyle == .touch
    let fullWidth = pinned || context.hasDeviceHinge
    column.maximum = fullWidth ? .greatestFiniteMagnitude : NewSessionPage.composerWidth
    optionColumn.maximum = fullWidth ? .greatestFiniteMagnitude : Theme.transcriptWidth
    optionColumn.insets = ContentInsets(
      horizontal: context.hasDeviceHinge ? Theme.Spacing.small : Theme.Spacing.extraLarge,
      vertical: 0)
    if !initial { model.editor(in: context).update(composer, in: context) }
    refreshOptions(model, in: context)
    let next = Layout(
      floating: model.isFloating, pinned: pinned, poweredBy: context.appBranding?.poweredBy == true,
      imports: model.importSessions != nil)
    if !model.isFloating { hero.show(model, in: context) }
    guard next != layout else { return }
    layout = next
    identify(model.isFloating ? "new-session-floating" : "new-session-page")
    if model.isFloating {
      content = editor
      return
    }
    let page = NativeStack(.vertical)
    page.backdrop = ThemeBackdrop(.canvas, in: context)
    let center = NativeStack(
      .vertical, spacing: Theme.Spacing.extraLarge,
      insets: .init(horizontal: 0, vertical: pinned ? Theme.Spacing.large : Theme.Spacing.section),
      alignment: .center)
    center.append(hero)
    if !pinned { center.append(editor) }
    if let run = model.importSessions {
      center.append(
        ContentAction(
          "Import your recent sessions", symbol: "square.and.arrow.down", in: context,
          action: run
        ).named("new-session-import"))
    }
    if next.poweredBy && !pinned { center.append(PoweredByFooter().makeView(in: context)) }
    let scroll = NativeScrollPane(content: center, centersShortContent: true)
    #if os(iOS)
      scroll.scrollView.keyboardDismissMode = .interactive
    #endif
    page.append(scroll, share: 1)
    if pinned { page.append(editor) }
    content = page
  }
}

private final class StarterHeading: NativeSlot {
  private var mascot: NativeView?
  private var context = NativeViewContext()
  private var key: Header?

  private struct Header: Equatable {
    let heading: String
    let subtitle: String?
    let branding: AppBranding?
    let compact: Bool
    let active: Bool
    let pointSize: CGFloat
    let dark: Bool
  }

  func show(_ model: NewSessionPage, in context: NativeViewContext) {
    self.context = context
    let next = Header(
      heading: model.heading, subtitle: model.subtitle, branding: context.appBranding,
      compact: context.layoutWidth == .compact, active: context.isActiveTabPane,
      pointSize: context.font(.body).pointSize, dark: context.isDark)
    guard key != next || model.workflow != nil else { return }
    key = next
    let view = NativeStack(
      .vertical, spacing: Theme.Spacing.large,
      insets: .init(horizontal: Theme.Spacing.extraLarge, vertical: 0),
      alignment: .center)
    let mark: NativeView
    if let branding = next.branding, let image = branding.logoImage {
      #if os(macOS)
        let logo = NSImageView()
        logo.imageScaling = .scaleProportionallyUpOrDown
      #else
        let logo = UIImageView()
        logo.contentMode = .scaleAspectFit
      #endif
      logo.image = image
      logo.describeContent(branding.name)
      mark = logo.named("new-session-logo")
      mascot = nil
    } else {
      mark = OttoView().makeView(in: context)
      mascot = mark
    }
    mark.fade(next.active ? 1 : 0)
    view.append(SizedContent(mark, width: Theme.Control.mascot, height: Theme.Control.mascot))
    if !model.heading.isEmpty {
      let heading = contentLabel(
        model.heading, font: context.font(next.compact ? .title2 : .largeTitle, weight: .medium))
      center(heading)
      #if os(macOS)
        heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
      #else
        heading.accessibilityTraits.insert(.header)
      #endif
      view.append(heading)
    }
    if let subtitle = model.subtitle {
      let label = contentLabel(subtitle, font: context.font(.body), color: .secondaryText)
      center(label)
      view.append(label.named("new-session-subtitle"))
    }
    if let workflow = model.workflow { view.append(workflow.makeView(in: context)) }
    content = view
  }

  private func center(_ label: ContentLabel) {
    #if os(macOS)
      label.alignment = .center
    #else
      label.textAlignment = .center
    #endif
  }

  #if os(macOS)
    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard tracking == nil else { return }
      let area = NSTrackingArea(
        rect: .zero,
        options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
      guard let mascot, !context.accessibilityReduceMotion, context.isActiveTabPane else { return }
      let gaze = NewSessionPage.gaze(
        at: convert(event.locationInWindow, from: nil), in: bounds.size)
      OttoView(gaze: gaze).update(mascot, in: context)
    }

    override func mouseExited(with event: NSEvent) {
      if let mascot { OttoView().update(mascot, in: context) }
    }
  #endif
}

/// The start options' actions. `nil` hides the control.
public struct NewSessionOptionActions {
  /// Choose a folder (absolute path).
  public var selectFolder: (@MainActor (String) -> Void)?
  /// Read a host folder for the browser: `nil` reads the home folder.
  public var browse: (@MainActor (String?) async -> Result<FolderListing, FolderBrowseError>)?
  /// Choose where in the repository the session works.
  public var selectWorktree: (@MainActor (NewSessionWorktreeChoice) -> Void)?
  /// Validate a new branch name.
  public var isValidBranch: (@MainActor (String) -> Bool)?
  /// Edit the sandbox repositories.
  public var repositories: SandboxRepositoriesActions?
  /// Choose the sandbox profile.
  public var profiles: SandboxProfilesActions?
  /// Open the harness setup sheet from the not-ready notice.
  public var setUpHarness: (@MainActor () -> Void)?
  /// Open Connect a Host from the no-host notice.
  public var connectHost: (@MainActor () -> Void)?
  /// Choose the project by name (`nil` for none).
  public var selectProject: (@MainActor (String?) -> Void)?
  /// Name the session.
  public var setName: (@MainActor (String) -> Void)?
  /// The MCPs menu's toggles and retry.
  public var mcpServices: McpLaunchActions?

  /// Creates actions.
  /// - Parameters:
  ///   - selectFolder: Choose a folder.
  ///   - browse: Read a host folder.
  ///   - selectWorktree: Choose a worktree.
  ///   - isValidBranch: Branch validation.
  ///   - repositories: Sandbox repositories.
  ///   - profiles: Sandbox profile.
  ///   - setUpHarness: Open the harness setup sheet.
  public init(
    selectFolder: (@MainActor (String) -> Void)? = nil,
    browse: (@MainActor (String?) async -> Result<FolderListing, FolderBrowseError>)? = nil,
    selectWorktree: (@MainActor (NewSessionWorktreeChoice) -> Void)? = nil,
    isValidBranch: (@MainActor (String) -> Bool)? = nil,
    repositories: SandboxRepositoriesActions? = nil,
    profiles: SandboxProfilesActions? = nil,
    setUpHarness: (@MainActor () -> Void)? = nil
  ) {
    self.selectFolder = selectFolder
    self.browse = browse
    self.selectWorktree = selectWorktree
    self.isValidBranch = isValidBranch
    self.repositories = repositories
    self.profiles = profiles
    self.setUpHarness = setUpHarness
  }
}
