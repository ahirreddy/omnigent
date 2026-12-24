import Foundation
import OmnigentCoreFFI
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

struct SessionLivenessRow {
  let notice: SessionLivenessNotice
  let actions: SessionLivenessActions

  private enum Mark {
    case spinner
    case symbol(String, ThemeColor)
  }

  /// What leads the line: a spinner while something is on its way, else a symbol.
  private var mark: Mark {
    if notice.failedLaunch != nil {
      return .symbol("exclamationmark.triangle.fill", Theme.failure)
    }
    switch notice.liveness {
    case .starting: return .spinner
    case .launching(let launch) where launch.standing == .progress: return .spinner
    case .launching: return .symbol("exclamationmark.circle", Theme.attention)
    default: return .symbol("moon.zzz", .secondary)
    }
  }

  private var lineStyle: ThemeColor {
    notice.failedLaunch == nil ? .secondary : Theme.failure
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let host = LivenessHost(frame: .zero)
    host.update(self, in: context)
    return host
  }

  fileprivate func line(in context: NativeViewContext, sheets: SessionLivenessSheets) -> NativeView?
  {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: 0), alignment: .center)
    row.appendSpace()
    if let line = notice.line {
      switch mark {
      case .spinner: row.append(inspectorSpinner(compact: true))
      case .symbol(let name, let style):
        row.append(contentIcon(name, size: 14, color: style.resolve(in: context)))
      }
      row.append(
        contentLabel(
          line, font: context.font(.footnote), color: lineStyle.resolve(in: context), lines: 2))
    } else if notice.liveness.isUnreachable {
      let title = notice.failedLaunch?.line ?? notice.title
      let button = ContentAction("\(title) — reconnect…", symbol: "wifi.slash", in: context) {
        sheets.shown = .reconnect
      }
      #if os(macOS)
        button.contentTintColor = Theme.failure.resolve(in: context)
      #else
        button.tintColor = Theme.failure.resolve(in: context)
      #endif
      button.explain("How to reconnect this session")
      row.append(button.named("composer-liveness-reconnect"))
    } else {
      return nil
    }
    row.appendSpace()
    return row.named("composer-liveness")
  }
}

/// Keep the sheet alive through connection status changes and wait for dismissal before replacing it.
final class LivenessHost: NativeSlot {
  private let local = SessionLivenessSheets()
  private let observation = NativeObservation()
  private var model: SessionLivenessRow?
  private var values = NativeViewContext()
  private var sheets: SessionLivenessSheets { model?.actions.sheets ?? local }
  private weak var active: NativeSheet?
  private var showing: SessionLivenessSheet?
  private var pendingFork: (@MainActor () -> Void)?

  func update(_ row: SessionLivenessRow, in context: NativeViewContext) {
    model = row
    values = context
    values.presentationAnchor = self
    content = row.line(in: context, sheets: sheets)
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached { self.watch() } else { self.observation.cancel() }
    }
    if contentIsAttached { watch() }
  }

  private func watch() {
    observation.bind(
      { [weak self] in self?.sheets.shown },
      update: { [weak self] next in
        self?.reconcile(next)
      })
  }

  private func reconcile(_ next: SessionLivenessSheet?) {
    guard let model, contentIsAttached else { return }
    if let active {
      if next != showing { active.dismiss() }
      return
    }
    guard let next else { return }
    let actions = model.actions
    let route = next == .switchHost ? actions.switchHost : actions.resume
    guard next == .reconnect || route != nil else {
      sheets.shown = nil
      return
    }
    let title =
      next == .reconnect
      ? model.notice.title : (next == .switchHost ? "Switch Host" : "Resume on a Machine")
    showing = next
    active = values.presentSheet(
      title, size: .init(width: 540, height: 540),
      showsDone: next == .reconnect,
      onDismiss: { [weak self, sheets] in
        if sheets.shown == next { sheets.shown = nil }
        self?.didDismiss()
      },
      content: { sheet in
        if next != .reconnect, let route {
          return HostMoveSheet(kind: route.kind, actions: route.actions, close: sheet.dismiss)
            .makeView(in: sheet)
        }
        var reconnect = actions
        if let fork = actions.fork {
          reconnect.fork = { [weak self] in self?.pendingFork = fork }
        }
        return ReconnectSessionSheet(notice: model.notice, actions: reconnect) { [sheets] target in
          sheets.shown = target
        }.makeView(in: sheet)
      })
    if active == nil {
      showing = nil
      sheets.shown = nil
    }
  }

  private func didDismiss() {
    active = nil
    showing = nil
    let fork = pendingFork
    pendingFork = nil
    fork?()
    reconcile(sheets.shown)
  }
}

