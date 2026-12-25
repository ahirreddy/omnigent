#if DEBUG
  import AppKit
  import OmnigentDesktop
  import OmnigentUIComponents

  @MainActor
  final class ChaosDriver {
    private static var shared: ChaosDriver?
    private static let demoSessions = ["demo-notes", "demo-design", "demo-question"]
    private static let weightedActions: [(Action, Int)] = [
      (.menu, 11), (.shortcut, 16), (.click, 20), (.doubleClick, 3), (.rightClick, 3), (.drag, 4),
      (.type, 11), (.paste, 3), (.key, 9), (.scroll, 11), (.resize, 3), (.session, 4),
      (.window, 1), (.hover, 4), (.compose, 3), (.sweep, 3), (.accessibility, 3),
    ]
    private lazy var toolbar = ChaosToolbarProbe { [weak self] in self?.write($0) }
    private var random: SplitMix
    private let seed: UInt64
    private let steps: Int
    private let interval: TimeInterval
    private let sessions: [String]
    private let serverURL: () -> URL?
    private let router: DesktopRouter
    private let log: ChaosLogFile?
    private let pressesUndo: Bool
    private var step = 0

    static func observeToolbar(in window: NSWindow) { shared?.toolbar.observe(window) }

    private init(
      seed: UInt64, defaults: UserDefaults, router: DesktopRouter, serverURL: @escaping () -> URL?
    ) {
      self.seed = seed
      random = SplitMix(seed: seed)
      (self.router, self.serverURL) = (router, serverURL)
      steps =
        defaults.object(forKey: "OmnigentChaosSteps") == nil
        ? 400 : defaults.integer(forKey: "OmnigentChaosSteps")
      interval = max(
        0.01,
        defaults.object(forKey: "OmnigentChaosInterval") == nil
          ? 0.2 : defaults.double(forKey: "OmnigentChaosInterval"))
      let listed = (defaults.string(forKey: "OmnigentChaosSessions") ?? "")
        .split(separator: ",").map(String.init)
      sessions = listed.isEmpty ? Self.demoSessions : listed
      log = defaults.string(forKey: "OmnigentChaosLog").flatMap(ChaosLogFile.init)
      pressesUndo = defaults.bool(forKey: "OmnigentChaosUndo")
    }
    static func startIfRequested(router: DesktopRouter, serverURL: @escaping () -> URL?) {
      let defaults = UserDefaults.standard
      guard shared == nil, let seed = defaults.string(forKey: "OmnigentChaos").flatMap(UInt64.init)
      else { return }
      let driver = ChaosDriver(seed: seed, defaults: defaults, router: router, serverURL: serverURL)
      shared = driver
      driver.toolbar.start()
      ChaosLog.startDiagnostics { driver.write($0) }
      Task { await driver.run() }
    }
    private func write(_ line: String) { log?.write(line) }
    private func pick(_ bound: Int) -> Int { random.int(below: bound) }
    private func pick<Item>(_ items: [Item]) -> Item { items[random.int(below: items.count)] }

    private func run() async {
      write("start seed=\(seed) steps=\(steps) sessions=\(sessions.joined(separator: ","))")
      NSApp.activate()
      do {
        try await ChaosWindows.waitForWindow(maxAttempts: 120)
        try await Task.sleep(for: .seconds(2))
      } catch {
        write("STOPPED before the first step: \(error)")
        exit(2)
      }
      // Common run-loop modes keep stepping inside modal alerts and menu tracking.
      let timer = Timer(timeInterval: interval, repeats: true) { [self] _ in
        MainActor.assumeIsolated { tick() }
      }
      RunLoop.main.add(timer, forMode: .common)
    }
    private func tick() {
      guard step < steps else {
        write("DONE steps=\(step) windows=\(ChaosWindows.visibleWindows.count)")
        exit(0)
      }
      if let field = ChaosLog.changedEditedField() { write(field) }
      step += 1
      performStep()
    }
    private enum Action {
      case menu, shortcut, click, doubleClick, rightClick, drag, type, paste, key, scroll, resize
      case session, window, hover, compose, sweep, accessibility
    }
    private func performStep() {
      guard let window = ChaosWindows.activeWindow else {
        write("\(step) reopen")
        openSession()
        return
      }
      let action = pickAction()
      switch action {
      case .menu:
        let items = ChaosMenu.items()
        if items.isEmpty {
          write("\(step) menu none")
        } else {
          let choice = pick(items)
          write("\(step) menu \(choice.path)")
          DispatchQueue.main.async { choice.menu.performActionForItem(at: choice.index) }
        }
      case .shortcut:
        let shortcut = pick(ChaosMenu.shortcuts)
        write("\(step) shortcut \(shortcut.name)")
        ChaosInput.press(shortcut.key, shortcut.modifiers, in: window)
      case .key:
        let (name, key) = pick(ChaosKey.allNamed)
        let modifiers: NSEvent.ModifierFlags = pick(4) == 0 ? .shift : []
        write("\(step) key \(name)\(modifiers.isEmpty ? "" : " shift")")
        ChaosInput.press(key, modifiers, in: window)
      case .drag, .hover: drag(in: window, hovers: action == .hover)
      case .accessibility:
        ChaosAccessibility.act(in: window, pick: { pick($0) }, log: { write("\(step) \($0)") })
      case .click, .doubleClick, .rightClick: click(action, in: window)
      case .type:
        let text = pick(ChaosText.snippets) + (pick(4) == 0 ? "\r" : "")
        write("\(step) type \(text.debugDescription), focus \(ChaosLog.focus(in: window))")
        ChaosInput.type(text, in: window)
      case .paste:
        let text = ChaosText.paste(lines: 1 + pick(800), seed: random.next())
        write("\(step) paste \(text.count) characters")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        ChaosInput.press(.shortcut("v"), .command, in: window)
      case .compose: compose(in: window)
      case .scroll: scroll(in: window)
      case .resize: resize(window)
      case .session: openSession()
      case .sweep: sweepHeight(window)
      case .window:
        let (choice, currentStep) = (pick(ChaosWindows.changes), step)
        LoopProbe.quiet(for: 2)
        ChaosWindows.change(window, choice: choice, look: pick(3)) { write("\(currentStep) \($0)") }
      }
      if pressesUndo, pick(4) == 0, let active = ChaosWindows.activeWindow {
        write("\(step) undo, focus \(ChaosLog.focus(in: active))")
        ChaosInput.press(.shortcut("z"), .command, in: active)
      }
    }
    private func pickAction() -> Action {
      var roll = pick(Self.weightedActions.reduce(0) { $0 + $1.1 })
      for (action, weight) in Self.weightedActions {
        if roll < weight { return action }
        roll -= weight
      }
      return .click
    }
    private func randomPoint(in window: NSWindow) -> CGPoint {
      let bounds = window.contentView?.bounds ?? .zero
      let pointY = pick(3) == 0 ? bounds.height - CGFloat(pick(52)) : random.unit * bounds.height
      return CGPoint(x: random.unit * bounds.width, y: pointY)
    }
    private func click(_ action: Action, in window: NSWindow) {
      var (point, target) = (CGPoint.zero, "")
      if pick(2) == 0 {
        let controls = ChaosTargets.controls(in: window)
        if !controls.isEmpty {
          let control = pick(controls)
          (point, target) = (control.point, "on \(control.name)")
        }
      }
      if target.isEmpty { point = randomPoint(in: window) }
      write(
        "\(step) \("\(action)".lowercased()) \(Int(point.x)),\(Int(point.y)) \(target) in \(ChaosLog.describe(window))"
      )
      switch action {
      case .doubleClick: ChaosInput.click(at: point, in: window, count: 2)
      case .rightClick: ChaosInput.click(at: point, in: window, right: true)
      default: ChaosInput.click(at: point, in: window, modifiers: pick(10) == 0 ? .command : [])
      }
    }
    private func drag(in window: NSWindow, hovers: Bool) {
      let (start, end) = (randomPoint(in: window), randomPoint(in: window))
      write(
        "\(step) \(hovers ? "hover" : "drag") \(Int(start.x)),\(Int(start.y)) to \(Int(end.x)),\(Int(end.y))"
      )
      if hovers {
        ChaosInput.hover(from: start, to: end, steps: 4 + pick(20), in: window)
      } else {
        LoopProbe.quiet(for: 1)
        ChaosInput.drag(from: start, to: end, steps: 4 + pick(12), in: window)
      }
    }
    private func scroll(in window: NSWindow) {
      let (point, upward) = (randomPoint(in: window), pick(3) != 0)
      let speed = CGFloat(20 + pick(400))
      let (ticks, momentum) = (1 + pick(30), pick(2) == 0)
      write(
        "\(step) scroll \(upward ? "up" : "down") \(Int(speed))x\(ticks)\(momentum ? " coasting" : "")"
          + " at \(Int(point.x)),\(Int(point.y)) in \(ChaosLog.describe(window))")
      ChaosInput.scroll(
        at: point, by: CGVector(dx: 0, dy: upward ? speed : -speed), ticks: ticks,
        momentum: momentum, in: window)
    }
    private func randomWidth(for window: NSWindow) -> (
      screen: CGRect, minimum: CGSize, width: CGFloat
    )? {
      guard let screen = (window.screen ?? NSScreen.main)?.visibleFrame else { return nil }
      let minimum = ChaosWindows.smallestSize(of: window)
      return (screen, minimum, minimum.width + random.unit * max(0, screen.width - minimum.width))
    }
    private func resize(_ window: NSWindow) {
      guard let (screen, minimum, width) = randomWidth(for: window) else { return }
      let height = minimum.height + random.unit * max(0, screen.height - minimum.height)
      write("\(step) resize \(Int(width))x\(Int(height))")
      LoopProbe.quiet(for: 1)
      window.setFrame(
        CGRect(x: screen.minX, y: screen.maxY - height, width: width, height: height),
        display: true, animate: pick(4) == 0)
    }
    private func openSession() {
      guard let server = serverURL() else {
        write("\(step) session: no server")
        return
      }
      let session = pick(sessions)
      write("\(step) session \(session)")
      router.open(.conversation(sessionID: session), onServer: server)
    }
    private func compose(in window: NSWindow) {
      let word = pick(["かんじ", "漢字かな", "한국어", "中文输入法", "ㅎㅏㄴ", "にほんご"])
      let (abandons, pause) = (pick(5) == 0, 0.02 + 0.3 * random.unit)
      write("\(step) compose \(word)\(abandons ? " abandoned" : "")")
      if ChaosInput.compose(word, abandons: abandons, pause: pause, in: window) { return }
      let fields = ChaosTargets.textControls(in: window)
      if fields.isEmpty {
        ChaosInput.press(.shortcut("l"), [.control, .shift], in: window)
      } else {
        let field = pick(fields)
        write("\(step) compose: click \(Int(field.point.x)),\(Int(field.point.y)) on \(field.name)")
        ChaosInput.click(at: field.point, in: window)
      }
      let currentStep = step
      ChaosInput.after(0.2) { [self] in
        if !ChaosInput.compose(word, abandons: abandons, pause: pause, in: window) {
          write("\(currentStep) compose: \(ChaosLog.describeTextFocus(in: window))")
        }
      }
    }
    private func sweepHeight(_ window: NSWindow) {
      guard let (screen, minimum, rawWidth) = randomWidth(for: window) else { return }
      let width = rawWidth.rounded()
      let tallest =
        minimum.height + (0.3 + 0.7 * random.unit) * max(0, screen.height - minimum.height)
      let (upward, steps) = (pick(2) == 0, 10 + pick(40))
      let heights = ChaosWindows.sweepHeights(
        from: upward ? minimum.height : tallest, to: upward ? tallest : minimum.height, steps: steps
      )
      guard let first = heights.first, let last = heights.last else { return }
      let pause = 0.05 + 0.3 * random.unit
      write(
        "\(step) sweep \(Int(width)) wide, \(Int(first)) to \(Int(last)) high, "
          + "\(steps) steps \(Int(pause * 1000)) ms apart")
      LoopProbe.quiet(for: pause * Double(heights.count) + 1)
      ChaosWindows.sweep(window, width: width, heights: heights, pause: pause)
    }
  }
#endif
