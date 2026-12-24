import Foundation
public import OmnigentCoreFFI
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
  fileprivate let heading: String?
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
  ///   - heading: A server or project's heading. An empty string hides the text.
  ///   - subtitle: A line under the heading, such as the session a nested agent joins.
  ///   - importSessions: "Import your recent sessions", shown when the list is empty.
  ///   - showsContextDetails: Open the execution-context details (playground captures).
  ///   - options: The folder, worktree and repository choices.
  ///   - optionActions: Their actions.
  ///   - isFloating: Only the composer and its chips, floated over another page (a project's
  ///     board), without the heading.
  ///   - workflow: A saved workflow's run or planning chat: its review choice and Cancel.
  public init(
    draft: NativeValue<String>, composer: ComposerViewState, actions: ComposerActions,
    heading: String? = nil, subtitle: String? = nil,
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

  static func greeting(hour: Int) -> String {
    let period = hour < 12 ? "morning" : (hour < 17 ? "afternoon" : "evening")
    return "Good \(period). \(defaultHeading)"
  }

  fileprivate func usesStartCard(in context: NativeViewContext) -> Bool {
    !isFloating && context.composerLayoutStyle == .card && !context.composerFillsWindow
  }

  /// Creates the session setup controls and draft editor.
  public func makeView(in context: NativeViewContext) -> NativeView { StartPage(self, in: context) }

  /// Updates available options and layout while retaining the draft editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? StartPage)?.refresh(self, in: context)
  }

  fileprivate func editor(in context: NativeViewContext) -> ComposerView {
    var state = composer
    if context.composerFillsWindow { state.submitWithCommandReturn = true }
    var editor = ComposerView(
      draft: $draft, state: state, actions: actions, showsContextDetails: showsContextDetails)
    editor.isStartCard = usesStartCard(in: context)
    return editor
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
  private var home: ContentColumn?

  private struct Layout: Equatable {
    let floating: Bool
    let pinned: Bool
    let startCard: Bool
    let poweredBy: Bool
    let imports: Bool
  }

  init(_ model: NewSessionPage, in context: NativeViewContext) {
    composer = model.editor(in: context).makeView(in: context)
    column = ContentColumn(composer, maximum: NewSessionPage.composerWidth)
    optionColumn = ContentColumn(options, maximum: Theme.transcriptWidth)
    super.init(frame: .zero)
    refresh(model, in: context, initial: true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func refreshOptions(_ model: NewSessionPage, in context: NativeViewContext) {
    if let value = model.options {
      let bar = NewSessionOptionsBar(
        options: value, actions: model.optionActions, integrated: model.usesStartCard(in: context))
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
    let startCard = model.usesStartCard(in: context)
    let fullWidth = startCard || pinned || context.hasDeviceHinge
    column.maximum = fullWidth ? .greatestFiniteMagnitude : NewSessionPage.composerWidth
    optionColumn.maximum = fullWidth ? .greatestFiniteMagnitude : Theme.transcriptWidth
    let gutter = context.hasDeviceHinge ? Theme.Spacing.small : Theme.Spacing.extraLarge
    optionColumn.insets = ContentInsets(
      horizontal: startCard ? Theme.Spacing.medium : gutter, vertical: 0)
    if !initial { model.editor(in: context).update(composer, in: context) }
    refreshOptions(model, in: context)
    let next = Layout(
      floating: model.isFloating, pinned: pinned, startCard: startCard,
      poweredBy: context.appBranding?.poweredBy == true,
      imports: model.importSessions != nil)
    if !model.isFloating { hero.show(model, in: context) }
    guard next != layout else { return }
    if layout?.startCard != startCard {
      editor.spacing = startCard ? 0 : Theme.Spacing.small
      editor.setViews(startCard ? [optionColumn, column] : [column, optionColumn])
    }
    home = nil
    layout = next
    identify(model.isFloating ? "new-session-floating" : "new-session-page")
    if model.isFloating {
      content = editor
      return
    }
    buildPage(model, layout: next, in: context)
  }

  private func buildPage(
    _ model: NewSessionPage, layout next: Layout, in context: NativeViewContext
  ) {
    let pinned = next.pinned
    let startCard = next.startCard
    let page = NativeStack(.vertical)
    page.backdrop = ThemeBackdrop(.canvas, in: context)
    let center = NativeStack(
      .vertical, spacing: startCard ? 32 : Theme.Spacing.extraLarge,
      insets: startCard
        ? .zero
        : .init(horizontal: 0, vertical: pinned ? Theme.Spacing.large : Theme.Spacing.section),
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
    if startCard { home = ContentColumn(center, maximum: 768) }
    let scroll = NativeScrollPane(content: home ?? center, centersShortContent: !startCard)
    #if os(iOS)
      scroll.scrollView.keyboardDismissMode = .interactive
    #endif
    page.append(scroll, share: 1)
    if pinned { page.append(editor) }
    content = page
  }

  override func arrange(in rect: CGRect) {
    if let home {
      let narrow = rect.width < 680
      let margin: CGFloat = narrow ? 20 : 40
      let top = narrow ? 40 : min(104, max(48, floor(rect.height * 0.1)))
      home.insets = .init(top: top, leading: margin, bottom: 40, trailing: margin)
    }
    super.arrange(in: rect)
  }
}

private final class StarterHeading: NativeSlot {
  private var mascot: NativeView?
  private var context = NativeViewContext()
  private var key: Header?

  private struct Header: Equatable {
    let heading: String
    let startCard: Bool
    let subtitle: String?
    let branding: AppBranding?
    let compact: Bool
    let active: Bool
    let pointSize: CGFloat
    let dark: Bool
  }

  func show(_ model: NewSessionPage, in context: NativeViewContext) {
    self.context = context
    let startCard = model.usesStartCard(in: context)
    let heading =
      model.heading
      ?? (startCard
        ? NewSessionPage.greeting(hour: Calendar.current.component(.hour, from: Date()))
        : NewSessionPage.defaultHeading)
    let next = Header(
      heading: heading, startCard: startCard, subtitle: model.subtitle,
      branding: context.appBranding,
      compact: context.layoutWidth == .compact, active: context.isActiveTabPane,
      pointSize: context.font(.body).pointSize, dark: context.isDark)
    guard key != next || model.workflow != nil else { return }
    key = next
    let view = NativeStack(
      .vertical, spacing: startCard ? Theme.Spacing.extraLarge : Theme.Spacing.large,
      insets: .init(horizontal: Theme.Spacing.extraLarge, vertical: 0),
      alignment: .center)
    let mark = logo(next.branding)
    mark.fade(next.active ? 1 : 0)
    let markSize: CGFloat = startCard ? 48 : Theme.Control.mascot
    view.append(SizedContent(mark, width: markSize, height: markSize))
    if !next.heading.isEmpty {
      let font =
        startCard
        ? NativeFont.systemFont(ofSize: next.pointSize * (next.compact ? 1.65 : 2))
        : context.font(next.compact ? .title2 : .largeTitle, weight: .medium)
      let heading = contentLabel(next.heading, font: font)
      center(heading)
      #if os(macOS)
        if startCard {
          let text = NSMutableAttributedString(attributedString: heading.attributedStringValue)
          text.addAttribute(
            .kern, value: -0.03 * font.pointSize, range: NSRange(location: 0, length: text.length))
          heading.attributedStringValue = text
        }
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

  private func logo(_ branding: AppBranding?) -> NativeView {
    if let branding, let image = branding.logoImage {
      #if os(macOS)
        let logo = NSImageView()
        logo.imageScaling = .scaleProportionallyUpOrDown
      #else
        let logo = UIImageView()
        logo.contentMode = .scaleAspectFit
      #endif
      logo.image = image
      logo.describeContent(branding.name)
      mascot = nil
      return logo.named("new-session-logo")
    }
    let mascot = OttoView().makeView(in: context)
    self.mascot = mascot
    return mascot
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

/// The new-session sheet: pick a host, harness and agent, a workspace on that host and an
/// optional model, then create. Availability comes from the core and is shown as the reason the
/// Create button is disabled. An uncertain creation blocks another until the user has checked.
public struct NewSessionView {
  fileprivate let state: NewSessionViewState
  fileprivate let actions: NewSessionActions

  fileprivate let initialSelection: CreationSelection

  /// Creates the sheet.
  /// - Parameters:
  ///   - state: Catalog, folders, models and request state.
  ///   - actions: Host actions.
  ///   - initialSelection: A preselected host, agent or workspace.
  public init(
    state: NewSessionViewState, actions: NewSessionActions,
    initialSelection: CreationSelection = CreationSelection()
  ) {
    self.state = state
    self.actions = actions
    self.initialSelection = initialSelection
  }

  /// Mounts a new form with its own editable draft.
  public func makeView(in context: NativeViewContext) -> NativeView {
    ContentFormHost(self) { SessionCreationDraft(input: $0).page(in: context) }
  }

  /// Refreshes the catalog and submission status without replacing the user's draft.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }
}

private final class SessionCreationDraft {
  let input: NativeValue<NewSessionView>
  @NativeValue var selection: CreationSelection
  @NativeValue var harness: String
  @NativeValue var title: String
  @NativeValue var firstMessage: String

  init(input: NativeValue<NewSessionView>) {
    self.input = input
    _selection = .local(input.value.initialSelection)
    _harness = .local("")
    _title = .local("")
    _firstMessage = .local("")
  }

  private var state: NewSessionViewState { input.value.state }
  private var actions: NewSessionActions { input.value.actions }
  private var catalog: CreationCatalog? { state.catalog.value }

  private var harnesses: [String] {
    let ids = (catalog?.agents ?? []).compactMap { $0.harness }.filter { !$0.isEmpty }
    return Array(Set(ids)).sorted()
  }

  private var agents: [CreationAgent] {
    (catalog?.agents ?? []).filter { harness.isEmpty || $0.harness == harness }
  }

  private var isBusy: Bool {
    if case .creating = state.phase { return true }
    return false
  }

  private var isUncertain: Bool {
    if case .uncertain = state.phase { return true }
    return false
  }

  private var blockedReason: String? {
    if catalog == nil { return "Load the hosts and agents first." }
    if isUncertain { return "Check Sessions before creating another." }
    if title.count > 120 { return "Titles can be up to 120 characters." }
    return actions.unavailableReason(selection)
  }

  func page(in context: NativeViewContext) -> NativeView {
    let page = PageSheet(
      "New Session", action: "Create", identifier: "create-session", in: context,
      cancel: { [self] in if !isBusy { actions.cancel() } },
      submit: { [self] in
        guard !isBusy, blockedReason == nil else { return }
        actions.create(selection, title, firstMessage)
      })
    page.validate { [self] in
      .init(enabled: blockedReason == nil, busy: isBusy, reason: blockedReason)
    }
    page.fields.append(
      ObservedContent(
        reading: { [self] in isBusy },
        render: { [self] busy in
          let values = context.setting(\.isEnabled, context.isEnabled && !busy)
          return NativeStack(
            spacing: Theme.Spacing.medium,
            views: [
              values.formSection(
                "Where",
                views: [
                  ObservedContent(
                    reading: { [self] in state.catalog },
                    render: { phase in
                      self.destination(phase, in: values)
                    })
                ]),
              workspace(in: values),
              values.formSection(
                "Conversation",
                views: [
                  ContentField("Title (optional)", text: $title, in: values).named(
                    "creation-title"),
                  ContentField(
                    "What should the agent work on?", text: $firstMessage, lines: 3...8, in: values
                  )
                  .named("creation-first-message"),
                  values.formDetail(
                    "The first message is kept as a draft in the new session, so you can review it before sending."
                  ),
                ]),
            ])
        }))
    page.fields.append(ObservedContent { [self] in status(in: context) })
    return page
  }

  private func setSelection(_ next: CreationSelection) {
    var value = next
    let changedHost = selection.hostId != next.hostId
    guard changedHost || selection.agentId != next.agentId else { return }
    if changedHost { value.workspace = "" }
    value.model = nil
    selection = value
    actions.selectionChanged?(value)
  }

  private var harnessBinding: NativeValue<String> {
    NativeValue(
      get: { self.harness },
      set: { [self] value in
        harness = value
        guard !agents.contains(where: { $0.id == selection.agentId }) else { return }
        var next = selection
        next.agentId =
          agents.first { agent in
            var candidate = selection
            candidate.agentId = agent.id
            return actions.unavailableReason(candidate) == nil
          }?.id ?? agents.first?.id ?? ""
        setSelection(next)
      })
  }

  private func catalogError(_ message: String, in context: NativeViewContext) -> NativeView {
    let line = NativeStack(spacing: Theme.Spacing.small)
    line.append(
      contentCaption(
        message, symbol: "exclamationmark.triangle.fill", in: context,
        color: Theme.failure.resolve(in: context), selectable: true))
    if actions.reload != nil {
      line.append(
        ContentAction("Try Again", in: context) { self.actions.reload?() }
          .named("creation-catalog-retry"))
    }
    return line.named("creation-catalog-error")
  }

  private func destination(_ phase: LoadPhase<CreationCatalog>, in context: NativeViewContext)
    -> NativeView
  {
    switch phase {
    case .idle, .loading:
      return LoadingCaptionView(title: "Loading hosts and agents")
    case .failed(let message):
      return catalogError(message, in: context)
    case .loaded(let catalog):
      let destination = NativeValue(get: { self.selection }, set: setSelection)
      let hosts = catalog.hosts.map { host in
        let detail =
          host.isAvailable ? "" : (host.sandboxProvider == nil ? " (Offline)" : " (Managed)")
        return (host.hostId, host.name + detail)
      }
      let choices = harnesses.map { ($0, HarnessAppearance(harness: $0).label) }
      return NativeStack(
        spacing: Theme.Spacing.medium,
        views: [
          context.formChoice(
            "Host", selection: destination.hostId,
            options: [("", "Choose a host")] + hosts, identifier: "creation-host"),
          context.formChoice(
            "Harness", selection: harnessBinding,
            options: [("", "Any harness")] + choices, identifier: "creation-harness"),
          ObservedContent(
            reading: { self.harness },
            render: { [self] _ in
              let options = agents.map { ($0.id, $0.name.isEmpty ? $0.id : $0.name) }
              return context.formChoice(
                "Agent", selection: destination.agentId,
                options: [("", "Choose an agent")] + options, identifier: "creation-agent")
            }),
          ObservedContent(
            reading: { self.selection.agentId },
            render: { agentID in
              guard
                let description = catalog.agents.first(where: { $0.id == agentID })?.description,
                !description.isEmpty
              else { return nil }
              return context.formDetail(description)
            }),
        ])
    }
  }

  private func workspace(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    let field = ContentField("/absolute/path/on/host", text: $selection.workspace, in: context)
    field.setFont(Theme.codeFont)
    #if os(iOS)
      field.field.autocapitalizationType = .none
      field.field.autocorrectionType = .no
    #endif
    row.append(field.named("creation-workspace"), share: 1)
    row.append(
      ObservedContent(
        reading: { self.state.workspaces },
        render: { phase in
          if phase.isLoading { return inspectorSpinner() }
          guard let folders = phase.value, !folders.isEmpty else { return nil }
          let menu = contentMenu("Choose a Folder", symbol: "folder", iconOnly: true, in: context) {
            folders.map { folder in
              .action(.init(title: folder.path) { self.selection.workspace = folder.path })
            }
          }.named("creation-workspace-choices")
          menu.explain("Choose a folder the host knows")
          return menu
        }))
    return context.formSection(
      "Workspace and Model",
      views: [
        row,
        ObservedContent { [self] in
          state.workspaces.errorMessage.map {
            context.formDetail("Folders could not be loaded: \($0) Enter an absolute path.")
          }
        },
        ObservedContent(
          reading: { self.state.models },
          render: { [self] phase in
            let models = phase.value?.filter { !$0.hidden } ?? []
            let options = models.map { (Optional($0.model ?? $0.id), $0.label) }
            let enabled = context.isEnabled && !options.isEmpty
            let picker = context.setting(\.isEnabled, enabled).formChoice(
              "Model", selection: $selection.model,
              options: [(nil, "Harness default")] + options, identifier: "creation-model")
            let group = NativeStack(spacing: Theme.Spacing.small, views: [picker])
            if phase.isLoading { group.append(LoadingCaptionView(title: "Loading models")) }
            if let error = phase.errorMessage {
              group.append(context.formDetail("Models could not be loaded: \(error)"))
            }
            return group
          }),
      ])
  }

  private func status(in context: NativeViewContext) -> NativeView? {
    switch state.phase {
    case .editing:
      guard catalog != nil, let reason = blockedReason else { return nil }
      return contentCaption(reason, symbol: "info.circle", in: context).named(
        "creation-blocked-reason")
    case .creating:
      return LoadingCaptionView(title: "Creating the session")
    case .failed(let message):
      return contentCaption(
        message, symbol: "exclamationmark.triangle.fill", in: context,
        color: Theme.failure.resolve(in: context), selectable: true
      ).named("creation-error")
    case .uncertain(let message):
      let line = contentCaption(
        message, symbol: "questionmark.circle.fill", in: context,
        color: Theme.warning.resolve(in: context)
      ).named("creation-uncertain")
      let group = context.formSection(views: [line])
      if let action = actions.acknowledgeUncertain {
        group.append(
          ContentAction("I Checked Sessions, Allow Another", in: context, action: action)
            .named("creation-acknowledge-uncertain"))
      }
      return group
    }
  }
}

/// What the new-session page shows before its composer can, such as an Add nested agent page
/// whose source is loading or can't be read: one line, a spinner while waiting, and an optional
/// way on.
public struct NewSessionNotice {
  private let title: String
  private let message: String
  private let isWaiting: Bool
  private let action: (title: String, run: @MainActor () -> Void)?

  /// Creates the notice.
  /// - Parameters:
  ///   - title: The navigation title.
  ///   - message: The line to show.
  ///   - isWaiting: Shows a spinner above it.
  ///   - action: A button under it, such as "Continue in a new session".
  public init(
    title: String, message: String, isWaiting: Bool = false,
    action: (title: String, run: @MainActor () -> Void)? = nil
  ) {
    self.title = title
    self.message = message
    self.isWaiting = isWaiting
    self.action = action
  }

  /// The notice.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.extraLarge),
      alignment: .center)
    stack.backdrop = ThemeBackdrop(.canvas, in: context)
    stack.appendSpace()
    stack.append(context.formHeading(title))
    if isWaiting {
      stack.append(LoadingCaptionView(title: message).named("new-session-notice"))
    } else {
      let label = contentLabel(message, font: context.font(.body), color: .secondaryText)
      label.alignmentForNotice()
      stack.append(label.named("new-session-notice"))
    }
    if let action {
      stack.append(
        ContentAction(action.title, in: context, action: action.run).named(
          "new-session-notice-action"))
    }
    stack.appendSpace()
    return stack
  }
}

extension ContentLabel {
  fileprivate func alignmentForNotice() {
    #if os(macOS)
      alignment = .center
    #else
      textAlignment = .center
    #endif
  }
}

/// Under the new-session heading while it runs or plans a saved workflow: whether the run starts
/// with the user reviewing the plan, and Cancel, which leaves the workflow.
public struct NewSessionWorkflowControls {
  private let reviewPlanFirst: NativeValue<Bool>?
  private let cancel: @MainActor () -> Void

  /// Creates the controls.
  /// - Parameters:
  ///   - reviewPlanFirst: A run's review choice; `nil` for a planning chat.
  ///   - cancel: Leaves the workflow for an ordinary new session.
  public init(reviewPlanFirst: NativeValue<Bool>?, cancel: @escaping @MainActor () -> Void) {
    self.reviewPlanFirst = reviewPlanFirst
    self.cancel = cancel
  }

  /// The controls.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.small)
    if let reviewPlanFirst {
      stack.append(
        ContentToggle(
          "Review the plan before work starts", isOn: reviewPlanFirst,
          identifier: "new-session-workflow-review", in: context))
      stack.append(context.formDetail("The agent shows you its plan and waits for your approval."))
    }
    stack.append(
      ContentAction("Cancel", in: context, action: cancel).named("new-session-workflow-cancel"))
    return stack.named("new-session-workflow")
  }
}

/// The new-session page's project chip (the web's "Work in a project"): the session is filed in
/// the chosen project from its creation.
struct NewSessionProjectMenu {
  /// The chosen project's name; `nil` for none.
  let project: String?
  /// The caller's projects, by name.
  let projects: [String]
  let select: @MainActor (String?) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let menu = contentMenu(
      project ?? "No project", symbol: "rectangle.stack", iconOnly: false, sectionTitle: "Projects",
      in: context
    ) {
      var items: [TabMenuEntry] = [.action(.init(title: "No Project") { select(nil) })]
      if !projects.isEmpty { items.append(.divider) }
      items += projects.map { name in
        .action(.init(title: name, symbol: project == name ? "checkmark" : nil) { select(name) })
      }
      return items
    }
    menu.explain("Work in a project: the session is filed there from the start")
    menu.describeContent("Project, \(project ?? "none")")
    return menu.named("new-session-project")
  }
}

#if os(macOS)
  /// The workspace tray and prompt share a single border where they meet.
  final class NewSessionSurface: NSView {
    enum Part { case workspace, prompt }

    private let part: Part
    private var contrast: ThemeContrast.Key?
    private var focused = false
    private var fill = NSColor.clear
    private var stroke = NSColor.clear
    private var lineWidth: CGFloat = 1
    private var edge: NSGradient?
    private var pixel: CGFloat = 1

    init(_ part: Part, in context: NativeViewContext, focused: Bool = false) {
      self.part = part
      super.init(frame: .zero)
      setAccessibilityElement(false)
      configure(in: context, focused: focused)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(in context: NativeViewContext, focused: Bool = false) {
      let palette = context.omnigentTheme.palette(for: context.colorScheme)
      let dark = context.isDark
      let increased = context.colorSchemeContrast == .increased
      let next = ThemeContrast.Key(palette: palette, dark: dark, increased: increased)
      let pixel = 1 / max(1, context.displayScale)
      guard contrast != next || self.focused != focused || self.pixel != pixel else { return }
      contrast = next
      self.focused = focused
      self.pixel = pixel
      let canvas = (palette.canvas ?? NSColor.windowBackgroundColor).resolved(in: context)
      let foreground = NSColor.primaryText.resolved(in: context)
      let tint = part == .workspace ? (dark ? 0.03 : 0.04) : (dark ? 0.05 : 0)
      let opacity: CGFloat = increased ? 0.5 : (dark ? 0.08 : 0.12) + (focused ? 0.04 : 0)
      fill = SRGB(canvas).mixed(with: SRGB(foreground), by: tint).color
      stroke = foreground.withAlphaComponent(opacity)
      lineWidth = increased ? 1.5 : 1
      if part == .prompt {
        let accent = ThemeContrast.roles(next).primaryFill.color
        let fade = accent.withAlphaComponent(0)
        let color = accent.withAlphaComponent(focused ? (dark ? 0.65 : 0.72) : (dark ? 0.25 : 0.6))
        edge = NSGradient(colors: [fade, color, color, color, color, color, fade])
      }
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      let radius = Theme.Radius.large
      var frame = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
      guard !frame.isEmpty else { return }
      if part == .workspace {
        // Clip the lower corners and let the prompt draw the seam.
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
        edge.draw(
          in: NSRect(
            x: radius, y: bounds.maxY - pixel, width: bounds.width - 2 * radius, height: pixel),
          angle: 0)
      }
    }
  }
#endif
