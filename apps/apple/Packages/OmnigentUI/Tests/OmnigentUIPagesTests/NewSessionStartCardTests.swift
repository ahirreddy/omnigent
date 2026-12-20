#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension NewSessionPageTests {
    @Test("The desktop greeting follows the local time of day")
    func greeting() {
      #expect(NewSessionPage.greeting(hour: 11) == "Good morning. What should we build?")
      #expect(NewSessionPage.greeting(hour: 12) == "Good afternoon. What should we build?")
      #expect(NewSessionPage.greeting(hour: 16) == "Good afternoon. What should we build?")
      #expect(NewSessionPage.greeting(hour: 17) == "Good evening. What should we build?")
    }

    @Test("The desktop workspace choices, draft and actions share one column in that order")
    func pageContents() throws {
      var options = NewSessionOptions(folder: "/src/app")
      options.projects = ["Design"]
      var actions = log.actions
      actions.setName = { _ in }
      let draft = NativeValue.local("First line\nSecond line")
      func updatedPage() -> NewSessionPage {
        NewSessionPage(
          draft: draft, composer: ComposerSamples.start, actions: composerLog.actions,
          options: options, optionActions: actions)
      }
      let screen = OffscreenWindow(updatedPage().makeView(in: .init()), width: 1_000, height: 800)
      defer { screen.close() }
      screen.settle()
      #expect(try screen.shows(NewSessionPage.defaultHeading))
      let editor = try #require(screen.textView)
      #expect(try screen.shows("app"))
      func frame(_ identifier: String) throws -> CGRect {
        let view = try #require(
          screen.drawnViews.first { $0.accessibilityIdentifier() == identifier })
        return view.convert(view.bounds, to: screen.host)
      }
      let workspace = try frame("new-session-options")
      let controls = try frame("new-session-actions")
      let input = editor.convert(editor.bounds, to: screen.host)
      #expect(workspace.maxY <= input.minY)
      #expect(input.maxY <= controls.minY)
      let prompt = try #require(screen.drawnViews.first { $0 is ComposerCardSurface })
      let card = prompt.convert(prompt.bounds, to: screen.host)
      #expect(card.width == 768)
      #expect(workspace.minX == card.minX + 12)
      #expect(workspace.maxX == card.maxX - 12)
      #expect(workspace.maxY == card.minY)
      #expect(card.contains(controls))
      #expect(card.height >= 105)
      #expect(try frame("new-session-project").midY < workspace.maxY)
      #expect(try frame("new-session-name").minX > frame("new-session-project").maxX)
      options.project = "Design"
      updatedPage().update(screen.host, in: .init())
      screen.window.setContentSize(CGSize(width: 486, height: 554))
      screen.settle()
      let compact = prompt.convert(prompt.bounds, to: screen.host)
      #expect(compact.minX == 20)
      #expect(compact.width == 446)
      #expect(try frame("new-session-options").maxY == compact.minY)
      #expect(try compact.contains(frame("new-session-actions")))
      #expect(screen.textView === editor)
      #expect(editor.string == draft.value)
    }
  }
#endif
