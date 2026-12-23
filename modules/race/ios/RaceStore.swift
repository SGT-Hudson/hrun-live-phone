import Foundation

/// What has to outlive the app: if iOS closes it, the next time it opens it goes on from here. The twin of
/// `RaceStore.kt`.
final class RaceStore {
  enum End: String {
    case unlinked
    case over
  }

  private let defaults = UserDefaults.standard

  /// The race this phone is linked to, as the server describes it; nil when it is not linked.
  var session: String? { defaults.string(forKey: "race.session") }

  /// The code it was linked with, so that a link opened twice does not do its work twice.
  var code: String? { defaults.string(forKey: "race.code") }

  /// Why it is not linked any more, when the server said so.
  var ended: String? { defaults.string(forKey: "race.ended") }

  var running: Bool { defaults.bool(forKey: "race.running") }

  var logFile: URL? { defaults.string(forKey: "race.log").map(Self.folder.appendingPathComponent) }

  /// The way of speaking that «Detalles» has chosen.
  var variant: VoiceVariant {
    get { defaults.string(forKey: "race.variant").flatMap(VoiceVariant.init) ?? .a }
    set { defaults.set(newValue.rawValue, forKey: "race.variant") }
  }

  /// The queue, the reports the server does not have yet, and where the last call left off.
  var rules: [String: Any]? {
    get {
      (try? Data(contentsOf: Self.rulesFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    }
    set {
      guard let newValue, let data = try? JSONSerialization.data(withJSONObject: newValue, options: [.sortedKeys]) else {
        try? FileManager.default.removeItem(at: Self.rulesFile)
        return
      }
      // With the usual stricter protection it could not be written with the phone locked.
      try? data.write(to: Self.rulesFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
  }

  func link(address: String, key: String, session: String, code: String) {
    Vault.write(key, .key)
    rules = nil
    defaults.set(address, forKey: "race.address")
    defaults.set(session, forKey: "race.session")
    defaults.set(code, forKey: "race.code")
    defaults.removeObject(forKey: "race.ended")
    defaults.set(false, forKey: "race.running")
  }

  /// Who to call, or nil when the phone is not linked or its key is not here: a backup put on another phone.
  func exchange() -> Exchange? {
    guard session != nil, let address = defaults.string(forKey: "race.address"), let key = Vault.read(.key) else { return nil }
    return Exchange(address: address, key: key)
  }

  func isLinked(_ exchange: Exchange) -> Bool { self.exchange() == exchange }

  /// The links that he has undone and that the server still has: it may have been without coverage, and what
  /// the server knows of the phone goes when it hears of it. Their keys are for nothing else.
  private(set) var leaving: [Exchange] {
    get {
      let all = Vault.read(.leaving).flatMap { try? JSONDecoder().decode([Exchange].self, from: Data($0.utf8)) }
      return all ?? []
    }
    set {
      let data = newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue)
      Vault.write(data.flatMap { String(data: $0, encoding: .utf8) }, .leaving)
    }
  }

  /// «Desenlazar»: the key stops being this phone's and waits to be taken out.
  func leave() {
    if let exchange = exchange() { leaving.append(exchange) }
    drop(nil)
  }

  /// The server has taken it out.
  func left(_ exchange: Exchange) {
    leaving.removeAll { $0 == exchange }
  }

  /// The start may move and the names may change after it was linked.
  func describe(_ session: String) {
    if session != self.session { defaults.set(session, forKey: "race.session") }
  }

  /// The key is erased. The logs stay: they say what happened.
  func forget(_ why: End) { drop(why) }

  private func drop(_ why: End?) {
    Vault.write(nil, .key)
    rules = nil
    defaults.removeObject(forKey: "race.session")
    defaults.set(false, forKey: "race.running")
    defaults.set(why?.rawValue, forKey: "race.ended")
  }

  /// A new race with its own log. What the server has not been told of an earlier one still goes.
  func begin() {
    let name = "race-\(Int(Date().timeIntervalSince1970 * 1000)).jsonl"
    rules = ["reports": rules?["reports"] ?? []]
    defaults.set(name, forKey: "race.log")
    defaults.set(true, forKey: "race.running")
    let old = ((try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? [])
      .filter { $0.hasPrefix("race-") && $0 != name }
      .sorted(by: >)
      .dropFirst(Self.logs - 1)
    for one in old { try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(one)) }
  }

  func end() { defaults.set(false, forKey: "race.running") }

  private static let logs = 3

  private static let folder: URL = {
    var place = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("race")
    try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    // The logs do not leave the phone unless he shares them, and a backup is leaving it.
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? place.setResourceValues(values)
    return place
  }()

  private static let rulesFile = folder.appendingPathComponent("rules.json")
}

/// What the screen shows and is not in the store. Written on the main thread and read from JavaScript's.
final class RaceStatus {
  static let shared = RaceStatus()

  struct Fields {
    /// Someone is in a race, or about to be: iOS is asking about the location.
    var racing = false
    var last: Last?
    /// Times since boot.
    var mutedUntil = 0
    var answeredAt: Int?
    /// In a race: since when there is no answer, counted from «Empezar» if there has been none.
    var silentFrom: Int?
    /// Whether the last call was answered; nil before the first.
    var answers: Bool?
    /// «Probar la voz»: `speaking`, `said` or `failed`; nil before the first try.
    var trial: String?
    /// As it was when the voice last sounded. At any other moment iOS gives an old one.
    var volume: Int?
    var battery: Int?
    var plugged = false
    var location = "ask"
  }

  private let lock = NSLock()
  private var fields = Fields()

  func read() -> Fields { lock.withLock { fields } }

  func change(_ how: (inout Fields) -> Void) { lock.withLock { how(&fields) } }
}
