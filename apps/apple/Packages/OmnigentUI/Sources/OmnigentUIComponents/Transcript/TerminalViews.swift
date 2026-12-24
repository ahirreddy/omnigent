import OmnigentCoreFFI
import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

struct TerminalPane {
  let status: TerminalStatus
  var keepsPanes = false
  let resume: (@MainActor () -> Void)?

  var showsPanes: Bool { status == .ready || status == .none || keepsPanes }

  func stateView(in context: NativeViewContext) -> NativeView? {
    let column = NativeStack(.vertical, spacing: Theme.Spacing.medium, alignment: .center)
    column.appendSpace()
    switch status {
    case .ready, .none:
      return nil
    case .startingUp(let stage):
      column.append(LoadingCaptionView(title: stage.map { "\($0)…" } ?? "Starting up…"))
      column.append(context.formDetail("The terminal will connect automatically."))
      column.identify("terminal-starting")
    case .sandboxOffline, .harnessNotRunning, .resuming:
      let sandbox = status != .harnessNotRunning
      column.append(contentIcon("powersleep", size: 32))
      column.append(contentLabel(message, font: context.font(.headline)))
      column.append(
        context.formDetail(
          sandbox
            ? "Resume it to reconnect the terminal."
            : "Resume the session to reconnect the terminal."))
      if let resume {
        let button = ContentAction(
          status == .resuming ? "Resuming…" : resumeTitle, in: context, action: resume)
        button.isEnabled = status != .resuming
        column.append(button)
      }
      column.identify("terminal-offline")
    }
    column.appendSpace()
    return column
  }

  func band(in context: NativeViewContext) -> NativeView? {
    guard showsPanes, status != .ready, status != .none else { return nil }
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: 0, vertical: Theme.Spacing.small), alignment: .center)
    row.appendSpace()
    if status == .sandboxOffline || status == .harnessNotRunning {
      row.append(contentCaption(message, symbol: "powersleep", in: context))
      if let resume { row.append(ContentAction(resumeTitle, in: context, action: resume)) }
    } else {
      row.append(LoadingCaptionView(title: status == .resuming ? "Resuming…" : "Starting up…"))
    }
    row.appendSpace()
    return NativeStack(.vertical, views: [row, contentDivider()]).named("terminal-state-band")
  }

  private var message: String {
    status == .harnessNotRunning ? "The harness is not running." : "The sandbox is offline."
  }

  private var resumeTitle: String {
    status == .sandboxOffline ? "Resume sandbox" : "Resume session"
  }
}

struct AgentInfoPopover {
  let info: AgentInfo

  func makeView(in context: NativeViewContext) -> NativeView {
    let column = NativeStack(
      .vertical, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
    column.append(contentLabel(info.name, font: context.font(.headline)))
    if !info.tools.isEmpty {
      column.append(context.formHeading("Tools"))
      column.append(
        FlowLayout(
          spacing: Theme.Spacing.extraSmall,
          views: info.tools.map {
            contentCaption($0, symbol: "wrench.and.screwdriver", in: context)
          }))
    }
    if !info.policies.isEmpty {
      column.append(context.formHeading("Policies"))
      for policy in info.policies {
        column.append(contentCaption(policy, symbol: "hand.raised", in: context))
      }
    }
    return NativeScrollPane(content: SizedContent(column, width: 300))
  }
}

/// Sample session console for the demo workspace.
public struct TerminalPlaceholderView {
  private let harness: String?

  /// Creates the placeholder.
  /// - Parameter harness: The harness id, for the banner.
  public init(harness: String?) {
    self.harness = harness
  }

  /// The mock terminal.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let name = HarnessAppearance(harness: harness).label
    let column = NativeStack(
      .vertical, spacing: Theme.Spacing.tiny, insets: .init(Theme.Spacing.large))
    func line(_ text: String, _ color: NativeColor = .white) {
      column.append(
        contentLabel(
          text.isEmpty ? " " : text,
          font: .monospacedSystemFont(ofSize: context.font(.callout).pointSize, weight: .regular),
          color: color, selectable: true))
    }
    line(
      "\u{256D}\u{2500} \(name) \u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}", .cyan
    )
    line("\u{2502} cwd: /workspace/omnigent", .gray)
    line(
      "\u{2570}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}",
      .cyan)
    line("")
    line("> refactor the token refresh and add tests", .white)
    line("")
    line("\u{25CF} Read(client-core/crates/omnigent-core/src/auth/refresh.rs)", .green)
    line("  \u{23BF} Read 182 lines", .gray)
    line("\u{25CF} Bash(cargo test -p omnigent-core auth)", .green)
    line("  \u{23BF} test result: FAILED. 41 passed; 1 failed", .red)
    line("\u{25CF} Update(auth/refresh.rs)", .green)
    line("  \u{23BF} +4 -3", .gray)
    line("")
    line("\u{2733} Re-running the expiry test\u{2026} (esc to interrupt)", .orange)
    line("")
    line("Terminal surface placeholder. The app supplies the real terminal view.", .gray)
    let body = NativeScrollPane(content: column)
    #if os(macOS)
      body.wantsLayer = true
      body.layer?.backgroundColor = NativeColor(hex: 0x141419).cgColor
    #else
      body.backgroundColor = NativeColor(hex: 0x141419)
    #endif
    body.describeContent("Terminal placeholder for \(name)")
    return body
  }
}
