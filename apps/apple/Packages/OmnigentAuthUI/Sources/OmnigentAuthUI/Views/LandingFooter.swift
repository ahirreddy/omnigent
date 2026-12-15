#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A landing-screen link, as the web's `LandingFooter`.
struct LandingLink: Identifiable, Equatable {
  let id: String
  let title: String
  let systemImage: String
  let url: URL

  /// The apps and community links, in the web's order.
  static let all: [Self] = [
    link("ios", "iOS App", "apple.logo", "https://apps.apple.com/us/app/omnigent/id6783102694"),
    link(
      "android", "Android App", "candybarphone",
      "https://omnigent.ai/docs/interact/mobile#android-app"),
    link(
      "github", "GitHub", "chevron.left.forwardslash.chevron.right",
      "https://github.com/omnigent-ai/omnigent"),
    link("discord", "Join Discord", "bubble.left.and.bubble.right", "https://discord.gg/omnigent"),
  ].compactMap(\.self)

  private static func link(_ id: String, _ title: String, _ symbol: String, _ address: String)
    -> Self?
  {
    URL(string: address).map { Self(id: id, title: title, systemImage: symbol, url: $0) }
  }
}

/// The landing's footer: app and community links, opened in the browser, and who maintains
/// Omnigent.
struct LandingFooter: AuthContent {
  func render(in view: AuthView) {
    let open = view.options.openURL
    let links = LandingLink.all.map { link in
      AuthButton(
        title: link.title, kind: .link, icon: link.systemImage,
        identifier: "auth.landing-link.\(link.id)"
      ) { open(link.url) }
    }
    let footer = view.buttons(links, key: "links", gap: 26, centered: true)
    footer?.identify("auth.landing-footer")
    let attribution = view.label(
      "maintainers", "Maintained by Databricks and the Omnigent community",
      style: .caption1, secondary: true, gap: 4)
    #if os(macOS)
      attribution.alignment = .center
    #else
      attribution.textAlignment = .center
    #endif
  }
}
