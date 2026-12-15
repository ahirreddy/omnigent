import Foundation

#if os(macOS)
  import AppKit
#endif

/// The connect screen: a server URL field with validation, the organization's servers (marked as
/// managed), and recent servers with whether each answers.
///
/// Return in the field, or the default Connect button, connects. Picking a server connects to it;
/// picking this Mac's stopped local install starts it. Recent servers can be forgotten from their
/// context menu or the trailing button.
public struct ServerPickerView: AuthContent {
  static let heading = String(localized: "Join your team")
  static let subtitle = String(
    localized: "Pick a server, or enter the URL of your team’s Omnigent server.")

  private let directory: ServerDirectory
  private let prefill: String
  private let banner: AuthBanner?
  private let validator: ServerURLValidator
  private let actions: AuthActions
  private let localSetup: LocalSetupState?
  private let back: (() -> Void)?
  private let join: ((String) -> Void)?
  private let startLocal: (() -> Void)?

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
    back: (() -> Void)? = nil, join: ((String) -> Void)? = nil, startLocal: (() -> Void)? = nil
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
    #if os(macOS)
      let form = view.row(
        "server-picker", make: { MacServerPickerForm.Form(frame: .zero) },
        height: { $0.height(for: $1) })
      form.sizeChanged = { [weak view] in view?.resize() }
      form.update(
        MacServerPickerForm(
          directory: directory, prefill: prefill, banner: banner, validator: validator,
          actions: actions, back: back, join: joinServer, startLocalIfNeeded: startLocalIfNeeded),
        environment: view.context)
    #else
      view.heading(Self.heading, icon: "server.rack", subtitle: Self.subtitle)
      if let banner { AuthBannerView(banner, retry: actions.retry).render(in: view) }
      MobileServerPicker(
        directory: directory, prefill: prefill, validator: validator,
        actions: actions, back: back, join: joinServer, startLocalIfNeeded: startLocalIfNeeded
      ).show(in: view)
    #endif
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
