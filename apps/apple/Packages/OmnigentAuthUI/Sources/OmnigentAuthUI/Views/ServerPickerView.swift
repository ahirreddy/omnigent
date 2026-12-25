import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Server connect screen with URL validation, managed servers, and probed recents.
public struct ServerPickerView: AuthContent {
  private let directory: ServerDirectory
  private let prefill: String
  private let banner: AuthBanner?
  private let validator: ServerURLValidator
  private let actions: AuthActions
  private let back: (@MainActor () -> Void)?
  private let join: (@MainActor (String) -> Void)?
  private let startLocal: (@MainActor () -> Void)?
  private final class PickerState {
    var prefillDraft = SyncedFieldDraft()
    var revealed = false
    var statuses: [String: ServerReachability] = [:]
    var probes: [String: Task<Void, Never>] = [:]
    var isAttached = false
    deinit { for probe in probes.values { probe.cancel() } }
    func cancelProbes() {
      for probe in probes.values { probe.cancel() }
      probes.removeAll()
    }
    func probe(
      _ recent: [String], check: @escaping @MainActor (String) async -> ServerReachability,
      update: @escaping @MainActor (String, ServerReachability) -> Void
    ) {
      let urls = Set(recent)
      for url in Set(probes.keys).subtracting(urls) { probes.removeValue(forKey: url)?.cancel() }
      statuses = statuses.filter { urls.contains($0.key) }
      guard isAttached else { return }
      for url in recent where statuses[url] == nil && probes[url] == nil {
        probes[url] = Task { @MainActor [weak self] in
          let status = await check(url)
          guard let self, !Task.isCancelled else { return }
          (probes[url], statuses[url]) = (nil, status)
          update(url, status)
        }
      }
    }
  }
  /// Creates the server picker screen.
  public init(
    directory: ServerDirectory, prefill: String, banner: AuthBanner?,
    validator: ServerURLValidator, actions: AuthActions, localSetup: LocalSetupState? = nil,
    back: (@MainActor () -> Void)? = nil, join: (@MainActor (String) -> Void)? = nil,
    startLocal: (@MainActor () -> Void)? = nil
  ) {
    (self.directory, self.prefill, self.banner, self.validator) = (
      directory, prefill, banner, validator
    )
    (self.actions, self.back, self.join, self.startLocal) = (actions, back, join, startLocal)
  }
  /// Displays the server directory alongside its editable URL.
  public func render(in view: AuthView) {
    view.heading(
      String(localized: "Join your team"), icon: "server.rack",
      subtitle: String(
        localized: "Pick a server, or enter the URL of your team’s Omnigent server."))
    view.banner(banner, retry: actions.retry)
    let state = view.state(PickerState())
    let field = urlEditor(in: view, state: state)
    let joinServer = join ?? actions.connect
    let connect: @MainActor () -> Void = { [weak view, weak field] in
      guard let field, field.isEnabled, !field.hasMarkedText else { return }
      state.revealed = true
      view?.refresh()
      if case .valid(let normalized) = validator.check(field.value) { joinServer(normalized) }
    }
    (field.submitted, field.escaped) = (connect, back)
    #if os(iOS)
      PairedMacsSection().render(in: view)
    #endif
    let choose: (String) -> Void = { [weak field] url in
      guard field?.isEnabled == true else { return }
      if let startLocal, LocalInstall.isLocalInstall(url), state.statuses[url] == .unreachable {
        startLocal()
      } else {
        (state.prefillDraft.pending, state.revealed) = (nil, false)
        field?.replace(url)
        connect()
      }
    }
    if !directory.managed.isEmpty {
      view.row("managed") {
        ServerPickerSection(title: String(localized: "Provided by your organization"))
      }.update(
        directory.managed.map { ($0.url, ServerPickerOption(managed: $0)) },
        footer: directory.serversAreForced, choose: choose, forget: nil, host: view)
    }
    var recentSection: ServerPickerSection?
    if !directory.recentServers.isEmpty {
      let section = view.row("recents") {
        ServerPickerSection(title: String(localized: "Recent servers"))
      }
      section.update(
        directory.recentServers.enumerated().map {
          ($1, ServerPickerOption(url: $1, reachability: state.statuses[$1], isLastUsed: $0 == 0))
        }, footer: false, choose: choose, forget: actions.forgetServer, host: view)
      recentSection = section
    }
    let startProbes: () -> Void = { [weak view, weak recentSection] in
      let recents = directory.recentServers
      state.probe(recents, check: actions.checkServer) { url, status in
        guard let view else { return }
        recentSection?.row(for: url)?.show(
          ServerPickerOption(url: url, reachability: status, isLastUsed: recents.first == url),
          enabled: view.context.isEnabled, rtl: view.context.rtl, host: view)
      }
    }
    state.isAttached = field.isAttachedToWindow
    let existingAttachment = field.attachmentDidChange
    field.attachmentDidChange = { attached in
      existingAttachment?(attached)
      state.isAttached = attached
      if attached { startProbes() } else { state.cancelProbes() }
    }
    startProbes()
    var actionButtons: [AuthButton] = back.map { [.back($0)] } ?? []
    #if os(iOS)
      actionButtons.append(
        AuthButton(String(localized: "Scan Pairing Code"), id: "auth.scan-pairing-code") {
          [weak view] in if let view { presentScanner(in: view) }
        })
    #endif
    actionButtons.append(
      AuthButton(
        String(localized: "Connect"), role: .primary,
        enabled: validator.check(field.value).canConnect, id: "auth.connect", action: connect))
    view.buttons(actionButtons)
  }
  private func urlEditor(in view: AuthView, state: PickerState) -> NativeTextField {
    let field = view.textField(
      "auth.server-url", title: String(localized: "Server URL"), content: .URL,
      prompt: "https://omnigent.example.com", initial: true)
    if state.prefillDraft.sync(prefill, in: field) { state.revealed = false }
    let onEdit: (Bool) -> Void = { [weak field, weak view] revealed in
      if let field { state.prefillDraft.flush(into: field) }
      state.revealed = revealed
      view?.refresh()
    }
    (field.changed, field.ended) = ({ _ in onEdit(false) }, { onEdit(true) })
    if let message = validator.hint(for: field.value, revealed: state.revealed) {
      view.row("url-hint", gap: AuthMetrics.fieldSpacing, minHeight: 14) {
        ServerURLHintRow(frame: .zero)
      }.show(message.text, isError: message.isError, host: view)
    }
    return field
  }
  #if os(iOS)
    private func presentScanner(in view: AuthView) {
      guard let owner = view.containingController, owner.presentedViewController == nil else {
        return
      }
      view.endEditing(true)
      let sheet = UIViewController()
      sheet.view.backgroundColor = .systemBackground
      var options = view.options
      options.dismiss = { [weak sheet] in sheet?.dismiss(animated: true) }
      let scanner = PairingScannerSheet(validator: validator, connect: actions.connect).makeView(
        options: options)
      scanner.translatesAutoresizingMaskIntoConstraints = false
      sheet.view.addSubview(scanner)
      let guide = sheet.view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        scanner.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
        scanner.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        scanner.topAnchor.constraint(equalTo: guide.topAnchor),
        scanner.bottomAnchor.constraint(equalTo: sheet.view.keyboardLayoutGuide.topAnchor),
      ])
      owner.present(sheet, animated: true)
    }
  #endif
}

