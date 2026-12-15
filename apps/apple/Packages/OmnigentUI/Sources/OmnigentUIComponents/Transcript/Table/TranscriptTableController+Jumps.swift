#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import QuartzCore

  /// The viewport eases toward a target that may move as rows are measured.
  @MainActor
  struct TranscriptTableJump {
    static let duration: CFTimeInterval = 0.25

    let start: CGFloat
    let startedAt: CFTimeInterval
    let target: @MainActor () -> CGFloat
    /// Runs once the jump arrives.
    let arrived: @MainActor () -> Void

    /// The origin at `now`, and whether the jump has arrived.
    func origin(at now: CFTimeInterval) -> (offset: CGFloat, isDone: Bool) {
      let progress = min(1, max(0, (now - startedAt) / Self.duration))
      let eased = 1 - pow(1 - progress, 3)
      return (start + (target() - start) * CGFloat(eased), progress >= 1)
    }
  }

  extension TranscriptTableController {
    // MARK: Animated jumps

    /// Moves to `target`, animated unless motion is off or reduced; `arrived` runs at the end.
    func jump(
      to target: @escaping @MainActor () -> CGFloat,
      arrived: @escaping @MainActor () -> Void = {}
    ) {
      cancelJump()
      probe("transcript jump", "\(target()), \(follow)")
      guard animatesJumps, isShown, let window = unsafe clipView.window,
        let screen = window.screen ?? NSScreen.main
      else {
        move(to: target())
        arrived()
        return
      }
      let start = CACurrentMediaTime()
      activeJump = TranscriptTableJump(
        start: clipView.bounds.minY, startedAt: start, target: target, arrived: arrived)
      let link = screen.displayLink(target: self, selector: #selector(jumpStep(_:)))
      link.preferredFrameRateRange = DisplayCadence.interactive
      jumpLink = link
      link.add(to: .main, forMode: .common)
      // A display can disconnect mid-jump and stop delivering callbacks.
      MainRunLoop.perform(after: TranscriptTableJump.duration + 0.05) { [weak self] in
        MainActor.assumeIsolated {
          guard self?.activeJump?.startedAt == start else { return }
          self?.advanceJump(at: CACurrentMediaTime())
        }
      }
    }

    @objc private func jumpStep(_ link: CADisplayLink) {
      guard jumpLink === link else { return }
      advanceJump(at: link.targetTimestamp)
    }

    private func advanceJump(at time: CFTimeInterval) {
      guard let jump = activeJump else { return }
      let (offset, isDone) = jump.origin(at: time)
      move(to: offset)
      guard isDone, activeJump?.startedAt == jump.startedAt else { return }
      cancelJump()
      jump.arrived()
    }

    /// Stops a jump under way where it is: the reader scrolled, or another jump began.
    func cancelJump() {
      jumpLink?.invalidate()
      jumpLink = nil
      activeJump = nil
      if position.seeksTop {
        position.endSeekingTop()
        releaseRows()
      }
    }

    // MARK: Previous and next message

    /// Moves to the previous or next user message, from the rows on screen. With none above,
    /// older history loads; with none below, the newest row shows.
    func step(_ direction: TranscriptNavigation.Direction) {
      let target = model.rows.userMessage(direction, from: visibleRange)
      guard let target else {
        if direction == .previous { loadOlderPage() } else { jumpToLatest(animated: true) }
        return
      }
      show(target, at: .top, animated: true)
    }
  }
#endif
