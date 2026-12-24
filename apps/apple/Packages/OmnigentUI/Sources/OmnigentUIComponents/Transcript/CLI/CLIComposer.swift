import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

struct TranscriptComposer {
  let draft: ComposerDraft
  let state: ComposerViewState
  let actions: ComposerActions
  let focusRequest: Int
  let hasTextChanged: @MainActor (Bool) -> Void
  private func composer(in context: NativeViewContext) -> ComposerView {
    var composer = ComposerView(
      draft: draft.binding, state: state, actions: actions, focusRequest: focusRequest)
    composer.isCLI = context.transcriptAppearance.isCLI
    composer.hasTextChanged = hasTextChanged
    return composer
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    composer(in: context).makeView(in: context)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    composer(in: context).update(view, in: context)
  }
}

nonisolated enum ComposerDraftText {
  /// The draft has something to send besides whitespace.
  static func hasText(_ text: String) -> Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}

/// The CLI composer: a full-width band with a `›` prompt and a dim placeholder, then a status
/// line (model and effort · directory · branch, task indicators and warnings on the right). Only
/// the presentation differs from ``ComposerView``: it shares the keys (``ComposerKeyboard``), the
/// send rules, command output, completions and pickers (``ComposerSuggestions``,
/// ``View/composerPickerRequests(state:actions:)``). Queued messages, delivery problems, command
/// output, completions, attachments, `@` mentions and the connection row keep their native views.
/// The touch bar's controls (``ComposerControlParts``: Add with photos, files and paste, Mic,
/// Stop and Send) sit at the band's trailing edge: always on touch, in the thumb zone, and on
/// hover or focus on the Mac. Touch never mentions Esc.
public struct CLIComposer {
  private let composer: ComposerView

  /// Binds the CLI editor to a conversation draft, actions and focus requests.
  public init(
    draft: NativeValue<String>, state: ComposerViewState, actions: ComposerActions,
    focusRequest: Int = 0
  ) {
    var content = ComposerView(
      draft: draft, state: state, actions: actions, focusRequest: focusRequest)
    content.isCLI = true
    composer = content
  }

  /// Builds a terminal-style composer with the conversation's native text editor.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    composer.makeView(in: context)
  }

  /// Refreshes state without remounting the text editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    composer.update(view, in: context)
  }
}

// MARK: - CLIComposerStatusLine

struct CLIStatusLine {
  let state: ComposerViewState
  let actions: ComposerActions
  let warnings: [String]
  @NativeValue var showsWarnings: Bool

  func makeView(in context: NativeViewContext) -> ComposerStatus {
    let controls = ComposerStatus(.cli)
    update(controls, in: context)
    return controls
  }

  func update(_ controls: ComposerStatus, in context: NativeViewContext) {
    controls.apply(
      state, actions: actions, in: context, isEditable: state.availability.reason == nil,
      warnings: warnings
    ) {
      row(controls, in: context)
    }
  }

