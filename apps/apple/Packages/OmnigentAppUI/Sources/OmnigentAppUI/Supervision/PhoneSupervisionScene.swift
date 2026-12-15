#if os(iOS)
  public import OmnigentAuthUI
  public import OmnigentPlatform
  import OmnigentStores
  public import OmnigentUIComponents
  public import UIKit
  import UserNotifications

  extension NativeViewContext {
    private enum PhonePairing: NativeContextKey {
      static let defaultValue: (@MainActor () -> PhonePairingActions?)? = nil
    }

    fileprivate var pairingSource: (@MainActor () -> PhonePairingActions?)? {
      get { self[PhonePairing.self] }
      set { self[PhonePairing.self] = newValue }
    }

    /// Reads the current paired Macs, so a disconnect or forgotten route updates open settings.
    public var phonePairingActions: PhonePairingActions? { pairingSource?() }

    /// The scene's sign-in and pairing options, including its current sheet's dismissal action.
    public var phoneAuthOptions: AuthViewOptions {
      var options = AuthViewOptions()
      options.phonePairingActions = phonePairingActions
      options.locale = locale
      options.direction = isRightToLeft ? .rightToLeft : .leftToRight
      options.isEnabled = isEnabled
      options.dismiss = dismiss
      options.openURL = openURL
      return options
    }
  }

  /// Owns notification delivery, pairing and Settings routing for one connected scene.
  @MainActor
  public final class PhoneSupervisionScene {
    private let supervision: PhoneSupervision
    private let selection: NativeValue<SidebarDestination?>
    private let onPair: @MainActor (PhoneRelayLink) -> Void
    private let settings: PhoneSettingsHost
    private let changes = NativeObservation()
    private let preferences = SettingsDefaultsMonitor()
    private var context = NativeViewContext()
    private var session: ServerSession?
    private var last: Notifications?
    private var pendingPairing: URL?
    private var reconnect: NativeView?
    private let workspace = NativeValue.local(true)
    private static let workspaceKey = "omnigent.phone.prefersPairedWorkspace"

    /// Connects the scene’s sidebar selection and pairing handler to phone supervision.
    public init(
      supervision: PhoneSupervision, selection: NativeValue<SidebarDestination?>,
      onPair: @escaping @MainActor (PhoneRelayLink) -> Void
    ) {
      self.supervision = supervision
      self.selection = selection
      self.onPair = onPair
      settings = PhoneSettingsHost(supervision: supervision, connection: nil, selection: selection)
      preferences.watch(.standard) { [weak self] in self?.refreshPreference() }
      refreshPreference()
    }

    private var connection: ConnectionStore? {
      session.flatMap { $0.isSignedIn ? $0.connection : nil }
    }

    /// Publishes settings and pairing commands. A disconnected paired workspace can temporarily
    /// replace the sign-in screen with a prompt to scan a new code.
    public func update(_ context: inout NativeViewContext, session: ServerSession?) -> UIView? {
      self.session = session
      context.pairingSource = { [weak self] in
        guard let self else { return nil }
        return PhoneRelayPairingController.shared.actions(for: self.session) { [weak self] link in
          self?.choosePairedWorkspace(true)
          self?.onPair(link)
        }
      }
      settings.update(&context, connection: connection)
      self.context = context
      observeNotifications()
      if let pendingPairing, context.presentationAnchor?.window != nil {
        openPairingCode(pendingPairing)
      }
      guard session?.signIn.pairedConnect == nil, workspace.value,
        PhoneRelayPairingController.shared.needsScan, connection == nil
      else {
        reconnect = nil
        return nil
      }
      if reconnect == nil { reconnect = reconnectPrompt() }
      return reconnect
    }

    private struct Notifications: Equatable {
      let connection: ObjectIdentifier?
      let allowed: Bool
      let badge: Int
      let pending: Int
      let tapped: SupervisionPayload?
    }

    private func observeNotifications() {
      changes.bind { [session, supervision] in
        let store = session.flatMap { $0.isSignedIn ? $0.connection : nil }
        return Notifications(
          connection: store.map(ObjectIdentifier.init), allowed: supervision.isAllowed,
          badge: store?.notifications?.badgeCount ?? 0,
          pending: store?.notifications?.pending.count ?? 0, tapped: supervision.pendingOpen)
      } update: { [weak self] current in
        self?.notice(current)
      }
    }

    private func notice(_ current: Notifications) {
      let previous = last
      last = current
      if let previous, previous.badge != current.badge {
        Task { [supervision] in await supervision.setBadge(current.badge) }
      }
      guard let connection else { return }
      let changed = previous?.connection != current.connection
      if changed { Task { [supervision] in await supervision.didSignIn(connection) } }
      if changed || previous?.allowed != current.allowed {
        connection.notifications?.setAllowed(current.allowed)
      }
      if current.pending > 0,
        changed || previous?.pending != current.pending || previous?.allowed != current.allowed
      {
        Task { [supervision] in await supervision.deliverPending(from: connection) }
      }
      if changed || previous?.tapped != current.tapped { open() }
    }

    /// Schedules the scene's background check and gives active streams their grace period.
    public func didEnterBackground() {
      if let connection { supervision.didEnterBackground(connection) }
    }

    /// Rechecks permission after the user may have changed it in Settings.
    public func didBecomeActive() {
      if connection != nil { Task { [supervision] in await supervision.refreshAuthorization() } }
      if let pendingPairing { openPairingCode(pendingPairing) }
    }

    private func open() {
      guard let payload = supervision.pendingOpen, let connection, let session,
        let server = connection.supervisedServerURL,
        SupervisionConnections.key(server) == SupervisionConnections.key(payload.serverURL)
      else { return }
      supervision.pendingOpen = nil
      Task { [weak self] in
        let destination = await session.showLinkedSession(payload.openSessionID)
        guard let self, self.session === session, self.connection === connection else { return }
        selection.value = destination
      }
    }

    private func refreshPreference() {
      let preferred = UserDefaults.standard.object(forKey: Self.workspaceKey) as? Bool ?? true
      if workspace.value != preferred { workspace.value = preferred }
    }

    private func choosePairedWorkspace(_ preferred: Bool) {
      workspace.value = preferred
      UserDefaults.standard.set(preferred, forKey: Self.workspaceKey)
    }

    private func reconnectPrompt() -> NativeView {
      let column = NativeStack(spacing: 14, insets: .init(24), alignment: .center)
      column.appendSpace()
      column.append(contentIcon("laptopcomputer", size: 42))
      column.append(context.formHeading("Reconnect to your Mac"))
      column.append(context.formDetail("Scan the sharing code in Omnigent on your signed-in Mac."))
      let scan = ContentAction("Scan Pairing Code", in: context) { [weak self] in self?.scan() }
      scan.configuration = .filled()
      scan.configuration?.title = "Scan Pairing Code"
      column.append(scan.named("scan-pairing-code"))
      column.append(
        ContentAction("Use another connection", in: context) { [weak self] in
          self?.choosePairedWorkspace(false)
        }.named("choose-connection"))
      column.appendSpace()
      return column
    }

    private func scan() {
      context.presentSheet("Scan Pairing Code", showsDone: false) { [weak self] sheet in
        PairingScannerSheet(validator: .app) { [weak self] server in
          self?.choosePairedWorkspace(false)
          self?.session?.signIn.connect(server)
        }.makeView(options: sheet.phoneAuthOptions)
      }
    }

    /// Validates a Camera link and waits for explicit confirmation before connecting.
    public func openPairingCode(_ url: URL) {
      let code: PairingCode
      do {
        code = try PairingCode(parsing: url.absoluteString)
      } catch .notAPairingCode {
        return
      } catch {
        showPairingError(error.message, url: url)
        return
      }
      do {
        let confirmation = try code.confirmation(validator: .app)
        guard session != nil else {
          pendingPairing = url
          return
        }
        let sheet = context.presentSheet("Pairing code", showsDone: false) { [weak self] sheet in
          PairingConfirmationView(
            confirmation: confirmation,
            connect: {
              self?.session?.signIn.connect(confirmation.serverURL)
              sheet.dismiss()
            }, cancel: sheet.dismiss
          ).makeView(options: sheet.phoneAuthOptions)
        }
        pendingPairing = sheet == nil ? url : nil
      } catch {
        showPairingError(error.message, url: url)
      }
    }

    private func showPairingError(_ message: String, url: URL) {
      guard let anchor = context.presentationAnchor, anchor.window != nil else {
        pendingPairing = url
        return
      }
      pendingPairing = nil
      let alert = UIAlertController(title: "Pairing code", message: message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "OK", style: .cancel))
      anchor.presentFromFront(alert)
    }
  }

  /// Notification permission, delivery controls and any failure reported by the app's coordinator.
  struct PhoneNotificationSettingsView {
    let supervision: PhoneSupervision

    func makeView(in context: NativeViewContext) -> NativeView {
      let form = NativeStack(spacing: 18, insets: .init(16))
      form.append(ObservedContent { permissionSection(in: context) })
      let notify = context.formSection("Notify when")
      notify.append(toggle("Approval requests", .approval, in: context))
      notify.append(toggle("Questions", .question, in: context))
      notify.append(toggle("Finished turns", .completed, in: context))
      notify.append(toggle("Failed turns", .failed, in: context))
      notify.append(
        context.formDetail(
          """
          Approve needs Face ID, Touch ID or your passcode. Omnigent checks that a request \
          is still waiting before it answers. Notifications arrive while Omnigent is open or \
          recently used, and from periodic background checks. Instant alerts while it is \
          closed need server push.
          """))
      form.append(notify)
      form.append(
        ObservedContent {
          guard let error = supervision.lastError else { return nil }
          return context.formSection(
            "Last problem",
            views: [
              context.formDetail(error).named("notifications.last-error")
            ])
        })
      form.attachmentDidChange = { visible in
        if visible { Task { await supervision.refreshAuthorization() } }
      }
      return NativeScrollPane(content: form).named("notification-settings")
    }

    private func permissionSection(in context: NativeViewContext) -> NativeView {
      let section = context.formSection(
        "Permission",
        views: [
          contentLabel(permission, font: context.font(.body))
        ])
      switch supervision.authorization {
      case .notDetermined:
        section.append(
          ContentAction("Allow Notifications", in: context) {
            Task { await supervision.requestAuthorization() }
          }.named("notifications.allow"))
      case .denied:
        section.append(
          ContentAction("Open Settings", in: context) {
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
              context.openURL(url)
            }
          })
      default: break
      }
      return section
    }

    private func toggle(
      _ title: String, _ kind: SupervisionKind, in context: NativeViewContext
    ) -> NativeView {
      let enabled = NativeValue(
        get: { supervision.preferences.isEnabled(kind) },
        set: { supervision.preferences.set(kind, enabled: $0) })
      return ContentToggle(
        title, isOn: enabled, identifier: "notifications.\(kind.rawValue)", in: context)
    }

    private var permission: String {
      switch supervision.authorization {
      case .notDetermined: "Not requested"
      case .denied: "Off in Settings"
      case .authorized: "Allowed"
      case .provisional: "Delivered quietly"
      case .ephemeral: "Allowed for now"
      @unknown default: "Unknown"
      }
    }
  }
#endif
