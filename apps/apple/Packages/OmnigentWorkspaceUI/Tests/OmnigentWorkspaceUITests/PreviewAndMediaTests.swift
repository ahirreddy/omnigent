import CoreGraphics
import Foundation
import OmnigentCoreFFI
@testable import OmnigentWorkspaceUI
import SceneKit
import Testing

/// Core non-UI media logic: 3D model loading, PDF comment coordinate conversion, and chunked
/// video streaming loader/playback.
@MainActor
@Suite("Media viewers logic", .serialized)
struct MediaViewerTests {
  @Test("STL and OBJ models read into SceneKit meshes and reject invalid payloads")
  func modelScenes() throws {
    #expect(ModelPreviewView.canRead(.stl) && ModelPreviewView.canRead(.obj))
    let obj = "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n"
    #expect(ModelPreviewView.scene(Data(obj.utf8), format: .obj) != nil)
    #expect(ModelPreviewView.scene(Data("not a model".utf8), format: .obj) == nil)
    let scene = try #require(ModelPreviewView.scene(Self.binarySTL, format: .stl))
    let meshes = ModelPreviewView.meshes(in: scene)
    #expect(!meshes.isEmpty)
    #expect(meshes.first?.geometry?.materials.first?.lightingModel == .physicallyBased)
  }

  /// One triangle as binary STL: an 80-byte header, the count, then the facet.
  private static var binarySTL: Data {
    func bytes(_ word: UInt32) -> [UInt8] {
      [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: word >> UInt32($0)) }
    }
    var data = Data(count: 80)
    data.append(contentsOf: bytes(1))
    let floats: [Float32] = [0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0]
    for value in floats { data.append(contentsOf: bytes(value.bitPattern)) }
    data.append(contentsOf: [0, 0])
    return data
  }

  @Test("PDF comment coordinates round-trip between page boxes and top-left fractions")
  func pdfCommentGeometry() throws {
    let box = CGRect(x: 0, y: 0, width: 600, height: 800)
    let line = CGRect(x: 60, y: 600, width: 300, height: 20)
    let fraction = try #require(PDFCommentCoordinator.fraction(line, in: box))
    #expect(fraction == CGRect(x: 0.1, y: 0.225, width: 0.5, height: 0.025))
    #expect(PDFCommentCoordinator.pageRect(fraction, in: box) == line)
    #expect(PDFCommentCoordinator.fraction(.zero, in: box) == nil)
    let span = FileTextSpan.pdf("Total", mark: PdfMark(page: 3, rects: [fraction]), path: "a.pdf")
    #expect(span.linesTitle == "page 3")
  }

  @Test("video loader plans bounded chunks, slices offsets, and validates content facts")
  func videoLoader() throws {
    let ranged = WorkspaceVideoLoader.Plan(start: 10, end: 20)
    #expect(ranged.length(from: 10) == 10 && ranged.length(from: 20) == 0)
    let open = WorkspaceVideoLoader.Plan(start: 0, end: nil)
    #expect(open.length(from: 5_000_000) == WorkspaceVideoLoader.chunkLength)
    let long = WorkspaceVideoLoader.Plan(start: 0, end: 5 * WorkspaceVideoLoader.chunkLength)
    #expect(long.length(from: 0) == WorkspaceVideoLoader.chunkLength)

    let part = WorkspaceVideoChunk(
      data: Data("cdef".utf8), offset: 2, totalLength: 10, videoType: "video/mp4")
    #expect(try WorkspaceVideoLoader.slice(part, from: 2, length: 3) == Data("cde".utf8))
    let whole = WorkspaceVideoChunk(
      data: Data("0123456789".utf8), offset: 0, totalLength: 10, videoType: "video/mp4")
    #expect(try WorkspaceVideoLoader.slice(whole, from: 7, length: 5) == Data("789".utf8))
    #expect(throws: WorkspaceVideoLoader.Failure.misplacedBytes) {
      try WorkspaceVideoLoader.slice(part, from: 1, length: 1)
    }

    let facts = try WorkspaceVideoLoader.facts(of: part)
    #expect(facts.type == "public.mpeg-4" && facts.length == 10)
    #expect(throws: WorkspaceVideoLoader.Failure.unsupportedType) {
      try WorkspaceVideoLoader.facts(
        of: WorkspaceVideoChunk(data: Data(), offset: 0, totalLength: 10, videoType: nil))
    }
    #expect(throws: WorkspaceVideoLoader.Failure.unknownLength) {
      try WorkspaceVideoLoader.facts(
        of: WorkspaceVideoChunk(
          data: Data(), offset: 0, totalLength: nil, videoType: "video/quicktime"))
    }
  }

  @Test("Play reads video chunks through the source and reports failures cleanly")
  func failedPlayback() async throws {
    let playback = WorkspaceVideoPlayback()
    let reads = ReadLog()
    playback.play { offset, length throws(WorkspaceFailure) in
      reads.ranges.append((offset, length))
      throw WorkspaceFailure(.runnerOffline, message: "asleep")
    }
    #expect(playback.phase == .loading)
    let deadline = ContinuousClock.now + .seconds(20)
    while playback.phase == .loading, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(playback.phase == .failed && !reads.ranges.isEmpty)
    playback.stop()
    #expect(playback.phase == .idle && playback.player == nil)
  }
}

@MainActor
private final class ReadLog {
  var ranges: [(UInt64, UInt64)] = []
}
