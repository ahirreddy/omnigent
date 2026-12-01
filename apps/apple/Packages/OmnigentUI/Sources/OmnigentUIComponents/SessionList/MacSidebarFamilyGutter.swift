#if os(macOS)
  import AppKit
  import SwiftUI

  /// The disclosure or connector at the leading edge of a session in the native table.
  @MainActor struct MacSidebarFamilyGutter {
    private(set) var disclosure: MacSessionFamilyButton?
    struct Branch: Equatable {
      let continues: Bool
      let ink: Color
    }
    private(set) var branch: Branch?

    var indent: CGFloat { branch == nil ? 0 : SessionFamilyMetrics.step }

    mutating func show(_ row: SessionRow, in view: NSView, environment: EnvironmentValues) {
      if case .head(let expanded, let toggle) = row.family {
        let button = disclosure ?? MacSessionFamilyButton()
        if disclosure == nil {
          disclosure = button
          view.addSubview(button)
          view.needsLayout = true
        }
        button.show(sessionID: row.session.id, expanded: expanded, toggle: toggle)
      } else if let disclosure {
        disclosure.removeFromSuperview()
        self.disclosure = nil
      }
      let next: Branch? =
        if case .nested(let continues) = row.family {
          Branch(continues: continues, ink: Theme.mutedText.resolve(in: environment))
        } else { nil }
      if branch != next {
        branch = next
        view.needsLayout = true
        view.needsDisplay = true
      }
    }

    func layout(in bounds: CGRect, inset: CGFloat) {
      let size = SessionFamilyMetrics.gutter
      disclosure?.frame = CGRect(x: inset, y: bounds.midY - size / 2, width: size, height: size)
    }

    func draw(in bounds: CGRect, inset: CGFloat, turn: CGFloat) {
      guard let branch, let context = NSGraphicsContext.current?.cgContext else {
        return
      }
      let rect = CGRect(
        x: inset + SessionFamilyMetrics.connectorX, y: bounds.minY,
        width: SessionFamilyMetrics.connectorEnd - SessionFamilyMetrics.connectorX,
        height: bounds.height)
      let connector = SessionFamilyConnector(
        turn: turn, continues: branch.continues, cornerRadius: SessionFamilyMetrics.connectorRadius)
      context.saveGState()
      context.setLineWidth(1)
      context.setStrokeColor(NSColor(branch.ink.opacity(0.4)).cgColor)
      context.addPath(connector.path(in: rect).cgPath)
      context.strokePath()
      context.restoreGState()
    }
  }
#endif
