#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension OffscreenWindow {
    fileprivate var terminalResumeButton: NSButton? {
      drawnViews.compactMap { $0 as? NSButton }.first {
        $0.title.hasPrefix("Resume ") || $0.title == "Resuming…"
      }
    }
  }

  @Suite("Transcript banners and empty states", .serialized)
  @MainActor
  struct TranscriptBannerTests {
    private typealias Fixture = TranscriptFixture

    @Test("The failure banner offers Resume only when the session can resume")
    func failureBanner() throws {
      let log = HostLog()
      let screen = transcriptScreen(
        { context in
          FailureBanner(message: "It broke", resume: { log.add("resume") }).makeView(in: context)
        })
      defer { screen.close() }
      #expect(try screen.shows("The last turn failed"))
      #expect(try screen.shows("It broke"))
      #expect(try screen.shows("Resume session"))
      try screen.clickControl(at: screen.controlFrames.count - 1)
      #expect(log.entries == ["resume"])

      let stuck = transcriptScreen({ context in
        FailureBanner(message: "It broke", resume: nil).makeView(in: context)
      })
      defer { stuck.close() }
      #expect(try !stuck.shows("Resume session"))
    }

    @Test("The error banner's Dismiss and Retry each do their own thing")
    func errorBannerActions() throws {
      let log = HostLog()
      let screen = transcriptScreen(
        { context in
          ErrorBanner(
            message: "No connection", dismiss: { log.add("dismiss") }, retry: { log.add("retry") }
          ).makeView(in: context)
        })
      defer { screen.close() }
      #expect(try screen.shows("No connection"))
      let count = screen.controlFrames.count
      try screen.clickControl(at: count - 2)
      try screen.clickControl(at: count - 1)
      #expect(log.entries == ["dismiss", "retry"])
    }

    @Test("An error banner with no actions has only its overflow menu")
    func errorBannerAlone() throws {
      let screen = transcriptScreen({ context in
        ErrorBanner(message: "No connection", title: "Offline").makeView(in: context)
      })
      defer { screen.close() }
      #expect(try screen.shows("Offline"))
      #expect(try !screen.shows("Retry"))
      #expect(screen.controlFrames.count == 1)
      let menu = try screen.openMenu(center(of: screen.controlFrames[0]))
      #expect(menu.items.map(\.title) == ["Copy Error"])
      SystemSideEffects.reset()
      try screen.choose("Copy Error", in: menu)
      #expect(copiedText() == "No connection")
    }

    @Test("A notice's overflow copy isn't called an error, and it has none without text to copy")
    func noticeMenu() throws {
      let screen = transcriptScreen(
        { context in
          StatusBanner(
            kind: .notice, title: "Moved", detail: "Elsewhere", copyText: "Elsewhere",
            identifier: "n"
          ).makeView(in: context)
        })
      defer { screen.close() }
      let menu = try screen.openMenu(center(of: screen.controlFrames[0]))
      #expect(menu.items.map(\.title) == ["Copy"])

      let bare = transcriptScreen(
        { context in
          StatusBanner(kind: .uncertain, title: nil, detail: "Unclear", identifier: "u").makeView(
            in: context)
        })
      defer { bare.close() }
      #expect(try bare.shows("Unclear"))
      #expect(bare.controlFrames.isEmpty)
    }

    @Test("Each banner kind has its own glyph")
    func bannerKinds() {
      let kinds: [StatusBannerKind] = [.failure, .uncertain, .notice]
      #expect(Set(kinds.map(\.systemImage)).count == 3)
    }

    @Test("A superseded session opens its successor, or just says so without a host")
    func superseded() throws {
      let log = HostLog()
      let section = EventSection(
        id: "superseded", title: "Moved on", summary: "Continued elsewhere", sessionId: "next")
      let screen = transcriptScreen(
        { context in SupersededBanner(section: section, target: "next").makeView(in: context) },
        actions: ConversationActions(openSession: { log.add($0) }))
      defer { screen.close() }
      #expect(try screen.shows("Moved on"))
      try screen.clickControl(at: 0)
      #expect(log.entries == ["next"])

      let readOnly = transcriptScreen({ context in
        SupersededBanner(section: section, target: "next").makeView(in: context)
      })
      defer { readOnly.close() }
      #expect(try readOnly.shows("Continued elsewhere"))
      #expect(readOnly.controlFrames.isEmpty)
    }

    @Test("Startup is a spinner line until the launch fails, then a banner with the reason")
    func startup() throws {
      let starting = transcriptScreen(
        { context in
          StartupLine(section: EventSection(id: "startup", title: "", summary: "Provisioning"))
            .makeView(in: context)
        })
      defer { starting.close() }
      #expect(try starting.shows("Provisioning"))

      let failed = transcriptScreen(
        { context in
          StartupLine(
            section: EventSection(
              id: "startup", title: "", summary: "Sandbox failed",
              details: [
                DetailSection(id: "stage", title: "Stage", text: "failed"),
                DetailSection(id: "error", title: "Error", text: "Out of disk"),
              ])
          ).makeView(in: context)
        })
      defer { failed.close() }
      #expect(try failed.shows("Sandbox failed"))
      #expect(try failed.shows("Out of disk"))
    }

    @Test("An empty conversation says what to do next, for each kind of empty")
    func emptyText() {
      var state = ConversationViewState(header: Fixture.header)
      #expect(EmptyTranscriptView.title(state) == EmptyTranscriptView.heading)
      #expect(EmptyTranscriptView.detail(state) == "Send a message to get started.")
      state.header.readOnly = true
      #expect(EmptyTranscriptView.detail(state) == "This session has no messages yet.")
      state.hasMoreHistory = true
      #expect(EmptyTranscriptView.title(state) == "No messages on this page")
      #expect(EmptyTranscriptView.detail(state) == "Load earlier messages to continue.")
    }

    @Test("An empty conversation draws loading first, never the empty heading")
    func emptyStates() throws {
      var state = ConversationViewState(header: Fixture.header)
      state.isHydrating = true
      let loading = transcriptScreen({ context in
        EmptyTranscriptView(state: state).makeView(in: context)
      })
      defer { loading.close() }
      #expect(try loading.shows("Loading conversation\u{2026}"))
      #expect(try !loading.shows(EmptyTranscriptView.heading))

      state.isHydrating = false
      let empty = transcriptScreen({ context in
        EmptyTranscriptView(state: state).makeView(in: context)
      })
      defer { empty.close() }
      #expect(try empty.shows(EmptyTranscriptView.heading))

      state.turnStartedAt = Date(timeIntervalSince1970: 0)
      let running = transcriptScreen({ context in
        EmptyTranscriptView(state: state).makeView(in: context)
      })
      defer { running.close() }
      #expect(try !running.shows(EmptyTranscriptView.heading))
    }

    @Test("The terminal pane shows the surface, its stage, or the way back")
    func terminalStates() throws {
      let log = HostLog()
      func pane(_ status: TerminalStatus, resumes: Bool = true, keepsPanes: Bool = false)
        -> OffscreenWindow<NSView>
      {
        var state = ConversationViewState(header: Fixture.header, terminal: status)
        state.terminalKeepsPanes = keepsPanes
        var actions = ConversationActions()
        if resumes { actions.resume = { log.add(keepsPanes ? "kept" : "resume") } }
        return transcriptScreen { context in
          ConversationScreen(
            state: state, composer: ComposerViewState(), draft: ComposerDraft(.constant("")),
            showsInspector: .constant(false), mode: .constant(.terminal),
            actions: actions, composerActions: ComposerActions(send: {})
          ) { _ in NSTextField(labelWithString: keepsPanes ? "The shells" : "The surface") }
          .makeView(in: context)
        }
      }
      let ready = pane(.ready)
      defer { ready.close() }
      #expect(try ready.shows("The surface"))

      let staged = pane(.startingUp(stage: "Provisioning"))
      defer { staged.close() }
      #expect(try staged.shows("Provisioning\u{2026}"))
      let starting = pane(.startingUp(stage: nil))
      defer { starting.close() }
      #expect(try starting.shows("Starting up\u{2026}"))

      let offline = pane(.sandboxOffline)
      defer { offline.close() }
      #expect(try offline.shows("The sandbox is offline."))
      #expect(try offline.shows("Resume sandbox"))
      try offline.click(#require(offline.terminalResumeButton))
      #expect(log.entries == ["resume"])

      let harness = pane(.harnessNotRunning)
      defer { harness.close() }
      #expect(try harness.shows("The harness is not running."))
      #expect(try harness.shows("Resume session"))

      let resuming = pane(.resuming)
      defer { resuming.close() }
      #expect(try resuming.shows("Resuming\u{2026}"))
      // While it resumes, the button can't take a second click.
      #expect(resuming.terminalResumeButton?.isEnabled == false)

      let noHost = pane(.sandboxOffline, resumes: false)
      defer { noHost.close() }
      #expect(noHost.terminalResumeButton == nil)

      // A split whose shells still run keeps its panes under the state, as the web's.
      let kept = pane(.harnessNotRunning, keepsPanes: true)
      defer { kept.close() }
      #expect(try kept.shows("The shells"))
      #expect(try kept.shows("The harness is not running."))
      try kept.click(#require(kept.terminalResumeButton))
      #expect(log.entries == ["resume", "kept"])
    }

    @Test("The agent info popover lists only what the agent has")
    func agentInfo() throws {
      let full = transcriptScreen(
        { context in
          AgentInfoPopover(info: AgentInfo(name: "Otto", tools: ["Bash"], policies: ["No main"]))
            .makeView(in: context)
        })
      defer { full.close() }
      for text in ["Otto", "Tools", "Bash", "Policies", "No main"] {
        #expect(try full.shows(text), "\(text)")
      }
      let bare = transcriptScreen({ context in
        AgentInfoPopover(info: AgentInfo(name: "Otto")).makeView(in: context)
      })
      defer { bare.close() }
      #expect(try !bare.shows("Tools"))
      #expect(try !bare.shows("Policies"))
    }

    @Test("The terminal placeholder names its harness")
    func placeholder() throws {
      let screen = transcriptScreen({ context in
        TerminalPlaceholderView(harness: nil).makeView(in: context)
      })
      defer { screen.close() }
      #expect(try screen.shows("Terminal surface placeholder."))
    }

    private func center(of frame: CGRect) -> CGPoint {
      CGPoint(x: frame.midX, y: frame.midY)
    }
  }
#endif
