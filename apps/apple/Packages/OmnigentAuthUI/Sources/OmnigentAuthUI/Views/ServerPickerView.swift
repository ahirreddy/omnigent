import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The connect screen: a server URL field with validation, the organization's servers (marked as
/// managed), and recent servers with whether each answers.
///
/// Return in the field, or the default Connect button, connects. Picking a server connects to it;
/// picking this Mac's stopped local install starts it. Recent servers can be forgotten from their
/// context menu or the trailing button.
public struct ServerPickerView: AuthContent {
  private static let heading = String(localized: "Join your team")
  private static let subtitle = String(
    localized: "Pick a server, or enter the URL of your team’s Omnigent server.")

  private let directory: ServerDirectory
  private let prefill: String
  private let banner: AuthBanner?
  private let validator: ServerURLValidator
  private let actions: AuthActions
  private let localSetup: LocalSetupState?
  private let back: (@MainActor () -> Void)?
  private let join: (@MainActor (String) -> Void)?
  private let startLocal: (@MainActor () -> Void)?

  /// Creates the picker.
  /// - Parameters:
  ///   - directory: The servers to offer.
  ///   - prefill: The URL to start with (kept on cancel and failure).
  ///   - banner: A notice or the last connection failure.
  ///   - validator: Checks the typed URL with the core's normalizer.
  ///   - actions: The store's actions.
  ///   - localSetup: This Mac's local setup, when it has one.
  ///   - back: Back to the landing, when the flow has one.
  ///   - join: Joins a server; by default ``AuthActions/connect``.
  ///   - startLocal: Starts this Mac's local install, when it can.
  public init(
    directory: ServerDirectory, prefill: String, banner: AuthBanner?,
    validator: ServerURLValidator, actions: AuthActions, localSetup: LocalSetupState? = nil,
    back: (@MainActor () -> Void)? = nil, join: (@MainActor (String) -> Void)? = nil,
    startLocal: (@MainActor () -> Void)? = nil
  ) {
    self.directory = directory
    self.prefill = prefill
    self.banner = banner
    self.validator = validator
    self.actions = actions
    self.localSetup = localSetup
    self.back = back
    self.join = join
    self.startLocal = startLocal
  }

  /// Displays the server directory alongside its editable URL.
  public func render(in view: AuthView) {
    view.heading(Self.heading, icon: "server.rack", subtitle: Self.subtitle)
    if let banner { AuthBannerView(banner, retry: actions.retry).render(in: view) }
    ServerPickerContent(
      directory: directory, prefill: prefill, validator: validator, actions: actions,
      back: back, join: joinServer, startLocalIfNeeded: startLocalIfNeeded
    ).render(in: view)
  }

  private func startLocalIfNeeded(_ url: String, _ status: ServerReachability?) -> Bool {
    guard let startLocal, LocalInstall.isLocalInstall(url), status == .unreachable else {
      return false
    }
    startLocal()
    return true
  }

  private func joinServer(_ normalized: String) {
    if let join {
      join(normalized)
    } else {
      actions.connect(normalized)
    }
  }
}

/// Unified server URL input, directory sections, reachability probes, and connect/scanner controls.
private struct ServerPickerContent {
  let directory: ServerDirectory
  let prefill: String
  let validator: ServerURLValidator
  let actions: AuthActions
  let back: (@MainActor () -> Void)?
  let join: @MainActor (String) -> Void
  let startLocalIfNeeded: @MainActor (String, ServerReachability?) -> Bool

