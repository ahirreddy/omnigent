import Foundation
import OmnigentPlatform
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Web page addresses explicitly supplied by the user, without credentials or callback parameters.
nonisolated struct BrowserTabImport {
  var pages: [URL] = []

  mutating func add(_ urls: [String]) {
    var seen = Set(pages)
    for value in urls {
      let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard var components = URLComponents(string: text),
        ["http", "https"].contains(components.scheme?.lowercased()),
        components.user == nil, components.password == nil, components.host?.isEmpty == false
      else { continue }
      components.query = nil
      components.fragment = nil
      guard let url = components.url, seen.insert(url).inserted else { continue }
      pages.append(url)
    }
  }

  mutating func addBookmarks(_ data: Data) throws {
    let result = try BrowserBookmarkHTML.parse(data)
    func links(_ entries: [BrowserBookmark]) -> [String] {
      entries.flatMap { entry in
        if let url = entry.url { return [url.absoluteString] }
        return links(entry.children ?? [])
      }
    }
    add(links(result.toolbar + result.other))
  }

  @MainActor func open(
    _ selection: Set<URL>, in environment: BrowserEnvironment, beside opener: BrowserTabModel
  ) {
    for (index, url) in pages.filter(selection.contains).enumerated() {
      environment.openTab(
        url: url, profileID: opener.profileID, opener: opener,
        disposition: index == 0 ? .foregroundTab : .backgroundTab)
    }
  }
}

final class BrowserTabImportView: BrowserSheetPanel {
  private let explanation = BrowserLabel.browserLabel(
    "Paste page addresses on separate lines or choose a bookmarks HTML export. Query strings "
      + "and fragments are removed. Sign in to sites in this browser profile.", secondary: true,
    lines: 0)
  private let draft = BrowserTextEditor("Page addresses", identifier: "browser.import.addresses")
  private let reviewButton = BrowserButton("Review Addresses", identifier: "browser.import.review")
  private let chooseFile = BrowserButton("Choose HTML File…", identifier: "browser.import.file")
  private let selectAll = BrowserButton(
    "Select All", identifier: "browser.import.selectAll", style: .plain)
  private let list = BrowserRowList(rowHeight: 44)
  private var review = BrowserTabImport()
  private var chosen: Set<URL> = []

  init(environment: BrowserEnvironment, opener: BrowserTabModel) {
    super.init(title: "Import Tabs", action: "Open Selected Tabs", cancelable: true)
    explanation.font = .preferredFont(forTextStyle: .callout)
    reviewButton.isEnabled = false
    for child in [explanation, draft, reviewButton, chooseFile, selectAll, list]
      as [BrowserPlatformView]
    {
      addSubview(child)
    }
    draft.changed = { [weak self] text in
      self?.reviewButton.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    reviewButton.pressed = { [weak self] in self?.reviewDraft() }
    chooseFile.pressed = { [weak self] in self?.showPicker() }
    selectAll.pressed = { [weak self] in
      guard let self else { return }
      chosen = chosen.count == review.pages.count ? [] : Set(review.pages)
      refresh()
    }
    done.pressed = { [weak self] in
      guard let self else { return }
      review.open(chosen, in: environment, beside: opener)
      dismissSheet()
    }
    #if os(iOS)
      draft.editor.autocorrectionType = .no
      draft.editor.autocapitalizationType = .none
      for button in [reviewButton, chooseFile, done, selectAll] {
        button.configuration?.contentInsets = .init(top: 4, leading: 6, bottom: 4, trailing: 6)
        button.configuration?.titleLineBreakMode = .byWordWrapping
      }
    #endif
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func reviewDraft() {
    let count = review.pages.count
    review.add(draft.text.components(separatedBy: .newlines))
    showIssue(review.pages.count == count ? "No new web page addresses were found." : nil)
    draft.text = ""
    reviewButton.isEnabled = false
    #if os(iOS)
      draft.editor.resignFirstResponder()
    #endif
    refresh()
  }

  private func refresh() {
    updateButtons()
    list.show(review.pages) {
      DataToggle("", selected: false) { _ in }
    } update: { [weak self] row, page in
      guard let self else { return }
      row.configure(
        page.absoluteString, selected: chosen.contains(page), singleLine: true
      ) { [weak self] selected in
        guard let self else { return }
        if selected { chosen.insert(page) } else { chosen.remove(page) }
        updateButtons()
      }
    }
  }

  private func updateButtons() {
    done.isEnabled = !chosen.isEmpty
    selectAll.isHidden = review.pages.isEmpty
    selectAll.setLabel(chosen.count == review.pages.count ? "Deselect All" : "Select All")
    requestLayout()
  }

  private func showPicker() {
    #if os(macOS)
      guard let window else { return }
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.html]
      panel.beginSheetModal(for: window) { [weak self] result in
        if result == .OK, let file = panel.url { self?.importBookmarks(file) }
      }
    #else
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.html])
      picker.delegate = self
      BrowserSheets.presenter(of: self)?.present(picker, animated: true)
    #endif
  }

  fileprivate func importBookmarks(_ file: URL) {
    do {
      let access = file.startAccessingSecurityScopedResource()
      defer { if access { file.stopAccessingSecurityScopedResource() } }
      try review.addBookmarks(Data(contentsOf: file))
      showIssue(review.pages.isEmpty ? "No web page addresses were found." : nil)
      refresh()
    } catch let issue as CocoaError where issue.code == .userCancelled {} catch let issue {
      showIssue(issue.localizedDescription)
    }
  }

  override func arrange(in rect: CGRect) {
    let compact = rect.width < 414
    var frame = placeSheet(in: rect, leading: compact ? nil : selectAll)
    if compact && !selectAll.isHidden {
      frame.size.height = max(0, frame.height - controlHeight)
      selectAll.frame = CGRect(
        x: frame.minX, y: frame.maxY, width: frame.width, height: controlHeight)
    }
    let info = explanation.contentSizeThatFits(width: frame.width)
    explanation.frame = CGRect(
      x: frame.minX, y: frame.minY, width: frame.width, height: info.height)
    let height = min(90, max(50, floor((frame.height - info.height - controlHeight - 26) / 2)))
    draft.frame = CGRect(
      x: frame.minX, y: explanation.frame.maxY + 8, width: frame.width, height: height)
    let width = (frame.width - 8) / 2
    reviewButton.frame = CGRect(
      x: isLayoutRightToLeft ? frame.midX + 4 : frame.minX,
      y: draft.frame.maxY + 6, width: width, height: controlHeight)
    chooseFile.frame = CGRect(
      x: isLayoutRightToLeft ? frame.minX : frame.midX + 4,
      y: draft.frame.maxY + 6, width: width, height: controlHeight)
    let start = reviewButton.frame.maxY + 8
    list.frame = CGRect(
      x: frame.minX, y: start, width: frame.width, height: max(0, frame.maxY - start))
  }
}

#if os(iOS)
  extension BrowserTabImportView: UIDocumentPickerDelegate {
    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      if let file = urls.first { importBookmarks(file) }
    }
  }
#endif
