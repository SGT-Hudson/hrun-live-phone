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

  /// The link it had, if any, waits to be taken out as with «Desenlazar». Throws, and changes nothing, when
  /// the key cannot be kept.
  func link(address: String, key: String, session: String, code: String) throws {
    let before = exchange()
    try Vault.write(key, .key)
    if let before { wait(for: before) }
    rules = RaceRules.unlinked(rules)
    Self.sounds.clear()
    defaults.set(address, forKey: "race.address")
    defaults.set(session, forKey: "race.session")
    defaults.set(code, forKey: "race.code")
    defaults.removeObject(forKey: "race.ended")
    defaults.set(false, forKey: "race.running")
  }

  /// Who to call, or nil when the phone is not linked or its key cannot be read, now or ever: see `isKeyLost`.
  func exchange() -> Exchange? {
    guard session != nil, let address = defaults.string(forKey: "race.address"), case let .text(key) = Vault.read(.key) else { return nil }
    return Exchange(address: address, key: key)
  }

  /// Whether the key is gone for good. A Keychain that fails once must not cost him the link in the middle of a race.
  var isKeyLost: Bool { Vault.read(.key) == .lost }

  func isLinked(_ exchange: Exchange) -> Bool { self.exchange() == exchange }

  /// The links that he has undone and that the server still has: it may have been without coverage, and what
  /// the server knows of the phone goes when it hears of it. Their keys are for nothing else.
  /// Nil when they cannot be read now.
  var leaving: [Exchange]? {
    switch Vault.read(.leaving) {
    case let .text(all): return (try? JSONDecoder().decode([Exchange].self, from: Data(all.utf8))) ?? []
    case .lost: return []
    case .notNow: return nil
    }
  }

  /// «Desenlazar»: the key stops being this phone's and waits to be taken out.
  func leave() {
    if let exchange = exchange() { wait(for: exchange) }
    drop(nil)
  }

  private func wait(for exchange: Exchange) { keep((leaving ?? []) + [exchange]) }

  /// The server has taken it out.
  func left(_ exchange: Exchange) {
    if let all = leaving { keep(all.filter { $0 != exchange }) }
  }

  /// If they cannot be kept, the server goes on with a phone that no longer calls: nothing the runner would notice.
  private func keep(_ all: [Exchange]) {
    guard !all.isEmpty, let data = try? JSONEncoder().encode(all) else { return Vault.erase(.leaving) }
    try? Vault.write(String(decoding: data, as: UTF8.self), .leaving)
  }

  /// The start may move and the names may change after it was linked.
  func describe(_ session: String) {
    if session != self.session { defaults.set(session, forKey: "race.session") }
  }

  /// The key is erased. The logs stay: they say what happened.
  func forget(_ why: End) { drop(why) }

  private func drop(_ why: End?) {
    Vault.erase(.key)
    rules = RaceRules.unlinked(rules)
    Self.sounds.clear()
    defaults.removeObject(forKey: "race.session")
    defaults.set(false, forKey: "race.running")
    defaults.set(why?.rawValue, forKey: "race.ended")
  }

  /// A new race with its own log. What the server has not been told of an earlier one still goes.
  func begin() {
    let name = "race-\(Int(Date().timeIntervalSince1970 * 1000)).jsonl"
    rules = RaceRules.begin(rules, at: BootClock.elapsed())
    defaults.set(name, forKey: "race.log")
    defaults.set(true, forKey: "race.running")
    let old = ((try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? [])
      .filter { $0.hasPrefix("race-") && $0 != name }
      .sorted(by: >)
      .dropFirst(Self.logs - 1)
    for one in old { try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(one)) }
  }

  func end() {
    defaults.set(false, forKey: "race.running")
    Self.sounds.clear()
  }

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

  static let sounds = CheerSounds(folder: folder.appendingPathComponent("cheers"))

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
    /// The test cheers that wait in «Antes de salir», as the server gives them.
    var tests: [Cheer] = []
    /// The one that sounds now, and the last one that could not.
    var playing: Int?
    var unheard: Int?
    /// In a race: nothing that is given to the voice is heard.
    var voiceFails = false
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
