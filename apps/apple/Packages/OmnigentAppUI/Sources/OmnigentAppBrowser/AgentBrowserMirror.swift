import Foundation
import OmnigentBrowser
import OmnigentPlatform
import OmnigentUIComponents

#if os(macOS)
  import AppKit
  private typealias SnapshotImage = NSImageView
#else
  import UIKit
  private typealias SnapshotImage = UIImageView
#endif

/// Mirrors the agent's offscreen page without forwarding input or moving its engine view.
final class AgentBrowserMirror: NativeLayoutView {
  private let tab: any BrowserTab
  private let refreshInterval: Duration
  private let status = NativeObservation()
  private let snapshot = SnapshotImage(frame: .zero)
  private let body = NativeSlot(frame: .zero)
  private var context = NativeViewContext()
  private var refresh: Task<Void, Never>?
  private var attached = false

  init(
    tab: any BrowserTab, refreshInterval: Duration = .seconds(1),
    in context: NativeViewContext = .init()
  ) {
    self.tab = tab
    self.refreshInterval = refreshInterval
    super.init(frame: .zero)
    identify("agent-browser-tab")
    let stack = NativeStack()
    let header = NativeStack(.horizontal, spacing: 8, insets: .init(8), alignment: .center)
    header.append(
      contentCaption("The agent is browsing. This view is read-only.", symbol: "eye", in: context))
    let address = contentLabel("", font: context.font(.callout), color: .secondaryText, lines: 1)
    address.lineBreakMode = .byTruncatingMiddle
    header.append(address, share: 1)
    stack.append(header)
    stack.append(contentDivider(), fixed: 1)
    stack.append(body, share: 1)
    addSubview(stack)
    body.content = LoadingCaptionView(title: "Loading page")
    #if os(macOS)
      snapshot.imageScaling = .scaleProportionallyUpOrDown
      snapshot.setAccessibilityLabel("The page the agent is on")
    #else
      snapshot.contentMode = .scaleAspectFit
      snapshot.isAccessibilityElement = true
      snapshot.accessibilityLabel = "The page the agent is on"
    #endif
    attachmentDidChange = { [weak self] attached in
      self?.attached = attached
      self?.syncCapture()
    }
    status.observe { [weak self] in
      address.setContent(tab.state.url?.absoluteString ?? "")
      self?.showTitle()
    }
    update(in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func update(in context: NativeViewContext) {
    self.context = context
    showTitle()
    syncCapture()
  }

  private func showTitle() {
    guard !context.isTabContentHidden, context.isActiveTabPane else { return }
    context.sessionTitle?(tab.state.title.isEmpty ? "Agent Browser" : tab.state.title, "")
  }

  private func syncCapture() {
    guard attached && !context.isTabContentHidden else {
      refresh?.cancel()
      refresh = nil
      return
    }
    guard refresh == nil else { return }
    refresh = Task { [weak self, tab, refreshInterval] in
      while !Task.isCancelled, self != nil {
        do {
          let data = try await tab.takeSnapshotPNG()
          guard !Task.isCancelled else { break }
          if let image = Self.image(from: data) {
            self?.snapshot.image = image
            self?.body.content = self?.snapshot
          } else {
            self?.showFailure("The page's picture could not be read.")
          }
        } catch {
          if Task.isCancelled { break }
          self?.showFailure(error.localizedDescription)
        }
        do { try await Task.sleep(for: refreshInterval) } catch { break }  // Hidden or detached.
      }
    }
  }

  private func showFailure(_ message: String) {
    snapshot.image = nil
    body.content = NativeStack(
      spacing: 8, insets: .init(16),
      views: [
        context.formHeading("No Picture of the Page"),
        contentCaption(message, symbol: "exclamationmark.triangle", in: context, selectable: true),
      ])
  }

  static func image(from data: Data) -> NativeImage? { NativeImage(data: data) }
}
