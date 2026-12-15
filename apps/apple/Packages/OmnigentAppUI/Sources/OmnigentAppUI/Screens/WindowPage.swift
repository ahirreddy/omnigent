import Foundation
import OmnigentPlatform
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NewTabPage: PageContent {}

struct WaitingPage: PageContent {
  var title: String
  var identifier: String?

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = LoadingCaptionView(title: title)
    view.identify(identifier)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {}
}

struct UnavailablePage: PageContent {
  let title: String
  let symbol: String
  let message: String
  var showSessions: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: 8, insets: .init(16), alignment: .center)
    stack.appendSpace()
    stack.append(contentCaption(title, symbol: symbol, in: context))
    stack.append(context.formDetail(message))
    if let showSessions {
      stack.append(ContentAction("Show Sessions", in: context, action: showSessions))
    }
    stack.appendSpace()
    return stack
  }
  func update(_ view: NativeView, in context: NativeViewContext) {}
}

/// Keeps inactive pages mounted without reading their stores in the window's observation scope.
final class WindowPage: NativeLayoutView {
  private let body = NativeSlot(frame: .zero)
  private let banner = NativeSlot(frame: .zero)
  private let changes = NativeObservation()
  private let notices = NativeObservation()
  private var screen: (any PageContent)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    let column = NativeStack()
    column.append(banner)
    column.append(body, share: 1)
    addSubview(column)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(
    in context: NativeViewContext,
    notice: @escaping @MainActor () -> NativeView? = { nil },
    page: @escaping @MainActor () -> any PageContent
  ) {
    if context.isTabContentHidden {
      changes.cancel()
      notices.cancel()
      if let view = body.content { screen?.update(view, in: context) }
      return
    }
    notices.observe { [weak self] in self?.banner.content = notice() }
    changes.start(page) { [weak self] next in
      guard let self else { return }
      if let screen = self.screen, type(of: screen) == type(of: next), let view = self.body.content
      {
        next.update(view, in: context)
      } else {
        self.body.content = next.makeView(in: context)
      }
      self.screen = next
    }
  }
}
