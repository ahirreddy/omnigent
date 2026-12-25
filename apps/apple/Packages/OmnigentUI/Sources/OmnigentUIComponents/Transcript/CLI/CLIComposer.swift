import CoreGraphics
import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
struct TranscriptComposer: SlotContent {
  let draft: ComposerDraft
  let state: ComposerViewState
  let actions: ComposerActions
  let focusRequest: Int
  let hasTextChanged: @MainActor (Bool) -> Void
  private func composer(in ctx: TabCtx) -> ComposerView {
    var comp = ComposerView(
      draft: draft.binding, state: state, actions: actions, focusRequest: focusRequest)
    (comp.isCLI, comp.hasTextChanged) = (ctx.transcriptAppearance.isCLI, hasTextChanged)
    return comp
  }
  func makeView(in ctx: TabCtx) -> NativeView { composer(in: ctx).makeView(in: ctx) }
  func update(_ view: NativeView, in ctx: TabCtx) { composer(in: ctx).update(view, in: ctx) }
}
nonisolated enum ComposerDraftText {
  static func hasText(_ text: String) -> Bool { !text.trimmed.isEmpty }
}
/// Full-width CLI composer band with prompt, status line, and trailing controls.
public struct CLIComposer {
  private let composer: ComposerView
  /// Binds the CLI editor to a conversation draft, actions, and focus requests.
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
  public func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    composer.makeView(in: ctx)
  }
  /// Refreshes state without remounting the text editor.
  public func update(_ view: NativeView, in ctx: NativeViewContext) {
    composer.update(view, in: ctx)
  }
}
struct CLIStatusLine {
  let state: ComposerViewState
  let actions: ComposerActions
  let warnings: [String]
  @NativeValue var showsWarnings: Bool
  func makeView(in ctx: TabCtx) -> ComposerStatus {
    ComposerStatus(.cli).tabWith { update($0, in: ctx) }
  }
  func update(_ ctl: ComposerStatus, in ctx: TabCtx) {
    ctl.apply(
      state, actions: actions, in: ctx, isEditable: state.availability.reason == nil,
      warnings: warnings
    ) {
      let (pal, compact, font) = (ctx.cliPalette, ctx.layoutWidth == .compact, ctx.cliFont())
      let (row, tray, info) = (hRow(0, alignment: .fill), state.tray, state.context)
      @MainActor func lbl(_ txt: String, _ col: SRGB) -> ContentLabel {
        contentLabel(txt, font: font, color: col.color, lines: 1)
      }
      @MainActor func append(_ view: NativeView, share: CGFloat = 0) {
        if !row.subviews.isEmpty { row.append(lbl(" · ", pal.dim)) }
        row.append(view, share: share)
      }
      if !ctx.showsModelInSessionToolbar, state.configuration != nil { append(ctl.model) }
      if let hosts = state.hosts, !hosts.isLocked {
        append(
          HostChip(hosts: hosts, actions: ctl.menus.forwarded.extras, showsName: !compact)
            .makeView(in: ctx.setting(\.isEnabled, !state.isReadOnly)))
      } else if let info, info.host != nil {
        append(
          ExecutionContextRow(
            context: info, bindings: state.isReadOnly ? nil : ctl.menus,
            labelStyle: .host(showsName: !compact)
          ).makeView(in: ctx))
      }
      if !compact, let dir = tray?.directory ?? info?.directory {
        let path = lbl(dir, pal.code)
        path.lineBreakMode = .byTruncatingHead
        path.explain(dir)
        append(path, share: 2)
      }
      if let branch = tray?.branch ?? info?.branch { append(lbl(branch, pal.link), share: 1) }
      if !ctx.showsApprovalsInSessionToolbar, state.approvalModes != nil { append(ctl.approvals) }
      if state.isRunning && ctx.composerLayoutStyle == .card {
        append(lbl("esc to interrupt", pal.dim))
      }
      var warnView: NativeView?
      if !warnings.isEmpty {
        let label = "⚠ \(warnings.count) warning\(warnings.count == 1 ? "" : "s")"
        let (text, popup) = (lbl(label, pal.heading), PullRequestPopover())
        let show = { [weak text] in
          guard let text, text.contentIsAttached, !popup.isShown else { return }
          let stack = vCol(warnings.map { ctx.text($0) }, insets: .large)
          stack.attachmentDidChange = { if !$0 { showsWarnings = false } }
          let size = cgSize(360, min(440, stack.contentSizeThatFits(width: 360).height))
          popup.present(
            NativeScrollPane(content: stack, maximumHeight: size.height), size: size, from: text,
            in: ctx)
        }
        let trigger = ctx.pressable(text, label: label, id: "composer-warnings") {
          if popup.isShown {
            popup.close()
          } else {
            showsWarnings = true
            show()
          }
        }
        trigger.attachmentDidChange = { if $0 && showsWarnings { Task { @MainActor in show() } } }
        warnView = trigger
      }
      var cleanTray = tray ?? ComposerTray()
      cleanTray.indicators.goal = nil
      let indViews: [NativeView] = [
        actions.extras.isPlanOn && state.purpose == .session
          ? lbl("plan mode", pal.heading).tabWith {
            $0.explain("The agent plans and asks before making changes")
          }.named("composer-plan-mode") : nil,
        cleanTray.indicators.isEmpty ? nil : ctl.indicators,
        cleanTray.pullRequest != nil ? ctl.requests : nil,
        cleanTray.contextFraction != nil ? ctl.usage : nil,
      ].compactMap(\.self)
      let counters: NativeView? =
        indViews.isEmpty ? nil : FlowLayout(spacing: Gap.medium, views: indViews)
      let line = NativeStack.spread(
        row, [compact ? nil : counters, warnView], spacing: Gap.medium, alignment: .fill)
      let goal = tray?.indicators.goal != nil ? ctl.goal : nil
      return vCol(Gap.extraSmall, [goal, line, compact ? counters : nil])
    }
  }
  #if os(iOS)
    static func model(_ menu: ConfigurationMenu, in ctx: TabCtx) -> NativeView {
      let cfg = menu.configuration
      let vals = ctx.setting(\.isEnabled, ctx.isEnabled && !cfg.isApplying)
      let title = joinNonNil([cfg.modelTitle, cfg.effortTitle?.lowercased()], sep: " ")
      let text = contentLabel(
        title, font: vals.cliFont(), color: vals.cliPalette.strong.color, lines: 1)
      let btn = contentMenu("Agent, model and effort, \(cfg.title)", symbol: nil, in: vals) {
        menu.menuContent
      }
      return ComposerMenuFace(text, trigger: btn.named("composer-configuration"))
    }
  #endif
  static func contextUsage(_ fraction: Double, in ctx: TabCtx) -> NativeView {
    let pct = Int((fraction * 100).rounded())
    let col = fraction > 0.85 ? ctx.cliPalette.needsYou.color : ctx.cliPalette.dim.color
    let usage = contentLabel("\(pct)% context", font: ctx.cliFont(), color: col, lines: 1)
    usage.explain("Context used: \(pct)% of the context window")
    usage.describeContent("Context used, \(pct) percent")
    return usage.named("composer-context-usage")
  }
}