  private final class PickerState {
    var prefill: String?
    var pendingPrefill: String?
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
          self.probes[url] = nil
          self.statuses[url] = status
          update(url, status)
        }
      }
    }
  }

  func render(in view: AuthView) {
    let state = view.state(PickerState())
    let field = urlEditor(in: view, state: state)
    let connect: @MainActor () -> Void = { [weak view, weak field] in
      guard let field, field.isEnabled, !field.hasMarkedText else { return }
      state.revealed = true
      view?.refresh()
      if case .valid(let normalized) = validator.check(field.value) { join(normalized) }
    }
    field.submitted = connect
    field.escaped = back

    #if os(iOS)
      PairedMacsSection().render(in: view)
    #endif

    let choose: (String) -> Void = { [weak field] url in
      guard field?.isEnabled == true else { return }
      if !startLocalIfNeeded(url, state.statuses[url]) {
        state.pendingPrefill = nil
        state.revealed = false
        field?.replace(url)
        connect()
      }
    }

    if !directory.managed.isEmpty {
      let section = view.row(
        "managed",
        make: { ServerPickerSection(title: String(localized: "Provided by your organization")) },
        height: { $0.contentSizeThatFits(width: $1).height })
      section.update(
        directory.managed.map { ($0.url, ServerPickerOption(managed: $0)) },
        footer: directory.serversAreForced, choose: choose, forget: nil, host: view)
    }

    var recentSection: ServerPickerSection?
    if !directory.recentServers.isEmpty {
      let section = view.row(
        "recents",
        make: { ServerPickerSection(title: String(localized: "Recent servers")) },
        height: { $0.contentSizeThatFits(width: $1).height })
      let entries = directory.recentServers.enumerated().map { index, url in
        (url, ServerPickerOption(url: url, reachability: state.statuses[url], isLastUsed: index == 0))
      }
      section.update(
        entries, footer: false, choose: choose, forget: actions.forgetServer, host: view)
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
    #if os(macOS)
      state.isAttached = unsafe field.window != nil
    #else
      state.isAttached = field.window != nil
    #endif
    let existingAttachment = field.attachmentDidChange
    field.attachmentDidChange = { attached in
      existingAttachment?(attached)
      state.isAttached = attached
      if attached { startProbes() } else { state.cancelProbes() }
    }
    startProbes()

    var actionButtons: [AuthButton] = []
    if let back {
      actionButtons.append(
        AuthButton(
          title: String(localized: "Back"), kind: .cancel, identifier: "auth.back", action: back))
    }
    #if os(iOS)
      let scan: @MainActor () -> Void = { [weak view] in
        if let view { presentScanner(in: view) }
      }
      actionButtons.append(
        AuthButton(
          title: String(localized: "Scan Pairing Code"), identifier: "auth.scan-pairing-code",
          action: scan))
    #endif
    actionButtons.append(
      AuthButton(
        title: String(localized: "Connect"), kind: .primary,
        enabled: validator.check(field.value).canConnect, identifier: "auth.connect",
        action: connect))
    view.buttons(actionButtons)
  }

  private func urlEditor(in view: AuthView, state: PickerState) -> NativeTextField {
    let field = view.textField(
      "auth.server-url", title: String(localized: "Server URL"), content: .URL,
      prompt: "https://omnigent.example.com", initial: true)
    if state.prefill != prefill {
      state.prefill = prefill
      if field.hasMarkedText {
        state.pendingPrefill = prefill
      } else {
        state.pendingPrefill = nil
        state.revealed = false
        field.replace(prefill)
      }
    }
    let applyPending: () -> Void = { [weak field] in
      guard let field, let pending = state.pendingPrefill, !field.hasMarkedText else { return }
      state.pendingPrefill = nil
      state.revealed = false
      field.replace(pending)
    }
    field.changed = { [weak view] _ in
      applyPending()
      state.revealed = false
      view?.refresh()
    }
    field.ended = { [weak view] in
      applyPending()
      state.revealed = true
      view?.refresh()
    }
    if let message = validator.hint(for: field.value, revealed: state.revealed) {
      let row = view.row(
        "url-hint", gap: AuthMetrics.fieldSpacing, make: { ServerURLHintRow(frame: .zero) },
        height: { $0.contentSizeThatFits(width: $1).height })
      row.show(message.text, isError: message.isError, host: view)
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

private final class ServerURLHintRow: NativeLayoutView {
  private let stack = NativeStack(.horizontal, spacing: 4, alignment: .start)
  private let icon = NativeIcon(pointSize: 12)
  private let label = NativeLabel("", secondary: true)

  override init(frame: CGRect) {
    super.init(frame: frame)
    stack.append(icon, fixed: 14)
    stack.append(label, share: 1)
    addSubview(stack)
  }

  func show(_ text: String, isError: Bool, host: AuthView) {
    let rtl = host.context.rtl
    applyDirection(rtl)
    stack.applyDirection(rtl)
    let color: NativeColor
    #if os(macOS)
      color = isError ? .systemRed : .secondaryLabelColor
    #else
      color = isError ? .systemRed : .secondaryLabel
    #endif
    icon.show(
      symbol: isError ? "exclamationmark.circle.fill" : "arrow.right.circle", pointSize: 12,
      tintColor: color)
    label.font = host.authFont(.caption1)
    label.textColor = color
    label.value = text
    label.align(rtl ? .right : .left)
    let id = isError ? "auth.url-error" : "auth.url-hint"
    label.identify(id)
    #if os(macOS)
      label.cell?.setAccessibilityIdentifier(id)
    #endif
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let measured = stack.preferredSize(in: limit)
    return CGSize(width: limit.width ?? measured.width, height: max(14, measured.height))
  }
}

/// Display and accessibility text for the same server choice on both platforms.
private struct ServerPickerOption: Equatable {
  let title: String
  let subtitle: String?
  let systemImage: String
  let isManaged: Bool
  let badge: String?
  let subtitleIsError: Bool

  init(managed server: ManagedServerEntry) {
    title = ServerText.escaped(server.displayName, limit: 80)
    subtitle = server.authority == server.displayName ? nil : server.authority
    systemImage = "building.2"
    isManaged = true
    badge = nil
    subtitleIsError = false
  }

  init(url: String, reachability: ServerReachability?, isLastUsed: Bool) {
    let status = RecentStatus(url: url, reachability: reachability, isLastUsed: isLastUsed)
    title = status.title
    subtitle = status.subtitle
    systemImage = status.systemImage
    isManaged = false
    badge = status.badge
    subtitleIsError = status.isError
  }

  var identifier: String { isManaged ? "auth.managed-server" : "auth.recent-server" }

  var accessibilityLabel: String {
    var label = title
    if let badge { label += ", \(badge)" }
    if let subtitle { label += ", \(subtitle)" }
    if isManaged { label += ", managed by your organization" }
    return label
  }
}

/// A titled card listing retained server rows, keeping focus across status updates and reorders.
private final class ServerPickerSection: NativeLayoutView {
  private let heading = NativeLabel("", secondary: true, lines: 1)
  private let card = NativeCardView(cornerRadius: AuthMetrics.radius, borderWidth: 0.5)
  private let list = NativeStack(.vertical)
  private let footer = NativeLabel(
    String(localized: "Your organization manages this list."), secondary: true)
  private var rows: [ServerPickerRow] = []
  private var byURL: [String: ServerPickerRow] = [:]

  init(title: String) {
    super.init(frame: .zero)
    heading.value = title.localizedUppercase
    heading.isHeading = true
    card.content = list
    footer.isHidden = true
    for view in [heading, card, footer] as [NativeView] { addSubview(view) }
  }

  func row(for url: String) -> ServerPickerRow? { byURL[url] }

  func update(
    _ entries: [(String, ServerPickerOption)], footer showsFooter: Bool,
    choose: @escaping (String) -> Void, forget: ((String) -> Void)?, host: AuthView
  ) {
    let context = host.context
    heading.font = host.authFont(.caption1, weight: .semibold)
    heading.align(context.rtl ? .right : .left)
    footer.font = host.authFont(.caption1)
    footer.align(context.rtl ? .right : .left)
    for view in [self, card, list] as [NativeView] { view.applyDirection(context.rtl) }

    var previous = byURL
    byURL.removeAll(keepingCapacity: true)
    rows.removeAll(keepingCapacity: true)
    for (url, option) in entries {
      let row = previous.removeValue(forKey: url) ?? ServerPickerRow(frame: .zero)
      row.choose = { choose(url) }
      row.forget = forget.map { handler in { handler(url) } }
      row.show(option, enabled: context.isEnabled, rtl: context.rtl, host: host)
      rows.append(row)
      byURL[url] = row
    }
    list.setViews(rows)
    isHidden = rows.isEmpty
    footer.isHidden = !showsFooter
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    guard !rows.isEmpty else { return .zero }
    let width = limit.width ?? AuthMetrics.cardWidth
    let headingHeight = heading.height(for: width)
    let cardHeight = card.contentSizeThatFits(width: width).height
    let footerHeight = footer.isHidden ? 0 : 6 + footer.height(for: width)
    return CGSize(
      width: width,
      height: headingHeight + 6 + cardHeight + footerHeight)
  }

  override func arrange(in rect: CGRect) {
    guard !rows.isEmpty else { return }
    let width = rect.width
    let headingHeight = heading.height(for: width)
    heading.place(x: 0, y: 0, width: width, height: headingHeight)
    let cardTop = headingHeight + 6
    let cardHeight = card.contentSizeThatFits(width: width).height
    card.place(x: 0, y: cardTop, width: width, height: cardHeight)
    if !footer.isHidden {
      footer.place(x: 0, y: cardTop + cardHeight + 6, width: width, height: footer.height(for: width))
    }
  }
}

/// Cross-platform server row with hover-reveal forget on macOS and trailing forget + context menu on iOS.
private final class ServerPickerRow: NativeLayoutView {
  var choose: (() -> Void)?
  var forget: (() -> Void)?

  #if os(macOS)
    private let primary = ChoiceButton()
    private var trackingArea: NSTrackingArea?
    private var hovered = false
    private lazy var forgetAccessibilityAction = NSAccessibilityCustomAction(
      name: String(localized: "Forget Server")
    ) { [weak self] in
      guard let self, self.primary.isEnabled, let forget = self.forget else { return false }
      forget()
      return true
    }
  #else
    private let primary = UIButton(type: .system)
  #endif

  private let icon = NativeIcon(pointSize: 16)
  private let titleLabel = NativeLabel("", lines: 1)
  private let badgeLabel = NativeLabel("", lines: 1)
  private let badgePill: NativeCardView
  private let subtitleLabel = NativeLabel("", secondary: true, lines: 1)
  private let managedLabel = NativeLabel(String(localized: "Managed"), lines: 1)
  private let managedPill: NativeCardView
  private let forgetButton = NativeButton(
    "", symbol: "xmark.circle.fill", role: .link, id: "auth.forget-server", iconOnly: true)
  private var option: ServerPickerOption?
  private var rtl = false

  override init(frame: CGRect) {
    badgePill = NativeCardView(
      cornerRadius: 4, borderWidth: 0, insets: ContentInsets(horizontal: 5, vertical: 1),
      content: badgeLabel)
    managedPill = NativeCardView(
      cornerRadius: 7, borderWidth: 0, insets: ContentInsets(horizontal: 6, vertical: 2),
      content: managedLabel)
    super.init(frame: frame)
    titleLabel.lineBreakMode = .byTruncatingTail
    subtitleLabel.lineBreakMode = .byTruncatingMiddle
    managedLabel.align(.center)
    #if os(macOS)
      wantsLayer = true
      primary.title = ""
      primary.isBordered = false
      primary.setButtonType(.momentaryPushIn)
      primary.target = self
      primary.action = #selector(selectServer)
      primary.owner = self
      badgePill.fillColor = .quaternaryLabelColor
      managedPill.fillColor = .quaternaryLabelColor
      forgetButton.contentTintColor = .tertiaryLabelColor
      forgetButton.isHidden = true
      for decorative in [titleLabel, badgeLabel, subtitleLabel, managedLabel] {
        decorative.setAccessibilityElement(false)
        decorative.cell?.setAccessibilityElement(false)
      }
    #else
      primary.addTarget(self, action: #selector(selectServer), for: .primaryActionTriggered)
      primary.isPointerInteractionEnabled = true
      badgePill.fillColor = .quaternarySystemFill
      managedPill.fillColor = .quaternarySystemFill
      forgetButton.tintColor = .tertiaryLabel
      forgetButton.configuration?.baseForegroundColor = .tertiaryLabel
      for decorative in [icon, titleLabel, badgePill, badgeLabel, subtitleLabel, managedPill, managedLabel]
        as [UIView]
      {
        decorative.isUserInteractionEnabled = false
        decorative.isAccessibilityElement = false
      }
      addInteraction(UIContextMenuInteraction(delegate: self))
    #endif
    forgetButton.onPress = { [weak self] in self?.performForget() }
    forgetButton.setHelp(String(localized: "Forget this server"))
    for child in [primary, icon, titleLabel, badgePill, subtitleLabel, managedPill, forgetButton]
      as [NativeView]
    {
      addSubview(child)
    }
  }

  func show(_ value: ServerPickerOption, enabled: Bool, rtl: Bool, host: AuthView) {
    self.rtl = rtl
    applyDirection(rtl)
    primary.isEnabled = enabled
    forgetButton.isEnabled = enabled
    let needsUpdate = option != value
    option = value
    titleLabel.font = host.authFont(.body)
    badgeLabel.font = host.authFont(.caption2, weight: .medium)
    subtitleLabel.font = host.authFont(.caption1)
    managedLabel.font = host.authFont(.caption2, weight: .semibold)
    titleLabel.align(rtl ? .right : .left)
    subtitleLabel.align(rtl ? .right : .left)
    if needsUpdate {
      icon.show(symbol: value.systemImage, pointSize: 16)
      titleLabel.value = value.title
      badgeLabel.value = value.badge ?? ""
      badgePill.isHidden = value.badge == nil
      subtitleLabel.value = value.subtitle ?? ""
      subtitleLabel.isHidden = value.subtitle == nil
      subtitleLabel.textColor =
        value.subtitleIsError ? .systemRed : secondaryColor
      managedPill.isHidden = !value.isManaged
      primary.identify(value.identifier, label: value.accessibilityLabel)
      forgetButton.identify("auth.forget-server", label: "Forget \(value.title)")
      #if os(macOS)
        if value.isManaged {
          primary.setAccessibilityCustomActions([])
          primary.cell?.setAccessibilityCustomActions([])
          forgetButton.isHidden = true
        } else {
          primary.setAccessibilityCustomActions([forgetAccessibilityAction])
          primary.cell?.setAccessibilityCustomActions([forgetAccessibilityAction])
          forgetButton.isHidden = !hovered
        }
        primary.setAccessibilityHelp(String(localized: "Connects to this server"))
      #endif
    }
    #if os(iOS)
      forgetButton.isHidden = value.isManaged || forget == nil
    #endif
    icon.alphaValueCompat = enabled ? 1 : 0.5
    invalidateMeasurement()
  }

  private var secondaryColor: NativeColor {
    #if os(macOS)
      .secondaryLabelColor
    #else
      .secondaryLabel
    #endif
  }

  private var rowHeight: CGFloat {
    let hasSecondLine = option?.subtitle != nil || option?.badge != nil
    #if os(macOS)
      return hasSecondLine ? 48 : 36
    #else
      return hasSecondLine ? 54 : 48
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? AuthMetrics.cardWidth, height: rowHeight)
  }

  override func arrange(in rect: CGRect) {
    let width = rect.width
    let height = rect.height
    #if os(macOS)
      let trailingControlWidth: CGFloat = 20
      primary.place(in: rect)
    #else
      let trailingControlWidth: CGFloat = forgetButton.isHidden ? 0 : 44
      primary.place(
        x: rtl ? trailingControlWidth : 0, y: 0,
        width: max(0, width - trailingControlWidth), height: height)
    #endif

    icon.place(x: rtl ? width - 30 : 12, y: (height - 18) / 2, width: 18, height: 18)

    let managedSize = managedPill.isHidden ? .zero : managedPill.contentSizeThatFits()
    let trailingSpace = max(managedSize.width, trailingControlWidth)
    let textStart: CGFloat = 42
    let textEnd = trailingSpace + 20
    let textWidth = max(0, width - textStart - textEnd)
    let textX = rtl ? textEnd : textStart

    let titleHeight = ceil(titleLabel.contentSizeThatFits(width: textWidth).height)
    let hasSecondLine = !badgePill.isHidden || !subtitleLabel.isHidden
    if hasSecondLine {
      let badgeSize = badgePill.isHidden ? .zero : badgePill.contentSizeThatFits()
      let subtitleHeight =
        subtitleLabel.isHidden ? 0 : ceil(subtitleLabel.contentSizeThatFits(width: textWidth).height)
      let secondHeight = max(badgeSize.height, subtitleHeight)
      let total = titleHeight + 2 + secondHeight
      let top = max(2, floor((height - total) / 2))
      titleLabel.place(x: textX, y: top, width: textWidth, height: titleHeight)
      let secondY = top + titleHeight + 2
      let badgeGap: CGFloat = badgePill.isHidden ? 0 : 6
      let subWidth = max(0, textWidth - badgeSize.width - badgeGap)
      if !badgePill.isHidden {
        badgePill.place(
          x: rtl ? textX + textWidth - badgeSize.width : textX,
          y: secondY + floor((secondHeight - badgeSize.height) / 2),
          width: badgeSize.width, height: badgeSize.height)
      }
      if !subtitleLabel.isHidden {
        subtitleLabel.place(
          x: rtl ? textX : textX + badgeSize.width + badgeGap,
          y: secondY + floor((secondHeight - subtitleHeight) / 2),
          width: subWidth, height: subtitleHeight)
      }
    } else {
      titleLabel.place(
        x: textX, y: floor((height - titleHeight) / 2), width: textWidth, height: titleHeight)
    }

    if !managedPill.isHidden {
      managedPill.place(
        x: rtl ? 12 : width - 12 - managedSize.width,
        y: floor((height - managedSize.height) / 2),
        width: managedSize.width, height: managedSize.height)
    }
    #if os(macOS)
      forgetButton.place(x: rtl ? 12 : width - 30, y: (height - 18) / 2, width: 18, height: 18)
    #else
      if !forgetButton.isHidden {
        forgetButton.place(
          x: rtl ? 0 : width - trailingControlWidth, y: 0,
          width: trailingControlWidth, height: height)
      }
    #endif
  }

  @objc private func selectServer() {
    guard primary.isEnabled else { return }
    choose?()
  }

  private func performForget() {
    guard primary.isEnabled else { return }
    forget?()
  }

  #if os(macOS)
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard trackingArea == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
        owner: self)
      trackingArea = area
      addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
      hovered = true
      if option?.isManaged == false && forget != nil { forgetButton.isHidden = false }
      updateHoverFill()
    }

    override func mouseExited(with event: NSEvent) {
      hovered = false
      forgetButton.isHidden = true
      updateHoverFill()
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateHoverFill()
    }

    private func updateHoverFill() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor =
          hovered ? NSColor.labelColor.withAlphaComponent(0.05).cgColor : nil
      }
    }

    override func hitTest(_ point: CGPoint) -> NSView? {
      guard super.hitTest(point) != nil else { return nil }
      let location = unsafe convert(point, from: superview)
      if !forgetButton.isHidden, forgetButton.frame.contains(location) { return forgetButton }
      return primary
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard option?.isManaged == false, forget != nil, primary.isEnabled else { return nil }
      let menu = NSMenu()
      menu.addItem(
        .action(title: String(localized: "Forget Server"), symbol: "trash") { [weak self] in
          self?.performForget()
        })
      return menu
    }

    private final class ChoiceButton: NSButton {
      weak var owner: ServerPickerRow?
      override func menu(for event: NSEvent) -> NSMenu? { owner?.menu(for: event) }
    }
  #endif
}

#if os(iOS)
  extension ServerPickerRow: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction,
      configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard option?.isManaged == false, forget != nil, primary.isEnabled else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        let item = UIAction(
          title: String(localized: "Forget Server"), image: UIImage(systemName: "trash"),
          attributes: .destructive
        ) { [weak self] _ in self?.performForget() }
        return UIMenu(children: [item])
      }
    }
  }
#endif

extension NativeView {
  fileprivate var alphaValueCompat: CGFloat {
    get {
      #if os(macOS)
        alphaValue
      #else
        alpha
      #endif
    }
    set {
      #if os(macOS)
        alphaValue = newValue
      #else
        alpha = newValue
      #endif
    }
  }
}
