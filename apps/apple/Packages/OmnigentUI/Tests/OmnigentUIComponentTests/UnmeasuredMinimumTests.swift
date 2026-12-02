import OmnigentPlatform
import SwiftUI
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
#endif

@Suite("The detail column answers size questions without measuring its content")
struct UnmeasuredMinimumTests {
  let minimum = UnmeasuredMinimum.column

  @Test("the zero and unspecified proposals a hosting controller asks read as the minimum")
  func smallProposals() {
    #expect(UnmeasuredMinimum.size(for: .zero, minimum: minimum) == minimum)
    #expect(UnmeasuredMinimum.size(for: .unspecified, minimum: minimum) == minimum)
  }

  @Test("larger proposals are taken as they are, so the column resizes freely")
  func largerProposals() {
    let size = UnmeasuredMinimum.size(
      for: ProposedViewSize(width: 900, height: 700), minimum: minimum)
    #expect(size == CGSize(width: 900, height: 700))
    let unbounded = UnmeasuredMinimum.size(for: .infinity, minimum: minimum)
    #expect(unbounded.width.isInfinite && unbounded.height.isInfinite)
  }
}

#if os(macOS)
  extension UnmeasuredMinimumTests {
    @MainActor
    @Test("Sizing a conversation viewport defers its field measurement until placement")
    func tabViewportSizing() throws {
      let measurements = Measurements()
      let view = InputField(measurements: measurements).holdsSizeWhileTabHidden()
      let controller = NSHostingController(rootView: view)
      for width in [640, 384, 700, 410] {
        let proposed = CGSize(width: width, height: 320)
        #expect(controller.sizeThatFits(in: proposed) == proposed)
      }
      #expect(measurements.probes == 0)
      let screen = OffscreenWindow(view, width: 410, height: 320)
      defer { screen.close() }
      let field = try #require(screen.allViews.compactMap { $0 as? NSTextField }.first)
      #expect(measurements.probes > 0)
      #expect(field.frame.size == CGSize(width: 410, height: 320))
      try screen.click(field)
      #expect(field.currentEditor() != nil)
    }

    @MainActor
    @Test("A tab with an unspecified axis can still report its content’s ideal size")
    func tabViewportIntrinsicSize() {
      let ideal = CGSize(width: 180, height: 48)
      let content = Color.clear.frame(width: ideal.width, height: ideal.height)
        .holdsSizeWhileTabHidden()
      for horizontal in [true, false] {
        let controller = NSHostingController(
          rootView: content.fixedSize(horizontal: horizontal, vertical: !horizontal))
        #expect(controller.sizeThatFits(in: CGSize(width: 500, height: 300)) == ideal)
      }
    }

    @MainActor
    @Test("Probing column alignment leaves its field unmeasured until it actually appears")
    func alignmentSizing() throws {
      let measurements = Measurements()
      let view = ProbeColumnAlignment {
        UnmeasuredMinimum(minimum: minimum) {
          InputField(measurements: measurements)
            .alignmentGuide(.firstTextBaseline) { $0.height }
            .alignmentGuide(.leading) { $0.width }
        }
      }
      let controller = NSHostingController(rootView: view)
      for width in [640, 384, 700, 410] {
        let proposed = CGSize(width: width, height: 320)
        #expect(controller.sizeThatFits(in: proposed) == proposed)
      }
      #expect(measurements.probes == 0)

      let screen = OffscreenWindow(view, width: 410, height: 320)
      defer { screen.close() }
      let field = try #require(screen.allViews.compactMap { $0 as? NSTextField }.first)
      #expect(measurements.probes > 0)
      #expect(!field.visibleRect.isEmpty)
      try screen.click(field)
      #expect(field.currentEditor() != nil)
    }
  }

  @MainActor
  private final class Measurements {
    var probes = 0
  }

  private struct InputField: NSViewRepresentable {
    let measurements: Measurements

    func makeNSView(context: Context) -> NSTextField { NSTextField(string: "Panel") }

    func updateNSView(_ view: NSTextField, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context)
      -> CGSize?
    {
      measurements.probes += 1
      return proposal.replacingUnspecifiedDimensions()
    }
  }

  private struct ProbeColumnAlignment: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      let size = proposal.replacingUnspecifiedDimensions()
      for subview in subviews {
        let dimensions = subview.dimensions(in: proposal)
        _ = dimensions[explicit: HorizontalAlignment.leading]
        _ = dimensions[explicit: VerticalAlignment.firstTextBaseline]
      }
      return size
    }

    func placeSubviews(
      in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
      for subview in subviews {
        subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
      }
    }
  }
#endif
