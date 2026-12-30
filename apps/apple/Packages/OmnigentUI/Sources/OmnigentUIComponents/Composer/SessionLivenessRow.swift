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
  private let fallback: SessionLivenessActions
  private let bindings: ComposerMenuBindings?
  private var liveness: SessionLivenessActions { bindings?.current.extras.liveness ?? fallback }
  private let isPresented: Bool
  init(
    context: ExecutionContext, liveness: SessionLivenessActions = SessionLivenessActions(),
    bindings: ComposerMenuBindings? = nil, labelStyle: LabelStyle = .summary,
    isPresented: Bool = false
  ) {
    (self.labelStyle, self.context, fallback) = (labelStyle, context, liveness)
    (self.bindings, self.isPresented) = (bindings, isPresented)
  }
  private func hostActions(_ popover: PullRequestPopover, in ctx: NativeViewContext)
    -> ExecutionHostActions
  {
    var out = ExecutionHostActions()
    if context.isHostOnline == false, let sheets = liveness.sheets {
      // The offline notice under the composer holds the reconnect and move sheets.
      out.reconnect = { [weak popover] in
        popover?.close()
        sheets.shown = .reconnect
      }
      if liveness.switchHost != nil {
        out.switchHost = { [weak popover] in
          popover?.close()
          sheets.shown = .switchHost
        }
      }
    } else if liveness.switchHost != nil {
      out.switchHost = { [weak popover] in
        popover?.close()
        guard let route = liveness.switchHost else { return }
        Task { @MainActor in HostMoveSheet.present(route.kind, actions: route.actions, in: ctx) }
      }
    }
    return out
  }
  private var summary: String { context.summary() }
  private var labelText: String? {
    switch labelStyle {
    case .summary: summary
    case .host(let showsName): showsName ? context.host : nil
    }
  }
  func makeView(in ctx: NativeViewContext) -> NativeView {
    let warn = context.unavailableReason != nil
    let color: NativeColor = warn ? ctx.tint(Theme.warning) : .secondaryText
    let symbol =
      warn
      ? "exclamationmark.triangle.fill" : (context.hostKind == .cloud ? "cloud" : "desktopcomputer")
    let line = hRow(Gap.extraSmall, [contentIcon(symbol, size: 14, color: color)])
    if let labelText {
      line.append(
        ctx.text(labelText, style: .caption1, color: color, lines: 1), share: 1, hugs: true)
    }
    if !warn, let online = context.isHostOnline {
      let dotTint: NativeColor = online ? ctx.tint(Theme.success) : .secondaryText
      line.append(contentIcon(online ? "circle.fill" : "circle", size: 6, color: dotTint))
    }
    let popover = PullRequestPopover()
    let badge = PressableContent(line, label: "Runs on \(summary)", in: ctx) { [weak line] in
      guard let line else { return }
      guard !popover.isShown else {
        popover.close()
        return
      }
      let body = ExecutionContextDetails(
        context: context, hostActions: hostActions(popover, in: ctx)
      ).makeView(in: ctx)
      let height = min(520, body.contentSizeThatFits(width: 340).height)
      popover.present(
        NativeScrollPane(content: body, maximumHeight: height),
        size: .init(width: 340, height: height), from: line, compact: true, in: ctx)
    }
    badge.button.composerMeta(
      id: "composer-context", help: context.unavailableReason ?? "Where this runs: \(summary)")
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
  var reconnect: (@MainActor () -> Void)?
  var switchHost: (@MainActor () -> Void)?
}
struct ExecutionContextDetails {
  let context: ExecutionContext
  var hostActions = ExecutionHostActions()
  func makeView(in ctx: NativeViewContext) -> NativeView {
    let column = vCol(Gap.medium, insets: .init(Gap.large))
    if let reason = context.unavailableReason {
      let warn = ctx.note(
        reason, "exclamationmark.triangle.fill", color: ctx.tint(Theme.warning),
        id: "composer-context-unavailable")
      column.append(warn)
    }
    let font = ctx.font(.callout)
    let code = monoFont(font.pointSize)
    let hostLine = context.host.map { host in
      context.isHostOnline.map { "\(host) \u{00B7} \($0 ? "online" : "offline")" } ?? host
    }
    let lines = [
      ("Agent", context.agent), ("Server", context.server), ("Host", hostLine),
      ("Sandbox", context.sandbox), ("Directory", context.directory), ("Branch", context.branch),
    ]
    let width = lines.map { contentLabel($0.0, font: font).contentSizeThatFits().width }.max() ?? 0
    for (name, text) in lines {
      let row = hRow(Gap.medium, alignment: .start)
      row.append(contentLabel(name, font: font, color: .secondaryText), fixed: width)
      let mono = name == "Directory" || name == "Branch"
      let value = contentLabel(
        text ?? "Not reported", font: mono && text != nil ? code : font,
        color: text == nil ? .secondaryText : .primaryText, lines: 3, selectable: true)
      row.append(value, share: 1)
      column.append(row)
    }
    let controls: [NativeView] = [
      hostActions.reconnect.map {
        ctx.button(
          "Reconnect Host", symbol: "arrow.clockwise", id: "composer-context-reconnect", action: $0)
      },
      hostActions.switchHost.map {
        ctx.button(
          "Switch Host…", symbol: "arrow.left.arrow.right", id: "composer-context-switch-host",
          action: $0)
      },
    ].compactMap(\.self)
    if !controls.isEmpty {
      column.append(contentDivider())
      column.append(FlowLayout(spacing: Gap.small, views: controls))
    }
    return column.named("composer-context-details")
  }
}
struct SessionLivenessRow {
  let notice: SessionLivenessNotice
  let actions: SessionLivenessActions
  func makeView(in ctx: NativeViewContext) -> NativeView {
    let host = LivenessHost()
    host.update(self, in: ctx)
    return host
  }
  fileprivate func line(in ctx: NativeViewContext, sheets: SessionLivenessSheets) -> NativeView? {
    let row = hRow(Gap.small, insets: .edges(Gap.medium, 0))
    row.appendSpace()
    if let text = notice.line {
      let lead: NativeView =
        if notice.failedLaunch != nil {
          contentIcon("exclamationmark.triangle.fill", size: 14, color: ctx.tint(Theme.failure))
        } else if case .starting = notice.liveness {
          inspectorSpinner(compact: true)
        } else if case .launching(let launch) = notice.liveness, launch.standing == .progress {
          inspectorSpinner(compact: true)
        } else if case .launching = notice.liveness {
          contentIcon("exclamationmark.circle", size: 14, color: ctx.tint(Theme.attention))
        } else { contentIcon("moon.zzz", size: 14, color: ctx.tint(.secondary)) }
      let color = ctx.tint(notice.failedLaunch == nil ? .secondary : Theme.failure)
      row.append(lead)
      row.append(ctx.text(text, style: .footnote, color: color, lines: 2))
    } else if notice.liveness.isUnreachable {
      let title = notice.failedLaunch?.line ?? notice.title
      let btn = ctx.button(
        "\(title) — reconnect…", symbol: "wifi.slash", help: "How to reconnect this session",
        id: "composer-liveness-reconnect", tint: ctx.tint(Theme.failure)
      ) { sheets.shown = .reconnect }
      row.append(btn)
    } else {
      return nil
    }
    row.appendSpace()
    return row.named("composer-liveness")
  }
}
final class LivenessHost: NativeSlot {
  private let (local, observation) = (SessionLivenessSheets(), NativeObservation())
  private var (model, values): (SessionLivenessRow?, NativeViewContext) = (nil, .init())
  private var sheets: SessionLivenessSheets { model?.actions.sheets ?? local }
  private weak var active: NativeSheet?
  private var (showing, pendingFork): (SessionLivenessSheet?, (@MainActor () -> Void)?) = (nil, nil)
  func update(
    notice: SessionLivenessNotice?, actions: SessionLivenessActions, showsInlineRow: Bool = true,
    in ctx: NativeViewContext
  ) {
    if let notice {
      update(SessionLivenessRow(notice: notice, actions: actions), showsInlineRow: showsInlineRow, in: ctx)
    } else {
      (model, content) = (nil, nil)
      observation.cancel()
    }
  }
  func update(_ row: SessionLivenessRow, showsInlineRow: Bool = true, in ctx: NativeViewContext) {
    (model, values) = (row, ctx)
    values.presentationAnchor = self
    content = showsInlineRow ? row.line(in: ctx, sheets: sheets) : nil
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached { watch() } else { observation.cancel() }
    }
    if contentIsAttached { watch() }
  }
  private func watch() {
    observation.bind(
      key: ObjectIdentifier(sheets),
      { [weak self] in self?.sheets.shown }, update: { [weak self] in self?.reconcile($0) })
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
      title, size: .init(width: 540, height: 540), showsDone: next == .reconnect,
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
        if let fork = actions.fork { reconnect.fork = { [weak self] in self?.pendingFork = fork } }
        return ReconnectSessionSheet(notice: model.notice, actions: reconnect) { [sheets] in
          sheets.shown = $0
        }.makeView(in: sheet)
      })
    if active == nil { (showing, sheets.shown) = (nil, nil) }
  }
  private func didDismiss() {
    (active, showing) = (nil, nil)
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
  func makeView(in ctx: NativeViewContext) -> NativeView {
    let stack = vCol(Gap.large, insets: .init(Gap.large), [ctx.text(notice.message)])
    if let reconnect = actions.reconnectThisMachine {
      stack.append(reconnectThisMachine(reconnect, in: ctx))
    }
    if let cmd = notice.command {
      let font = monoFont(ctx.font(.body).pointSize)
      stack.append(
        ctx.cardSection(
          "Command",
          [
            contentLabel(cmd, font: font, selectable: true).named("reconnect-session-command"),
            contentCopy(cmd, label: "Copy Command", showsLabel: true, in: ctx)
              .named("reconnect-session-copy"),
          ]))
    }
    if actions.switchHost != nil {
      let btn = ctx.button(
        "Switch Host…", symbol: "arrow.left.arrow.right", id: "reconnect-session-switch-host"
      ) { show(.switchHost) }
      let detail = "Can’t bring that machine back? Move the session to another one instead."
      stack.append(ctx.cardSection([btn, ctx.formDetail(detail)]))
    } else if actions.resume != nil {
      let btn = ctx.button(
        "Resume on a Machine…", symbol: "desktopcomputer", id: "reconnect-session-resume"
      ) { show(.resume) }
      let detail = "Pick one of your machines and a directory to continue the conversation there."
      stack.append(ctx.cardSection([btn, ctx.formDetail(detail)]))
    }
    if let check = actions.checkAgain {
      stack.append(
        ctx.button("Check Again", symbol: "arrow.clockwise", id: "reconnect-session-check") {
          check()
          show(nil)
        })
    }
    if let fork = actions.fork {
      let btn = ctx.button(
        "Fork Session…", symbol: "arrow.triangle.branch", id: "reconnect-session-fork"
      ) {
        show(nil)
        fork()
      }
      stack.append(btn)
      let note =
        actions.switchHost == nil
        ? "Can’t bring that machine back? Fork the session to continue in a copy."
        : "Or fork the session to continue in a copy."
      stack.append(ctx.formDetail(note))
    }
    return NativeScrollPane(content: stack).named("reconnect-session-sheet")
  }
  private func reconnectThisMachine(
    _ reconnect: @escaping @MainActor () async -> String?, in ctx: NativeViewContext
  ) -> NativeView {
    let (busy, status) = (NativeValue.local(false), NativeValue<String?>.local(nil))
    let note = "This session’s host is this Mac. Reconnect it here, or run the command below."
    return ctx.cardSection([
      observing(
        { busy.value },
        { working in
          if working { return LoadingCaptionView(title: "Reconnecting this Mac…") }
          return ctx.button(
            "Reconnect This Mac", symbol: "bolt.horizontal.circle",
            id: "reconnect-session-this-machine"
          ) {
            guard !busy.value else { return }
            busy.value = true
            Task {
              status.value = await reconnect()
              busy.value = false
              actions.checkAgain?()
            }
          }
        }),
      observing(
        { status.value },
        { $0.map { ctx.formDetail($0).named("reconnect-session-this-machine-status") } }),
      ctx.formDetail(note),
    ])
  }
}
