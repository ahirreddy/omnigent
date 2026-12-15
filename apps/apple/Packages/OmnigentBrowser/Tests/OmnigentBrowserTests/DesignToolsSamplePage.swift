import OmnigentPlatform

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A plain storefront beneath the actual outline, request card or drawing controls.
@MainActor final class DesignToolsSamplePage: NativeLayoutView {
  private let hit: BrowserDesignHit
  private let title = BrowserLabel.browserLabel("Example Store")
  private let order = BrowserLabel.browserLabel("Your order")
  private let info = BrowserLabel.browserLabel("Two items ship in two days.")
  private let buy = BrowserLabel.browserLabel("Buy now")
  private var outline: BrowserDesignOutline?
  private var card: BrowserAnnotateRequestCard?
  private var canvas: BrowserDesignCanvas?
  private var bar: BrowserDesignBar?
  private var notice: BrowserDesignNoticeView?
  #if os(macOS)
    private let cart = BrowserLabel.browserLabel("Cart (2)")
  #endif

  init(tools: BrowserDesignTools, hit: BrowserDesignHit) {
    self.hit = hit
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      layer?.backgroundColor = NSColor.white.cgColor
      buy.wantsLayer = true
      buy.drawsBackground = true
      buy.backgroundColor = .systemBlue
      buy.layer?.cornerRadius = 8
      buy.layer?.masksToBounds = true
      cart.textColor = .black
      addSubview(cart)
      info.browserText += " Taxes are added at checkout."
    #else
      backgroundColor = .white
      buy.backgroundColor = .systemBlue
      buy.layer.cornerRadius = 8
      buy.clipsToBounds = true
    #endif
    title.font = .preferredFont(forTextStyle: .title2)
    order.font = .preferredFont(forTextStyle: .title3)
    buy.font = .preferredFont(forTextStyle: .headline)
    buy.textColor = .white
    #if os(macOS)
      buy.alignment = .center
    #else
      buy.textAlignment = .center
    #endif
    for label in [title, order, info] {
      label.textColor = .black
      addSubview(label)
    }
    addSubview(buy)
    addTools(tools)
  }

  private func addTools(_ tools: BrowserDesignTools) {
    if tools.tool == .draw {
      canvas = BrowserDesignCanvas(tools: tools)
      bar = BrowserDrawDock(tools: tools, send: {})
    } else {
      outline = BrowserDesignOutline(frame: .zero)
      outline?.apply(hit: hit, picked: tools.picked != nil)
      if tools.picked == nil {
        bar = BrowserDesignPickHint(close: tools.close)
      } else {
        card = BrowserAnnotateRequestCard(tools: tools)
      }
      notice = tools.notice.map(BrowserDesignNoticeView.init)
    }
    for view in [outline, canvas, bar, card, notice] as [NativeLayoutView?] {
      if let view { addSubview(view) }
    }
    #if os(macOS)
      card?.wantsLayer = true
      card?.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
      card?.layer?.cornerRadius = 10
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    let target = hit.rect(in: rect.size)
    title.frame = CGRect(x: target.minX, y: 20, width: 210, height: 30)
    order.frame = CGRect(x: target.minX, y: 74, width: 200, height: 28)
    info.frame = CGRect(x: target.minX, y: 108, width: rect.width - 40, height: 24)
    buy.frame = target
    #if os(macOS)
      cart.frame = CGRect(x: rect.width - 90, y: 24, width: 78, height: 28)
      let compact = false
      card?.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    #else
      let compact = traitCollection.horizontalSizeClass == .compact
    #endif
    outline?.place(in: rect)
    canvas?.place(in: rect)
    card?.place(in: CGRect(x: target.minX, y: target.maxY + 12, width: 320, height: 188))
    for item in [bar, notice].compactMap({ $0 }) {
      let size = item.contentSizeThatFits(width: rect.width - 24)
      let bottom = item === notice || (compact && canvas != nil)
      item.frame = CGRect(
        x: floor(rect.midX - size.width / 2), y: bottom ? rect.maxY - size.height - 12 : 12,
        width: size.width, height: size.height)
    }
  }
}
