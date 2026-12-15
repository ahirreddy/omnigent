import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ExecutionContextRow {
  enum LabelStyle {
    case summary
    case host(showsName: Bool)
  }

  let labelStyle: LabelStyle
  let context: ExecutionContext
  /// The session's reconnect and host moves; the offline host's sheets show from its notice.
  private let fallback: SessionLivenessActions
  private let bindings: ComposerMenuBindings?
  private var liveness: SessionLivenessActions { bindings?.current.extras.liveness ?? fallback }

  private let isPresented: Bool

  /// Creates the row.
  /// - Parameters:
  ///   - context: What to show.
  ///   - liveness: The session's reconnect and host moves.
  ///   - bindings: Current host actions for menus that stay open during updates.
  ///   - labelStyle: The context summary or just the host in a CLI status line.
  ///   - isPresented: Start with the details open (playground captures).
  init(
    context: ExecutionContext, liveness: SessionLivenessActions = SessionLivenessActions(),
    bindings: ComposerMenuBindings? = nil, labelStyle: LabelStyle = .summary,
    isPresented: Bool = false
  ) {
    self.labelStyle = labelStyle
    self.context = context
    fallback = liveness
    self.bindings = bindings
    self.isPresented = isPresented
  }

  private func hostActions(_ popover: PullRequestPopover, in values: NativeViewContext)
    -> ExecutionHostActions
  {
    var actions = ExecutionHostActions()
    if context.isHostOnline == false, let sheets = liveness.sheets {
      // The offline notice under the composer holds the reconnect and move sheets.
      actions.reconnect = { [weak popover] in
        popover?.close()
        sheets.shown = .reconnect
      }
      if liveness.switchHost != nil {
        actions.switchHost = { [weak popover] in
          popover?.close()
          sheets.shown = .switchHost
        }
      }
    } else if liveness.switchHost != nil {
      actions.switchHost = { [weak popover] in
        popover?.close()
        guard let route = liveness.switchHost else { return }
        Task { @MainActor in
          HostMoveSheet.present(route.kind, actions: route.actions, in: values)
        }
      }
    }
    return actions
  }

  private var summary: String { context.summary() }

  private var labelText: String? {
    switch labelStyle {
    case .summary: summary
    case .host(let showsName): showsName ? context.host : nil
    }
  }

  func makeView(in values: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    let warning = context.unavailableReason != nil
    let color: NativeColor = warning ? Theme.warning.resolve(in: values) : .secondaryText
    let hostSymbol = context.hostKind == .cloud ? "cloud" : "desktopcomputer"
    line.append(
      contentIcon(warning ? "exclamationmark.triangle.fill" : hostSymbol, size: 14, color: color))
    if let labelText {
      line.append(
        contentLabel(labelText, font: values.font(.caption1), color: color, lines: 1), share: 1)
    }
    if !warning, let online = context.isHostOnline {
      line.append(
        contentIcon(
          online ? "circle.fill" : "circle", size: 6,
          color: online ? Theme.success.resolve(in: values) : .secondaryText))
    }
    let popover = PullRequestPopover()
    let badge = PressableContent(line, label: "Runs on \(summary)", in: values) { [weak line] in
      guard let line else { return }
      if popover.isShown {
        popover.close()
        return
      }
      let body = ExecutionContextDetails(
        context: context, hostActions: hostActions(popover, in: values)
      )
      .makeView(in: values)
      let height = min(520, body.contentSizeThatFits(width: 340).height)
      popover.present(
        NativeScrollPane(content: body, maximumHeight: height),
        size: .init(width: 340, height: height), from: line, compact: true, in: values)
    }
    badge.button.identify("composer-context")
    badge.button.explain(context.unavailableReason ?? "Where this runs: \(summary)")
    if isPresented {
      badge.attachmentDidChange = { [weak badge] attached in
        guard attached else { return }
        Task { @MainActor [weak badge] in
          guard let badge, badge.contentIsAttached, !popover.isShown else { return }
          badge.button.invoke()
        }
      }
    }
    return badge
  }
}

struct ExecutionHostActions {
  /// Opens the reconnect sheet.
  var reconnect: (@MainActor () -> Void)?
  /// Opens Switch Host.
  var switchHost: (@MainActor () -> Void)?
}

/// A host status dot: filled when online, hollow when not.

struct ExecutionContextDetails {
  let context: ExecutionContext
  var hostActions = ExecutionHostActions()

  func makeView(in values: NativeViewContext) -> NativeView {
    let column = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
    if let reason = context.unavailableReason {
      column.append(
        contentCaption(
          reason, symbol: "exclamationmark.triangle.fill", in: values,
          color: Theme.warning.resolve(in: values)
        ).named("composer-context-unavailable"))
    }
    let font = values.font(.callout)
    let code = NativeFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
    let lines = [
      ("Agent", context.agent), ("Server", context.server), ("Host", hostLine),
      ("Sandbox", context.sandbox), ("Directory", context.directory), ("Branch", context.branch),
    ]
    let width = lines.map { contentLabel($0.0, font: font).contentSizeThatFits().width }.max() ?? 0
    for (name, text) in lines {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .start)
      row.append(contentLabel(name, font: font, color: .secondaryText), fixed: width)
      let monospaced = name == "Directory" || name == "Branch"
      row.append(
        contentLabel(
          text ?? "Not reported", font: monospaced && text != nil ? code : font,
          color: text == nil ? .secondaryText : .primaryText, lines: 3, selectable: true), share: 1)
      column.append(row)
    }
    if hostActions.reconnect != nil || hostActions.switchHost != nil {
      column.append(contentDivider())
      let actions = FlowLayout(spacing: Theme.Spacing.small, views: [])
      if let reconnect = hostActions.reconnect {
        actions.addSubview(
          ContentAction(
            "Reconnect Host", symbol: "arrow.clockwise", in: values,
            action: reconnect
          ).named("composer-context-reconnect"))
      }
      if let switchHost = hostActions.switchHost {
        actions.addSubview(
          ContentAction(
            "Switch Host…", symbol: "arrow.left.arrow.right", in: values,
            action: switchHost
          ).named("composer-context-switch-host"))
      }
      column.append(actions)
    }
    return column.named("composer-context-details")
  }

  private var hostLine: String? {
    guard let host = context.host else { return nil }
    switch context.isHostOnline {
    case true?: return "\(host) \u{00B7} online"
    case false?: return "\(host) \u{00B7} offline"
    case nil: return host
    }
  }
}
