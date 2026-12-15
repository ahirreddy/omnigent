import OmnigentPlatform
import OmnigentViewTesting
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
@Suite("Inbox native notification summaries", .serialized)
struct NativeInboxSummaryTests {
  private let now = Date(timeIntervalSince1970: 1_700_000_000)

  private func item(_ index: Int) -> InboxItem {
    InboxItem(
      id: "item-\(index)", kind: .unread, sessionId: "session-\(index)",
      sessionTitle: "Title \(index)", preview: "Update \(index)",
      date: now.addingTimeInterval(-Double(index)), isUnread: true)
  }

  @Test("Inbox paging follows the selected filter, available actions and loaded items")
  func paging() {
    var state = InboxViewState(items: [])
    state.hasMoreSuggestions = true
    state.hasMoreAutomations = true
    state.hasMoreSessions = true
    state.isAssembling = true
    var actions = InboxActions()
    func footer(_ filter: InboxFilter) -> InboxFeedPaging {
      InboxFeedPaging(
        state: state, actions: actions, filter: filter, hasItems: !state.items.isEmpty)
    }
    #expect(footer(.all).isEmpty)
    actions.loadMoreSuggestions = {}
    actions.loadMoreAutomations = {}
    #expect(footer(.awaiting).isEmpty)
    #expect(Set(footer(.all).commands.keys) == [.suggestions, .automations])
    actions.loadMoreSessions = {}
    state.items.append(item(0))
    let awaiting = footer(.awaiting)
    #expect(awaiting.checking && Set(awaiting.commands.keys) == [.sessions])
  }

  @Test("Retained text wraps at compact widths and refreshes the current markers, context and age")
  func metricsAndUpdates() {
    var notification = item(0)
    notification.preview = String(repeating: "Longer headline ", count: 8)
    notification.agentName = "Agent"
    notification.executionContext = "Local"
    notification.isPinned = true
    let env = NativeViewContext()
    let face = InboxSummaryFace(frame: .zero)
    let summary = InboxSummary(notification, now: now)
    #expect(summary.lines.contains("Pinned") && summary.lines.contains("Unread"))
    #expect(summary.source == "Title 0 · Agent" && summary.age.hasPrefix("Last activity"))
    #expect(face.update(summary, environment: env))
    #expect(!face.update(summary, environment: env))
    let wide = face.size(for: 520)
    #expect(face.size(for: 160).height > wide.height)
    #if os(iOS)
      var large = env
      large.dynamicTypeSize = .init(.accessibilityExtraLarge)
      face.update(summary, environment: large)
      #expect(face.size(for: 520).height > wide.height)
    #endif
    notification.isUnread = false
    notification.isPinned = false
    notification.preview = ""
    let read = InboxSummary(notification, now: now.addingTimeInterval(180))
    face.update(read, environment: env)
    #expect(read.headline == notification.kind.title && read.kind == "Read")
    #expect(
      !read.unread && !read.pinned && read.age != summary.age)
  }

  @Test("The normal list materializes visible faces and updates a mounted headline in place")
  func mountedFeed() async throws {
    var state = InboxViewState(items: (0..<250).map(item))
    state.now = now
    let store = try #require(UserDefaults(suiteName: "inbox-native-\(UUID())"))
    func list() -> InboxView {
      InboxView(state: state, actions: InboxActions(), store: store)
    }
    let host = list().makeView()
    #if os(macOS)
      let screen = OffscreenWindow(host, width: 900, height: 640)
      defer { screen.close() }
      await screen.settleTasks()
      func faces() -> [InboxSummaryFace] { screen.allViews.compactMap { $0 as? InboxSummaryFace } }
    #else
      let screen = try InProcessWindow(
        view: host, width: 375, height: 640, horizontalSizeClass: .compact)
      defer { screen.close() }
      await screen.settle()
      func faces() -> [InboxSummaryFace] { screen.views(InboxSummaryFace.self) }
    #endif
    let first = try #require(faces().first { $0.summary?.headline == "Update 0" })
    #expect(faces().count < 50)
    state.items[0].preview = "A new headline"
    state.items[0].isUnread = false
    list().update(host, in: .init())
    #if os(macOS)
      await screen.settleTasks()
    #else
      await screen.settle()
    #endif
    let updated = try #require(faces().first { $0.summary?.headline == "A new headline" })
    #expect(updated === first && updated.summary?.kind == "Read")
    #if os(macOS)
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      table.scrollRowToVisible(220)
      await screen.settleTasks()
      #expect(faces().contains { $0.summary?.headline == "Update 219" })
      #expect(faces().count < 50)
    #endif
  }
}

