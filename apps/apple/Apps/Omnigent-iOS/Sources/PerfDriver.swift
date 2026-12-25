#if DEBUG
  import OSLog
  import OmnigentPlatform
  import UIKit

  @MainActor final class PerfDriver: NSObject {
    static let launchArgument = "OmnigentPerfDriver"
    private static var shared: PerfDriver?
    nonisolated private static let logger = Logger(
      subsystem: FrameMonitor.subsystem, category: "driver")
    private struct Scroll {
      let (view, speed): (UIScrollView, CGFloat)
      var (phaseEnd, isUp): (CFTimeInterval, Bool)
    }
    private var (scroll, link): (Scroll?, CADisplayLink?) = (nil, nil)
    static func startIfRequested() {
      guard shared == nil, UserDefaults.standard.bool(forKey: launchArgument) else { return }
      let drv = PerfDriver()
      shared = drv
      let acts: [(String, @MainActor () -> Void)] = [
        ("scroll", { drv.startScroll(atX: 0.5) }),
        ("scroll.leading", { drv.startScroll(atX: 1.0 / 6) }),
        ("type", { drv.type(intoLowest: true) }), ("type.top", { drv.type(intoLowest: false) }),
        ("keyboard", { drv.toggleKeyboard() }), ("rotate", { drv.rotate() }),
        ("sidebar", { drv.toggleSidebar() }),
      ]
      for (name, act) in acts {
        DarwinNotifications.observe("ai.omnigent.perf.\(name)") {
          logger.notice("action \(name, privacy: .public)")
          act()
        }
      }
    }
    private var keyWindow: UIWindow? {
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        .first(where: \.isKeyWindow)
    }
    private func startScroll(atX fraction: CGFloat) {
      guard let win = keyWindow else { return }
      let pos = CGPoint(x: win.bounds.width * fraction, y: win.bounds.midY)
      var cur = win.hitTest(pos, with: nil)
      while let view = cur {
        if let scr = view as? UIScrollView, scr.contentSize.height > scr.bounds.height + 1 { break }
        cur = view.superview
      }
      guard let scr = cur as? UIScrollView else {
        Self.logger.error("No scroll view at \(pos.debugDescription, privacy: .public)")
        return
      }
      scroll = Scroll(view: scr, speed: 2400, phaseEnd: CACurrentMediaTime() + 3, isUp: true)
      guard link == nil else { return }
      let dlnk = CADisplayLink(target: self, selector: #selector(step(_:)))
      dlnk.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
      dlnk.add(to: .main, forMode: .common)
      link = dlnk
    }
    @objc private func step(_ link: CADisplayLink) {
      guard var scr = scroll else {
        link.invalidate()
        self.link = nil
        return
      }
      let view = scr.view
      let top = -view.adjustedContentInset.top
      let bot = max(
        top, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
      let dlt = scr.speed * (link.targetTimestamp - link.timestamp) * (scr.isUp ? -1 : 1)
      view.contentOffset.y = min(max(view.contentOffset.y + dlt, top), bot)
      if CACurrentMediaTime() >= scr.phaseEnd {
        guard scr.isUp else {
          scroll = nil
          return
        }
        (scr.isUp, scr.phaseEnd) = (false, CACurrentMediaTime() + 3)
      }
      scroll = scr
    }
    private func textInputs() -> [UIView] {
      guard let win = keyWindow else { return [] }
      var (found, stack): ([UIView], [UIView]) = ([], [win])
      while let view = stack.popLast() {
        if view.isHidden || view.alpha < 0.01 { continue }
        if (view as? UITextView)?.isEditable == true || view is UITextField {
          let mid = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: win)
          if win.hitTest(mid, with: nil)?.isDescendant(of: view) == true { found.append(view) }
          continue
        }
        stack.append(contentsOf: view.subviews)
      }
      return found.sorted {
        $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY
      }
    }
    private func type(intoLowest: Bool) {
      let inputs = textInputs()
      let found =
        intoLowest
        ? inputs.last
        : inputs.first
          ?? firstController(includePresented: true) { ctl -> UIView? in
            guard let srch = ctl.navigationItem.searchController else { return nil }
            srch.isActive = true
            return srch.searchBar.searchTextField
          }
      guard let input = found as? (any UIView & UIKeyInput) else {
        Self.logger.error("No text input to type into")
        return
      }
      input.becomeFirstResponder()
      Task { @MainActor in
        do {
          for char in "measure the composer" {
            try await Task.sleep(for: .milliseconds(80))
            input.insertText(String(char))
          }
          for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(80))
            input.deleteBackward()
          }
        } catch {
          Self.logger.error("Typing stopped: \(error.localizedDescription, privacy: .public)")
        }
      }
    }
    private func firstController<Result>(
      includePresented: Bool = false, _ match: (UIViewController) -> Result?
    ) -> Result? {
      var queue = keyWindow?.rootViewController.map { [$0] } ?? []
      while !queue.isEmpty {
        let next = queue.removeFirst()
        if let hit = match(next) { return hit }
        queue.append(contentsOf: next.children)
        if includePresented, let pres = next.presentedViewController { queue.append(pres) }
      }
      return nil
    }
    private func toggleKeyboard() {
      let inputs = textInputs()
      if let foc = inputs.first(where: \.isFirstResponder) {
        foc.resignFirstResponder()
      } else if let comp = inputs.last {
        comp.becomeFirstResponder()
      } else {
        Self.logger.error("No text input to focus")
      }
    }
    static func requestedSession() -> String? {
      let file = FileManager.default.temporaryDirectory.appending(path: "perf-link.txt")
      do {
        return try String(contentsOf: file, encoding: .utf8).trimmingCharacters(
          in: .whitespacesAndNewlines)
      } catch {
        logger.error("No session to open: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
    private func rotate() {
      guard let scn = keyWindow?.windowScene else { return }
      let tgt: UIInterfaceOrientationMask =
        scn.effectiveGeometry.interfaceOrientation.isLandscape ? .portrait : .landscapeRight
      scn.requestGeometryUpdate(.iOS(interfaceOrientations: tgt)) { @Sendable err in
        Self.logger.error("Rotation refused: \(err.localizedDescription, privacy: .public)")
      }
    }
    private func toggleSidebar() {
      guard let split = firstController({ $0 as? UISplitViewController }) else {
        Self.logger.error("No split view to resize")
        return
      }
      guard !split.isCollapsed else { return }
      let shown = split.displayMode != .secondaryOnly
      UIView.animate(withDuration: 0.35) {
        if shown { split.hide(.primary) } else { split.show(.primary) }
      }
    }
  }
#endif
