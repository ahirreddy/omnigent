import Foundation
public import OmnigentCoreFFI
import OmnigentServices

extension HostConfig {
  /// This build's policy.
  public static var app: HostConfig { app(databricks: nil) }
  /// This build's policy, with the Databricks OAuth client read from the bundle.
  public static func app(databricks: DatabricksOAuthSettings?) -> HostConfig {
    #if DEBUG
      let policy = UrlPolicy.development
    #else
      let policy = UrlPolicy.release
    #endif
    #if os(macOS)
      let redirect: OidcRedirect = .loopback(path: "/oauth/callback")
    #else
      let redirect: OidcRedirect = .privateScheme(redirectUri: "ai.omnigent.ios:/oauth/callback")
    #endif
    return HostConfig(
      urlPolicy: policy, oidcRedirect: redirect, databricks: databricks,
      cacheDirectory: MessageCacheDirectory.prepared()?.path(percentEncoded: false),
      timezone: TimeZone.current.identifier)
  }
}

extension AuthMode {
  /// A short user-facing name for the sign-in mode.
  public var displayName: String {
    switch self {
    case .oidc: "OpenID Connect"
    case .accounts: "Accounts"
    case .header: "Header"
    case .custom: "Custom"
    case .unauthenticated: "None"
    case .unknown(let value): "Unknown (\(value))"
    }
  }
}
