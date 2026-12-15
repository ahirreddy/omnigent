import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
