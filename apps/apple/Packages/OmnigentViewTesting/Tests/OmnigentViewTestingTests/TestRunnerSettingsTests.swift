#if os(macOS)
  import Foundation
  import Testing

  @testable import OmnigentViewTesting

  @Suite("Test runner settings")
  struct TestRunnerSettingsTests {
    @Test("only a test runner's own settings domain is cleared")
    func domainSelection() {
      #expect(TestRunnerSettings.domainToClear(processName: "Omnigent") == nil)
      #expect(TestRunnerSettings.domainToClear(processName: "swiftpm-testing-helper2") == nil)
      #expect(
        TestRunnerSettings.domainToClear(processName: "swiftpm-testing-helper")
          == "swiftpm-testing-helper")
      #expect(TestRunnerSettings.domainToClear(processName: "xctest") == "xctest")
    }

    @Test("environment defaults parse key=value pairs and skip malformed entries")
    func environmentDefaults() {
      let parsed = TestRunnerSettings.environmentDefaults(
        "omnigent:message-text=textkit; other = a=b;novalue;=orphan;empty=")
      #expect(parsed == ["omnigent:message-text": "textkit", "other": "a=b", "empty": ""])
      #expect(TestRunnerSettings.environmentDefaults("").isEmpty)
    }
  }
#endif
