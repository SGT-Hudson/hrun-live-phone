// NOT COMPILED FOR IPHONE. There is no Mac here: written against Apple's documentation and only checked
// with the Swift compiler for Linux, with hand-made stand-ins for Apple's frameworks. It has never run.

import Foundation

/// Times since boot, in milliseconds. Nobody can change them.
enum BootClock {
  /// Goes on while the phone sleeps.
  static func elapsed() -> Int { Int(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1_000_000) }

  /// How long the processor has been asleep in all that time.
  static func asleep() -> Int { elapsed() - Int(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1_000_000) }
}

/// The log of a test: one JSON object per line, with the same names as `RaceLog.kt`. Only used from
/// the main thread. Each line goes to the system in one write, so it outlives a crash of the app.
final class RaceLog {
  private let handle: FileHandle

  init?(file: URL) {
    if !FileManager.default.fileExists(atPath: file.path) {
      // With the usual stricter protection the file could not be written with the phone locked.
      FileManager.default.createFile(
        atPath: file.path,
        contents: nil,
        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
      )
    }
    guard let handle = try? FileHandle(forUpdating: file) else { return nil }
    self.handle = handle
    let size = (try? handle.seekToEnd()) ?? 0
    if size > 0 {
      try? handle.seek(toOffset: size - 1)
      let cutShort = (try? handle.readToEnd()) != Data("\n".utf8)
      if cutShort { try? handle.write(contentsOf: Data("\n".utf8)) }
    }
  }

  func write(_ event: String, _ fields: [String: Any?] = [:]) {
    var line: [String: Any] = fields.compactMapValues { $0 }
    line["t"] = Int(Date().timeIntervalSince1970 * 1000)
    line["m"] = BootClock.elapsed()
    line["e"] = event
    guard var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
    data.append(contentsOf: Data("\n".utf8))
    try? handle.write(contentsOf: data)
  }

  func sync() {
    try? handle.synchronize()
  }
}
