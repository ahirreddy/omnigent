#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentWorkspaceUI

  /// A preference with a dot in its key renders its reader for its own changes only.
  @MainActor
  @Suite("Stored preferences", .serialized)
  struct StoredPreferenceTests {
    private static let key = "probe.stored.choice"

    /// Body evaluations of the views under test.
    private enum Choice: String {
      case first, second
    }

    private final class Reader {
      let preference: StoredPreference<Choice>
      let label = WorkspaceLabel()
      let observation = NativeObservation()
      var renders = 0

      init(store: UserDefaults) {
        preference = StoredPreference(StoredPreferenceTests.key, default: .first, store: store)
        observation.observe { [weak self] in
          guard let self else { return }
          self.renders += 1
          self.label.value = "reader \(self.preference.value.rawValue)"
        }
      }
    }

    private func store() throws -> UserDefaults {
      try #require(UserDefaults(suiteName: "stored-preference-\(UUID())"))
    }

    @Test("unrelated writes to dotted keys leave the reader alone")
    func unrelatedWrite() async throws {
      let store = try store()
      let reader = Reader(store: store)
      let screen = OffscreenWindow(reader.label, width: 300, height: 200)
      defer { screen.close() }
      store.set(1, forKey: "probe.other.preference")
      await screen.settleTasks()
      #expect(reader.renders == 1)
      #expect(try screen.shownText().contains("reader first"))
    }

    @Test("the stored value is shown from the first frame and followed when it changes")
    func followsTheStore() async throws {
      let store = try store()
      store.set("second", forKey: Self.key)
      let reader = Reader(store: store)
      let screen = OffscreenWindow(reader.label, width: 300, height: 200)
      defer { screen.close() }
      #expect(try screen.shownText() == ["reader second"])
      store.set("first", forKey: Self.key)
      await screen.settleTasks()
      #expect(try screen.shownText() == ["reader first"])
      #expect(reader.renders == 2)
    }

    @Test("what the view sets is stored")
    func writesThrough() async throws {
      let store = try store()
      let reader = Reader(store: store)
      let screen = OffscreenWindow(reader.label, width: 300, height: 200)
      defer { screen.close() }
      reader.preference.value = .second
      await screen.settleTasks()
      #expect(try screen.shownText() == ["reader second"])
      #expect(store.string(forKey: Self.key) == "second")
      let enabled = StoredPreference("probe.enabled", default: true, store: store)
      #expect(enabled.value)
      enabled.value = false
      #expect(store.object(forKey: "probe.enabled") as? Bool == false)
    }

    @Test("a text preference preserves empty strings and follows removal")
    func text() throws {
      let store = try store()
      let saved = StoredPreference(Self.key, default: "Pinned", store: store)
      #expect(saved.value == "Pinned")
      saved.value = ""
      #expect(store.string(forKey: Self.key)?.isEmpty == true)
      store.set("Shared\nProjects", forKey: Self.key)
      #expect(saved.value == "Shared\nProjects")
      store.removeObject(forKey: Self.key)
      #expect(saved.value == "Pinned")
    }

    @Test("a stored choice that is missing or unknown reads as the default")
    func firstRenderChoice() throws {
      let store = try store()
      #expect(store.choice(Self.key, default: Choice.first) == .first)
      store.set("second", forKey: Self.key)
      #expect(store.choice(Self.key, default: Choice.first) == .second)
      store.set("neither", forKey: Self.key)
      #expect(store.choice(Self.key, default: Choice.first) == .first)
    }

    @Test("the file viewer follows and stores the current mode without replacing the picker")
    func fileViewer() async throws {
      let store = try store()
      let file = WorkspaceFile(
        path: "notes/plan.md", byteCount: 7,
        preview: .text(TextPreview(text: "# Plan\n", lineCount: 1)))
      var viewer = FileViewerView(file: file, source: SampleWorkspaceDataSource())
      viewer.defaults = store
      let screen = OffscreenWindow(viewer.makeView(), width: 900, height: 400)
      defer { screen.close() }
      let picker = try #require(screen.segmentedPickers.first)
      #expect(picker.selectedSegment == 0)
      store.set("source", forKey: FileViewerView.viewModeKey)
      await screen.settleTasks()
      #expect(screen.segmentedPickers.first === picker)
      #expect(try #require(screen.segmentedPickers.first).selectedSegment == 1)
      try screen.clickSegment(0, of: try #require(screen.segmentedPickers.first))
      #expect(store.string(forKey: FileViewerView.viewModeKey) == "preview")
    }
  }
#endif
