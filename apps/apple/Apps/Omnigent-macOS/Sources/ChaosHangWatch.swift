#if DEBUG
  import Foundation
  import OSLog
  import OmnigentUIComponents

  nonisolated final class ChaosHangWatch: @unchecked Sendable {
    private static let logger = Logger(subsystem: "ai.omnigent.mac.lab", category: "chaos")
    private static let reports = 3
    private let path: String
    private let threshold: TimeInterval
    private let span: TimeInterval
    private let lock = NSLock()
    private var lastBeat = Date()
    private var isStopped = false

    init(path: String, threshold: TimeInterval = 20, span: TimeInterval = 5) {
      (self.path, self.threshold, self.span) = (path, threshold, span)
    }
    func start() {
      HangTrace.isEnabled = true
      Thread.detachNewThread { [self] in watch() }
    }
    func stop() { lock.withLock { isStopped = true } }
    private func watch() {
      var (reported, isHung) = (0, false)
      while !lock.withLock({ isStopped }) {
        // Run-loop block rather than DispatchQueue.main so modal loops still beat.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { [self] in
          lock.withLock { lastBeat = Date() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        Thread.sleep(forTimeInterval: min(1, threshold / 4))
        let silent = Date().timeIntervalSince(lock.withLock { lastBeat })
        guard silent >= threshold else {
          isHung = false
          continue
        }
        guard !isHung, reported < Self.reports else { continue }
        (isHung, reported) = (true, reported + 1)
        report(silentFor: silent, number: reported)
      }
    }
    private func report(silentFor silent: TimeInterval, number: Int) {
      let (before, sampleFile) = (HangTrace.passCounts(), "\(path).hang-\(number).txt")
      let sampler = sampling(into: sampleFile)
      Thread.sleep(forTimeInterval: span)
      let trace = HangTrace.report(since: before)
      append("HANG main thread silent for \(Int(silent)) s; over the next \(span) s, \(trace)\n")
      switch sampler {
      case .success(let process):
        process.waitUntilExit()
        append("sample: \(sampleFile), exit \(process.terminationStatus)\n")
      case .failure(let error): append("sample failed: \(error.localizedDescription)\n")
      }
    }
    private func sampling(into file: String) -> Result<Process, any Error> {
      let process = Process()
      process.executableURL = URL(filePath: "/usr/bin/sample")
      process.arguments = [
        "\(ProcessInfo.processInfo.processIdentifier)", "\(max(1, Int(span.rounded(.up))))",
        "-file", file,
      ]
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      return Result {
        try process.run()
        return process
      }
    }
    private func append(_ text: String) {
      do { try ChaosLog.appendFile(text, at: path) } catch {
        Self.logger.error("Chaos log write failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }
#endif