  private func row(_ controls: ComposerStatus, in context: NativeViewContext) -> NativeView {
    let status = NativeStack(spacing: Theme.Spacing.extraSmall)
    if state.tray?.indicators.goal != nil { status.append(controls.goal) }
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.medium)
    line.append(leading(controls, in: context), share: 1)
    let counters = indicators(controls, in: context)
    if context.layoutWidth != .compact, let counters { line.append(counters) }
    if !warnings.isEmpty { line.append(warningsButton(in: context)) }
    status.append(line)
    if context.layoutWidth == .compact, let counters { status.append(counters) }
    return status
  }

  private func warningsButton(in context: NativeViewContext) -> NativeView {
    let label = "⚠ \(warnings.count) warning\(warnings.count == 1 ? "" : "s")"
    let text = contentLabel(
      label, font: context.cliFont(), color: context.cliPalette.heading.color, lines: 1)
    let popup = PullRequestPopover()
    let show = { [weak text] in
      guard let text, text.contentIsAttached, !popup.isShown else { return }
      let stack = NativeStack(spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.large))
      for warning in warnings { stack.append(contentLabel(warning, font: context.font(.body))) }
      stack.attachmentDidChange = { if !$0 { showsWarnings = false } }
      let size = CGSize(width: 360, height: min(440, stack.contentSizeThatFits(width: 360).height))
      popup.present(
        NativeScrollPane(content: stack, maximumHeight: size.height), size: size, from: text,
        in: context)
    }
    let trigger = PressableContent(text, label: label, in: context) {
      if popup.isShown {
        popup.close()
      } else {
        showsWarnings = true
        show()
      }
    }
    trigger.button.identify("composer-warnings")
    trigger.attachmentDidChange = { attached in
      if attached && showsWarnings { Task { @MainActor in show() } }
    }
    return trigger
  }

  private func leading(_ controls: ComposerStatus, in context: NativeViewContext) -> NativeView {
    let actions = controls.menus.forwarded
    let palette = context.cliPalette
    let compact = context.layoutWidth == .compact
    let row = NativeStack(.horizontal)
    let font = context.cliFont()
    func append(_ view: NativeView, share: CGFloat = 0) {
      if !row.subviews.isEmpty {
        row.append(contentLabel(" · ", font: font, color: palette.dim.color, lines: 1))
      }
      row.append(view, share: share)
    }
    if !context.showsModelInSessionToolbar, state.configuration != nil { append(controls.model) }
    if let hosts = state.hosts, !hosts.isLocked {
      append(
        HostChip(hosts: hosts, actions: actions.extras, showsName: !compact)
          .makeView(in: context.setting(\.isEnabled, !state.isReadOnly)))
    } else if let info = state.context, info.host != nil {
      append(
        ExecutionContextRow(
          context: info,
          bindings: state.isReadOnly ? nil : controls.menus,
          labelStyle: .host(showsName: !compact)
        ).makeView(in: context))
    }
    if !compact, let directory = state.tray?.directory ?? state.context?.directory {
      let path = contentLabel(directory, font: font, color: palette.code.color, lines: 1)
      path.lineBreakMode = .byTruncatingHead
      path.explain(directory)
      append(path, share: 2)
    }
    if let branch = state.tray?.branch ?? state.context?.branch {
      append(contentLabel(branch, font: font, color: palette.link.color, lines: 1), share: 1)
    }
    if !context.showsApprovalsInSessionToolbar, state.approvalModes?.selected != nil {
      append(controls.approvals)
    }
    if state.isRunning && context.composerLayoutStyle == .card {
      append(contentLabel("esc to interrupt", font: font, color: palette.dim.color, lines: 1))
    }
    return row
  }

  #if os(iOS)
    static func model(_ menu: ConfigurationMenu, in context: NativeViewContext) -> NativeView {
      let configuration = menu.configuration
      let values = context.setting(\.isEnabled, context.isEnabled && !configuration.isApplying)
      let title = [configuration.modelTitle, configuration.effortTitle?.lowercased()]
        .compactMap { $0 }.joined(separator: " ")
      let text = contentLabel(
        title, font: values.cliFont(), color: values.cliPalette.strong.color, lines: 1)
      let button = contentMenu(
        "Agent, model and effort, \(configuration.title)", symbol: nil,
        in: values
      ) { menu.menuContent }
      return ComposerMenuFace(text, trigger: button.named("composer-configuration"))
    }
  #endif

  private func indicators(_ controls: ComposerStatus, in context: NativeViewContext) -> NativeView?
  {
    var tray = state.tray ?? ComposerTray()
    tray.indicators.goal = nil
    let palette = context.cliPalette
    let items = FlowLayout(spacing: Theme.Spacing.medium)
    if actions.extras.isPlanOn && state.purpose == .session {
      let badge = contentLabel(
        "plan mode", font: context.cliFont(), color: palette.heading.color, lines: 1)
      badge.explain("The agent plans and asks before making changes")
      items.addSubview(badge.named("composer-plan-mode"))
    }
    if !tray.indicators.isEmpty { items.addSubview(controls.indicators) }
    if tray.pullRequest != nil { items.addSubview(controls.requests) }
    if tray.contextFraction != nil { items.addSubview(controls.usage) }
    return items.subviews.isEmpty ? nil : items
  }

  static func contextUsage(_ fraction: Double, in context: NativeViewContext) -> NativeView {
    let palette = context.cliPalette
    let percent = Int((fraction * 100).rounded())
    let usage = contentLabel(
      "\(percent)% context", font: context.cliFont(),
      color: fraction > 0.85 ? palette.needsYou.color : palette.dim.color, lines: 1)
    usage.explain("Context used: \(percent)% of the context window")
    usage.describeContent("Context used, \(percent) percent")
    return usage.named("composer-context-usage")
  }
}

enum CLIDirectoryText {
  static func minimumText(_ directory: String) -> String {
    let name =
      directory.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last
      .map(String.init) ?? directory
    let shown = name.count > 24 ? "\u{2026}" + name.suffix(23) : name
    return shown == directory ? shown : "\u{2026}/" + shown
  }
}
