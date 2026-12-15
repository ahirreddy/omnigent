import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentWorkspaceUI

#if os(macOS)
  @testable import OmnigentUITestSupport
#elseif os(iOS)
  import UIKit
#endif

/// The screens ported from the web this week, drawn from generic data so their look can be
/// checked against the Mac's and iOS's conventions. Set `OMNIGENT_UI_RENDER_DIR`
/// (`TEST_RUNNER_OMNIGENT_UI_RENDER_DIR` for the simulator) to keep the PNGs, and
/// `OMNIGENT_LOOK_SCREENS` to a comma-separated list of name prefixes to draw only those.
enum LookScreen: String, CaseIterable, CustomTestStringConvertible {
  case decisionsQuestion = "decisions-question"
  /// The card under a window root's accent: the theme's, then the system's.
  case decisionsQuestionThemeAccent = "decisions-question-theme-accent"
  case decisionsQuestionSystemAccent = "decisions-question-system-accent"
  case decisionsForm = "decisions-form"
  case decisionsDates = "decisions-dates"
  case decisionsPage = "decisions-page"
  case decisionsSuggestion = "decisions-suggestion"
  case decisionsPlanModes = "decisions-plan-modes"
  case decisionsCodexQuestion = "decisions-codex-question"
  case decisionsOptionalFields = "decisions-optional-fields"
  case decisionsLongSelect = "decisions-long-select"
  case decisionsQuestionFallback = "decisions-question-fallback"
  case decisionsWorkflowQuestion = "decisions-workflow-question"
  case markersChat = "markers-chat"
  case composerRewind = "composer-rewind"
  case composerMcp = "composer-mcp"
  case composerEditResend = "composer-edit-resend"
  /// The composer context's details with Reconnect Host and Switch Host.
  case composerHostActions = "composer-host-actions"
  case prChanges = "pr-changes"
  case prFind = "pr-find"
  case prCommits = "pr-commits"
  case prThreads = "pr-threads"
  case prFileHeader = "pr-file-header"
  case inboxSuggestion = "inbox-suggestion"
  case inboxFailure = "inbox-failure"
  case settingsAgents = "settings-agents"
  case settingsSessions = "settings-sessions"
  case settingsHarness = "settings-harness"
  case settingsPlugin = "settings-plugin"
  case settingsAdminGeneral = "settings-admin-general"
  case sessionsDeleteAutomation = "sessions-delete-automation"
  case sessionsRecentSwitcher = "sessions-recent-switcher"
  case sessionsProjectFolders = "sessions-project-folders"
  case shareManaged = "share-managed"
  case composerReconnectThisMac = "composer-reconnect-this-mac"
  case transcriptPresence = "transcript-presence"
  case tasksPlan = "tasks-plan"
  case tasksStopping = "tasks-stopping"
  case tasksHistory = "tasks-history"
  case automationsLegacyShare = "automations-legacy-share"
  case automationsNew = "automations-new"
  /// Runs that follow a plan: tasks, the agent's last words and the plan's buttons.
  case automationsRunTasks = "automations-run-tasks"
  case automationsTriggerWorkflow = "automations-trigger-workflow"
  case automationsExamples = "automations-examples"
  case automationsRunHighlight = "automations-run-highlight"
  case automationsNewDefaults = "automations-new-defaults"
  case automationsSandboxNotice = "automations-sandbox-notice"
  case automationsTriggerWorkers = "automations-trigger-workers"
  case viewersPDF = "viewers-pdf"
  case viewersVideo = "viewers-video"
  /// Recording links in a reply: a workspace recording and a remote one.
  case viewersChatVideo = "viewers-chat-video"
  case projectsNewFolder = "projects-new-folder"
  case projectsNewRepository = "projects-new-repository"
  case viewersTable = "viewers-table"
  case viewersTableFiltered = "viewers-table-filtered"
  case projectBoard = "project-board"
  case projectBoardEmpty = "project-board-empty"
  case projectBoardQuickView = "project-board-quick-view"
  case projectBoardComposer = "project-board-composer"
  case workflowsList = "workflows-list"
  case workflowsEmpty = "workflows-empty"
  case workflowNew = "workflows-new"
  case workflowDetail = "workflows-detail"
  case workflowDetailProposal = "workflows-detail-proposal"
  case workflowDetailDraft = "workflows-detail-draft"
  case workflowDetailShared = "workflows-detail-shared"
  case workflowRunSheet = "workflows-run-sheet"
  case workflowTasks = "workflows-tasks"
  /// The connection line while the core restores the connection, once retrying stopped, the
  /// moment it is back, and the saved copy shown offline.
  case connectionReconnecting = "connection-reconnecting"
  case connectionUnreachable = "connection-unreachable"
  case connectionReconnected = "connection-reconnected"
  case connectionOffline = "connection-offline"

