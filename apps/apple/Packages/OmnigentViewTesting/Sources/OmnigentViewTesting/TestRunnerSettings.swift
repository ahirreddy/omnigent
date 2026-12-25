#if os(macOS)
  import Foundation
  @_cdecl("omnigent_view_testing_clear_earlier_settings")
  func clearEarlierSettings() { TestRunnerSettings.clearEarlierRun() }
  @_cdecl("omnigent_view_testing_apply_environment_defaults")
  func applyEnvironmentDefaults() { TestRunnerSettings.applyEnvironmentDefaults() }
  @_cdecl("omnigent_view_testing_overlay_scroll_bars")
  func overlayScrollBars() { TestRunnerSettings.overlayScrollBars() }
  @_cdecl("omnigent_view_testing_quiet_motion")
  func quietMotion() { TestRunnerSettings.quietMotion() }
  enum TestRunnerSettings {
    static let scrollBarsKey = "AppleShowScrollBars"
    static let scrollBarsWhenScrolling = "WhenScrolling"
    static let environmentDefaultsVariable = "OMNIGENT_TEST_DEFAULTS"
    static let animationsKey = "OmnigentDisableAnimations"
    static var quietMotionSettings: [String: Any] {
      [
        animationsKey: true, "OmnigentReportsPauses": true, "NSWindowResizeTime": 0.001,
        "NSAutomaticWindowAnimationsEnabled": false, "NSScrollAnimationEnabled": false,
      ]
    }
    static func domainToClear(processName: String) -> String? {
      ["swiftpm-testing-helper", "xctest"].contains {
        processName == $0 || (processName.hasPrefix("\($0)-") && processName.count > $0.count + 1)
      } ? processName : nil
    }
    static func clearEarlierRun() {
      if let domain = domainToClear(processName: ProcessInfo.processInfo.processName) {
        UserDefaults.standard.removePersistentDomain(forName: domain)
      }
    }
    private static func mergeArguments(_ entries: [String: Any]) {
      let defaults = UserDefaults.standard
      var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
      arguments.merge(entries) { _, next in next }
      defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }
    static func overlayScrollBars() { mergeArguments([scrollBarsKey: scrollBarsWhenScrolling]) }
    static func environmentDefaults(_ value: String) -> [String: String] {
      value.split(separator: ";").reduce(into: [:]) { settings, pair in
        let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        let key = parts[0].trimmingCharacters(in: .whitespaces)
        if parts.count == 2, !key.isEmpty {
          settings[key] = parts[1].trimmingCharacters(in: .whitespaces)
        }
      }
    }
    static func applyEnvironmentDefaults() {
      if let value = ProcessInfo.processInfo.environment[environmentDefaultsVariable] {
        mergeArguments(environmentDefaults(value))
      }
    }
    static func quietMotion() { mergeArguments(quietMotionSettings) }
  }
#endif
