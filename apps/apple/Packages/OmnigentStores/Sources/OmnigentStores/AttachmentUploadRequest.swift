import Foundation
import OmnigentCoreFFI
import OmnigentServices

/// The platform task for one attempt. Cancelling before the core hands it a request is safe.
@MainActor
final class AttachmentUploadRequest: AttachmentTransport {
  private let http: any HttpTransport
  private let changed: @MainActor @Sendable () -> Void
  private var task: Task<HttpResponse, any Error>?
  private(set) var cancelled = false

  init(http: any HttpTransport, changed: @escaping @MainActor @Sendable () -> Void) {
    self.http = http
    self.changed = changed
  }

  nonisolated func sendUpload(request: HttpRequest, progress: AttachmentProgress)
    async
    throws(TransportError) -> HttpResponse
  {
    try await send(request, progress: progress)
  }

  private func send(_ request: HttpRequest, progress: AttachmentProgress)
    async
    throws(TransportError) -> HttpResponse
  {
    guard !cancelled else { throw .Cancelled }
    changed()
    let task = Task { [http, changed] in
      if let live = http as? URLSessionHttpTransport {
        return try await live.upload(request) { fraction in
          if progress.report(fraction: fraction) { Task { @MainActor in changed() } }
        }
      }
      return try await http.send(request: request)
    }
    self.task = task
    defer { self.task = nil }
    do { return try await task.value } catch { throw TransportErrorMapping.map(error) }
  }

  func cancel() {
    cancelled = true
    task?.cancel()
  }
}
