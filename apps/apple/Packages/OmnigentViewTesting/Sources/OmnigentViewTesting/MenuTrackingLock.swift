#if os(macOS)
  import Darwin

  enum MenuTrackingLock {
    static let path = "/tmp/omnigent-offscreen-menu-tracking.lock"
    static func holding<Result>(at file: String = path, _ body: () throws -> Result) throws
      -> Result
    {
      let descriptor = unsafe open(file, O_CREAT | O_RDWR | O_CLOEXEC, 0o666)
      guard descriptor >= 0, flock(descriptor, LOCK_EX) == 0 else {
        let failure = errno
        if descriptor >= 0 { close(descriptor) }
        throw MenuTrackingLockError.unavailable(failure)
      }
      defer { close(descriptor) }
      return try body()
    }
  }
  enum MenuTrackingLockError: Error, Equatable { case unavailable(Int32) }
#endif
