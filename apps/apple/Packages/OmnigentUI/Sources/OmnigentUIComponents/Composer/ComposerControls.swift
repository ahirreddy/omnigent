import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct AddMenu {
  let canAttach: Bool
  let extras: ComposerExtraActions
  let chooseFiles: () -> Void
  let choosePhotos: () -> Void
  let paste: ([NSItemProvider]) -> Void
  var queue: (() -> Void)?
  var queueEnabled = false
  static func makeView(in context: NativeViewContext, source: @escaping () -> Self?)
    -> NativeView
  {
    let trigger = contentMenu("Add", symbol: "plus", in: context) {
      source()?.entries(in: context) ?? []
    }
    trigger.explain("Add files, images and more")
    return trigger.named("composer-add")
  }

  private func entries(in context: NativeViewContext) -> [TabMenuEntry] {
    var entries: [TabMenuEntry] = []
    if let queue {
      entries.append(
        .action(
          .init(
            title: "Queue after this turn", symbol: "text.append",
            enabled: queueEnabled, run: { queue() })))
      entries.append(.divider)
    }
    entries.append(
      .action(
        .init(
          title: "Files and images…", symbol: "paperclip",
          enabled: canAttach, run: { chooseFiles() })))
    entries.append(
      .action(
        .init(
          title: "Photos…", symbol: "photo.on.rectangle",
          enabled: canAttach, run: { choosePhotos() })))
    entries.append(
      .action(
        .init(title: "Paste", symbol: "doc.on.clipboard", enabled: canAttach) {
          #if os(macOS)
            _ = PasteboardImages.handlePaste(
              from: .general, paste: paste, pasteText: { _ in false })
          #else
            paste(UIPasteboard.general.itemProviders)
          #endif
        }))
    let session = sessionEntries(in: context)
    if !session.isEmpty { entries.append(.divider) }
    return entries + session
  }

  private func sessionEntries(in context: NativeViewContext) -> [TabMenuEntry] {
    var session: [TabMenuEntry] = []
    if let newSideChat = extras.newSideChat {
      session.append(
        .action(
          .init(
            title: "Start a new side chat", symbol: "bubble.left.and.bubble.right",
            run: newSideChat)))
    }
    if let setGoal = extras.setGoal {
      session.append(.action(.init(title: "Goal", symbol: "target", run: setGoal)))
    }
    if let togglePlan = extras.togglePlan {
      session.append(
        .action(
          .init(
            title: "Plan", symbol: extras.isPlanOn ? "checkmark" : "checklist",
            run: togglePlan)))
    }
    if let source = extras.runWorkflow {
      session.append(
        .action(
          .init(
            title: "Run a workflow…", symbol: "flowchart",
            identifier: "composer-run-workflow"
          ) {
            context.presentSheet(
              "Run a workflow", size: .init(width: 560, height: 520), showsDone: false
            ) { sheet in
              RunWorkflowSheet(source: source, close: sheet.dismiss).makeView(in: sheet)
            }
          }))
    }
    return session
  }
}

struct HostChip {
  let hosts: ComposerHosts
  let actions: ComposerExtraActions
  var showsName = true

  func makeView(in context: NativeViewContext) -> NativeView {
    let selected = hosts.selected
    let online = selected?.isOnline == true
    let description = "Host, \(selected?.name ?? "none"), \(online ? "online" : "offline")"
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    line.append(contentIcon(selected?.kind == .cloud ? "cloud" : "laptopcomputer", size: 14))
    if showsName, !hosts.isLocked, let name = selected?.name {
      let label = contentLabel(name, font: context.font(.callout), color: .secondaryText, lines: 1)
      line.append(
        label, fixed: min(Theme.Control.serverNameWidth, label.contentSizeThatFits().width))
    }
    line.append(
      contentIcon(
        online ? "circle.fill" : "circle", size: 6,
        color: online ? Theme.success.resolve(in: context) : .secondaryText))
    let trigger = contentMenu(description, symbol: nil, in: context) { entries(in: context) }
    trigger.isEnabled = context.isEnabled && !hosts.isLocked && actions.selectHost != nil
    trigger.explain(
      description + (hosts.isLocked ? ". The host can't change once the session starts" : ""))
    return ComposerMenuFace(line, trigger: trigger.named("composer-host"))
  }