private final class ServerURLHintRow: NativeSlot {
  private let icon = NativeIcon(pointSize: 12)
  private let label = NativeLabel("", secondary: true)
  override init(frame: CGRect) {
    super.init(frame: frame)
    let stack = NativeStack(.horizontal, spacing: 4, alignment: .start)
    stack.append(icon, fixed: 14)
    stack.append(label, share: 1)
    content = stack
  }
  func show(_ text: String, isError: Bool, host: AuthView) {
    let color: NativeColor = isError ? .systemRed : .secondaryLabel
    applyDirection(host.context.rtl)
    icon.show(
      symbol: isError ? "exclamationmark.circle.fill" : "arrow.right.circle", pointSize: 12,
      tintColor: color)
    (label.font, label.textColor, label.value) = (host.authFont(.caption1), color, text)
    label.align(rtl: host.context.rtl)
    label.identifyField(isError ? "auth.url-error" : "auth.url-hint")
    invalidateMeasurement()
  }
}

private struct ServerPickerOption: Equatable {
  let title: String
  let subtitle: String?
  let systemImage: String
  let isManaged: Bool
  let badge: String?
  let subtitleIsError: Bool
  var identifier: String { isManaged ? "auth.managed-server" : "auth.recent-server" }
  var accessibilityLabel: String {
    [title, badge, subtitle, isManaged ? "managed by your organization" : nil]
      .compactMap(\.self).joined(separator: ", ")
  }
  init(managed server: ManagedServerEntry) {
    title = ServerText.escaped(server.displayName, limit: 80)
    subtitle = server.authority == server.displayName ? nil : server.authority
    (systemImage, isManaged, badge, subtitleIsError) = ("building.2", true, nil, false)
  }
  init(url: String, reachability: ServerReachability?, isLastUsed: Bool) {
    let status = RecentStatus(url: url, reachability: reachability, isLastUsed: isLastUsed)
    (title, subtitle, systemImage) = (status.title, status.subtitle, status.systemImage)
    (isManaged, badge, subtitleIsError) = (false, status.badge, status.isError)
  }
}

