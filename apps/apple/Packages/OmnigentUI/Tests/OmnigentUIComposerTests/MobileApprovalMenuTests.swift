#if os(iOS)
  import OmnigentViewTesting
  import Observation
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @Suite("Native composer approval menus", .serialized)
  @MainActor
  struct MobileApprovalMenuTests {
    @Observable fileprivate final class Report {
      var modes = ComposerSamples.claudeModes()
      var selected: [String] = []
      var enabled = true
    }

    private func composer(_ report: Report, cli: Bool, toolbar: Bool = false) -> UIView {
      let draft = NativeValue.local("Working draft")
      return ComposerTouchHost { view, environment in
        var context = environment
        context.isEnabled = report.enabled
        context.layoutWidth = .compact
        context.showsApprovalsInSessionToolbar = toolbar
        var actions = ComposerActions(send: {})
        actions.extras.selectApprovalMode = { report.selected.append($0.id) }
        let state = ComposerViewState(approvalModes: report.modes)
        if cli {
          let line = CLIStatusLine(
            state: state, actions: actions, warnings: [], showsWarnings: .constant(false))
          if let status = view as? ComposerStatus {
            line.update(status, in: context)
            return status
          }
          return line.makeView(in: context)
        }
        let composer = ComposerView(draft: draft, state: state, actions: actions)
        if let view {
          composer.update(view, in: context)
          return view
        }
        return composer.makeView(in: context)
      }
    }

    @Test(
      "Chat opens the current harness choices, keeps the long accessible name and rejects stale actions"
    )
    func chat() async throws {
      let report = Report()
      let screen = try InProcessWindow(
        view: composer(report, cli: false))
      defer { screen.close() }
      await screen.settle()
      let button = try #require(screen.views(MobileApprovalMenuButton.self).first)
      #expect(
        button.showsMenuAsPrimaryAction && button.menu?.children.first is UIDeferredMenuElement)
      #expect(button.bounds.height >= 44)
      #expect(button.configuration?.title == "Ask")
      #expect(button.accessibilityLabel == "Approval mode, Ask first")
      try await screen.activate("composer-approval-mode")
      await screen.settle(.milliseconds(300))
      #expect(screen.shows("Auto-edit"))
      button.contextMenuInteraction?.dismissMenu()
      await screen.settle(.milliseconds(300))
      let section = try #require(button.choices().first as? UIMenu)
      let actions = section.children.compactMap { $0 as? UIAction }
      #expect(actions.map(\.title) == report.modes.options.map(\.label))
      #expect(actions.first?.state == .on)
      #expect(actions.first?.subtitle == report.modes.options.first?.detail)
      let autoEdit = try #require(actions.first { $0.title == "Auto-edit" })
      button.sendAction(autoEdit)
      #expect(report.selected == ["acceptEdits"])
      report.modes = ComposerSamples.codexModes()
      await screen.settle()
      button.sendAction(autoEdit)
      #expect(report.selected == ["acceptEdits"])
      #expect(button.accessibilityLabel == "Approval mode, Auto-approve")
      report.enabled = false
      await screen.settle()
      #expect(!button.isEnabled && !button.accessibilityActivate() && button.choices().isEmpty)
    }

    @Test("The CLI lists only switchable modes and keeps the updated selection")
    func statusLine() async throws {
      let report = Report()
      report.modes.options[0].isSwitchable = false
      let screen = try InProcessWindow(view: composer(report, cli: true))
      defer { screen.close() }
      await screen.settle()
      let button = try #require(screen.views(MobileApprovalMenuButton.self).first)
      let actions = button.choices().compactMap { $0 as? UIAction }
      #expect(actions.map(\.title) == report.modes.options.filter(\.isSwitchable).map(\.label))
      let option = try #require(actions.first)
      button.sendAction(option)
      #expect(report.selected == [report.modes.options[1].id])
      report.modes.selectedID = report.selected.last
      await screen.settle()
      #expect(button.configuration?.title == option.title)
      #expect((button.choices().first as? UIAction)?.state == .on)
    }

    @Test("The toolbar approval picker follows the selected session")
    @available(iOS 27.1, *)
    func toolbarSwitchesSessions() async throws {
      let report = Report()
      let screen = try InProcessWindow(view: toolbar(report))
      defer { screen.close() }
      await screen.settle()
      let button = "session-toolbar-approvals"
      #expect(try screen.value(of: button) == "Ask first")
      report.modes = ComposerSamples.codexModes()
      await screen.settle()
      #expect(try screen.value(of: button) == "Auto-approve")
      try await screen.activate(button)
      await screen.settle(.milliseconds(300))
      #expect(screen.shows("composer-approval-mode-full-access") || screen.shows("Full access"))
      #expect(!screen.shows("Plan only"))
    }

    @Test(
      "The chat footer and CLI status line leave relocated approvals in the side column",
      arguments: [false, true])
    func sideColumnOwnsApprovals(cli: Bool) async throws {
      let report = Report()
      report.modes = ComposerSamples.codexModes(selected: "full-access")
      let screen = try InProcessWindow(
        view: composer(report, cli: cli, toolbar: true))
      defer { screen.close() }
      await screen.settle()
      #expect(screen.views(MobileApprovalMenuButton.self).isEmpty)
    }

    @available(iOS 27.1, *)
    private func toolbar(_ report: Report) -> UIView {
      ComposerTouchHost { _, context in
        var actions = ComposerActions(send: {})
        actions.extras.selectApprovalMode = { report.selected.append($0.id) }
        guard
          let menus = SessionHarnessMenus(
            state: ComposerViewState(approvalModes: report.modes), actions: actions)
        else { return UIView() }
        return SessionHarnessToolbar(menus: menus, sessionID: report.modes.title).makeView(
          in: context)
      }
    }
  }
#endif
