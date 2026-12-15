import Foundation
import OmnigentPlatform

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Generic data for sweep G's outbox, prompt and terminal screens.
@MainActor
extension SweepLookFixtures {
  /// The composer over requests kept across a relaunch: one the server is slow to answer, one
  /// that may have reached the agent before the app closed, and one another account would send.
  static func outboxSaved(in values: NativeViewContext) -> NativeView {
    var state = ComposerViewState(purpose: .session)
    state.designRequests = [
      DesignRequestRow(
        id: UUID(), tool: .annotate, label: "Annotate button \"Buy now\"", state: .slow),
      DesignRequestRow(
        id: UUID(), tool: .draw, label: "Draw: Tighten the header",
        state: .failed(
          "The app closed before this was confirmed sent, so it may have reached the agent. "
            + "Look in the chat: if it isn't there, Retry sends it.", canRetry: true)),
      DesignRequestRow(
        id: UUID(), tool: .annotate, label: "Annotate h1 \"Your order\"",
        state: .failed(
          "Another account is signed in now, so this wasn't sent. Sign back in as the account "
            + "that made it to Retry, or Remove it.", canRetry: true)),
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

  /// Sent prompts whose leading command the session knows, tinted in the chat bubble and in
  /// the CLI transcript; an unknown one stays plain.
  static func promptCommand(in values: NativeViewContext) -> NativeView {
    let commands = [SlashCommand(name: "review"), SlashCommand(name: "compact")]
    let chat = values.setting(\.promptCommands, commands)
    var terminal = chat.setting(\.transcriptAppearance, TranscriptAppearance(style: .cli))
    terminal.applyCLIPalette()
    let cli = CLIUserText(text: "/compact keep the decisions", tintsCommand: true)
    let line = NativeStack(insets: .init(Theme.Spacing.small), views: [cli.makeView(in: terminal)])
    #if os(macOS)
      line.wantsLayer = true
      line.layer?.backgroundColor = terminal.cliPalette.canvas.color.cgColor
    #else
      line.backgroundColor = terminal.cliPalette.canvas.color
    #endif
    return NativeStack(
      spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.medium),
      views: [
        MessageRowView(
          row: Row(id: "command", role: .user, text: "/review the paging in the session store"),
          decoration: MessageDecoration()
        ).makeView(in: chat),
        MessageRowView(
          row: Row(id: "unknown", role: .user, text: "/unknown stays as typed"),
          decoration: MessageDecoration()
        ).makeView(in: chat),
        line,
      ])
  }

  /// A split Terminal view while the agent's terminal is down: the shell keeps its pane, the
  /// agent's says it's unavailable, and a band above says why with Resume.
  static func terminalKept(in values: NativeViewContext) -> NativeView {
    let terminal = TerminalPane(status: .harnessNotRunning, keepsPanes: true, resume: {})
    let root = NativeStack()
    if let band = terminal.band(in: values) { root.append(band) }
    let left = NativeStack(spacing: 8, alignment: .center)
    left.appendSpace()
    left.append(contentIcon("apple.terminal", size: 32))
    left.append(contentLabel("Terminal Unavailable", font: values.font(.headline)))
    left.appendSpace()
    let right = NativeStack(
      insets: .init(8),
      views: [
        contentLabel(
          "$ git status\nOn branch main\nnothing to commit, working tree clean\n$ ",
          font: .monospacedSystemFont(ofSize: 12, weight: .regular))
      ])
    right.appendSpace()
    let panes = NativeStack(.horizontal, spacing: 1, alignment: .fill)
    panes.append(left, share: 1)
    panes.append(right, share: 1)
    root.append(panes, share: 1)
    return root
  }
}
