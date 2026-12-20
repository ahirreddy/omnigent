import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ComposerFooter {
  let state: ComposerViewState
  let actions: ComposerActions
  let isEditable: Bool
  let showsContextDetails: Bool
  var startCard = false

  private var tray: ComposerTrayView {
    ComposerTrayView(
      tray: state.tray ?? ComposerTray(), context: state.context, actions: actions.extras,
      showsContextDetails: showsContextDetails)
  }

  /// A host the user can still choose (a new session); a locked one is in the context line.
  private var choosableHosts: ComposerHosts? {
    guard let hosts = state.hosts, !hosts.isLocked else { return nil }
    return hosts
  }

  private var indicators: ComposerTaskIndicators { state.tray?.indicators ?? .init() }

  private var hasLeading: Bool {
    choosableHosts != nil || !indicators.isEmpty
      || ((state.tray != nil || state.context != nil) && tray.hasLeadingItems)
  }

  /// How narrow where it runs may get before the row splits in two.
  static let shortestLeadingWidth: CGFloat = 140

  func makeView(in context: NativeViewContext) -> ComposerStatus {
    let status = ComposerStatus(.footer)
    update(status, in: context)
    return status
  }

  func update(_ status: ComposerStatus, in context: NativeViewContext) {
    status.apply(
      state, actions: actions, in: context, isEditable: isEditable, details: showsContextDetails
    ) {
      let row = row(status, in: context)
      return context.composerFillsWindow
        ? NativeStack(spacing: Theme.Spacing.small, views: [contentDivider(), row]) : row
    }
  }

  private func row(_ status: ComposerStatus, in context: NativeViewContext) -> NativeView {
    if startCard { return startControls(status, in: context) }
    let actions = status.menus.forwarded
    let leading = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .center)
    if let hosts = choosableHosts {
      leading.append(
        HostChip(hosts: hosts, actions: actions.extras, showsName: false).makeView(in: context))
    }
    if tray.hasLeadingItems {
      leading.append(tray.leadingItems(status, in: context), share: 1)
    }
    if !indicators.isEmpty {
      leading.append(status.indicators)
    }
    let trailing = FlowLayout(spacing: Theme.Spacing.small)
    if actions.extras.isPlanOn, state.purpose == .session {
      trailing.addSubview(PlanModeBadge(exit: actions.extras.togglePlan).makeView(in: context))
    }
    if state.configuration != nil { trailing.addSubview(status.model) }
    if state.approvalModes != nil { trailing.addSubview(status.approvals) }
    if state.tray?.contextFraction != nil { trailing.addSubview(status.usage) }
    let footer = NativeStack(insets: .init(horizontal: Theme.Spacing.small, vertical: 0))
    if hasLeading {
      var minimum = Self.shortestLeadingWidth
      if !indicators.isEmpty {
        // Keep the indicators visible while the host and directory labels give up space.
        let fixed = status.indicators.contentSizeThatFits().width
        minimum =
          tray.hasLeadingItems || choosableHosts != nil
          ? minimum + leading.spacing + fixed : max(minimum, fixed)
      }
      footer.append(
        ContentPair(
          leading.named("composer-tray"), trailing,
          minimumLeading: minimum, spacing: Theme.Spacing.small))
    } else {
      footer.alignment = .end
      footer.append(trailing)
    }
    return footer.named("composer-footer")
  }

  private func startControls(_ status: ComposerStatus, in context: NativeViewContext) -> NativeView
  {
    let leading = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .center)
    if let hosts = choosableHosts, !showsContextDetails {
      leading.append(
        HostChip(hosts: hosts, actions: status.menus.forwarded.extras).makeView(in: context))
    } else if tray.hasLeadingItems {
      leading.append(tray.leadingItems(status, in: context))
    }
    if state.approvalModes != nil { leading.append(status.approvals) }
    leading.identify("composer-tray")
    let width = leading.contentSizeThatFits().width
    return ContentPair(
      leading, status.model, minimumLeading: width, spacing: Theme.Spacing.small
    ).named("composer-footer")
  }
}

struct PlanModeBadge {
  let exit: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let label = contentCaption("Plan mode", symbol: "doc.text", in: context, color: .primaryText)
    label.explain("The agent plans and asks before making changes")
    let badge = ContentMenuHost(label) { _ in
      guard let exit else { return [] }
      return [.action(.init(title: "Exit Plan mode", run: exit))]
    }
    #if os(macOS)
      badge.setAccessibilityElement(true)
      badge.setAccessibilityRole(.group)
    #else
      badge.isAccessibilityElement = true
    #endif
    badge.describeContent("Plan mode")
    return badge.named("composer-plan-mode")
  }
}

