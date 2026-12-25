import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct McpServersPanel {
  let state: McpServersPanelState
  let actions: McpServersPanelActions

  func makeView(in context: NativeViewContext) -> NativeView { McpPanelContent(self, in: context) }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? McpPanelContent)?.refresh(self, in: context)
  }
}

private final class McpPanelContent: NativeSlot {
  private let activity = VisibleActivity()
  private let rows = NativeSlot(frame: .zero)
  private let header = NativeSlot(frame: .zero)
  private let footer = NativeSlot(frame: .zero)
  private let panel = NativeStack(
    spacing: Theme.Spacing.small,
    insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
  private var model: McpServersPanel
  private var context: NativeViewContext

  init(_ model: McpServersPanel, in context: NativeViewContext) {
    self.model = model
    self.context = context
    super.init(frame: .zero)
    panel.backdrop = ThemeBackdrop(.glass(), in: context, radius: Theme.Radius.large)
    panel.append(header)
    panel.append(NativeScrollPane(content: rows, maximumHeight: 256))
    panel.append(contentDivider())
    panel.append(footer)
    content = panel
    identify("mcp-servers-panel")
    attachmentDidChange = { [weak self] _ in self?.watch() }
    refresh(model, in: context, initial: true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private var canRefresh: Bool { model.state.scopeID != nil && model.actions.watch != nil }

  private func watch(restart: Bool = false) {
    if restart || !canRefresh { activity.update(nil, attached: false, in: context) }
    guard canRefresh, let run = model.actions.watch else { return }
    activity.update({ _ in await run() }, attached: contentIsAttached, in: context)
  }

  func refresh(_ next: McpServersPanel, in context: NativeViewContext, initial: Bool = false) {
    let previous = model
    let hadRefresh = canRefresh
    let different = previous.state.scopeID != next.state.scopeID
    self.model = next
    self.context = context
    if initial || canRefresh != hadRefresh {
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      line.append(
        NativeStack(views: [
          contentLabel("MCP servers", font: context.font(.callout, weight: .semibold)),
          context.formDetail("Enabled for this session"),
        ]), share: 1)
      if canRefresh {
        line.append(
          ContentAction(
            "Refresh MCP servers", symbol: "arrow.clockwise", iconOnly: true, in: context
          ) { [weak self] in
            self?.watch(restart: true)
          })
      }
      header.content = line
    }
    if initial || (next.actions.openSettings == nil) != (previous.actions.openSettings == nil) {
      footer.isHidden = next.actions.openSettings == nil
      if !footer.isHidden {
        let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
        line.append(
          ContentAction("Go to Settings", in: context) { [weak self] in
            self?.model.actions.openSettings?()
          })
        line.append(context.formDetail("to configure MCP servers."), share: 1)
        footer.content = line
      } else {
        footer.content = nil
      }
    }
    if initial || next.state != previous.state
      || (next.actions.perform == nil) != (previous.actions.perform == nil)
    {
      rows.content = body(next.state)
    }
    watch(restart: different)
  }

  private func body(_ state: McpServersPanelState) -> NativeView {
    let all = NativeStack(spacing: Theme.Spacing.small)
    if state.isLoading {
      all.append(context.formDetail("Loading MCP servers\u{2026}"))
    } else if state.rows.isEmpty, state.status == nil, state.failure == nil {
      all.append(context.formDetail("No MCP servers enabled for this session."))
    }
    var perform: (@MainActor (McpServersPanelState.Action) -> Void)?
    if model.actions.perform != nil {
      perform = { [weak self] value in self?.model.actions.perform?(value) }
    }
    for row in state.rows {
      all.append(McpServerRowView(row: row, perform: perform).makeView(in: context))
    }
    if let message = state.failure { all.append(context.formDetail(message, color: .systemRed)) }
    if let status = state.status { all.append(context.formDetail(status)) }
    return all
  }
}

private struct McpServerRowView {
  let row: McpServersPanelState.Row
  let perform: (@MainActor (McpServersPanelState.Action) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .start)
    line.append(symbol, fixed: 16)
    let details = NativeStack(spacing: 1)
    details.append(contentLabel(row.name, font: context.font(.body)))
    if let detail = row.detail {
      details.append(
        contentLabel(detail, font: context.font(.caption1), color: .secondaryText, lines: 1))
    }
    if let account = row.account {
      details.append(context.formDetail(account, color: color(row.accountTone)))
    }
    if let live = row.live { details.append(context.formDetail(live, color: color(row.liveTone))) }
    if let error = row.error { details.append(context.formDetail(error, color: .systemRed)) }
    if let action = row.action, let perform {
      line.append(
        ContentPair(details, button(action, in: context) { perform(action) }, minimumLeading: 130),
        share: 1)
    } else {
      line.append(details, share: 1)
    }
    return line.named("mcp-server-row-\(row.name)")
  }

  private var symbol: NativeView {
    switch row.symbol {
    case .failed: contentIcon("xmark.circle.fill", color: .systemRed)
    case .connecting: inspectorSpinner(compact: true)
    case .needsSignIn: contentIcon("exclamationmark.triangle.fill", color: .systemOrange)
    case .unavailable: contentIcon("exclamationmark.circle", color: .secondaryText)
    case .connected: contentIcon("powerplug.fill", color: .systemGreen)
    case .idle: contentIcon("powerplug", color: .secondaryText)
    }
  }

  private func color(_ tone: McpServersPanelState.Tone) -> NativeColor {
    switch tone {
    case .secondary: .secondaryText
    case .warning: .systemOrange
    case .failure: .systemRed
    }
  }

  private func button(
    _ action: McpServersPanelState.Action,
    in context: NativeViewContext, perform: @escaping @MainActor () -> Void
  ) -> NativeView {
    switch action {
    case .signIn: return ContentAction("Sign in", in: context, action: perform)
    case .signInFromSettings:
      return ContentAction("Sign in from Settings", in: context, action: perform)
    case .reconnect(_, let reconnecting, let enabled):
      let group = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
      if reconnecting { group.append(inspectorSpinner(compact: true)) }
      let button = ContentAction(
        reconnecting ? "Reconnecting\u{2026}" : "Reconnect", in: context, action: perform)
      button.isEnabled = enabled && context.isEnabled
      group.append(button)
      return group
    }
  }
}