  var testDescription: String { rawValue }

  /// Whether `OMNIGENT_LOOK_SCREENS` asks for this screen; all of them when it is unset.
  var isSelected: Bool {
    let environment = ProcessInfo.processInfo.environment
    guard let list = environment["OMNIGENT_LOOK_SCREENS"], !list.isEmpty else { return true }
    return list.split(separator: ",").contains { rawValue.hasPrefix($0) }
  }

  /// The width a Mac draws it at; the height follows the content unless ``macHeight`` says.
  var macWidth: CGFloat {
    switch self {
    case .prChanges, .prFind, .prCommits, .inboxSuggestion, .inboxFailure: 900
    case .viewersTable, .viewersTableFiltered: 820
    case .projectBoard, .projectBoardEmpty, .projectBoardQuickView, .projectBoardComposer: 1_360
    case .workflowDetailDraft: 1_240
    case .workflowsList, .workflowsEmpty, .workflowDetail, .workflowDetailProposal,
      .workflowDetailShared:
      960
    case .workflowNew, .workflowRunSheet: 560
    case .workflowTasks: 480
    case .composerMcp, .markersChat, .viewersPDF, .viewersVideo, .viewersChatVideo: 736
    case .composerRewind, .tasksPlan, .tasksStopping, .prFileHeader: 480
    case .tasksHistory: 420
    case .sessionsDeleteAutomation: 460
    case .automationsLegacyShare, .automationsRunTasks, .automationsExamples,
      .automationsRunHighlight:
      900
    case .automationsNew, .automationsTriggerWorkflow, .automationsNewDefaults,
      .automationsSandboxNotice, .automationsTriggerWorkers:
      600
    case .shareManaged, .composerReconnectThisMac: 520
    case .transcriptPresence: 240
    case .sessionsProjectFolders: 300
    case .projectsNewFolder, .projectsNewRepository: 460
    case .settingsAgents, .settingsSessions, .settingsHarness, .settingsPlugin,
      .settingsAdminGeneral:
      640
    default: 640
    }
  }

  /// A fixed height for screens that fill their space.
  var macHeight: CGFloat? {
    switch self {
    case .prChanges, .prFind, .prCommits: 560
    case .inboxSuggestion, .inboxFailure: 640
    case .composerRewind: 460
    case .tasksPlan: 620
    case .tasksStopping: 420
    case .sessionsProjectFolders: 760
    case .automationsLegacyShare: 640
    case .automationsRunTasks, .automationsRunHighlight: 900
    case .automationsNew: 760
    case .automationsNewDefaults, .automationsSandboxNotice, .automationsTriggerWorkers: 1_640
    case .shareManaged: 760
    case .composerReconnectThisMac: 820
    case .projectsNewFolder, .projectsNewRepository: 440
    case .settingsAgents, .settingsSessions, .settingsHarness, .settingsPlugin: 560
    case .viewersPDF: 520
    case .viewersTable, .viewersTableFiltered: 480
    case .projectBoard, .projectBoardEmpty, .projectBoardQuickView, .projectBoardComposer: 780
    case .workflowsList, .workflowsEmpty: 720
    case .workflowDetail, .workflowDetailProposal, .workflowDetailShared: 1_280
    case .workflowDetailDraft: 760
    case .workflowNew: 440
    case .workflowRunSheet: 480
    case .workflowTasks: 560
    default: nil
    }
  }

  /// Screens that fill the window rather than sit in a column.
  var fillsScreen: Bool { macHeight != nil }

