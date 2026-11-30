import SwiftUI

/// The execution-context line in the composer tray: `Codex · Mac Studio · omnigent / auth-refresh`
/// with the host's status, and a warning when nothing can run there. Click for the server, host,
/// sandbox and directory, and, as the web's host badge, Reconnect Host and Switch Host.
struct ExecutionContextRow: View {
  enum LabelStyle {
    case summary
    case host(showsName: Bool)
  }

  let labelStyle: LabelStyle
  let context: ExecutionContext
  /// The session's reconnect and host moves; the offline host's sheets show from its notice.
  var liveness = SessionLivenessActions()

  @State private var isPresented: Bool
  @State private var isSwitching = false

  /// Creates the row.
  /// - Parameters:
  ///   - context: What to show.
  ///   - liveness: The session's reconnect and host moves.
  ///   - labelStyle: The context summary or just the host in a CLI status line.
  ///   - isPresented: Start with the details open (playground captures).
  init(
    context: ExecutionContext, liveness: SessionLivenessActions = SessionLivenessActions(),
    labelStyle: LabelStyle = .summary, isPresented: Bool = false
  ) {
    self.labelStyle = labelStyle
    self.context = context
    self.liveness = liveness
    _isPresented = State(initialValue: isPresented)
  }

  /// Reconnect Host while the host is offline, and Switch Host where the session can move.
  private var hostActions: ExecutionHostActions {
    var actions = ExecutionHostActions()
    if context.isHostOnline == false, let sheets = liveness.sheets {
      // The offline notice under the composer holds the reconnect and move sheets.
      actions.reconnect = {
        isPresented = false
        sheets.shown = .reconnect
      }
      if liveness.switchHost != nil {
        actions.switchHost = {
          isPresented = false
          sheets.shown = .switchHost
        }
      }
    } else if liveness.switchHost != nil {
      actions.switchHost = {
        isPresented = false
        Task { isSwitching = true }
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

  var body: some View {
    Button {
      isPresented.toggle()
    } label: {
      HStack(spacing: Theme.Spacing.extraSmall) {
        if context.unavailableReason != nil {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(Theme.warning)
            .accessibilityHidden(true)
        } else {
          Image(systemName: context.hostKind == .cloud ? "cloud" : "desktopcomputer")
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        if let labelText {
          Text(labelText)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        if context.unavailableReason == nil, let online = context.isHostOnline {
          StatusDot(isOnline: online)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .foregroundStyle(
      context.unavailableReason == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.warning)
    )
    .help(context.unavailableReason ?? "Where this runs: \(summary)")
    .accessibilityLabel("Runs on \(summary)")
    .accessibilityValue(
      context.unavailableReason ?? (context.isHostOnline == false ? "Host offline" : "")
    )
    .accessibilityHint("Shows the server, host, sandbox and directory")
    .accessibilityIdentifier("composer-context")
    .popover(isPresented: $isPresented, arrowEdge: .bottom) {
      ExecutionContextDetails(context: context, hostActions: hostActions)
        .presentationCompactAdaptation(.popover)
    }
    .sheet(isPresented: $isSwitching) {
      if let route = liveness.switchHost {
        HostMoveSheet(kind: route.kind, actions: route.actions) { isSwitching = false }
      }
    }
  }
}

/// What the context details offer for the session's host.
struct ExecutionHostActions {
  /// Opens the reconnect sheet.
  var reconnect: (@MainActor () -> Void)?
  /// Opens Switch Host.
  var switchHost: (@MainActor () -> Void)?
}

/// A host status dot: filled when online, hollow when not.
private struct StatusDot: View {
  let isOnline: Bool

  var body: some View {
    Circle()
      .fill(isOnline ? AnyShapeStyle(Theme.success) : AnyShapeStyle(.clear))
      .overlay { Circle().strokeBorder(.secondary, lineWidth: isOnline ? 0 : 1) }
      .frame(width: 6, height: 6)
      .accessibilityHidden(true)
  }
}

/// The context row's popover: every part of where the session runs, labelled.
struct ExecutionContextDetails: View {
  let context: ExecutionContext
  var hostActions = ExecutionHostActions()

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
      if let reason = context.unavailableReason {
        Label {
          Text(reason).fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
        }
        .font(.callout)
        .accessibilityIdentifier("composer-context-unavailable")
      }
      Grid(
        alignment: .leadingFirstTextBaseline, horizontalSpacing: Theme.Spacing.medium,
        verticalSpacing: Theme.Spacing.small
      ) {
        row("Agent", context.agent)
        row("Server", context.server)
        row("Host", hostLine)
        row("Sandbox", context.sandbox)
        row("Directory", context.directory, monospaced: true)
        row("Branch", context.branch, monospaced: true)
      }
      if hostActions.reconnect != nil || hostActions.switchHost != nil {
        Divider()
        HStack(spacing: Theme.Spacing.small) {
          if let reconnect = hostActions.reconnect {
            Button("Reconnect Host", systemImage: "arrow.clockwise", action: reconnect)
              .accessibilityIdentifier("composer-context-reconnect")
          }
          if let switchHost = hostActions.switchHost {
            Button("Switch Host\u{2026}", systemImage: "arrow.left.arrow.right", action: switchHost)
              .accessibilityIdentifier("composer-context-switch-host")
          }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }
    }
    .padding(Theme.Spacing.large)
    .frame(minWidth: 260, idealWidth: 320, maxWidth: 420, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("composer-context-details")
  }

  private var hostLine: String? {
    guard let host = context.host else { return nil }
    switch context.isHostOnline {
    case true?: return "\(host) \u{00B7} online"
    case false?: return "\(host) \u{00B7} offline"
    case nil: return host
    }
  }

  @ViewBuilder
  private func row(_ title: String, _ value: String?, monospaced: Bool = false) -> some View {
    GridRow {
      Text(title)
        .font(.callout)
        .foregroundStyle(.secondary)
        .gridColumnAlignment(.trailing)
      Text(value ?? "Not reported")
        .font(monospaced && value != nil ? .callout.monospaced() : .callout)
        .foregroundStyle(value == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
        .textSelection(.enabled)
        .lineLimit(3)
        .truncationMode(.middle)
    }
  }
}
