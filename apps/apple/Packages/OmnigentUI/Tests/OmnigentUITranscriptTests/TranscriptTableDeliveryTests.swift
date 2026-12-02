#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents

  extension TranscriptTableTextCellGapsTests {
    @Test("Delivery evidence wraps at the hosted label's actual width")
    func deliveryLabelFit() throws {
      let environment = textCellEnvironment()
      let style = textCellStyle(environment)
      let reference = TranscriptTableAccessoryView.make(environment: environment)
      let status = TranscriptTableStatusLabel(environment: environment)
      let window = OffscreenWindow(Color.clear, width: 320, height: 160)
      defer { window.close() }
      window.host.addSubview(status)
      for outcome: StartupDelivery in [.unconfirmed, .notDelivered] {
        let accessory = TranscriptTableAccessory.startupDelivery(outcome)
        reference.show(accessory, rowID: "delivery", width: 300)
        let singleLine = reference.idealSize
        status.show(accessory, rowID: "delivery", width: singleLine.width)
        status.frame = CGRect(origin: .zero, size: status.idealSize)
        window.settle()
        #expect(status.idealSize == singleLine)
        #expect(status.accessibilityLabel() == status.label.stringValue)
        #expect(status.label.frame.maxY <= status.bounds.height)
        #expect(
          TranscriptTableAccessoryRenderer(accessory, style: style, width: singleLine.width)
            == .status)

        let narrow = singleLine.width - 1
        reference.show(accessory, rowID: "delivery", width: narrow)
        #expect(reference.idealSize.height > singleLine.height)
        #expect(TranscriptTableAccessoryRenderer(accessory, style: style, width: narrow) == .hosted)
      }
    }
  }
#endif
