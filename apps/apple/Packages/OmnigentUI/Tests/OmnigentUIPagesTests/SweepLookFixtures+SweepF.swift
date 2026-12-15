import Foundation
import OmnigentPlatform
import OmnigentWorkspaceUI

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Generic data for the screens sweep F added.
@MainActor
extension SweepLookFixtures {
  /// The Terminal view split three ways: the agent's pane, and two shells stacked on the right
  /// with the lower one focused, under the toolbar's split actions.
  static func terminalSplit(in values: NativeViewContext) -> NativeView {
    let suite = "sweep-f-terminal-split"
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    defaults.removePersistentDomain(forName: suite)
    let panes = TerminalSplitPanes(sessionID: "conv_split", defaults: defaults)
    panes.split(with: "shell_1", axis: .columns)
    panes.split(with: "shell_2", axis: .rows)
    let controls = TerminalSplitControls(
      panes: panes, shells: ["zsh", "bash"], isBusy: false, split: { _, _ in }, close: { _ in })
    let bar = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small))
    bar.appendSpace()
    bar.append(TerminalSplitToolbarItems(controls: controls).makeView(in: values))
    let body = TerminalSplitView(
      state: panes.state, resize: { _, _ in },
      pane: { key, context in FixtureTerminalPane(key: key).makeView(in: context) })
    let stack = NativeStack(views: [bar, contentDivider()])
    stack.append(body.makeView(in: values), share: 1)
    return stack
  }
}

extension SweepLookFixtures {
  /// Drafts with a known command and a tagged path, and a shell command, each tinted.
  static func composerTints(in values: NativeViewContext) -> NativeView {
    var state = ComposerViewState(purpose: .session)
    state.slashCommands = [SlashCommand(name: "review"), SlashCommand(name: "compact")]
    state.mentions = ["Sources/Store.swift"]
    var shell = ComposerViewState(purpose: .session)
    shell.shellHint = ComposerShellHint()
    return NativeStack(
      spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.medium),
      views: [
        ComposerView(
          draft: .constant("/review the paging in @Sources/Store.swift"), state: state,
          actions: ComposerActions(send: {})
        ).makeView(in: values),
        ComposerView(
          draft: .constant("!git log --oneline -5"), state: shell,
          actions: ComposerActions(send: {})
        ).makeView(in: values),
      ])
  }
}

extension SweepLookFixtures {
  /// The session overview's rows for a workspace with uncommitted changes.
  static func overviewChanges(in values: NativeViewContext) -> NativeView {
    let usage = SessionOverviewReading(
      EventSection(
        id: "usage", title: "Usage", summary: "",
        details: [
          DetailSection(id: "overview_cost", title: "Session cost", text: "$1.27"),
          DetailSection(id: "overview_tokens", title: "Tokens", text: "184200"),
        ]))
    let changes = ChangesList(
      files: [
        ChangedFile(path: "Sources/Store.swift", status: .modified, linesAdded: 42),
        ChangedFile(path: "Sources/Paging.swift", status: .created, linesAdded: 120),
        ChangedFile(path: "Sources/Old.swift", status: .deleted, linesRemoved: 31),
      ],
      totals: ChangeTotals(created: 1, modified: 1, deleted: 1, linesAdded: 162, linesRemoved: 31))
    return SessionOverviewTable(
      rows: SessionOverviewRow.rows(
        usage: usage, changes: changes, children: [], tags: [:], failure: nil)
    ).makeView(in: values)
  }
}

/// A terminal's look without a surface: monospaced lines on the terminal background.
private struct FixtureTerminalPane {
  let key: TerminalPaneKey

  private var lines: [String] {
    switch key {
    case .agent:
      [
        "> Refactor the session store", "", "  Read Sources/Store.swift (212 lines)",
        "  Edited Sources/Store.swift +18 -6", "", "  Done. The store now pages its rows.",
      ]
    case .shell(let id) where id == "shell_1": ["~/project $ git status --short", " M Store.swift"]
    case .shell: ["~/project $ swift test --filter Store", "Test run with 12 tests passed"]
    }
  }

  func makeView(in values: NativeViewContext) -> NativeView {
    let font = NativeFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    let foreground = NativeColor(white: values.isDark ? 0.85 : 0.15, alpha: 1)
    let face = NativeColor(white: values.isDark ? 0.04 : 1, alpha: 1)
    let stack = NativeStack(
      spacing: 2, insets: .init(8),
      views: lines.map {
        contentLabel($0, font: font, color: foreground)
      })
    stack.appendSpace()
    #if os(macOS)
      stack.wantsLayer = true
      stack.layer?.backgroundColor = face.cgColor
    #else
      stack.backgroundColor = face
    #endif
    return stack
  }
}

extension SweepLookFixtures {
  /// A picked element's request and a drawing's note, each as its compact card in the bubble.
  static func designRequests(in values: NativeViewContext) -> NativeView {
    let header = "\n\n---\n[Design Mode \u{2014} "
    let element =
      "Make the button **red** and a little larger" + header
      + "modify this element in the browser preview]\nElement: <CheckoutButton>\n"
      + "CSS selector: button.primary\nText: \"Buy now\"\nPage: http://localhost:5173/cart\n---"
    let drawing =
      "Move the heading above the image" + header
      + "marked-up screenshot of the browser preview]\nPage: http://localhost:5173\n"
      + "The attached screenshot shows the page with my marks drawn on it.\n---"
    return NativeStack(
      spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.medium),
      views: [
        MessageRowView(
          row: Row(id: "design-element", role: .user, text: element),
          decoration: MessageDecoration()
        ).makeView(in: values),
        MessageRowView(
          row: Row(id: "design-drawing", role: .user, text: drawing),
          decoration: MessageDecoration()
        ).makeView(in: values),
      ])
  }
}

extension SweepLookFixtures {
  /// The composer over a session's Browser design requests: one on its way, one waiting for the
  /// turn, and one the server refused, with Retry and Remove.
  static func designOutbox(in values: NativeViewContext) -> NativeView {
    var state = ComposerViewState(purpose: .session)
    state.isRunning = true
    state.designRequests = [
      DesignRequestRow(
        id: UUID(), tool: .annotate, label: "Annotate button \"Buy now\"", state: .sending),
      DesignRequestRow(
        id: UUID(), tool: .draw, label: "Draw: Tighten the header", state: .waiting),
      DesignRequestRow(
        id: UUID(), tool: .annotate, label: "Annotate h1 \"Your order\"",
        state: .failed(
          "The session's host is offline, so this wasn't sent. Retry once it's back.",
          canRetry: true)),
    ]
    var actions = ComposerActions(send: {})
    actions.extras.designRequests = DesignRequestActions(retry: { _ in }, remove: { _ in })
    return NativeStack(
      insets: .init(Theme.Spacing.medium),
      views: [
        ComposerView(draft: .constant(""), state: state, actions: actions)
          .makeView(in: values)
      ])
  }
}
