#if os(macOS)
  import AppKit
  import Observation
  import SwiftUI

  /// A native chat row that can be highlighted when a link opens its message.
  @MainActor
  protocol TranscriptTableFlashCell: TranscriptTableCell {
    var style: TranscriptTableTextStyle { get }
    var flashFrame: CGRect { get }
    var flashView: NSView? { get set }
    var flashingRowID: String? { get set }
    var flashFading: Task<Void, Never>? { get set }
  }

  extension TranscriptTableTextCell: TranscriptTableFlashCell {
    var flashFrame: CGRect {
      contentFrame.insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }
  }

  extension TranscriptTableFlashCell {
    /// Tints the message while `flashedRowID` is the row shown, and stops otherwise.
    func showFlash(_ flashedRowID: String?) {
      guard let id = shown?.id, flashedRowID == id else {
        endFlash()
        return
      }
      guard flashingRowID != id else { return }
      flashingRowID = id
      let view = flashView ?? makeFlashView()
      view.layer?.backgroundColor = flashColor()
      view.frame = flashFrame
      view.alphaValue = 1
      view.isHidden = false
      flashFading?.cancel()
      flashFading = Task { [weak self] in
        do {
          try await Task.sleep(for: Theme.Timing.pause(.seconds(0.6)))
        } catch {
          return  // The flash ended, or another took over, with a fade of its own.
        }
        self?.fadeFlash()
      }
    }

    /// Takes the tint away at once: the flash ended, or the cell shows another row.
    func endFlash() {
      flashFading?.cancel()
      flashFading = nil
      flashingRowID = nil
      flashView?.isHidden = true
    }

    private func fadeFlash() {
      guard let view = flashView else { return }
      let reduceMotion = style.environment.values?.accessibilityReduceMotion ?? false
      guard Theme.Motion.isEnabled, !reduceMotion else {
        view.alphaValue = 0
        return
      }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.9
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        view.animator().alphaValue = 0
      }
    }

    /// The warning color at the flash's strength for the transcript's light or dark look.
    private func flashColor() -> CGColor? {
      guard let values = style.environment.values else { return nil }
      let warning = NSColor(Color(ThemeColor.warning.resolve(in: values).resolve(in: values)))
      return warning.withAlphaComponent(values.colorScheme == .dark ? 0.24 : 0.16).cgColor
    }

    private func makeFlashView() -> NSView {
      let view = TranscriptTableFlashView()
      view.wantsLayer = true
      view.layer?.cornerRadius = Theme.Radius.medium
      view.layer?.cornerCurve = .continuous
      addSubview(view, positioned: .below, relativeTo: nil)
      flashView = view
      return view
    }
  }

  /// The tint behind a flashed message: it takes no clicks and reads as nothing.
  final class TranscriptTableFlashView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func isAccessibilityElement() -> Bool { false }
  }

  extension TranscriptTableController {
    /// Follows the window's linked-message flash: the text cell showing the flashed row tints,
    /// as a SwiftUI row reading the focus does.
    func watchFlash() {
      guard !awaitsFlash, let focus = environment.values?.transcriptFocus else { return }
      awaitsFlash = true
      let flashed = withObservationTracking {
        focus.flashedRowID
      } onChange: { [weak self] in
        MainRunLoop.perform {
          MainActor.assumeIsolated {
            self?.awaitsFlash = false
            self?.watchFlash()
          }
        }
      }
      tableView.enumerateAvailableRowViews { rowView, _ in
        guard rowView.numberOfColumns > 0 else { return }
        (rowView.view(atColumn: 0) as? any TranscriptTableFlashCell)?.showFlash(flashed)
      }
    }
  }
#endif
