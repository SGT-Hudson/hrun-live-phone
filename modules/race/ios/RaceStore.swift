// NOT COMPILED FOR IPHONE. There is no Mac here: written against Apple's documentation and only checked
// with the Swift compiler for Linux, with hand-made stand-ins for Apple's frameworks. It has never run.
//
// Since 22-12-2026 `ios-tests/check-speaker.sh` compiles it, with the voice variant.

import Foundation

/// What has to outlive the app, to know when it opens again that a test was cut short.
final class RaceStore {
  private let defaults = UserDefaults.standard

  var running: Bool {
    get { defaults.bool(forKey: "race.running") }
    set { defaults.set(newValue, forKey: "race.running") }
  }

  var address: String { defaults.string(forKey: "race.address") ?? "" }

  /// The way of speaking of the last test, which the screen also shows.
  var variant: VoiceVariant { defaults.string(forKey: "race.variant").flatMap(VoiceVariant.init) ?? .a }

  var logFile: URL? {
    guard let name = defaults.string(forKey: "race.log") else { return nil }
    return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent(name)
  }

  func begin(address: String, variant: VoiceVariant) {
    defaults.set(address, forKey: "race.address")
    defaults.set(variant.rawValue, forKey: "race.variant")
    defaults.set("race-\(Int(Date().timeIntervalSince1970)).jsonl", forKey: "race.log")
    running = true
  }
}

/// What the screen shows. Written from the main thread and read from JavaScript's.
final class RaceStatus {
  static let shared = RaceStatus()

  private let lock = NSLock()
  private var fields: [String: Any] = [:]

  func set(_ name: String, _ value: Any?) {
    lock.withLock { fields[name] = value }
  }

  /// The name of the voice, or why there is none.
  func setVoice(_ fields: [String: Any?]) {
    let known = fields.compactMapValues { $0 }
    set("voice", known["name"] ?? known["why"])
  }

  func all() -> [String: Any] {
    lock.withLock { fields }
  }

  /// What belongs to the phone and not to a test stays.
  func clear() {
    lock.withLock { fields = fields.filter { $0.key == "voice" || $0.key == "battery" } }
  }
}
