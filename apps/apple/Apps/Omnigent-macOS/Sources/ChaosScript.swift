#if DEBUG
  import AppKit
  import OmnigentDesktop

  @MainActor
  final class ChaosScript {
    enum Step: Equatable {
      case session(String)
      case resize(width: CGFloat, height: CGFloat)
      case click(String, count: Int)
      case wait(TimeInterval)
      case shortcut(String, count: Int)
      case type(String)
      case key(String)
      case scroll(delta: CGFloat, ticks: Int)
    }
    struct Malformed: Error, Equatable { let line: String }
    private static var shared: ChaosScript?
    private static let pause: Duration = .milliseconds(300)
    private let steps: [Step]
    private let log: ChaosLogFile?
    private let router: DesktopRouter
    private let serverURL: () -> URL?

    private init(
      steps: [Step], log: ChaosLogFile?, router: DesktopRouter, serverURL: @escaping () -> URL?
    ) { (self.steps, self.log, self.router, self.serverURL) = (steps, log, router, serverURL) }

    nonisolated static func parse(_ text: String) throws(Malformed) -> [Step] {
      var steps: [Step] = []
      for line in text.split(whereSeparator: \.isNewline) {
        let words = line.split(separator: " ").map(String.init)
        guard let command = words.first, !command.hasPrefix("#") else { continue }
        guard let step = step(command, Array(words.dropFirst())) else {
          throw Malformed(line: String(line))
        }
        steps.append(step)
      }
      return steps
    }
    nonisolated private static func step(_ command: String, _ args: [String]) -> Step? {
      switch (command, args.count) {
      case ("session", 1): .session(args[0])
      case ("click", 1): .click(args[0], count: 1)
      case ("doubleclick", 1): .click(args[0], count: 2)
      case ("shortcut", 1...): .shortcut(args.joined(separator: " "), count: 1)
      case ("twice", 1...): .shortcut(args.joined(separator: " "), count: 2)
      case ("wait", 1): TimeInterval(args[0]).map(Step.wait)
      case ("type", 1...):
        .type(args.joined(separator: " ").replacingOccurrences(of: "\\r", with: "\r"))
      case ("resize", 2):
        Double(args[0]).flatMap { width in Double(args[1]).map { .resize(width: width, height: $0) }
        }
      case ("key", 1): ChaosKey.scriptKeys[args[0]] != nil ? .key(args[0]) : nil
      case ("scroll", 2):
        Double(args[0]).flatMap { delta in Int(args[1]).map { .scroll(delta: delta, ticks: $0) } }
      default: nil
      }
    }
    static func startIfRequested(router: DesktopRouter, serverURL: @escaping () -> URL?) -> Bool {
      let defaults = UserDefaults.standard
      guard shared == nil, let path = defaults.string(forKey: "OmnigentChaosScript") else {
        return false
      }
      let log = defaults.string(forKey: "OmnigentChaosLog").flatMap(ChaosLogFile.init)
      let steps: [Step]
      do { steps = try parse(try String(contentsOfFile: path, encoding: .utf8)) } catch {
        log?.write("SCRIPT \(path) cannot run: \(error)")
        exit(2)
      }
      let script = ChaosScript(steps: steps, log: log, router: router, serverURL: serverURL)
      shared = script
      ChaosLog.startDiagnostics { log?.write($0) }
      Task { await script.run() }
      return true
    }
    private func run() async {
      NSApp.activate()
      do {
        try await ChaosWindows.waitForWindow()
        try await Task.sleep(for: .seconds(2))
        for (number, step) in steps.enumerated() {
          log?.write("\(number + 1) \(step)")
          try await perform(step)
          try await Task.sleep(for: Self.pause)
        }
      } catch {
        log?.write("SCRIPT stopped: \(error)")
        exit(2)
      }
      log?.write("DONE steps=\(steps.count) windows=\(NSApp.windows.count)")
      exit(0)
    }
    private func perform(_ step: Step) async throws {
      switch step {
      case .wait(let seconds): try await Task.sleep(for: .seconds(seconds))
      case .session(let id):
        guard let server = serverURL() else {
          log?.write("session: no server")
          return
        }
        router.open(.conversation(sessionID: id), onServer: server)
      case .resize, .click, .shortcut, .type, .key, .scroll:
        guard let window = ChaosWindows.activeWindow else {
          log?.write("\(step): no window")
          return
        }
        if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
        act(step, in: window)
        log?.write(
          "\(step), focus \(ChaosLog.focus(in: window)), in \(ChaosLog.describe(window)),"
            + " key \(window.isKeyWindow)")
      }
    }
    private func act(_ step: Step, in window: NSWindow) {
      switch step {
      case .resize(let width, let height):
        var frame = window.frame
        frame.size = CGSize(width: width, height: height)
        window.setFrame(frame, display: true)
      case .click(let identifier, let count):
        let controls = ChaosTargets.controls(in: window)
        guard
          let control = controls.first(where: {
            $0.name.split(separator: " ").contains("#\(identifier)")
          })
        else {
          let named = controls.map(\.name).filter { $0.contains("#") }.prefix(40)
          log?.write(
            "click: no control \(identifier) among \(controls.count) in "
              + "\(ChaosLog.describe(window)): \(named.joined(separator: "; "))")
          return
        }
        ChaosInput.click(at: control.point, in: window, count: count)
      case .shortcut(let name, let count):
        guard let shortcut = ChaosMenu.shortcuts.first(where: { $0.name == name }) else {
          log?.write("shortcut: no shortcut \(name)")
          return
        }
        for _ in 0..<count { ChaosInput.press(shortcut.key, shortcut.modifiers, in: window) }
      case .type(let text): ChaosInput.type(text, in: window)
      case .key(let name):
        if let key = ChaosKey.scriptKeys[name] { ChaosInput.press(key, [], in: window) }
      case .scroll(let delta, let ticks):
        let bounds = window.contentView?.bounds ?? .zero
        ChaosInput.scroll(
          at: CGPoint(x: bounds.midX, y: bounds.midY), by: CGVector(dx: 0, dy: delta),
          ticks: ticks, momentum: true, in: window)
      case .session, .wait: break
      }
    }
  }
#endif
