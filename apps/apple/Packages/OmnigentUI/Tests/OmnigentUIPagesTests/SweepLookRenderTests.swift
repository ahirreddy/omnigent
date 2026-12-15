import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  @testable import OmnigentUITestSupport
#elseif os(iOS)
  import UIKit
#endif

/// The screens the parity sweep changed, drawn from generic data to check their look against
/// the Mac's and iOS's conventions. `OMNIGENT_UI_RENDER_DIR` keeps the PNGs and
/// `OMNIGENT_LOOK_SCREENS` picks screens by name prefix, as for ``LookScreen``.
enum SweepLookScreen: String, CaseIterable, CustomTestStringConvertible {
  case prList = "sweep-pr-list"
  case prListAsleep = "sweep-pr-list-asleep"
  case prSummary = "sweep-pr-summary"
  case prComments = "sweep-pr-comments"
  case prSuggestion = "sweep-pr-suggestion"
  case prUnresolved = "sweep-pr-unresolved"
  case prRemote = "sweep-pr-remote"
  case toolFields = "sweep-tool-fields"
  case smartRouting = "sweep-smart-routing"
  case mcpPanel = "sweep-mcp-panel"
  case quickAnswer = "sweep-quick-answer"
  case markdownContents = "sweep-markdown-toc"
  case sideChatSettings = "sweep-side-chat-model"
  case advisorInbox = "sweep-advisor-inbox"
  case advisorInboxEmpty = "sweep-advisor-inbox-empty"
  case advisorSettings = "sweep-advisor-settings"
  case advisorAdmin = "sweep-advisor-admin"
  case approvalLink = "sweep-approval-link"
  case approvalLinkResolved = "sweep-approval-link-resolved"
  case staleProfile = "sweep-sandbox-profile-changed"
  case brandedNewSession = "sweep-branded-new-session"
  case adminView = "sweep-admin-view"
  case mcpSwitches = "sweep-mcp-switches"
  case extensionFailed = "sweep-extension-failed"
  case extensionNotFound = "sweep-extension-not-found"
  case extensionSidebar = "sweep-extension-sidebar"
  case switchHostSandbox = "sweep-c-switch-host-sandbox"
  case executionStream = "sweep-c-execution-stream"
  case sessionOverview = "sweep-c-session-overview"
  case agentCosts = "sweep-c-agent-costs"
  case canvasQuickView = "sweep-c-canvas-quick-view"
  case importReview = "sweep-c-import-review"
  case questionSubmitBlocked = "sweep-e-question-submit-blocked"
  case mutedRows = "sweep-e-muted-rows"
  case shellComposer = "sweep-e-shell-composer"
  case automationsSorted = "sweep-e-automations-sorted"
  case terminalSplit = "sweep-f-terminal-split"
  case composerTints = "sweep-f-composer-tints"
  case overviewChanges = "sweep-f-overview-changes"
  case spreadsheetSheets = "sweep-f-spreadsheet-sheets"
  case spreadsheetUnreadable = "sweep-f-spreadsheet-unreadable"
  case designRequests = "sweep-f-design-requests"
  case designOutbox = "sweep-f-design-outbox"
  case rruleEditor = "sweep-g-rrule-editor"
  case floatingPanel = "sweep-g-floating-panel"
  case tableFind = "sweep-g-table-find"
  case outboxSaved = "sweep-g-outbox-saved"
  case promptCommand = "sweep-g-prompt-command"
  case terminalKept = "sweep-g-terminal-kept"
  case browserTarget = "sweep-h-browser-target"

  var testDescription: String { rawValue }

  var isSelected: Bool {
    let environment = ProcessInfo.processInfo.environment
    guard let list = environment["OMNIGENT_LOOK_SCREENS"], !list.isEmpty else { return true }
    return list.split(separator: ",").contains { rawValue.hasPrefix($0) }
  }

  var macWidth: CGFloat {
    switch self {
    case .canvasQuickView: 960
    case .automationsSorted, .terminalSplit, .spreadsheetSheets, .tableFind, .terminalKept: 760
    case .shellComposer, .composerTints, .designRequests, .designOutbox, .floatingPanel,
      .outboxSaved, .promptCommand:
      680
    case .rruleEditor: 560
    default: 480
    }
  }

  var macHeight: CGFloat? {
    switch self {
    case .prList, .prListAsleep: 320
    case .prComments: 560
    case .prUnresolved, .prRemote, .markdownContents: 420
    case .sideChatSettings: 520
    case .advisorInbox, .advisorInboxEmpty: 520
    case .advisorSettings: 300
    case .advisorAdmin: 760
    case .approvalLink: 460
    case .approvalLinkResolved: 300
    case .brandedNewSession: 620
    case .adminView: 260
    case .mcpSwitches: 300
    case .extensionFailed, .extensionNotFound: 360
    case .extensionSidebar: 620
    case .switchHostSandbox, .executionStream: 460
    case .sessionOverview: 360
    case .agentCosts: 300
    case .canvasQuickView: 420
    case .importReview: 480
    case .mutedRows: 160
    case .automationsSorted: 640
    case .terminalSplit, .terminalKept: 420
    case .spreadsheetSheets: 440
    case .spreadsheetUnreadable: 320
    case .rruleEditor: 340
    case .tableFind: 420
    case .browserTarget: 360
    case .prSummary, .prSuggestion, .toolFields, .smartRouting, .mcpPanel,
      .quickAnswer, .staleProfile, .questionSubmitBlocked, .shellComposer, .composerTints,
      .overviewChanges, .designRequests, .designOutbox, .floatingPanel, .outboxSaved,
      .promptCommand:
      nil
    }
  }