  @MainActor var makeView: @MainActor (NativeViewContext) -> NativeView {
    typealias Fixture = LookFixtures
    switch self {
    case .decisionsQuestion:
      return { Fixture.card(PreviewData.claudeQuestion, draft: Fixture.questionDraft, in: $0) }
    case .decisionsQuestionThemeAccent, .decisionsQuestionSystemAccent:
      return { values in
        var themed = values
        themed.omnigentTheme =
          self == .decisionsQuestionSystemAccent ? OmnigentTheme.omni.withSystemAccent() : .omni
        return Fixture.card(PreviewData.claudeQuestion, draft: Fixture.questionDraft, in: themed)
      }
    case .decisionsForm: return { Fixture.card(PreviewData.form, draft: Fixture.formDraft, in: $0) }
    case .decisionsDates: return { Fixture.card(Fixture.dates, draft: Fixture.datesDraft, in: $0) }
    case .decisionsPage: return { Fixture.card(PreviewData.externalPage, in: $0) }
    case .decisionsSuggestion: return { Fixture.card(PreviewData.claudeSuggestion, in: $0) }
    case .decisionsPlanModes: return { Fixture.card(PreviewData.planReviewModes, in: $0) }
    case .decisionsCodexQuestion:
      return {
        Fixture.card(
          Fixture.codexQuestion, draft: Fixture.codexQuestionDraft, context: "Codex", in: $0)
      }
    case .decisionsOptionalFields:
      return {
        Fixture.card(
          Fixture.optionalFields, draft: Fixture.optionalFieldsDraft, context: "Release notes",
          in: $0)
      }
    case .decisionsLongSelect:
      return {
        Fixture.card(
          Fixture.longSelect, draft: Fixture.longSelectDraft, context: "Pi", in: $0)
      }
    case .decisionsQuestionFallback: return { Fixture.card(Fixture.questionFallback, in: $0) }
    case .decisionsWorkflowQuestion:
      return { Fixture.card(Fixture.workflowQuestion, context: "Omnigent", in: $0) }
    case .markersChat: return { LookMarkers().makeView(in: $0) }
    case .composerRewind: return Fixture.rewind(in:)
    case .composerMcp: return Fixture.mcpBar(in:)
    case .composerEditResend: return { LookEditResend().makeView(in: $0) }
    case .composerHostActions:
      return {
        ExecutionContextDetails(
          context: ComposerSamples.context,
          hostActions: ExecutionHostActions(reconnect: {}, switchHost: {})
        ).makeView(in: $0)
      }
    case .prChanges: return { Fixture.changes(find: false, in: $0) }
    case .prFind: return { Fixture.changes(find: true, in: $0) }
    case .prCommits: return Fixture.commits(in:)
    case .prThreads: return Fixture.threads(in:)
    case .prFileHeader: return Fixture.fileHeader(in:)
    case .inboxSuggestion: return { Fixture.inbox([Fixture.suggestion, Fixture.failure], in: $0) }
    case .inboxFailure: return { Fixture.inbox([Fixture.failure], in: $0) }
    case .settingsAgents: return { Fixture.settings(Fixture.agents(in: $0)) }
    case .settingsSessions: return { Fixture.settings(Fixture.sessions(in: $0)) }
    case .settingsHarness: return { Fixture.settings(Fixture.harness(in: $0)) }
    case .settingsPlugin: return { Fixture.settings(Fixture.pluginPage(in: $0)) }
    case .settingsAdminGeneral: return { Fixture.settings(Fixture.adminGeneral(in: $0)) }
    case .sessionsDeleteAutomation: return Fixture.deleteAutomationSource(in:)
    case .sessionsRecentSwitcher: return Fixture.recentSwitcher(in:)
    case .sessionsProjectFolders: return Fixture.projectFolders(in:)
    case .shareManaged: return Fixture.shareManaged(in:)
    case .composerReconnectThisMac: return Fixture.reconnectThisMac(in:)
    case .transcriptPresence: return Fixture.presence(in:)
    case .tasksPlan: return Fixture.tasks(in:)
    case .tasksStopping: return Fixture.tasksStopping(in:)
    case .tasksHistory: return Fixture.taskHistory(in:)
    case .automationsLegacyShare: return Fixture.legacyShareDetail(in:)
    case .automationsNew: return Fixture.newAutomation(in:)
    case .automationsRunTasks: return { Fixture.automationRunTasks(in: $0) }
    case .automationsRunHighlight: return { Fixture.automationRunTasks(highlighted: "r1", in: $0) }
    case .automationsNewDefaults: return Fixture.newAutomationDefaults(in:)
    case .automationsSandboxNotice: return Fixture.sandboxNotice(in:)
    case .automationsTriggerWorkers: return Fixture.triggerWorkers(in:)
    case .automationsExamples:
      return { AutomationExamplesView(back: {}, done: {}).makeView(in: $0) }
    case .automationsTriggerWorkflow: return Fixture.triggerWorkflow(in:)
    case .viewersPDF:
      return { PDFPreviewView(data: Fixture.pdf, truncated: false).makeView(in: $0) }
    case .viewersVideo: return Fixture.video(in:)
    case .viewersChatVideo: return Fixture.chatVideo(in:)
    case .projectsNewFolder: return Fixture.newProjectFolder(in:)
    case .projectsNewRepository: return Fixture.newProjectRepository(in:)
    case .viewersTable: return Fixture.dataTableViewer(in:)
    case .viewersTableFiltered: return Fixture.dataTableFiltered(in:)
    case .projectBoard, .projectBoardEmpty, .projectBoardQuickView, .projectBoardComposer:
      return { LookFixtures.board(self, in: $0) }
    case .workflowsList, .workflowsEmpty, .workflowNew, .workflowDetail, .workflowDetailProposal,
      .workflowDetailDraft, .workflowDetailShared, .workflowRunSheet, .workflowTasks:
      return { LookFixtures.workflows(self, in: $0) }
    case .connectionReconnecting, .connectionUnreachable, .connectionReconnected,
      .connectionOffline:
      return { LookFixtures.connection(self, in: $0) }
    }
  }
}

