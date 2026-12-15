public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The full app with sample data, used by the playground app and previews.
public struct PlaygroundView {
  let model: PlaygroundModel
  let slots: @MainActor () -> WorkspaceSlots

  /// Pairs the sample workspace with a fixed set of workspace slots.
  public init(model: PlaygroundModel, slots: WorkspaceSlots = WorkspaceSlots()) {
    self.model = model
    self.slots = { slots }
  }

  /// Reads the current workspace tabs as their selection or document list changes.
  public init(model: PlaygroundModel, workspace: @escaping @MainActor () -> WorkspaceSlots) {
    self.model = model
    self.slots = workspace
  }

  /// Builds the playground workspace from the current sample data.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    PlaygroundRoot(self, in: context)
  }

  /// Applies the latest workspace model and slots to the existing playground.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? PlaygroundRoot)?.apply(self, in: context)
  }
}

private final class PlaygroundRoot: NativeSlot {
  private struct Snapshot: Equatable {
    let scenario: PlaygroundScenario
    let theme: OmnigentTheme
    let mode: AppearancePreference
    let transcript: TranscriptAppearance
  }

  private let observation = NativeObservation()
  private var configuration: PlaygroundView
  private var context: NativeViewContext
  private var showPalette = false
  private var active: PlaygroundScenario?

  init(_ configuration: PlaygroundView, in context: NativeViewContext) {
    self.configuration = configuration
    self.context = context
    super.init(frame: .zero)
    attachmentDidChange = { [weak self] attached in
      if attached { self?.presentInitialPalette() }
    }
    apply(configuration, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ input: PlaygroundView, in context: NativeViewContext) {
    configuration = input
    observation.bind {
      let preferences = input.model.preferences
      return Snapshot(
        scenario: input.model.scenario, theme: preferences.theme,
        mode: preferences.mode, transcript: preferences.transcript.appearance())
    } update: { [weak self] snapshot in
      guard let self else { return }
      self.context = context
      self.context.presentationAnchor = self
      self.context.omnigentTheme = snapshot.theme
      self.context.appearanceSettings(input.model.preferences)
      if let scheme = snapshot.mode.colorScheme { self.context.colorScheme = scheme }
      #if os(macOS)
        self.appearance = snapshot.mode.colorScheme.flatMap {
          NSAppearance(named: $0 == .dark ? .darkAqua : .aqua)
        }
      #else
        self.overrideUserInterfaceStyle =
          snapshot.mode.colorScheme.map { $0 == .dark ? .dark : .light } ?? .unspecified
      #endif
      self.showPalette = snapshot.scenario == .palette && self.active != .palette
      self.active = snapshot.scenario
      self.content = self.page(snapshot.scenario)
      self.presentInitialPalette()
    }
  }

  private func page(_ scenario: PlaygroundScenario) -> NativeView {
    switch scenario {
    case .decisions: return DecisionPlayground().makeView(in: context)
    case .tabs: return TabsPlayground().makeView(in: context)
    case .tabSplit: return TabsPlayground(split: true).makeView(in: context)
    case .subagents: return SubagentPlayground().makeView(in: context)
    case .phoneReading: return PhoneReadingPlayground().makeView(in: context)
    case .cliStyle: return CLIPlayground().makeView(in: context)
    case .inboxTriage: return InboxTriagePlayground().makeView(in: context)
    case .composer: return ComposerPlayground().makeView(in: context)
    default: return scenarioPage(scenario)
    }
  }

  private func scenarioPage(_ scenario: PlaygroundScenario) -> NativeView {
    switch scenario {
    case .gallery: return GalleryCatalogView().makeView(in: context)
    case .themes: return ThemeGalleryView().makeView(in: context)
    case .serverSettings:
      return ServerSettingsView(
        state: PreviewData.serverSettings, selectedServer: .local("dbx"),
        actions: ServerSettingsActions()
      ).makeView(in: context)
    case .compact:
      return compactPage()
    default: return shell()
    }
  }

  private func shell() -> NativeView {
    let model = configuration.model
    let slots = configuration.slots
    let values = NativeValue.constant(model)
    let tabs = ShellTabs(
      isShown: { true },
      content: {
        (model.shellTabs, TabActions(newTab: { model.selection = .newSession }))
      })
    let page = AppShell(
      sidebar: { model.sidebar }, selection: values.selection, searchText: { values.search },
      actions: model.sidebarActions, tabs: tabs,
      updateDetail: { view, environment in
        (view as? PlaygroundDestination)?.update(in: environment)
      },
      detail: { environment in
        PlaygroundDestination(model: model, slots: slots, in: environment)
      })
    return page.makeView(in: context)
  }

  private func compactPage() -> NativeView {
    var environment = context
    environment.layoutWidth = .compact
    environment.composerLayoutStyle = .touch
    let sample = PlaygroundDestination(
      model: configuration.model, slots: configuration.slots, in: environment)
    let area = ContentColumn(sample, maximum: 390, insets: .init(24))
    #if os(iOS)
      sample.traitOverrides.horizontalSizeClass = .compact
    #endif
    sample.catalogLayer.cornerRadius = 36
    sample.catalogLayer.masksToBounds = true
    sample.catalogLayer.borderWidth = 2
    sample.catalogLayer.borderColor = NativeColor.secondaryText.withAlphaComponent(0.5).cgColor
    return area
  }

  private func presentInitialPalette() {
    guard showPalette, contentIsAttached else { return }
    showPalette = false
    Task { @MainActor [weak self] in self?.presentPalette() }
  }

  @objc private func presentPalette() {
    let model = configuration.model
    context.presentSheet("Command Palette", size: .init(width: 640, height: 540)) { context in
      model.palette(in: context)
    }
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
        event.charactersIgnoringModifiers == "k"
      {
        presentPalette()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  #else
    override var keyCommands: [UIKeyCommand] {
      [UIKeyCommand(input: "k", modifierFlags: .command, action: #selector(presentPalette))]
    }
  #endif
}
extension PlaygroundModel {
  /// The shell's one tab: the shown session (its status line as the tooltip), the new-session
  /// page, the Inbox or the Canvas.
  var shellTabs: TabsState {
    var tab: TabItemState
    switch selection {
    case .session:
      let line = SessionStatusLine(conversation)
      let status: TabStatus =
        switch line.kind {
        case .waiting: .needsYou
        case .failed: .failed
        case .running: .running
        case .finished, .ready: .none
        }
      tab = TabItemState(
        id: "shell", kind: .chat, title: conversation.header.title, status: status)
      tab.statusDetail = line.text
    case .inbox: tab = TabItemState(id: "shell", kind: .inbox, title: "Inbox")
    case .canvas: tab = TabItemState(id: "shell", kind: .canvas, title: "Canvas")
    case .automations: tab = TabItemState(id: "shell", kind: .automations, title: "Automations")
    case .workflows: tab = TabItemState(id: "shell", kind: .workflows, title: "Workflows")
    case .usage: tab = TabItemState(id: "shell", kind: .usage, title: "Usage")
    case .extensionPage:
      tab = TabItemState(id: "shell", kind: .extensionPage, title: PreviewData.extensionPage.title)
    case .grid: tab = TabItemState(id: "shell", kind: .grid, title: "Grid")
    case .project:
      tab = TabItemState(id: "shell", kind: .project, title: PreviewData.boardProject.name)
    case .newSession, .nestedSession, nil:
      tab = TabItemState(id: "shell", kind: .newSession, title: "New Session")
    }
    return TabsState(tabs: [tab], selectedID: tab.id)
  }
}
