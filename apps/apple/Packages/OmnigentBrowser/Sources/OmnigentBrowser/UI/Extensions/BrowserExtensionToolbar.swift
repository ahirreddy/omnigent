#if os(macOS)
  internal import SwiftUI
  internal import os

  /// One toolbar button per loaded extension with a popup, as in Chrome's toolbar.
  struct BrowserExtensionButtons: View {
    let model: BrowserTabModel
    let environment: BrowserEnvironment

    var body: some View {
      ForEach(model.toolbarExtensions) { item in
        BrowserExtensionActionButton(item: item, model: model, environment: environment)
      }
    }
  }

  /// An extension's action: its icon, opening its popup in a popover. Its `_execute_action`
  /// shortcut opens the same popover through `BrowserTabModel.extensionPopupRequest`.
  struct BrowserExtensionActionButton: View {
    let item: BrowserExtension
    let model: BrowserTabModel
    let environment: BrowserEnvironment
    @State private var showing = false

    var body: some View {
      Button {
        showing.toggle()
      } label: {
        Label {
          Text(item.manifest?.actionTitle ?? item.name)
        } icon: {
          BrowserExtensionIcon(url: item.iconURL, size: 16)
        }
      }
      .help(item.manifest?.actionTitle ?? item.name)
      .popover(isPresented: $showing, arrowEdge: .bottom) {
        BrowserExtensionPopup(item: item, model: model, environment: environment) {
          showing = false
        }
      }
      .onChange(of: model.extensionPopupRequest) { _, request in
        if request?.extensionID == item.id { showing = true }
      }
      .accessibilityIdentifier("browser.extension.\(item.id)")
    }
  }

  /// The extension's popup page in a Chromium tab of the page's profile, sized to its content
  /// within Chrome's limits. The tab closes with the popover, or when the page closes itself.
  struct BrowserExtensionPopup: View {
    let item: BrowserExtension
    let model: BrowserTabModel
    let environment: BrowserEnvironment
    let close: () -> Void
    @State private var tab: (any BrowserTab)?
    @State private var size = CGSize(width: 320, height: 200)
    @State private var error: BrowserError?

    /// Chrome's bounds for a popup.
    static let minimum = CGSize(width: 25, height: 25)
    static let maximum = CGSize(width: 800, height: 600)

    var body: some View {
      Group {
        if let tab {
          BrowserTabContent(tab: tab)
        } else if let error {
          Text(error.localizedDescription).padding().foregroundStyle(.secondary)
        } else {
          ProgressView()
        }
      }
      .frame(width: size.width, height: size.height)
      .task { await open() }
      .onChange(of: tab?.state.isClosed ?? false) { _, closed in
        if closed { close() }
      }
      .onDisappear {
        tab?.close()
        tab = nil
      }
      .accessibilityIdentifier("browser.extensionPopup")
    }

    private func open() async {
      guard tab == nil, let url = item.popupURL else { return }
      do throws(BrowserError) {
        let engine = try environment.provider.engine(for: .chromium)
        let popup = try engine.makeTab(profile: model.browserProfile, initialURL: url)
        popup.delegate = environment.presenter
        tab = popup
        await fit(popup)
      } catch {
        self.error = error
      }
    }

    /// Measures the page's preferred size once it has loaded, twice: the second pass sees the
    /// layout at the first size.
    private func fit(_ popup: any BrowserTab) async {
      for _ in 0..<50 where popup.state.isLoading || popup.state.url == nil {
        do {
          try await Task.sleep(for: .milliseconds(100))
        } catch {
          return  // The popover went away.
        }
      }
      for _ in 0..<2 {
        do throws(BrowserError) {
          let value = try await popup.evaluateJavaScript(Self.measure)
          guard case .array(let sides) = value, sides.count == 2,
            case .number(let width) = sides[0], case .number(let height) = sides[1]
          else { return }
          size = CGSize(
            width: min(max(width, Self.minimum.width), Self.maximum.width),
            height: min(max(height, Self.minimum.height), Self.maximum.height))
        } catch {
          Logger.tabs.error(
            "Sizing \(item.name, privacy: .public)'s popup failed: \(error.localizedDescription, privacy: .public)"
          )
          return
        }
      }
    }

    /// The content's shrink-to-fit width and its height at that width, in CSS pixels.
    static let measure = """
      (() => {
        const root = document.documentElement;
        const width = root.style.width;
        root.style.width = 'max-content';
        const size = [Math.ceil(root.getBoundingClientRect().width), Math.ceil(root.scrollHeight)];
        root.style.width = width;
        return size;
      })()
      """
  }
#endif