#if os(iOS)
  extension NativeInboxSummaryTests {
    @Test(
      "Inbox disclosure, actions and navigation stay with their item after scroll and reuse",
      arguments: [393, 1024])
    func touchFeed(width: Int) async throws {
      var state = InboxViewState(items: (0..<180).map(item))
      state.now = now
      state.items[0].canReply = true
      let store = try #require(UserDefaults(suiteName: "inbox-mobile-\(UUID())"))
      var opened = [String]()
      var marked = [String]()
      var approved = [String]()
      var loaded = 0
      var actions = InboxActions(
        open: { opened.append($0.id) }, markRead: { marked.append($0.id) },
        reply: { _, _ in }, respond: { card, _ in approved.append(card.id) })
      actions.loadMoreSessions = { loaded += 1 }
      func inbox() -> InboxView {
        InboxView(state: state, actions: actions, store: store)
      }
      let host = inbox().makeView()
      let screen = try InProcessWindow(
        view: host, width: CGFloat(width), height: 852,
        horizontalSizeClass: width == 393 ? .compact : .regular)
      defer { screen.close() }
      await draw(screen)
      let table = try #require(
        screen.views(UITableView.self).first { $0.accessibilityIdentifier == "inbox" })
      let button = try await activateReusedRow(in: table, screen: screen)
      #expect(marked == ["item-100"] && opened == ["item-100"])
      let offset = table.contentOffset.y
      state.items[1].preview = "Unrelated update"
      inbox().update(host, in: .init())
      await draw(screen)
      #expect(table.contentOffset.y == offset)
      #expect(button.accessibilityIdentifier == "inbox-toggle-item-100")

      state.items[100].kind = .approval
      state.items[100].decision = DecisionCard(
        id: "request", carryingSessionId: "session-100", title: "Run?", detail: "Details",
        kind: .approval)
      state.hasMoreSessions = true
      inbox().update(host, in: .init())
      await draw(screen)
      let approve = try #require(button.accessibilityCustomActions?.first { $0.name == "Approve" })
      let approveItem = try #require(approve.actionHandler)
      #expect(approveItem(approve))
      #expect(approved == ["request"])
      state.items[100].isReadOnly = true
      inbox().update(host, in: .init())
      await draw(screen)
      #expect(!approveItem(approve))
      #expect(!(button.accessibilityCustomActions ?? []).contains { $0.name == "Approve" })
      try await loadMore(in: table, screen: screen)
      #expect(loaded == 1)
    }

    @Test(
      "New arrivals keep the visible Inbox item in place and an active reply editable",
      arguments: [393, 1024])
    func incomingItems(width: Int) async throws {
      var state = InboxViewState(items: (0..<180).map(item))
      state.now = now
      state.items[0].canReply = true
      var replies = [String]()
      var edited: [String] = []
      var actions = InboxActions(open: { _ in }, reply: { _, text in replies.append(text) })
      actions.editReply = { edited.append($0.id) }
      let store = try #require(UserDefaults(suiteName: UUID().uuidString))
      store.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
      func inbox() -> InboxView {
        InboxView(state: state, actions: actions, store: store)
      }
      let host = inbox().makeView()
      let screen = try InProcessWindow(
        view: host, width: CGFloat(width), height: 852,
        horizontalSizeClass: width == 393 ? .compact : .regular)
      defer { screen.close() }
      await draw(screen)
      let table = try #require(
        screen.views(UITableView.self).first { $0.accessibilityIdentifier == "inbox" })
      let detail = try #require(
        table.visibleCells.first { $0.accessibilityIdentifier == "inbox-detail-item-0" })
      let editor = try #require(screen.views(UITextView.self).first { $0.isDescendant(of: detail) })
      #expect(detail is MobileInboxReplyCell)
      #expect(editor.becomeFirstResponder())
      editor.insertText("A draft")
      editor.selectedRange = NSRange(location: 2, length: 1)
      var newest = item(181)
      newest.date = now.addingTimeInterval(10)
      state.items.insert(newest, at: 0)
      inbox().update(host, in: .init())
      await draw(screen)
      #expect(editor.isFirstResponder)
      #expect(editor.selectedRange == NSRange(location: 2, length: 1))
      try await screen.activate("inbox-send-item-0")
      #expect(replies == ["A draft"])
      try await checkReplyPhases(in: screen, editor: editor) { phase in
        state.items[1].reply = phase
        inbox().update(host, in: .init())
        await draw(screen)
      }
      #expect(edited.contains("item-0"))
      #expect(replies == ["A draft", "A draft\nagain"])
      try await checkArrivalAnchor(in: table, screen: screen) {
        var arrival = item(180)
        arrival.date = now.addingTimeInterval(20)
        state.items.insert(arrival, at: 0)
        inbox().update(host, in: .init())
      }
    }

    private func checkArrivalAnchor(
      in table: UITableView, screen: InProcessWindow, insert: () -> Void
    ) async throws {
      table.scrollToRow(at: IndexPath(row: 101, section: 0), at: .top, animated: false)
      await draw(screen)
      let first = try #require(table.visibleCells.first)
      let identifier = try #require(first.accessibilityIdentifier)
      let before = first.convert(CGPoint.zero, to: table.superview).y
      insert()
      await draw(screen)
      let retained = try #require(
        table.visibleCells.first { $0.accessibilityIdentifier == identifier })
      let after = retained.convert(CGPoint.zero, to: table.superview).y
      #expect(abs(after - before) <= 1)
    }

    private func checkReplyPhases(
      in screen: InProcessWindow, editor: UITextView, setPhase: (InboxReplyPhase) async -> Void
    ) async throws {
      await setPhase(.sending)
      #expect(!editor.isEditable)
      #expect(try !screen.isEnabled("inbox-open-item-0"))
      #expect(try !screen.isEnabled("inbox-send-item-0"))
      await setPhase(.failed(message: "Try again"))
      #expect(screen.shows("inbox-reply-error-item-0"))
      #expect(editor.text == "A draft")
      #expect(editor.becomeFirstResponder())
      editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
      let firstLineHeight = editor.bounds.height
      editor.insertText("\n")
      editor.insertText("again")
      await draw(screen)
      #expect(editor.bounds.height > firstLineHeight)
      let command = try #require(
        editor.keyCommands?.first { $0.modifierFlags == .command && $0.input == "\r" })
      let action = try #require(command.action)
      #expect(UIApplication.shared.sendAction(action, to: editor, from: command, for: nil))
      editor.insertText(String(repeating: "\nline", count: 10))
      await draw(screen)
      let lineHeight = try #require(editor.font).lineHeight
      let insets = editor.textContainerInset.top + editor.textContainerInset.bottom
      #expect(abs(editor.bounds.height - ceil(6 * lineHeight + insets)) <= 1)
      editor.resignFirstResponder()
      await setPhase(.sent)
      #expect(screen.shows("inbox-reply-sent-item-0"))
      await setPhase(.idle)
      #expect(editor.text.isEmpty)
      #expect(try !screen.isEnabled("inbox-send-item-0"))
    }

    private func draw(_ screen: InProcessWindow) async {
      screen.controller.view.setNeedsLayout()
      screen.controller.view.layoutIfNeeded()
      await screen.settle()
    }

    private func loadMore(in table: UITableView, screen: InProcessWindow) async throws {
      let path = IndexPath(row: 0, section: table.numberOfSections - 1)
      table.scrollToRow(at: path, at: .bottom, animated: false)
      await draw(screen)
      #expect(table.cellForRow(at: path) is InboxPagingCell)
      try await screen.activate("inbox-load-more")
    }

    private func activateReusedRow(in table: UITableView, screen: InProcessWindow) async throws
      -> UIButton
    {
      let first = try #require(
        screen.views(UIButton.self).first { $0.accessibilityIdentifier == "inbox-toggle-item-0" })
      #expect(first.accessibilityTraits.contains(.selected))
      #expect(first.accessibilityValue == "Expanded")
      #expect(screen.shows("inbox-send-item-0"))
      first.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(first.accessibilityValue == "Collapsed")
      #expect(!screen.shows("inbox-send-item-0"))
      let initial = Set(screen.views(MobileInboxCell.self).map(ObjectIdentifier.init))
      #expect(!initial.isEmpty && initial.count < 30)
      for target in [45, 100] {
        table.scrollToRow(at: IndexPath(row: target, section: 0), at: .top, animated: false)
        table.layoutIfNeeded()
      }
      #expect(
        !initial.isDisjoint(with: screen.views(MobileInboxCell.self).map(ObjectIdentifier.init)))
      let button = try #require(
        screen.views(UIButton.self).first { $0.accessibilityIdentifier == "inbox-toggle-item-100" })
      #expect(button.accessibilityValue == "Collapsed")
      let read = try #require(
        button.accessibilityCustomActions?.first { $0.name == "Mark as read" })
      let readItem = try #require(read.actionHandler)
      #expect(readItem(read))

      let path = IndexPath(row: 100, section: 0)
      #expect(table.dataSource?.tableView?(table, canEditRowAt: path) == true)
      let open = try #require(
        table.delegate?.tableView?(table, leadingSwipeActionsConfigurationForRowAt: path)?.actions
          .first)
      #expect(open.title == "Open")
      open.handler(open, table) { _ in }

      button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(
        button.accessibilityValue == "Expanded" && button.accessibilityTraits.contains(.selected))
      #expect(screen.shows("inbox-open-item-100"))
      return button
    }
  }
#endif
