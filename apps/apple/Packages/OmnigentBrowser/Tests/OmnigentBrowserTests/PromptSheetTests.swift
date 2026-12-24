#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Testing
  import UniformTypeIdentifiers

  @testable import OmnigentBrowser

  final class FailingCredentialStore: BrowserCredentialStore {
    func credential(for space: BrowserProtectionSpace) throws(BrowserError) -> BrowserCredential? {
      throw .credentialStoreFailed("locked")
    }
    func save(_ credential: BrowserCredential, for space: BrowserProtectionSpace) throws(BrowserError) {
      throw .credentialStoreFailed("locked")
    }
    func removeCredential(for space: BrowserProtectionSpace) throws(BrowserError) {
      throw .credentialStoreFailed("locked")
    }
  }

  @MainActor
  struct PresenterFixture {
    let presenter: BrowserPromptPresenter
    let tab: FakeTab
    let window: NSWindow

    init(
      profile: BrowserProfile = .server("sheets"),
      credentials: any BrowserCredentialStore = InMemoryBrowserCredentialStore()
    ) throws {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      let defaults = try isolatedDefaults()
      presenter = BrowserPromptPresenter(
        permissionStore: BrowserPermissionStore(defaults: defaults),
        credentialStore: credentials,
        downloadSettings: BrowserDownloadSettings(defaults: defaults),
        downloadCenter: BrowserDownloadCenter())
      presenter.downloadSettings.askBeforeDownload = true
      tab = FakeTab(kind: .system, profile: profile, initialURL: nil)
      window = NSWindow(
        contentRect: CGRect(x: -20_000, y: -20_000, width: 400, height: 300),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = tab.platformView
    }

    static let space = BrowserProtectionSpace(
      host: "site.example", port: 443, realm: "Staff", scheme: "basic", isProxy: false,
      isSecure: true)
  }

  final class Answers<Value> {
    var values: [Value] = []
  }

  @MainActor
  @Suite("Prompt presenter behavior", .serialized)
  struct PromptSheetTests {
    @Test func dialogsAndPermissionsRememberAllowAndDeny() throws {
      let fixture = try PresenterFixture()
      let dialogAnswers = Answers<String?>()
      for kind: BrowserDialogKind in [.alert, .confirm, .prompt, .beforeUnload] {
        let prompt = BrowserDialogPrompt(
          kind: kind, origin: try testURL("https://a.example/"), message: "Hello",
          defaultText: "typed"
        ) { accepted, text in dialogAnswers.values.append(accepted ? text ?? "accepted" : nil) }
        fixture.presenter.tab(fixture.tab, didRequest: .dialog(prompt))
      }
      #expect(dialogAnswers.values == ["accepted", "accepted", "typed", "accepted"])

      let permAnswers = Answers<BrowserPermissionAnswer>()
      let ask = {
        fixture.presenter.tab(
          fixture.tab,
          didRequest: .permission(
            BrowserPermissionPrompt(
              origin: "https://a.example", permissions: [.camera, .microphone]
            ) { permAnswers.values.append($0) }))
      }
      SystemSideEffects.answer(alert: .cancel)
      ask()
      #expect(
        fixture.presenter.permissionStore.decision(
          for: .camera, origin: "https://a.example", profile: fixture.tab.profile) == nil)
      SystemSideEffects.reset()
      ask()
      let alertsAfterFirstAllow = SystemSideEffects.record.alertMessages.count
      ask()
      #expect(permAnswers.values == [.dismiss, .allow, .allow])
      #expect(SystemSideEffects.record.alertMessages.count == alertsAfterFirstAllow)
    }

    @Test func credentialsUseKeychainExceptForEphemeralProfiles() throws {
      let store = InMemoryBrowserCredentialStore()
      let saved = BrowserCredential(username: "ada", password: "lovelace")
      store.save(saved, for: PresenterFixture.space)
      let fixture = try PresenterFixture(credentials: store)
      let answers = Answers<BrowserCredential?>()
      fixture.presenter.tab(
        fixture.tab,
        didRequest: .authentication(
          BrowserAuthPrompt(space: PresenterFixture.space) { answers.values.append($0) }))
      #expect(answers.values == [saved])

      let locked = try PresenterFixture(credentials: FailingCredentialStore())
      locked.presenter.tab(
        locked.tab, didRequest: .authentication(BrowserAuthPrompt(space: PresenterFixture.space) { _ in }))
      #expect(locked.tab.state.lastError == .credentialStoreFailed("locked"))

      let privateFixture = try PresenterFixture(
        profile: .ephemeral("private"), credentials: FailingCredentialStore())
      privateFixture.presenter.tab(
        privateFixture.tab,
        didRequest: .authentication(BrowserAuthPrompt(space: PresenterFixture.space) { _ in }))
      #expect(privateFixture.tab.state.lastError == nil)
    }

    @Test func queueSkipsAnsweredAndWithdrawnAndNoWindowRefusesAll() throws {
      let fixture = try PresenterFixture()
      let answers = Answers<String?>()
      let color = BrowserColorPrompt(initialColor: "#000000") { answers.values.append($0) }
      fixture.presenter.tab(fixture.tab, didRequest: .color(color))

      func queued(_ name: String) -> BrowserDialogPrompt {
        BrowserDialogPrompt(kind: .alert, origin: nil, message: "", defaultText: "") { _, _ in
          answers.values.append(name)
        }
      }
      let finished = queued("finished")
      let withdrawn = queued("withdrawn")
      let waiting = queued("waiting")
      for dialog in [finished, withdrawn, waiting] {
        fixture.presenter.tab(fixture.tab, didRequest: .dialog(dialog))
      }
      finished.cancel()
      answers.values.removeAll()
      fixture.presenter.tab(fixture.tab, didCancel: .dialog(withdrawn))
      fixture.presenter.tab(fixture.tab, didCancel: .color(color))
      NotificationCenter.default.post(
        name: NSWindow.willCloseNotification, object: NSColorPanel.shared)
      #expect(answers.values == ["#000000", "waiting"])

      let unattached = try PresenterFixture()
      unattached.tab.platformView.removeFromSuperview()
      unattached.window.contentView = nil
      var denied = 0
      unattached.presenter.tab(
        unattached.tab,
        didRequest: .dialog(
          BrowserDialogPrompt(kind: .alert, origin: nil, message: "", defaultText: "") { _, _ in
            denied += 1
          }))
      #expect(denied == 1)
      guard case .featureUnsupported = unattached.tab.state.lastError else {
        Issue.record("expected featureUnsupported when tab has no window")
        return
      }
    }

    @Test func contentTypesDownloadFolderFailureAndCertificateInterstitial() throws {
      let chooser = BrowserFileChooserPrompt(
        mode: .open, allowedExtensions: ["png", "zzznotreal"],
        allowedMIMETypes: ["image/*", "application/pdf"], suggestedName: ""
      ) { _ in }
      let types = BrowserPromptPresenter.contentTypes(chooser)
      #expect(types.contains(.png) && types.contains(.image) && types.contains(.pdf))

      let fixture = try PresenterFixture()
      fixture.presenter.downloadSettings.askBeforeDownload = false
      let blocker = try temporaryDirectory().appending(path: "file")
      try Data().write(to: blocker)
      fixture.presenter.downloadSettings.directory = blocker.appending(path: "sub")
      var destination: URL? = blocker
      fixture.presenter.tab(
        fixture.tab,
        didRequest: .download(
          BrowserDownloadPrompt(url: nil, suggestedName: "f.zip", mimeType: "", totalBytes: nil) {
            destination = $0
          }))
      #expect(destination == nil)
      guard case .downloadFailed = fixture.tab.state.lastError else {
        Issue.record("expected downloadFailed")
        return
      }

      let cert = BrowserCertificatePrompt(
        url: nil, message: "", errorCode: 1, subject: "", issuer: "", isOverridable: false
      ) { _ in }
      fixture.presenter.tab(fixture.tab, didRequest: .certificateError(cert))
      #expect(fixture.presenter.interstitial(for: fixture.tab) != nil)
      fixture.presenter.tab(fixture.tab, didCancel: .certificateError(cert))
      #expect(fixture.presenter.interstitial(for: fixture.tab) == nil)
    }

    @Test func popupWindowsHandlerAndPopupProvider() throws {
      let fixture = try PresenterFixture()
      let popupTab = FakeTab(kind: .system, profile: fixture.tab.profile, initialURL: nil)
      let popup = BrowserPopup(
        tab: popupTab, opener: fixture.tab, targetURL: try testURL("https://pop.example/"),
        disposition: .popup, requestedSize: CGSize(width: 320, height: 240))

      var handled = 0
      fixture.presenter.onOpenPopup = { _ in handled += 1 }
      fixture.presenter.tab(fixture.tab, didOpen: popup)
      #expect(handled == 1 && SystemSideEffects.record.shownWindowTitles.isEmpty)

      fixture.presenter.onOpenPopup = nil
      fixture.presenter.tab(fixture.tab, didOpen: popup)
      #expect(SystemSideEffects.record.shownWindowTitles.last == "pop.example")
      let window = try #require(NSApp.windows.last { $0.title == "pop.example" })
      window.close()
      #expect(popupTab.state.isClosed)

      let provider = PopupProvider(tab: popupTab)
      #expect(provider.offeredEngines == [.system] && provider.availability(of: .system) == .available)
      #expect(throws: BrowserError.self) { try provider.engine(for: .chromium) }
    }
  }
#endif