#if os(macOS)
  /// Each screen at a Mac's width, light and dark.
  @Suite("Ported screens drawn on a Mac", .serialized)
  @MainActor
  struct MacLookRenderTests {
    @Test("draws the screen", arguments: LookScreen.allCases)
    func render(screen: LookScreen) throws {
      guard screen.isSelected else { return }
      for scheme in [InterfaceScheme.light, .dark] {
        let rendered = try RenderSupport.render(
          width: screen.macWidth, height: screen.macHeight, scheme: scheme,
          layout: .regular, content: screen.makeView)
        #expect(RenderSupport.inkCoverage(rendered) > 0.002, "\(screen) is blank")
        let suffix = scheme == .dark ? "-dark" : ""
        try RenderSupport.write(rendered, name: "\(screen.rawValue)-mac\(suffix)")
      }
    }
  }
#endif

#if os(iOS)
  /// Each screen on an iPhone and an iPad, drawn by UIKit in the simulator.
  @Suite("Ported screens drawn on iPhone and iPad", .serialized)
  @MainActor
  struct IOSLookRenderTests {
    enum Device: String, CaseIterable, CustomTestStringConvertible {
      case iphone, ipad

      var testDescription: String { rawValue }
      var size: CGSize {
        self == .iphone ? CGSize(width: 390, height: 844) : CGSize(width: 820, height: 1_180)
      }
    }

    @Test("draws the screen", arguments: LookScreen.allCases, Device.allCases)
    func render(screen: LookScreen, device: Device) throws {
      guard screen.isSelected else { return }
      let size = device.size
      let controller = UIViewController()
      controller.traitOverrides.horizontalSizeClass = device == .iphone ? .compact : .regular
      var values = NativeViewContext(view: controller.view)
      values.layoutWidth = device == .iphone ? .compact : .regular
      let page = screen.makeView(values)
      controller.view = screen.fillsScreen ? page : NativeScrollPane(content: page)
      controller.view.backgroundColor = .systemBackground
      let bounds = CGRect(origin: .zero, size: size)
      let window = Self.window(bounds)
      window.rootViewController = controller
      window.isHidden = false
      for _ in 0..<8 {
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      }
      let image = UIGraphicsImageRenderer(bounds: bounds).image { context in
        if !window.drawHierarchy(in: bounds, afterScreenUpdates: true) {
          window.layer.render(in: context.cgContext)
        }
      }
      window.isHidden = true
      let data = try #require(image.pngData())
      guard let directory = ProcessInfo.processInfo.environment["OMNIGENT_UI_RENDER_DIR"] else {
        return
      }
      let folder = URL(filePath: directory, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try data.write(to: folder.appending(path: "\(screen.rawValue)-\(device.rawValue).png"))
    }

    private static func window(_ bounds: CGRect) -> UIWindow {
      let scene = UIApplication.shared.connectedScenes.first { $0 is UIWindowScene }
      if let scene = scene as? UIWindowScene {
        let window = UIWindow(windowScene: scene)
        window.frame = bounds
        return window
      }
      let type: UIView.Type = UIWindow.self
      guard let window = type.init(frame: bounds) as? UIWindow else {
        preconditionFailure("a window type makes a window")
      }
      return window
    }
  }
#endif