  var fillsScreen: Bool { macHeight != nil }

  @MainActor var makeView: @MainActor (NativeViewContext) -> NativeView {
    typealias Fixture = SweepLookFixtures
    switch self {
    case .prList: return { Fixture.list(offline: false, in: $0) }
    case .prListAsleep: return { Fixture.list(offline: true, in: $0) }
    case .prSummary: return Fixture.summaryTab(in:)
    case .prComments: return Fixture.commentsTab(in:)
    case .prSuggestion: return Fixture.suggestion(in:)
    case .prUnresolved: return Fixture.unresolved(in:)
    case .prRemote: return Fixture.remote(in:)
    case .toolFields: return Fixture.toolFields(in:)
    case .smartRouting: return Fixture.smartRouting(in:)
    case .mcpPanel: return Fixture.mcpPanel(in:)
    case .quickAnswer: return Fixture.quickAnswer(in:)
    case .markdownContents: return Fixture.markdownContents(in:)
    case .sideChatSettings: return Fixture.sideChatSettings(in:)
    case .advisorInbox: return { Fixture.advisorInbox(empty: false, in: $0) }
    case .advisorInboxEmpty: return { Fixture.advisorInbox(empty: true, in: $0) }
    case .advisorSettings: return Fixture.advisorSettings(in:)
    case .advisorAdmin: return Fixture.advisorAdmin(in:)
    case .approvalLink: return { Fixture.approvalLink(pending: true, in: $0) }
    case .approvalLinkResolved: return { Fixture.approvalLink(pending: false, in: $0) }
    case .staleProfile: return Fixture.staleProfile(in:)
    case .brandedNewSession: return Fixture.brandedNewSession(in:)
    case .adminView: return Fixture.adminView(in:)
    case .mcpSwitches: return Fixture.mcpSwitches(in:)
    case .extensionFailed: return { Fixture.extensionPage(found: true, in: $0) }
    case .extensionNotFound: return { Fixture.extensionPage(found: false, in: $0) }
    case .extensionSidebar: return Fixture.extensionSidebar(in:)
    case .switchHostSandbox: return Fixture.switchHostSandbox(in:)
    case .executionStream: return Fixture.executionStream(in:)
    case .sessionOverview: return Fixture.sessionOverview(in:)
    case .agentCosts: return Fixture.agentCosts(in:)
    case .canvasQuickView: return Fixture.canvasQuickView(in:)
    case .importReview: return Fixture.importReview(in:)
    case .questionSubmitBlocked: return Fixture.questionSubmitBlocked(in:)
    case .mutedRows: return Fixture.mutedRows(in:)
    case .shellComposer: return Fixture.shellComposer(in:)
    case .automationsSorted: return Fixture.automationsSorted(in:)
    case .terminalSplit: return Fixture.terminalSplit(in:)
    case .composerTints: return Fixture.composerTints(in:)
    case .overviewChanges: return Fixture.overviewChanges(in:)
    case .spreadsheetSheets: return Fixture.spreadsheetSheets(in:)
    case .spreadsheetUnreadable: return Fixture.spreadsheetUnreadable(in:)
    case .designRequests: return Fixture.designRequests(in:)
    case .designOutbox: return Fixture.designOutbox(in:)
    case .rruleEditor: return Fixture.rruleEditor(in:)
    case .floatingPanel: return Fixture.floatingPanel(in:)
    case .tableFind: return Fixture.tableFind(in:)
    case .outboxSaved: return Fixture.outboxSaved(in:)
    case .promptCommand: return Fixture.promptCommand(in:)
    case .terminalKept: return Fixture.terminalKept(in:)
    case .browserTarget: return Fixture.browserTarget(in:)
    }
  }
}

#if os(macOS)
  /// Each sweep screen at a Mac's width, light and dark.
  @Suite("Sweep screens drawn on a Mac", .serialized)
  @MainActor
  struct SweepMacLookRenderTests {
    @Test("draws the screen", arguments: SweepLookScreen.allCases)
    func render(screen: SweepLookScreen) throws {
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
  /// Each sweep screen on an iPhone and an iPad, drawn by UIKit in the simulator.
  @Suite("Sweep screens drawn on iPhone and iPad", .serialized)
  @MainActor
  struct SweepIOSLookRenderTests {
    @Test("draws the screen", arguments: SweepLookScreen.allCases, [false, true])
    func render(screen: SweepLookScreen, pad: Bool) throws {
      guard screen.isSelected else { return }
      let size = pad ? CGSize(width: 820, height: 1_180) : CGSize(width: 390, height: 844)
      let controller = UIViewController()
      controller.traitOverrides.horizontalSizeClass = pad ? .regular : .compact
      var values = NativeViewContext(view: controller.view)
      values.layoutWidth = pad ? .regular : .compact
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
      let device = pad ? "ipad" : "iphone"
      try data.write(to: folder.appending(path: "\(screen.rawValue)-\(device).png"))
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
