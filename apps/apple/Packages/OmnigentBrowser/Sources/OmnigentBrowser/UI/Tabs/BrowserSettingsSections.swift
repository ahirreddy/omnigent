import Foundation

#if os(macOS)
  public import OmnigentPlatform
#endif

/// Preferences shared by the app's browser panes.
public enum BrowserSettingsSections {
  static let invalidTemplate: String.LocalizationValue =
    "Use an http(s) URL with one %s for the query. Google is used until then."
  static let agentDetail: String.LocalizationValue =
    "Agents in your own sessions can open and drive tabs here, signed in as you. Sessions shared with others never can, and no other app on this Mac can connect to the browser."
  static let advancedHelp: String.LocalizationValue =
    "Allow history, tabs and page input in sessions using the legacy browser relay."

  /// Describes what the default means for already open browser tabs.
  public static func engineFooter(preferences: BrowserPreferences) -> String {
    String(
      localized: "Default: \(preferences.defaultEngine.displayName). Open browser panes switch too."
    )
  }

  #if os(macOS)
    /// Engine choice and any unavailability reason.
    public static func engine(preferences: BrowserPreferences, provider: any BrowserEngineProvider)
      -> NativeSettingsContent
    {
      NativeSettingsContent(
        reuseID: "settings.browserEngine", makeView: { MacBrowserEngineControl() },
        update: { view, context in view.apply(preferences, provider: provider, in: context) },
        height: { view, width in view.height(at: width) })
    }

    /// Search, bookmarks, agent access and profile management.
    public static func browsing(environment: BrowserEnvironment) -> NativeSettingsContent {
      NativeSettingsContent(
        reuseID: MacBrowsingForm.engineID, makeView: { MacBrowsingForm() },
        update: { view, context in view.configure(environment, context: context) },
        height: { view, width in view.height(at: width) })
    }

    /// Download folder and confirmation switch.
    public static func downloads(settings: BrowserDownloadSettings) -> NativeSettingsContent {
      NativeSettingsContent(
        reuseID: "browser.downloads.ask", makeView: { DownloadSettingsControls(inForm: true) },
        update: { view, context in view.show(settings, in: context) },
        height: { view, width in view.height(at: width) })
    }
  #endif
}
