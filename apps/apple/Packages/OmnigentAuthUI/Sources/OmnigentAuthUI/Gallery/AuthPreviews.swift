#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// One preview per sample state, plus the sheet presentation and the account chip.

private struct SamplePreview: AuthContent {
  let id: String
  var presentation = AuthPresentation.window

  func render(in view: AuthView) {
    if let sample = AuthSamples.sample(id) {
      AuthFlowView(
        state: sample.state, actions: .inert, validator: .preview, presentation: presentation
      ).render(in: view)
    } else {
      view.label("error", "Unknown sample \(id)")
    }
  }
}

#Preview("Picker") { SamplePreview(id: "picker").makeView() }
#Preview("Picker, signed out") { SamplePreview(id: "picker-signed-out").makeView() }
#Preview("Picker, unreachable") { SamplePreview(id: "picker-unreachable").makeView() }
#Preview("Picker, invalid URL") { SamplePreview(id: "picker-invalid-url").makeView() }
#Preview("Discovering") { SamplePreview(id: "discovering").makeView() }
#Preview("Password") { SamplePreview(id: "password").makeView() }
#Preview("Password, error") { SamplePreview(id: "password-error").makeView() }
#Preview("Password, submitting") { SamplePreview(id: "password-submitting").makeView() }
#Preview("Browser") { SamplePreview(id: "browser").makeView() }
#Preview("Browser, refused") { SamplePreview(id: "browser-refused").makeView() }
#Preview("Signing in") { SamplePreview(id: "signing-in").makeView() }
#Preview("Ticket") { SamplePreview(id: "ticket").makeView() }
#Preview("Reauth, expired") { SamplePreview(id: "reauth-expired").makeView() }
#Preview("Reauth, ended") { SamplePreview(id: "reauth-ended").makeView() }
#Preview("Workspace") { SamplePreview(id: "workspace").makeView() }
#Preview("Workspace, signing in") { SamplePreview(id: "workspace-signing-in").makeView() }
#Preview("Unsupported") { SamplePreview(id: "unsupported").makeView() }
#Preview("Proxy") { SamplePreview(id: "proxy").makeView() }
#Preview("Connecting") { SamplePreview(id: "connecting").makeView() }
#Preview("Signed in") { SamplePreview(id: "signed-in").makeView() }

#Preview("Sheet, dark") {
  let view = SamplePreview(id: "password-error", presentation: .sheet).makeView()
  #if os(macOS)
    view.appearance = NSAppearance(named: .darkAqua)
  #else
    view.overrideUserInterfaceStyle = .dark
  #endif
  return view
}

#Preview("Account chip") {
  AccountChip(account: AuthSamples.account, actions: .inert).makeView()
}

#Preview("Account, sidebar footer") {
  let view = AccountChip(account: AuthSamples.account, style: .sidebarFooter, signOut: {})
    .makeView()
  view.preferredWidth = 248
  return view
}