/// Titled card listing retained server rows, keeping focus across status updates and reorders.
private final class ServerPickerSection: NativeSlot {
  private let heading = NativeLabel("", secondary: true, lines: 1)
  private let list = NativeStack(.vertical)
  private let footer = NativeLabel(
    String(localized: "Your organization manages this list."), secondary: true)
  private var byURL: [String: ServerPickerRow] = [:]
  init(title: String) {
    super.init(frame: .zero)
    (heading.value, heading.isHeading, footer.isHidden) = (title.localizedUppercase, true, true)
    content = NativeStack(
      .vertical, spacing: 6, views: [heading, NativeCardView(content: list), footer])
  }
  func row(for url: String) -> ServerPickerRow? { byURL[url] }
  func update(
    _ entries: [(String, ServerPickerOption)], footer showsFooter: Bool,
    choose: @escaping (String) -> Void, forget: ((String) -> Void)?, host: AuthView
  ) {
    let context = host.context
    (heading.font, footer.font) = (
      host.authFont(.caption1, weight: .semibold), host.authFont(.caption1)
    )
    heading.align(rtl: context.rtl)
    footer.align(rtl: context.rtl)
    var previous = byURL
    byURL.removeAll(keepingCapacity: true)
    let rows: [ServerPickerRow] = entries.map { url, option in
      let row = previous.removeValue(forKey: url) ?? ServerPickerRow(frame: .zero)
      (row.choose, row.forget) = ({ choose(url) }, forget.map { handler in { handler(url) } })
      row.show(option, enabled: context.isEnabled, rtl: context.rtl, host: host)
      byURL[url] = row
      return row
    }
    list.setViews(rows)
    applyDirection(context.rtl)
    isHidden = rows.isEmpty
    content?.isHidden = rows.isEmpty
    footer.isHidden = !showsFooter
    invalidateMeasurement()
  }
}

