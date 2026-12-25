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
      let driver = PerfDriver()
      shared = driver
      let actions: [(String, @MainActor () -> Void)] = [
        ("scroll", { driver.startScroll(atX: 0.5) }),
        ("scroll.leading", { driver.startScroll(atX: 1.0 / 6) }),
        ("type", { driver.type(intoLowest: true) }),
        ("type.top", { driver.type(intoLowest: false) }),
        ("keyboard", { driver.toggleKeyboard() }), ("rotate", { driver.rotate() }),
        ("sidebar", { driver.toggleSidebar() }),
      ]
      for (name, action) in actions {
        DarwinNotifications.observe("ai.omnigent.perf.\(name)") {
          logger.notice("action \(name, privacy: .public)")
          action()
        }
      }
    }
    private var keyWindow: UIWindow? {
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .flatMap(\.windows).first(where: \.isKeyWindow)
    }
    private func startScroll(atX fraction: CGFloat) {
      guard let win = keyWindow else { return }
      let pos = CGPoint(x: win.bounds.width * fraction, y: win.bounds.midY)
      var candidate = win.hitTest(pos, with: nil)
      while let cur = candidate {
        if let scr = cur as? UIScrollView, scr.contentSize.height > scr.bounds.height + 1 { break }
        candidate = cur.superview
      }
      guard let scrollView = candidate as? UIScrollView else {
        Self.logger.error("No scroll view at \(pos.debugDescription, privacy: .public)")
        return
      }
      scroll = Scroll(view: scrollView, speed: 2400, phaseEnd: CACurrentMediaTime() + 3, isUp: true)
      guard link == nil else { return }
      let displayLink = CADisplayLink(target: self, selector: #selector(step(_:)))
      displayLink.preferredFrameRateRange = CAFrameRateRange(
        minimum: 60, maximum: 120, preferred: 120)
      displayLink.add(to: .main, forMode: .common)
      link = displayLink
    }
    @objc private func step(_ link: CADisplayLink) {
      guard var scroll else {
        link.invalidate()
        self.link = nil
        return
      }
      let view = scroll.view
      let top = -view.adjustedContentInset.top
      let bottom = max(
        top, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
      let delta = scroll.speed * (link.targetTimestamp - link.timestamp) * (scroll.isUp ? -1 : 1)
      view.contentOffset.y = min(max(view.contentOffset.y + delta, top), bottom)
      if CACurrentMediaTime() >= scroll.phaseEnd {
        guard scroll.isUp else {
          self.scroll = nil
          return
        }
        (scroll.isUp, scroll.phaseEnd) = (false, CACurrentMediaTime() + 3)
      }
      self.scroll = scroll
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
          ?? firstController(includePresented: true) { ctrl -> UIView? in
            guard let search = ctrl.navigationItem.searchController else { return nil }
            search.isActive = true
            return search.searchBar.searchTextField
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
        if includePresented, let presented = next.presentedViewController {
          queue.append(presented)
        }
      }
      return nil
    }
    private func toggleKeyboard() {
      let inputs = textInputs()
      if let focused = inputs.first(where: \.isFirstResponder) {
        focused.resignFirstResponder()
      } else if let composer = inputs.last {
        composer.becomeFirstResponder()
      } else {
        Self.logger.error("No text input to focus")
      }
    }
    static func requestedSession() -> String? {
      let file = FileManager.default.temporaryDirectory.appending(path: "perf-link.txt")
      do {
        return try String(contentsOf: file, encoding: .utf8)
          .trimmingCharacters(in: .whitespacesAndNewlines)
      } catch {
        logger.error("No session to open: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
    private func rotate() {
      guard let scene = keyWindow?.windowScene else { return }
      let target: UIInterfaceOrientationMask =
        scene.effectiveGeometry.interfaceOrientation.isLandscape ? .portrait : .landscapeRight
      scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { @Sendable error in
        Self.logger.error("Rotation refused: \(error.localizedDescription, privacy: .public)")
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