  private func entries(in context: NativeViewContext) -> [TabMenuEntry] {
    func buttons(_ list: [ComposerHost]) -> [TabMenuEntry] {
      list.map { host in
        .action(
          .init(title: host.name, symbol: host.id == hosts.selectedID ? "checkmark" : nil) {
            actions.selectHost?(host)
          })
      }
    }
    let cloud = buttons(hosts.hosts.filter { $0.kind == .cloud && $0.isOnline })
    let machines = buttons(hosts.hosts.filter { $0.kind == .machine && $0.isOnline })
    let offline = buttons(hosts.hosts.filter { !$0.isOnline })
    var result = cloud
    if !cloud.isEmpty && !machines.isEmpty { result.append(.divider) }
    result += machines
    if !offline.isEmpty { result.append(.submenu("Offline hosts (\(offline.count))", offline)) }
    if let connect = actions.connectHost {
      let manage = context.remoteHostProviderSource != nil
      if !result.isEmpty { result.append(.divider) }
      result.append(
        .action(
          .init(
            title: manage ? "Manage Hosts…" : "Connect new host…",
            symbol: manage ? "server.rack" : "plus", run: connect)))
    }
    return result
  }
}

struct ComposerTrayView {
  let tray: ComposerTray
  let context: ExecutionContext?
  let actions: ComposerExtraActions
  var showsContextDetails = false

  /// Whether anything shows before the context gauge.
  var hasLeadingItems: Bool {
    context != nil || tray.directory != nil || tray.branch != nil || tray.pullRequest != nil
  }

  func makeView(in values: NativeViewContext) -> ComposerStatus {
    let status = ComposerStatus(.tray)
    update(status, in: values)
    return status
  }

  func update(_ status: ComposerStatus, in values: NativeViewContext) {
    status.apply(
      ComposerViewState(tray: tray, context: context), actions: .init(send: {}, extras: actions),
      in: values, isEditable: values.isEnabled, details: showsContextDetails
    ) {
      row(status, in: values)
    }
  }

  private func row(_ status: ComposerStatus, in values: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .center)
    if hasLeadingItems {
      row.append(chip(leadingItems(status, in: values), in: values), share: 1)
    } else {
      row.appendSpace()
    }
    if !tray.indicators.isEmpty {
      row.append(chip(status.indicators, in: values))
    }
    if tray.contextFraction != nil {
      row.append(chip(status.usage, in: values))
    }
    return row.named("composer-tray")
  }

  private func chip(_ content: NativeView, in values: NativeViewContext) -> NativeView {
    let chip = NativeStack(
      .horizontal,
      insets: .init(
        horizontal: Theme.Spacing.small,
        vertical: Theme.Spacing.extraSmall), alignment: .center, views: [content])
    chip.backdrop = ThemeBackdrop(.glass(), in: values, radius: 16)
    return chip
  }

  func leadingItems(_ status: ComposerStatus, in values: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .center)
    if let context {
      row.append(
        ExecutionContextRow(
          context: context, bindings: status.menus,
          isPresented: showsContextDetails
        ).makeView(in: values), share: 1)
    }
    if let directory = tray.directory, context == nil {
      let name = URL(filePath: directory).lastPathComponent
      let label = contentCaption(name, symbol: "folder", in: values)
      label.explain(directory)
      label.describeContent("Folder, \(name)")
      row.append(label.named("composer-directory"), share: 1)
    }
    if let branch = tray.branch, context?.branch == nil {
      let label = contentCaption(branch, symbol: "arrow.triangle.branch", in: values)
      label.explain("Branch: \(branch)")
      label.describeContent("Branch, \(branch)")
      row.append(label, share: 1)
    }
    if tray.pullRequest != nil { row.append(status.requests) }
    return row
  }

  static func contextUsage(
    _ fraction: Double, tokens: ContextTokens?, showsPercent: Bool,
    in values: NativeViewContext
  ) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    row.append(ProgressRing(fraction: fraction, size: 13, warnsNearFull: true).makeView(in: values))
    let percent = Int((fraction * 100).rounded())
    if showsPercent {
      row.append(
        contentLabel(
          "\(percent)% context", font: values.font(.caption1),
          color: fraction > 0.85 ? Theme.warning.resolve(in: values) : .secondaryText, lines: 1))
    }
    #if os(macOS)
      row.setAccessibilityElement(true)
      row.setAccessibilityRole(.progressIndicator)
      row.setAccessibilityValue(percent)
      row.setAccessibilityMinValue(0)
      row.setAccessibilityMaxValue(100)
    #else
      row.isAccessibilityElement = true
    #endif
    row.explain(Self.contextHelp(fraction, tokens: tokens))
    row.describeContent("Context used, \(percent) percent")
    return row.named("composer-context-usage")
  }
}

extension ComposerTrayView {
  /// "38% context used · 76K / 200K tokens", as the web's context ring tooltip.
  static func contextHelp(_ fraction: Double, tokens: ContextTokens?) -> String {
    let percent = "\(Int((fraction * 100).rounded()))% context used"
    guard let tokens else { return percent }
    let compact = IntegerFormatStyle<Int>.number.notation(.compactName)
      .precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))
    return "\(percent) \u{00B7} \(tokens.used.formatted(compact)) / "
      + "\(tokens.window.formatted(compact)) tokens"
  }
}
