#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  extension TranscriptTableTextCellGapsTests {
    @Test("Delivery evidence wraps at the hosted label's actual width")
    func deliveryLabelFit() throws {
      let environment = textCellEnvironment()
      let style = textCellStyle(environment)
      let reference = TranscriptTableAccessoryView.make(environment: environment)
      let status = TranscriptTableStatusLabel(environment: environment)
      let window = OffscreenWindow(NSView(), width: 320, height: 160)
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
        let cell = try #require(status.label.cell)
        #expect(status.label.frame.height == ceil(status.label.intrinsicContentSize.height))
        #expect(cell.expansionFrame(withFrame: status.label.bounds, in: status.label).isEmpty)
        #expect(status.accessibilityLabel() == status.label.stringValue)
        #expect(status.label.frame.maxY <= status.bounds.height)
        #expect(
          TranscriptTableAccessoryRenderer(accessory, style: style, width: singleLine.width)
            == .status)

        let narrow = singleLine.width - 1
        reference.show(accessory, rowID: "delivery", width: narrow)
        #expect(reference.idealSize.height > singleLine.height)
        #expect(TranscriptTableAccessoryRenderer(accessory, style: style, width: narrow) == .status)
        status.show(accessory, rowID: "narrow", width: narrow)
        #expect(status.idealSize == reference.idealSize)
        #expect(status.label.frame.height > ceil(status.label.intrinsicContentSize.height))
        #expect(status.accessibilityIdentifier() == "message-undelivered-narrow")
        status.show(accessory, rowID: "wide", width: 300)
        #expect(status.idealSize == singleLine)
      }
    }

    @Test("AppKit prompt and status accessories match the adaptive reference across widths")
    func adaptiveAccessories() throws {
      let window = OffscreenWindow(NSView(), width: 320, height: 300)
      defer { window.close() }
      for change: (inout NativeViewContext) -> Void in [
        { _ in }, { $0.dynamicTypeSize = .init(scale: 28.0 / 17) },
        { $0.layoutDirection = .rightToLeft },
        { $0.legibilityWeight = .bold },
      ] {
        let environment = textCellEnvironment(change)
        let style = textCellStyle(environment)
        let reference = TranscriptTableAccessoryView.make(environment: environment)
        for accessory: TranscriptTableAccessory in [
          .promptToggle(title: "Show full prompt", collapses: false), .interrupted,
          .startupDelivery(.unconfirmed), .startupDelivery(.notDelivered),
        ] {
          let renderer = TranscriptTableAccessoryRenderer(accessory, style: style, width: 1)
          let native = renderer.make(style: style)
          window.host.addSubview(native)
          defer { native.removeFromSuperview() }
          for width: CGFloat in [1, 50, 75, 300] {
            reference.show(accessory, rowID: "r", width: width)
            native.show(accessory, rowID: "r", width: width)
            #expect(native.idealSize == reference.idealSize, "\(accessory), width \(width)")
          }
          let rtl = environment.values?.layoutDirection == .rightToLeft
          if case .promptToggle = accessory {
            let button = try #require(native as? TranscriptTablePromptToggle)
            #expect(button.alignment == (rtl ? .right : .left))
          } else {
            let status = try #require(native as? TranscriptTableStatusLabel)
            let symbol = try #require(status.subviews.compactMap { $0 as? NSImageView }.first)
            #expect(status.label.alignment == (rtl ? .right : .left))
            #expect((symbol.frame.midX > status.label.frame.midX) == rtl)
          }
        }
      }
    }

    @Test("A standalone prompt wraps before measurement and forwards its toggle once")
    func standalonePromptToggle() throws {
      var presses = 0
      let prompt = UserPromptToggle(title: "Show full prompt", collapses: false) { presses += 1 }
      let view = prompt.makeView(in: NativeViewContext())
      let window = OffscreenWindow(view, width: 60, height: 120)
      defer { window.close() }
      let button = try #require(window.visibleTranscriptButton("user-prompt-show-more"))
      let title = button.attributedTitle.size()
      #expect(button.frame.width <= view.bounds.width)
      #expect(button.frame.height > ceil(title.height))
      try window.click(button)
      #expect(presses == 1)
    }

    @Test("The same prompt toggle wraps, activates and follows disabled and collapse changes")
    func nativePromptToggle() throws {
      let environment = textCellEnvironment()
      let button = TranscriptTablePromptToggle(environment: environment)
      let window = OffscreenWindow(NSView(), width: 300, height: 150)
      defer { window.close() }
      window.host.addSubview(button)
      var presses = 0
      button.onToggle = { presses += 1 }
      let expand = TranscriptTableAccessory.promptToggle(
        title: "Show full prompt", collapses: false)
      button.show(expand, rowID: "one", width: 300)
      let singleLine = button.idealSize
      #expect(singleLine.width == ceil(button.attributedTitle.size().width))
      #expect(singleLine.height == ceil(button.attributedTitle.size().height))
      button.show(expand, rowID: "one", width: 60)
      #expect(button.idealSize.height > singleLine.height && button.idealSize.width <= 60)
      #expect(button.cell?.wraps == true)
      button.frame = CGRect(origin: .zero, size: button.idealSize)
      window.settle()
      try window.click(button)
      #expect(presses == 1)
      environment.values?.isEnabled = false
      button.show(expand, rowID: "one", width: 300)
      #expect(!button.isEnabled && button.idealSize == singleLine)
      button.performClick(nil)
      #expect(presses == 1)
      environment.values?.isEnabled = true
      button.show(.promptToggle(title: "Collapse prompt", collapses: true), rowID: "two", width: 60)
      #expect(button.accessibilityIdentifier().isEmpty)
      #expect(button.accessibilityLabel() == "Collapse prompt")
      button.performClick(nil)
      #expect(presses == 2)
    }
  }
#endif
