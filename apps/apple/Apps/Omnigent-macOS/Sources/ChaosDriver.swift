#if DEBUG
  import AppKit
  import Foundation
  import OSLog
  import ObjectiveC
  import OmnigentDesktop
  import OmnigentUIComponents

  struct SplitMix {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var mixed = (state ^ (state >> 30)) &* 0xBF58_476D_1CE4_E5B9
      mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
      return mixed ^ (mixed >> 31)
    }
    mutating func int(below bound: Int) -> Int { bound > 0 ? Int(next() % UInt64(bound)) : 0 }
    var unit: CGFloat { mutating get { CGFloat(next() >> 11) / CGFloat(UInt64(1) << 53) } }
  }

  @MainActor enum ChaosWindows {
    struct NoWindow: Error {}
    static let changes = 7
    static var visibleWindows: [NSWindow] {
      NSApp.windows.filter { $0.isVisible && $0.canBecomeKey }
    }
    static var activeWindow: NSWindow? { NSApp.keyWindow ?? visibleWindows.first }
    static func launch(
      maxAttempts: Int? = nil, log: ChaosLogFile?, onError: String, body: () async throws -> Void
    ) async {
      NSApp.activate()
      do {
        var attempts = 0
        while activeWindow == nil {
          if let maxAttempts, attempts >= maxAttempts { throw NoWindow() }
          attempts += 1
          try await Task.sleep(for: .milliseconds(500))
        }
        try await Task.sleep(for: .seconds(2))
        try await body()
      } catch {
        log?.write("\(onError): \(error)")
        exit(2)
      }
    }
    static func frames() -> String {
      NSApp.windows.filter(\.isVisible).map {
        "\(ChaosLog.describe($0)) \($0.frame) min \($0.minSize) on \($0.screen.map { "\($0.visibleFrame)" } ?? "none")"
      }.joined(separator: "; ")
    }
    static func probeFrames() {
      _ = NotificationCenter.default.addObserver(
        forName: NSWindow.didResizeNotification, object: nil, queue: .main
      ) { note in
        guard let win = note.object as? NSWindow else { return }
        MainActor.assumeIsolated {
          LoopProbe.record("window frame \(win.windowNumber)", "\(win.frame)")
          ChaosLog.recordIfOversized(win)
        }
      }
    }
    static func change(_ win: NSWindow, choice: Int, look: Int, log: (String) -> Void) {
      func act(_ msg: String, _ body: () -> Void) {
        log(msg)
        body()
      }
      switch choice {
      case 0:
        act("window minimize and restore") { win.miniaturize(nil) }
        ChaosInput.after(1) { win.deminiaturize(nil) }
      case 1: act("window zoom") { win.zoom(nil) }
      case 2: act("window full screen") { win.toggleFullScreen(nil) }
      case 3:
        act("window smallest") {
          win.setFrame(CGRect(origin: win.frame.origin, size: smallestSize(of: win)), display: true)
        }
      case 4:
        let looks: [NSAppearance.Name?] = [nil, .aqua, .darkAqua]
        let name = looks[look % looks.count]
        act("appearance \(name?.rawValue ?? "system")") {
          NSApp.appearance = name.flatMap(NSAppearance.init(named:))
        }
      case 5:
        let frame = win.frame
        act("window off screen and back") { win.setFrameOrigin(CGPoint(x: -40_000, y: -40_000)) }
        ChaosInput.after(1) { win.setFrame(frame, display: true) }
      default: act("window new") { ChaosInput.press(.shortcut("n"), [.command, .shift], in: win) }
      }
    }
    static func smallestSize(of win: NSWindow) -> CGSize {
      let box = win.frameRect(forContentRect: CGRect(origin: .zero, size: win.contentMinSize)).size
      return CGSize(
        width: max(win.minSize.width, box.width, 100),
        height: max(
          win.minSize.height, box.height, win.frame.height - win.contentLayoutRect.height + 40))
    }
    nonisolated static func sweepHeights(from start: CGFloat, to end: CGFloat, steps: Int)
      -> [CGFloat]
    {
      let count = max(1, steps)
      return (0...count).map { (start + (end - start) * CGFloat($0) / CGFloat(count)).rounded() }
    }
    static func sweep(_ win: NSWindow, width: CGFloat, heights: [CGFloat], pause: TimeInterval) {
      let top = win.frame.maxY
      for (idx, height) in heights.enumerated() {
        ChaosInput.after(pause * Double(idx)) {
          win.setFrame(
            CGRect(x: win.frame.minX, y: top - height, width: width, height: height), display: true)
        }
      }
    }
  }

  @MainActor final class ChaosDriver {
    private static var shared: ChaosDriver?
    private lazy var toolbar = ChaosToolbarProbe { [weak self] in self?.write($0) }
    private let (seed, steps, interval, pressesUndo): (UInt64, Int, TimeInterval, Bool)
    private let (sessions, serverURL, router, log):
      (
        [String], () -> URL?, DesktopRouter, ChaosLogFile?
      )
    private var (random, step): (SplitMix, Int)
    static func observeToolbar(in window: NSWindow) { shared?.toolbar.observe(window) }

    private init(
      seed: UInt64, defaults: UserDefaults, router: DesktopRouter, serverURL: @escaping () -> URL?
    ) {
      let count =
        defaults.object(forKey: "OmnigentChaosSteps") == nil
        ? 400 : defaults.integer(forKey: "OmnigentChaosSteps")
      let pause = max(
        0.01,
        defaults.object(forKey: "OmnigentChaosInterval") == nil
          ? 0.2 : defaults.double(forKey: "OmnigentChaosInterval"))
      let listed = (defaults.string(forKey: "OmnigentChaosSessions") ?? "")
        .split(separator: ",").map(String.init)
      (self.seed, steps, interval, pressesUndo) = (
        seed, count, pause, defaults.bool(forKey: "OmnigentChaosUndo")
      )
      (sessions, self.serverURL, self.router, log) = (
        listed.isEmpty ? ["demo-notes", "demo-design", "demo-question"] : listed, serverURL, router,
        defaults.string(forKey: "OmnigentChaosLog").flatMap(ChaosLogFile.init)
      )
      (random, step) = (SplitMix(seed: seed), 0)
    }
    static func startIfRequested(router: DesktopRouter, serverURL: @escaping () -> URL?) {
      let defaults = UserDefaults.standard
      guard shared == nil, let seed = defaults.string(forKey: "OmnigentChaos").flatMap(UInt64.init)
      else { return }
      let driver = ChaosDriver(seed: seed, defaults: defaults, router: router, serverURL: serverURL)
      shared = driver
      driver.toolbar.start()
      ChaosLog.startDiagnostics { driver.write($0) }
      Task {
        driver.write(
          "start seed=\(driver.seed) steps=\(driver.steps) sessions=\(driver.sessions.joined(separator: ","))"
        )
        await ChaosWindows.launch(
          maxAttempts: 120, log: driver.log, onError: "STOPPED before the first step"
        ) {
          // Common run-loop modes keep stepping inside modal alerts and menu tracking.
          let timer = Timer(timeInterval: driver.interval, repeats: true) { _ in
            MainActor.assumeIsolated { driver.tick() }
          }
          RunLoop.main.add(timer, forMode: .common)
        }
      }
    }
    private func write(_ line: String) { log?.write(line) }
    private func pick(_ bound: Int) -> Int { random.int(below: bound) }
    private func pick<Item>(_ items: [Item]) -> Item { items[random.int(below: items.count)] }

    private func tick() {
      guard step < steps else {
        write("DONE steps=\(step) windows=\(ChaosWindows.visibleWindows.count)")
        exit(0)
      }
      if let field = ChaosLog.changedEditedField() { write(field) }
      step += 1
      let logStep: (String) -> Void = { [self] in write("\(step) \($0)") }
      guard let win = ChaosWindows.activeWindow else {
        logStep("reopen")
        openSession()
        return
      }
      func doClick(_ kind: String, right: Bool = false, count: Int = 1) {
        let hit = pick(2) == 0 ? ChaosTargets.controls(in: win) : []
        let chosen = hit.isEmpty ? nil : pick(hit)
        let pos = chosen?.point ?? randomPoint(in: win)
        logStep(
          "\(kind) \(Int(pos.x)),\(Int(pos.y)) \(chosen.map { "on \($0.name)" } ?? "") in \(ChaosLog.describe(win))"
        )
        let mods: NSEvent.ModifierFlags = kind == "click" && pick(10) == 0 ? .command : []
        ChaosInput.click(at: pos, in: win, right: right, count: count, modifiers: mods)
      }
      func doPointer(hover hovers: Bool) {
        let (start, end) = (randomPoint(in: win), randomPoint(in: win))
        logStep(
          "\(hovers ? "hover" : "drag") \(Int(start.x)),\(Int(start.y)) to \(Int(end.x)),\(Int(end.y))"
        )
        if hovers {
          ChaosInput.hover(from: start, to: end, steps: 4 + pick(20), in: win)
        } else {
          LoopProbe.quiet(for: 1)
          ChaosInput.drag(from: start, to: end, steps: 4 + pick(12), in: win)
        }
      }
      let actions: [(Int, () -> Void)] = [
        (
          11,
          {
            let items = ChaosMenu.items()
            if items.isEmpty {
              logStep("menu none")
            } else {
              let choice = self.pick(items)
              logStep("menu \(choice.path)")
              DispatchQueue.main.async { choice.menu.performActionForItem(at: choice.index) }
            }
          }
        ),
        (
          16,
          {
            let item = self.pick(ChaosMenu.shortcuts)
            logStep("shortcut \(item.name)")
            ChaosInput.press(item.key, item.modifiers, in: win)
          }
        ),
        (20, { doClick("click") }), (3, { doClick("doubleclick", count: 2) }),
        (3, { doClick("rightclick", right: true) }), (4, { doPointer(hover: false) }),
        (
          11,
          {
            let text = self.pick(ChaosText.snippets) + (self.pick(4) == 0 ? "\r" : "")
            logStep("type \(text.debugDescription), focus \(ChaosLog.focus(in: win))")
            ChaosInput.type(text, in: win)
          }
        ),
        (
          3,
          {
            let text = ChaosText.paste(lines: 1 + self.pick(800), seed: self.random.next())
            logStep("paste \(text.count) characters")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            ChaosInput.press(.shortcut("v"), .command, in: win)
          }
        ),
        (
          9,
          {
            let (name, key) = self.pick(ChaosKey.allNamed)
            let mods: NSEvent.ModifierFlags = self.pick(4) == 0 ? .shift : []
            logStep("key \(name)\(mods.isEmpty ? "" : " shift")")
            ChaosInput.press(key, mods, in: win)
          }
        ),
        (
          11,
          {
            let (pos, upward) = (self.randomPoint(in: win), self.pick(3) != 0)
            let (speed, ticks, coast) = (
              CGFloat(20 + self.pick(400)), 1 + self.pick(30), self.pick(2) == 0
            )
            logStep(
              "scroll \(upward ? "up" : "down") \(Int(speed))x\(ticks)\(coast ? " coasting" : "") at \(Int(pos.x)),\(Int(pos.y)) in \(ChaosLog.describe(win))"
            )
            ChaosInput.scroll(
              at: pos, by: CGVector(dx: 0, dy: upward ? speed : -speed), ticks: ticks,
              momentum: coast, in: win)
          }
        ),
        (3, { self.resize(win, sweep: false) }), (4, { self.openSession() }),
        (
          1,
          {
            let num = self.step
            LoopProbe.quiet(for: 2)
            ChaosWindows.change(win, choice: self.pick(ChaosWindows.changes), look: self.pick(3)) {
              self.write("\(num) \($0)")
            }
          }
        ),
        (4, { doPointer(hover: true) }), (3, { self.compose(in: win) }),
        (3, { self.resize(win, sweep: true) }),
        (3, { ChaosAccessibility.act(in: win, pick: { self.pick($0) }, log: logStep) }),
      ]
      var roll = pick(actions.reduce(0) { $0 + $1.0 })
      for (weight, perform) in actions {
        if roll < weight {
          perform()
          break
        }
        roll -= weight
      }
      if pressesUndo, pick(4) == 0, let active = ChaosWindows.activeWindow {
        logStep("undo, focus \(ChaosLog.focus(in: active))")
        ChaosInput.press(.shortcut("z"), .command, in: active)
      }
    }
    private func randomPoint(in win: NSWindow) -> CGPoint {
      let box = win.contentView?.bounds ?? .zero
      return CGPoint(
        x: random.unit * box.width,
        y: pick(3) == 0 ? box.height - CGFloat(pick(52)) : random.unit * box.height)
    }
    private func resize(_ win: NSWindow, sweep: Bool) {
      guard let scr = (win.screen ?? NSScreen.main)?.visibleFrame else { return }
      let min = ChaosWindows.smallestSize(of: win)
      let width = min.width + random.unit * max(0, scr.width - min.width)
      guard sweep else {
        let height = min.height + random.unit * max(0, scr.height - min.height)
        write("\(step) resize \(Int(width))x\(Int(height))")
        LoopProbe.quiet(for: 1)
        win.setFrame(
          CGRect(x: scr.minX, y: scr.maxY - height, width: width, height: height), display: true,
          animate: pick(4) == 0)
        return
      }
      let tallest = min.height + (0.3 + 0.7 * random.unit) * max(0, scr.height - min.height)
      let (upward, count, roundedWidth) = (pick(2) == 0, 10 + pick(40), width.rounded())
      let heights = ChaosWindows.sweepHeights(
        from: upward ? min.height : tallest, to: upward ? tallest : min.height, steps: count)
      guard let first = heights.first, let last = heights.last else { return }
      let pause = 0.05 + 0.3 * random.unit
      write(
        "\(step) sweep \(Int(roundedWidth)) wide, \(Int(first)) to \(Int(last)) high, \(count) steps \(Int(pause * 1000)) ms apart"
      )
      LoopProbe.quiet(for: pause * Double(heights.count) + 1)
      ChaosWindows.sweep(win, width: roundedWidth, heights: heights, pause: pause)
    }
    private func openSession() {
      if let server = serverURL() {
        let session = pick(sessions)
        write("\(step) session \(session)")
        router.open(.conversation(sessionID: session), onServer: server)
      } else {
        write("\(step) session: no server")
      }
    }
    private func compose(in win: NSWindow) {
      let word = pick(["かんじ", "漢字かな", "한국어", "中文输入法", "ㅎㅏㄴ", "にほんご"])
      let (abandons, pause) = (pick(5) == 0, 0.02 + 0.3 * random.unit)
      write("\(step) compose \(word)\(abandons ? " abandoned" : "")")
      if ChaosInput.compose(word, abandons: abandons, pause: pause, in: win) { return }
      let fields = ChaosTargets.controls(in: win).filter {
        $0.name.hasPrefix("AXTextField") || $0.name.hasPrefix("AXTextArea")
      }
      if fields.isEmpty {
        ChaosInput.press(.shortcut("l"), [.control, .shift], in: win)
      } else {
        let field = pick(fields)
        write("\(step) compose: click \(Int(field.point.x)),\(Int(field.point.y)) on \(field.name)")
        ChaosInput.click(at: field.point, in: win)
      }
      let num = step
      ChaosInput.after(0.2) { [self] in
        if !ChaosInput.compose(word, abandons: abandons, pause: pause, in: win) {
          write("\(num) compose: \(ChaosLog.describeTextFocus(in: win))")
        }
      }
    }
  }

  @MainActor final class ChaosScript {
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
    private let (steps, log, router, serverURL):
      (
        [Step], ChaosLogFile?, DesktopRouter, () -> URL?
      )
    private init(
      steps: [Step], log: ChaosLogFile?, router: DesktopRouter, serverURL: @escaping () -> URL?
    ) { (self.steps, self.log, self.router, self.serverURL) = (steps, log, router, serverURL) }

    nonisolated static func parse(_ text: String) throws(Malformed) -> [Step] {
      var parsed: [Step] = []
      for line in text.split(whereSeparator: \.isNewline) {
        let words = line.split(separator: " ").map(String.init)
        guard let cmd = words.first, !cmd.hasPrefix("#") else { continue }
        let args = Array(words.dropFirst())
        let item: Step? =
          switch (cmd, args.count) {
          case ("session", 1): .session(args[0])
          case ("click", 1): .click(args[0], count: 1)
          case ("doubleclick", 1): .click(args[0], count: 2)
          case ("shortcut", 1...): .shortcut(args.joined(separator: " "), count: 1)
          case ("twice", 1...): .shortcut(args.joined(separator: " "), count: 2)
          case ("wait", 1): TimeInterval(args[0]).map(Step.wait)
          case ("type", 1...):
            .type(args.joined(separator: " ").replacingOccurrences(of: "\\r", with: "\r"))
          case ("resize", 2):
            Double(args[0]).flatMap { wid in Double(args[1]).map { .resize(width: wid, height: $0) }
            }
          case ("key", 1): ChaosKey.scriptKeys[args[0]] != nil ? .key(args[0]) : nil
          case ("scroll", 2):
            Double(args[0]).flatMap { delta in Int(args[1]).map { .scroll(delta: delta, ticks: $0) }
            }
          default: nil
          }
        guard let item else { throw Malformed(line: String(line)) }
        parsed.append(item)
      }
      return parsed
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
      Task {
        await ChaosWindows.launch(log: log, onError: "SCRIPT stopped") {
          for (idx, step) in script.steps.enumerated() {
            log?.write("\(idx + 1) \(step)")
            try await script.perform(step)
            try await Task.sleep(for: .milliseconds(300))
          }
        }
        log?.write("DONE steps=\(script.steps.count) windows=\(NSApp.windows.count)")
        exit(0)
      }
      return true
    }
    private func perform(_ step: Step) async throws {
      switch step {
      case .wait(let seconds):
        try await Task.sleep(for: .seconds(seconds))
        return
      case .session(let id):
        if let server = serverURL() {
          router.open(.conversation(sessionID: id), onServer: server)
        } else {
          log?.write("session: no server")
        }
        return
      default: break
      }
      guard let win = ChaosWindows.activeWindow else {
        log?.write("\(step): no window")
        return
      }
      if !win.isKeyWindow { win.makeKeyAndOrderFront(nil) }
      switch step {
      case .resize(let width, let height):
        win.setFrame(
          CGRect(origin: win.frame.origin, size: CGSize(width: width, height: height)),
          display: true)
      case .click(let ident, let count):
        let controls = ChaosTargets.controls(in: win)
        if let hit = controls.first(where: { $0.name.split(separator: " ").contains("#\(ident)") })
        {
          ChaosInput.click(at: hit.point, in: win, count: count)
        } else {
          let named = controls.map(\.name).filter { $0.contains("#") }.prefix(40)
          log?.write(
            "click: no control \(ident) among \(controls.count) in \(ChaosLog.describe(win)): \(named.joined(separator: "; "))"
          )
        }
      case .shortcut(let name, let count):
        if let item = ChaosMenu.shortcuts.first(where: { $0.name == name }) {
          for _ in 0..<count { ChaosInput.press(item.key, item.modifiers, in: win) }
        } else {
          log?.write("shortcut: no shortcut \(name)")
        }
      case .type(let text): ChaosInput.type(text, in: win)
      case .key(let name):
        if let key = ChaosKey.scriptKeys[name] { ChaosInput.press(key, [], in: win) }
      case .scroll(let delta, let ticks):
        let box = win.contentView?.bounds ?? .zero
        ChaosInput.scroll(
          at: CGPoint(x: box.midX, y: box.midY), by: CGVector(dx: 0, dy: delta), ticks: ticks,
          momentum: true, in: win)
      case .session, .wait: break
      }
      log?.write(
        "\(step), focus \(ChaosLog.focus(in: win)), in \(ChaosLog.describe(win)), key \(win.isKeyWindow)"
      )
    }
  }

  enum ChaosLog {
    nonisolated(unsafe) private static var thrownCount = 0
    @MainActor private static var oversizedWindows = 0
    @MainActor private static var lastEditedField: String?

    static func focus(in win: NSWindow) -> String {
      guard let resp = win.firstResponder else { return "none" }
      let text = resp as? NSTextView
      let holder = text?.isFieldEditor == true ? (text?.delegate as AnyObject?) : resp
      let name = (holder as? NSView)?.accessibilityIdentifier() ?? ""
      let undo = resp.undoManager?.canUndo == true ? " can undo" : ""
      let len = text.map { " \($0.string.utf16.count) long" } ?? ""
      return "\(holder.map { String(describing: type(of: $0)) } ?? "none") \(name)\(len)\(undo)"
    }
    @MainActor static func describe(_ win: NSWindow) -> String {
      let kind = "\(Swift.type(of: win)) level=\(win.level.rawValue) screen=\(win.screen != nil)"
      return win.title.isEmpty ? "<\(kind)>" : "\"\(win.title)\""
    }
    static func startDiagnostics(write: @escaping @MainActor (String) -> Void) {
      NSSetUncaughtExceptionHandler {
        let stack = $0.callStackSymbols.prefix(40).joined(separator: "\n")
        Self.append("EXCEPTION \($0.name.rawValue): \($0.reason ?? "no reason")\n\(stack)\n")
      }
      objc_setExceptionPreprocessor { raw in
        if let exc = raw as? NSException { Self.recordThrown(exc) }
        return raw
      }
      ChaosWindows.probeFrames()
      if let path = UserDefaults.standard.string(forKey: "OmnigentChaosLog") {
        ChaosHangWatch(path: path).start()
      }
      LoopProbe.sink = { write("\($0)\n  \(ChaosWindows.frames())") }
    }
    nonisolated private static func appendStack(_ header: String, limit: Int) {
      let stack = Thread.callStackSymbols.dropFirst(2).prefix(limit).joined(separator: "\n")
      append("\(header)\n\(stack)\n")
    }
    nonisolated private static func recordThrown(_ exc: NSException) {
      unsafe thrownCount += 1
      guard unsafe thrownCount <= 200 else { return }
      appendStack("THROWN \(exc.name.rawValue): \(exc.reason ?? "no reason")", limit: 150)
      if exc.reason?.contains("Update Constraints in Window") == true, Thread.isMainThread {
        append(MainActor.assumeIsolated { viewsNeedingConstraints() })
      }
    }
    @MainActor static func recordIfOversized(_ win: NSWindow) {
      guard let scr = win.screen, win.frame.width > scr.frame.width * 2, oversizedWindows < 5
      else { return }
      oversizedWindows += 1
      appendStack("OVERSIZED \(describe(win)) \(win.frame)", limit: 150)
    }
    nonisolated static func recordNilMenuTitle() {
      appendStack("NIL MENU TITLE", limit: 20)
      if Thread.isMainThread { append(MainActor.assumeIsolated { toolbarItems() }) }
    }
    @MainActor private static func toolbarItems() -> String {
      NSApp.windows.filter(\.isVisible).compactMap { win -> String? in
        guard let bar = win.toolbar else { return nil }
        let rows = bar.items.map { item in
          let lbl = item.value(forKey: "label").map { "\"\($0)\"" } ?? "nil"
          let menu = item.menuFormRepresentation.map { "\"\($0.title)\"" } ?? "nil"
          return
            "  \(item.itemIdentifier.rawValue) label=\(lbl) menu=\(menu) visible=\(item.isVisible)"
        }
        return (["TOOLBAR ITEMS in \(describe(win))"] + rows).joined(separator: "\n")
      }.joined(separator: "\n") + "\n"
    }
    @MainActor private static func viewsNeedingConstraints() -> String {
      var (lines, deepest): ([String], NSView?) = ([], nil)
      func visit(_ view: NSView, depth: Int) {
        guard lines.count < 40 else { return }
        if view.needsUpdateConstraints {
          let type = String(describing: Swift.type(of: view)).prefix(400)
          lines.append(
            "  depth=\(depth) \(Int(view.frame.width))x\(Int(view.frame.height)) \(type)")
          deepest = view
        }
        for subview in view.subviews { visit(subview, depth: depth + 1) }
      }
      for win in NSApp.windows where win.isVisible {
        lines.append("NEEDS CONSTRAINTS in \(describe(win))")
        deepest = nil
        if let frame = unsafe win.contentView?.superview { visit(frame, depth: 0) }
        guard let deepest else { continue }
        let name = { (target: NSView) in
          "\(String(describing: Swift.type(of: target)).prefix(120)) \(target.frame)"
        }
        var (ancestors, cur): ([String], NSView?) = ([], unsafe deepest.superview)
        while let anc = cur {
          ancestors.append("    in " + name(anc))
          cur = unsafe anc.superview
        }
        let ins = deepest.safeAreaInsets
        lines +=
          ["  deepest \(name(deepest)) safeArea=\(ins.top),\(ins.left),\(ins.bottom),\(ins.right)"]
          + deepest.subviews.map { "    child " + name($0) } + ancestors
        lines += NSApp.windows.compactMap(\.toolbar).flatMap(\.items).compactMap { item in
          guard let view = item.view, deepest === view || deepest.isDescendant(of: view) else {
            return nil
          }
          let lbl = item.value(forKey: "label").map { "\($0)" } ?? "nil"
          return "  toolbar item \(item.itemIdentifier.rawValue) label=\"\(lbl)\" "
            + "tip=\"\(item.toolTip ?? "")\" view=\(Swift.type(of: view))"
        }
      }
      return lines.joined(separator: "\n") + "\n"
    }
    @MainActor static func describeTextFocus(in win: NSWindow) -> String {
      let focused = win.firstResponder.map { "\(Swift.type(of: $0))" } ?? "nothing"
      let enabled = ChaosMenu.items().contains { $0.path.hasSuffix("> Focus Composer") }
      return "\(focused) takes no text in \(describe(win)), "
        + "Focus Composer \(enabled ? "enabled" : "disabled")"
    }
    @MainActor static func changedEditedField() -> String? {
      let field: String? = {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor,
          let fld = editor.delegate as? NSTextField, fld.isEditable, let cell = fld.cell,
          cell.usesSingleLineMode || cell.isScrollable
        else { return nil }
        let text = editor.string
        let lines = text.reduce(1) { $1.isNewline ? $0 + 1 : $0 }
        guard lines > 1 || text.utf16.count > SingleLinePasteGuard.maximumLength * 2 else {
          return nil
        }
        return "FIELD \(Swift.type(of: fld)) editor=\(Swift.type(of: editor)) lines=\(lines) "
          + "length=\(text.utf16.count) singleLine=\(cell.usesSingleLineMode) "
          + "scrollable=\(cell.isScrollable) id=\(fld.identifier?.rawValue ?? "")"
      }()
      defer { lastEditedField = field }
      return field == lastEditedField ? nil : field
    }
    nonisolated static func appendFile(_ text: String, at path: String) throws {
      let handle = try FileHandle(forWritingTo: URL(filePath: path))
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: Data(text.utf8))
    }
    nonisolated private static func append(_ text: String) {
      guard let path = UserDefaults.standard.string(forKey: "OmnigentChaosLog") else { return }
      do { try appendFile(text, at: path) } catch {
        FileHandle.standardError.write(Data("chaos log write failed: \(error)\n\(text)".utf8))
      }
    }
  }

  final class ChaosLogFile {
    private static let logger = Logger(subsystem: "ai.omnigent.chaos", category: "driver")
    private let file: FileHandle
    init?(path: String) {
      guard FileManager.default.createFile(atPath: path, contents: nil),
        let file = FileHandle(forWritingAtPath: path)
      else {
        Self.logger.error("Cannot write the chaos log at \(path, privacy: .public)")
        return nil
      }
      self.file = file
    }
    func write(_ line: String) {
      Self.logger.notice("\(line, privacy: .public)")
      do {
        try file.seekToEnd()
        try file.write(contentsOf: Data((line + "\n").utf8))
      } catch {
        Self.logger.error("Chaos log write failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  nonisolated final class ChaosHangWatch: @unchecked Sendable {
    private static let logger = Logger(subsystem: "ai.omnigent.mac.lab", category: "chaos")
    private let (path, lock): (String, NSLock)
    private var lastBeat = Date()
    init(path: String) { (self.path, lock) = (path, NSLock()) }
    func start() {
      HangTrace.isEnabled = true
      Thread.detachNewThread { [self] in
        var (reported, isHung) = (0, false)
        while true {
          // Run-loop block rather than DispatchQueue.main so modal loops still beat.
          CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { [self] in
            lock.withLock { lastBeat = Date() }
          }
          CFRunLoopWakeUp(CFRunLoopGetMain())
          Thread.sleep(forTimeInterval: 1)
          let silent = Date().timeIntervalSince(lock.withLock { lastBeat })
          guard silent >= 20 else {
            isHung = false
            continue
          }
          guard !isHung, reported < 3 else { continue }
          (isHung, reported) = (true, reported + 1)
          let (before, sampleFile) = (HangTrace.passCounts(), "\(path).hang-\(reported).txt")
          let proc = Process()
          (proc.executableURL, proc.arguments, proc.standardOutput, proc.standardError) = (
            URL(filePath: "/usr/bin/sample"),
            ["\(ProcessInfo.processInfo.processIdentifier)", "5", "-file", sampleFile],
            FileHandle.nullDevice, FileHandle.nullDevice
          )
          let sampler = Result {
            try proc.run()
            return proc
          }
          Thread.sleep(forTimeInterval: 5)
          let tail: String
          switch sampler {
          case .success(let running):
            running.waitUntilExit()
            tail = "sample: \(sampleFile), exit \(running.terminationStatus)\n"
          case .failure(let error): tail = "sample failed: \(error.localizedDescription)\n"
          }
          do {
            try ChaosLog.appendFile(
              "HANG main thread silent for \(Int(silent)) s; over the next 5.0 s, \(HangTrace.report(since: before))\n\(tail)",
              at: path)
          } catch {
            Self.logger.error(
              "Chaos log write failed: \(error.localizedDescription, privacy: .public)")
          }
        }
      }
    }
  }

  @MainActor final class ChaosToolbarProbe {
    private let write: (String) -> Void
    private var (depth, observers): (Int, [ObjectIdentifier: NSKeyValueObservation]) = (0, [:])
    init(write: @escaping (String) -> Void) { self.write = write }
    func start() {
      for win in NSApp.windows { observe(win) }
      let center = NotificationCenter.default
      for name in [NSWindow.didBecomeKeyNotification, NSWindow.didUpdateNotification] {
        _ = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
          if let win = note.object as? NSWindow { MainActor.assumeIsolated { self?.observe(win) } }
        }
      }
      _ = center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) {
        [weak self] note in
        if let win = note.object as? NSWindow {
          MainActor.assumeIsolated { self?.observers[ObjectIdentifier(win)] = nil }
        }
      }
    }
    func observe(_ win: NSWindow) {
      let id = ObjectIdentifier(win)
      guard observers[id] == nil else { return }
      observers[id] = win.observe(\.toolbar, options: [.prior, .old, .new]) {
        [weak self] win, change in
        let (prior, old, new) = (
          change.isPrior, change.oldValue.flatMap { $0 }, change.newValue.flatMap { $0 }
        )
        MainActor.assumeIsolated {
          guard let self else { return }
          guard !prior else {
            self.depth += 1
            return
          }
          let desc = { (bar: NSToolbar?) in
            bar.map { "\($0.identifier) items=\($0.items.count)" } ?? "none"
          }
          var line =
            "TOOLBAR depth=\(self.depth) window=\"\(win.title)\" sheet=\(win.attachedSheet != nil) \(desc(old)) -> \(desc(new))"
          if self.depth > 1 {
            line += "\n" + Thread.callStackSymbols.prefix(60).joined(separator: "\n")
          }
          self.write(line)
          self.depth -= 1
        }
      }
    }
  }
#endif