/// Cross-platform server row with hover-reveal forget on macOS and context menu on both platforms.
private final class ServerPickerRow: NativeCardView {
  var choose: (() -> Void)?
  var forget: (() -> Void)?
  private let primary = NativeButton("", role: .link, iconOnly: true)
  private let icon = NativeIcon(pointSize: 16)
  private let titleLabel = NativeLabel("", lines: 1)
  private let badgeLabel = NativeLabel("", lines: 1)
  private let badgePill: NativeCardView
  private let subtitleLabel = NativeLabel("", secondary: true, lines: 1)
  private let secondRow = NativeStack(.horizontal, spacing: 6, alignment: .center)
  private let textColumn: NativeStack
  private let managedLabel = NativeLabel(String(localized: "Managed"), lines: 1)
  private let managedPill: NativeCardView
  private let forgetButton = NativeButton(
    "", symbol: "xmark.circle.fill", role: .link, id: "auth.forget-server", iconOnly: true)
  private var hoverTracker: NativeHoverTracker?
  private var hovered = false
  private var option: ServerPickerOption?
  private var rtl = false
  init(frame: CGRect) {
    badgePill = Self.pill(badgeLabel, radius: 4, horizontal: 5, vertical: 1)
    managedPill = Self.pill(managedLabel, radius: 7, horizontal: 6, vertical: 2)
    secondRow.append(badgePill)
    secondRow.append(subtitleLabel, share: 1)
    textColumn = NativeStack(.vertical, spacing: 2, views: [titleLabel, secondRow])
    super.init(cornerRadius: 0, borderWidth: 0)
    (fillColor, borderColor) = (.clear, .clear)
    (titleLabel.lineBreakMode, subtitleLabel.lineBreakMode) = (
      .byTruncatingTail, .byTruncatingMiddle
    )
    managedLabel.align(.center)
    #if os(macOS)
      forgetButton.contentTintColor = .tertiaryLabel
    #else
      forgetButton.tintColor = .tertiaryLabel
      forgetButton.configuration?.baseForegroundColor = .tertiaryLabel
    #endif
    forgetButton.isHidden = AuthMetrics.hoversToRevealActions
    forgetButton.onPress = { [weak self] in self?.performForget() }
    forgetButton.setHelp(String(localized: "Forget this server"))
    primary.onPress = { [weak self] in if self?.primary.isEnabled == true { self?.choose?() } }
    for decorative in [
      icon, textColumn, secondRow, titleLabel, badgePill, badgeLabel, subtitleLabel, managedPill,
      managedLabel,
    ] as [NativeView] { decorative.hideFromAccessibility() }
    // Primary sits above decorative labels so clicks hit it directly; forgetButton sits on top.
    addSubviews([icon, textColumn, managedPill, primary, forgetButton])
    if AuthMetrics.hoversToRevealActions {
      hoverTracker = onHover { [weak self] inside in
        guard let self else { return }
        hovered = inside
        syncForgetVisibility()
        fillColor = inside ? NativeColor.primaryLabel.withAlphaComponent(0.05) : .clear
      }
    }
  }
  private static func pill(
    _ label: NativeLabel, radius: CGFloat, horizontal: CGFloat, vertical: CGFloat
  ) -> NativeCardView {
    let pill = NativeCardView(
      cornerRadius: radius, borderWidth: 0,
      insets: ContentInsets(horizontal: horizontal, vertical: vertical), content: label)
    pill.fillColor = .quaternaryFill
    return pill
  }
  private func performForget() { if primary.isEnabled { forget?() } }
  func show(_ value: ServerPickerOption, enabled: Bool, rtl: Bool, host: AuthView) {
    self.rtl = rtl
    applyDirection(rtl)
    (primary.isEnabled, forgetButton.isEnabled) = (enabled, enabled)
    let needsUpdate = option != value
    option = value
    (titleLabel.font, subtitleLabel.font) = (host.authFont(.body), host.authFont(.caption1))
    badgeLabel.font = host.authFont(.caption2, weight: .medium)
    managedLabel.font = host.authFont(.caption2, weight: .semibold)
    titleLabel.align(rtl: rtl)
    subtitleLabel.align(rtl: rtl)
    if needsUpdate {
      icon.show(symbol: value.systemImage, pointSize: 16)
      (titleLabel.value, badgeLabel.value, badgePill.isHidden) = (
        value.title, value.badge ?? "", value.badge == nil
      )
      (subtitleLabel.value, subtitleLabel.isHidden) = (value.subtitle ?? "", value.subtitle == nil)
      secondRow.isHidden = badgePill.isHidden && subtitleLabel.isHidden
      subtitleLabel.textColor = value.subtitleIsError ? .systemRed : .secondaryLabel
      managedPill.isHidden = !value.isManaged
      primary.configureAccessibility(
        id: value.identifier, label: value.accessibilityLabel,
        help: String(localized: "Connects to this server"))
      forgetButton.identify("auth.forget-server", label: "Forget \(value.title)")
      let forgetName = value.isManaged ? nil : String(localized: "Forget Server")
      let forgetAction: @MainActor () -> Bool = { [weak self] in
        guard let self, primary.isEnabled, let forget else { return false }
        forget()
        return true
      }
      #if os(macOS)
        let customActions: [NSAccessibilityCustomAction] =
          forgetName.map { [NSAccessibilityCustomAction(name: $0, handler: forgetAction)] } ?? []
        primary.setAccessibilityCustomActions(customActions)
        primary.cell?.setAccessibilityCustomActions(customActions)
      #else
        primary.accessibilityCustomActions = forgetName.map { title in
          [UIAccessibilityCustomAction(name: title) { _ in forgetAction() }]
        }
      #endif
    }
    let menu: [NativeMenuItem] =
      !value.isManaged && forget != nil && enabled
      ? [
        .init(title: String(localized: "Forget Server"), symbol: "trash", isDestructive: true) {
          [weak self] in self?.performForget()
        }
      ] : []
    #if os(macOS)
      primary.menu = menu.isEmpty ? nil : NativeMenu.makeNSMenu(menu)
    #else
      primary.attachContextMenu { menu }
    #endif
    syncForgetVisibility()
    icon.setOpacity(enabled ? 1 : 0.5)
    invalidateMeasurement()
  }
  private func syncForgetVisibility() {
    let canForget = option?.isManaged == false && forget != nil
    forgetButton.isHidden = !canForget || (AuthMetrics.hoversToRevealActions && !hovered)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let twoLine = option?.subtitle != nil || option?.badge != nil
    return CGSize(
      width: limit.width ?? AuthMetrics.cardWidth,
      height: twoLine ? AuthMetrics.twoLineRowHeight : AuthMetrics.oneLineRowHeight)
  }
  override func arrange(in rect: CGRect) {
    let hover = AuthMetrics.hoversToRevealActions
    let trailing: CGFloat = hover ? 20 : (forgetButton.isHidden ? 0 : 44)
    primary.placeLeading(
      in: rect, inset: 0, width: max(0, rect.width - (hover ? 0 : trailing)),
      height: rect.height, top: 0, rtl: rtl)
    icon.placeLeading(in: rect, inset: 12, width: 18, height: 18, rtl: rtl)
    let managed = managedPill.isHidden ? .zero : managedPill.contentSizeThatFits()
    let textWidth = max(0, rect.width - 62 - max(managed.width, trailing))
    let textHeight = textColumn.contentSizeThatFits(width: textWidth).height
    let centered = floor((rect.height - textHeight) / 2)
    textColumn.placeLeading(
      in: rect, inset: 42, width: textWidth, height: textHeight,
      top: secondRow.isHidden ? centered : max(2, centered), rtl: rtl)
    if !managedPill.isHidden {
      managedPill.placeTrailing(
        in: rect, inset: 12, width: managed.width, height: managed.height, rtl: rtl)
    }
    if hover || !forgetButton.isHidden {
      forgetButton.placeTrailing(
        in: rect, inset: hover ? 12 : 0, width: hover ? 18 : trailing,
        height: hover ? 18 : rect.height, top: hover ? nil : 0, rtl: rtl)
    }
  }
}
