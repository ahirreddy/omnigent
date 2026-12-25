#if DEBUG
  import AppKit

  @MainActor
  enum ChaosAccessibility {
    struct Action {
      let name: String
      let perform: @MainActor () -> Void
    }

    static func actions(of element: any NSAccessibilityProtocol) -> [Action] {
      guard let object = element as? NSObject else { return [] }
      var actions: [Action] = []
      if object.responds(to: NSSelectorFromString("accessibilityPerformPress")),
        (element as? ChaosLegacyElement)?.offersPress != false
      {
        actions.append(Action(name: "press") { _ = element.accessibilityPerformPress() })
      }
      let adjustable: Set<NSAccessibility.Role> = [.slider, .incrementor, .scrollBar]
      if let role = element.accessibilityRole(), adjustable.contains(role) {
        actions.append(Action(name: "increment") { _ = element.accessibilityPerformIncrement() })
        actions.append(Action(name: "decrement") { _ = element.accessibilityPerformDecrement() })
      }
      if object.responds(to: NSSelectorFromString("accessibilityCustomActions")) {
        for custom in element.accessibilityCustomActions() ?? [] {
          actions.append(Action(name: "custom \"\(custom.name)\"") { perform(custom) })
        }
      }
      return actions
    }

    static func act(in window: NSWindow, pick: (Int) -> Int, log: (String) -> Void) {
      let controls = ChaosTargets.controls(in: window)
      guard !controls.isEmpty else {
        log(
          "accessibility: no controls in \(ChaosLog.describe(window)), visible \(window.isVisible), "
            + ChaosTargets.census(of: window))
        return
      }
      for _ in 0..<10 {
        let control = controls[pick(controls.count)]
        let offered = actions(of: control.element)
        guard !offered.isEmpty else { continue }
        let action = offered[pick(offered.count)]
        log("accessibility \(action.name) on \(control.name) in \(ChaosLog.describe(window))")
        DispatchQueue.main.async { action.perform() }
        return
      }
      log("accessibility: no actions")
    }

    private static func perform(_ custom: NSAccessibilityCustomAction) {
      if let handler = custom.handler {
        _ = handler()
      } else if let target = custom.target as? NSObject, let selector = custom.selector,
        target.responds(to: selector)
      {
        _ = unsafe target.perform(selector, with: custom)
      }
    }
  }
#endif