final class ComposerCardSurface: NativeSlot {
  let card = NativeStack(spacing: Theme.Spacing.small)
  private let background = ThemeBackdrop(.glass(), in: .init())
  private let hud = NativeSlot(frame: .zero)

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = card
    addSubview(hud)
    #if os(macOS)
      wantsLayer = true
    #else
      hud.isUserInteractionEnabled = false
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func configureSpacing(
    _ context: NativeViewContext, cli: Bool, startCard: Bool, collapsed: Bool
  ) {
    let touch = context.composerLayoutStyle == .touch
    if cli {
      card.insets = .init(
        horizontal: 0, vertical: touch ? ComposerBarMetrics.outerPadding : CLIMetrics.bandPadding)
    } else if startCard {
      card.insets = .init(
        top: Theme.Spacing.medium, leading: Theme.Spacing.medium, bottom: Theme.Spacing.small,
        trailing: Theme.Spacing.medium)
    } else if touch {
      card.insets =
        collapsed
        ? .init(
          horizontal: ComposerBarMetrics.collapsedHorizontalPadding,
          vertical: ComposerBarMetrics.collapsedVerticalPadding) : ComposerBarMetrics.openPadding
    } else {
      card.insets = .init(ComposerPillMetrics.padding)
    }
    card.spacing = collapsed || context.usesPhonePortraitComposer ? 0 : Theme.Spacing.small
  }

  func configure(
    in context: NativeViewContext, cli: Bool, startCard: Bool = false, collapsed: Bool,
    targeted: Bool,
    edit: ComposerEditing.Edit
  ) {
    let shell = edit.shell != nil && !cli
    let fills = context.composerFillsWindow
    configureSpacing(context, cli: cli, startCard: startCard, collapsed: collapsed)
    let radius: CGFloat =
      cli || fills ? 0 : (startCard ? Theme.Radius.large : Theme.Radius.composer)
    let style: ThemeBackdrop.Style =
      cli ? .card(tint: .system(context.cliPalette.composerBand.color)) : .glass()
    if fills && !cli {
      if card.backdrop != nil { card.backdrop = nil }
    } else if startCard && !cli {
      #if os(macOS)
        if let surface = card.backdrop as? NewSessionSurface {
          surface.configure(in: context, focused: edit.focused)
        } else {
          card.backdrop = NewSessionSurface(.prompt, in: context, focused: edit.focused)
        }
      #else
        background.configure(.card(), in: context, radius: radius)
        card.backdrop = background
      #endif
    } else {
      background.configure(style, in: context, radius: radius)
      if card.backdrop !== background { card.backdrop = background }
    }
    #if os(macOS)
      guard let layer else { return }
    #endif
    layer.cornerRadius = radius
    layer.cornerCurve = .continuous
    let stroke: ThemeColor = shell ? .accent : (targeted ? Theme.focus : .border)
    layer.borderColor = stroke.resolve(in: context).cgColor
    let fallback = context.flattensGlass || context.accessibilityReduceTransparency
    layer.borderWidth =
      shell || targeted ? 1.5 : (!startCard && !fills && !cli && edit.focused ? 1 : 0)
    layer.shadowColor = NativeColor.black.cgColor
    layer.shadowRadius = 10
    layer.shadowOffset = .init(width: 0, height: 3)
    if startCard && !cli {
      layer.shadowColor =
        (context.isDark ? NativeColor.black : ThemeColor.accent.resolve(in: context)).cgColor
      layer.shadowRadius = context.isDark ? 8 : 18
      layer.shadowOpacity =
        context.isDark ? (edit.focused ? 0.42 : 0.34) : (edit.focused ? 0.16 : 0.12)
    } else {
      layer.shadowOpacity = fallback && !fills && !cli ? (context.isDark ? 0.3 : 0.08) : 0
    }
    hud.content = edit.mode.map { ApprovalModeHUD(option: $0).makeView(in: context) }
  }

  override func arrange(in rect: CGRect) {
    card.place(in: rect)
    guard hud.content != nil else { return }
    let size = hud.contentSizeThatFits(width: rect.width)
    hud.place(
      in: CGRect(
        x: rect.midX - size.width / 2, y: rect.minY - Theme.Spacing.extraLarge,
        width: size.width, height: size.height))
  }
}