struct ReconnectSessionSheet {
  let notice: SessionLivenessNotice
  let actions: SessionLivenessActions
  let show: @MainActor (SessionLivenessSheet?) -> Void

  private func appendHostOptions(to stack: NativeStack, in context: NativeViewContext) {
    if actions.switchHost != nil {
      stack.append(
        context.formSection(views: [
          ContentAction("Switch Host…", symbol: "arrow.left.arrow.right", in: context) {
            show(.switchHost)
          }
          .named("reconnect-session-switch-host"),
          context.formDetail(
            "Can’t bring that machine back? Move the session to another one instead."),
        ]))
    } else if actions.resume != nil {
      stack.append(
        context.formSection(views: [
          ContentAction("Resume on a Machine…", symbol: "desktopcomputer", in: context) {
            show(.resume)
          }
          .named("reconnect-session-resume"),
          context.formDetail(
            "Pick one of your machines and a directory to continue the conversation there."),
        ]))
    }
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.large))
    stack.append(contentLabel(notice.message, font: context.font(.body)))
    if let reconnect = actions.reconnectThisMachine {
      stack.append(
        ReconnectThisMachineSection(reconnect: reconnect, checkAgain: actions.checkAgain)
          .makeView(in: context))
    }
    if let command = notice.command {
      stack.append(
        context.formSection(
          "Command",
          views: [
            contentLabel(
              command,
              font: .monospacedSystemFont(
                ofSize: context.font(.body).pointSize,
                weight: .regular), selectable: true
            ).named("reconnect-session-command"),
            contentCopy(command, label: "Copy Command", showsLabel: true, in: context)
              .named("reconnect-session-copy"),
          ]))
    }
    appendHostOptions(to: stack, in: context)
    if let checkAgain = actions.checkAgain {
      stack.append(
        ContentAction("Check Again", symbol: "arrow.clockwise", in: context) {
          checkAgain()
          show(nil)
        }.named("reconnect-session-check"))
    }
    if let fork = actions.fork {
      stack.append(
        ContentAction("Fork Session…", symbol: "arrow.triangle.branch", in: context) {
          show(nil)
          fork()
        }.named("reconnect-session-fork"))
      stack.append(
        context.formDetail(
          actions.switchHost == nil
            ? "Can’t bring that machine back? Fork the session to continue in a copy."
            : "Or fork the session to continue in a copy."))
    }
    return NativeScrollPane(content: stack).named("reconnect-session-sheet")
  }
}

struct ReconnectThisMachineSection {
  let reconnect: @MainActor () async -> String?
  let checkAgain: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let busy = NativeValue.local(false)
    let status = NativeValue<String?>.local(nil)
    return context.formSection(views: [
      ObservedContent(
        reading: { busy.value },
        render: { working in
          if working { return LoadingCaptionView(title: "Reconnecting this Mac…") }
          return ContentAction("Reconnect This Mac", symbol: "bolt.horizontal.circle", in: context)
          {
            guard !busy.value else { return }
            busy.value = true
            Task {
              status.value = await reconnect()
              busy.value = false
              checkAgain?()
            }
          }.named("reconnect-session-this-machine")
        }),
      ObservedContent(
        reading: { status.value },
        render: { value in
          value.map { context.formDetail($0).named("reconnect-session-this-machine-status") }
        }),
      context.formDetail(
        "This session’s host is this Mac. Reconnect it here, or run the command below."),
    ])
  }
}
