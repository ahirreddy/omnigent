#if os(macOS)
  import Foundation
  import OmnigentViewTestingBootstrap
  @_cdecl("omnigent_view_testing_install_runner_loop_shield")
  func installRunnerLoopShield() { RunnerLoopShield.install() }
  enum RunnerLoopShield {
    static var isRequested: Bool { omnigent_view_testing_shield_requested() == 1 }
    static func install() {
      let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent(), 0, 0, 0) { _ in
        guard isDirectlyOnRunnerLoop(callStack: Thread.callStackSymbols) else {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { install() }
          return
        }
        while CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, false) != .finished {}
      }
      CFRunLoopAddTimer(CFRunLoopGetMain(), timer, .defaultMode)
    }
    static func isDirectlyOnRunnerLoop(callStack: [String]) -> Bool {
      callStack.contains { $0.contains("swift_task_asyncMainDrainQueue") }
        && !callStack.contains { $0.contains("SERVICING_THE_MAIN_DISPATCH_QUEUE") }
    }
  }
#endif
