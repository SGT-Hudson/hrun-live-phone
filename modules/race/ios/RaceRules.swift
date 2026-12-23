import Foundation

/// A message as the server sends it, already a sentence. Times are the server's, in milliseconds.
struct Message: Equatable {
  let id: Int
  /// Whose turn it is: the copilot's (0), then who waits by the road (1), then the automatic ones (2).
  let p: Int
  /// What an automatic one is about: km, point or pace; nil when it is not known.
  let k: String?
  let say: String
  let made: Int
  let expires: Int
  /// Seconds it is worth saying after it arrives; 0: until it expires.
  let valid: Int
}

/// What the server answers. The words that only the phone can finish or say come in it, so that changing
/// them needs no other app.
struct Answer {
  let now: Int
  let last: Int
  let every: Int?
  let late: [String]?
  let net: [String]?
  let session: String?
  let messages: [Message]

  init?(_ data: Data) {
    guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    self.init(json)
  }

  /// Nil when it is not an answer. A message that cannot be read is left out: the others matter more.
  init?(_ json: [String: Any]) {
    guard
      let now = (json["now"] as? NSNumber)?.intValue,
      let last = (json["last"] as? NSNumber)?.intValue,
      let all = json["msgs"] as? [Any]
    else { return nil }
    self.now = now
    self.last = last
    every = (json["every"] as? NSNumber).map(\.intValue).flatMap { $0 > 0 ? $0 : nil }
    late = (json["late"] as? [String]).flatMap { $0.count == 2 ? $0 : nil }
    net = (json["net"] as? [String]).flatMap { $0.count == 2 ? $0 : nil }
    session = (json["session"] as? [String: Any])
      .flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
      .flatMap { String(data: $0, encoding: .utf8) }
    messages = all.compactMap { ($0 as? [String: Any]).flatMap(Message.init) }
  }
}

/// What has to sound now. `message` is nil for the phone's own phrases about the connection.
struct Speech {
  enum What: String { case message, `repeat`, offline, back }

  let what: What
  let text: String
  let message: Message?
}

/// What was done with a message: 1 said, 2 dropped before its turn, 3 the voice failed, 4 muted.
struct Report: Equatable {
  let id: Int
  let state: Int
  let lag: Int?

  /// As it goes in a call and in what is saved.
  var json: [Any] { [id, state, lag ?? NSNull()] }
}

/// The last message that sounded, for the screen and for «Repetir el último». `at` is the server's time.
struct Last {
  let message: Message
  let text: String
  let at: Int
}

/// What is said, when and in which order, and what the server is told about it. The twin of `RaceRules.kt`,
/// where the reasons are: the cases in `race-rules.cases.json` hold for both.
///
/// Every `at` is a time since boot. Whoever uses it saves `saved()` after each call that may change it and
/// before anything sounds.
final class RaceRules {
  private struct Waiting {
    let message: Message
    let until: Int
    var tries = 0
  }

  private struct Current {
    let speech: Speech
    let waiting: Waiting?
    var begun = false
    var lag: Int?
  }

  /// The last id that was dealt with, also while waiting for a race; nil when no answer has said it yet.
  private(set) var since: Int?
  private(set) var last: Last?
  /// Seconds between two calls, as the server says.
  private(set) var every = RaceRules.everyS

  /// When «Empezar» was, until the first answer of the race.
  private var beganAt: Int?
  private var waiting: [Waiting] = []
  private var reports: [Report] = []
  private var current: Current?
  private var repeatAsked = false
  /// Server time minus the phone's time since boot, or nil before the first answer.
  private var offset: Int?
  private var answeredAt: Int
  private var toldOffline = false
  private var toldOfflineAt: Int?
  private var tellBack = false
  private var mutedUntil = 0
  private var muteMs = 0
  private var late = RaceRules.lateWords
  private var net = RaceRules.netWords

  /// Called for each report as it is made, to be logged.
  private let onReport: (Report) -> Void

  init(at: Int, saved: [String: Any]? = nil, onReport: @escaping (Report) -> Void = { _ in }) {
    answeredAt = at
    self.onReport = onReport
    if let saved { restore(saved, at) }
  }

  // MARK: - What happens

  /// An answer to a linked phone that waits: what comes after `last` is for the race that begins next.
  func waited(_ last: Int) {
    since = max(since ?? 0, last)
  }

  /// A 200 of the server. `sent` and `at` are times since boot.
  func answered(sent: Int, at: Int, _ answer: Answer) {
    setClock(sent: sent, received: at, now: answer.now)
    answeredAt = at
    if toldOffline {
      toldOffline = false
      tellBack = true
    }
    if let seconds = answer.every { every = min(max(seconds, Self.fastestS), Self.slowestS) }
    if let words = answer.late { late = words }
    if let words = answer.net { net = words }

    // Nothing from before «Empezar» is said. Only now is it known when that was for the server.
    let began = beganAt.flatMap { serverTime(at: $0) }
    beganAt = nil
    guard let from = since else {
      since = answer.last
      return
    }
    var seen = Set<Int>()
    let fresh = answer.messages.filter { $0.id > from && seen.insert($0.id).inserted }.sorted { $0.id < $1.id }
    for message in fresh {
      if let began, message.made < began { report(message, Self.dropped) } else { arrived(message, at: at, now: answer.now) }
    }
    // Also past what is not for the voice, and past what could not be read.
    since = max(from, answer.last, fresh.last?.id ?? from)
  }

  private func arrived(_ message: Message, at: Int, now: Int) {
    if mutedFor(at: at) > 0 { return report(message, Self.muted) }
    // After a stretch without coverage only the latest km is worth saying.
    if message.p == Self.auto, let kind = message.k {
      drop(Self.dropped) { $0.message.p == Self.auto && $0.message.k == kind }
    }
    let until = message.valid > 0 ? min(message.expires, now + message.valid * 1000) : message.expires
    waiting.append(Waiting(message: message, until: until))
  }

  /// Is there something to say now? What is not to be said any more is put aside here.
  func ready(at: Int, speaker: Bool) -> Bool {
    guard current == nil else { return false }
    if repeatAsked { return true }
    let quiet = speaker || mutedFor(at: at) > 0
    if quiet { tellBack = false }
    if tellBack || (!quiet && isOutageDue(at)) { return true }

    guard let server = serverTime(at: at) else { return false }
    drop(Self.dropped) { server >= $0.until }
    if quiet { drop(Self.muted) { _ in true } }
    return !waiting.isEmpty
  }

  /// The next thing to say, which is then the current one until `ended` or `failed`.
  func next(at: Int, speaker: Bool) -> Speech? {
    guard ready(at: at, speaker: speaker) else { return nil }
    let speech: Speech
    var from: Waiting?
    if repeatAsked, let again = last {
      repeatAsked = false
      speech = Speech(what: .repeat, text: text(of: again.message, at), message: again.message)
    } else if tellBack {
      tellBack = false
      speech = Speech(what: .back, text: net[1], message: nil)
    } else if !speaker, mutedFor(at: at) == 0, isOutageDue(at) {
      toldOffline = true
      toldOfflineAt = at
      speech = Speech(what: .offline, text: net[0], message: nil)
    } else {
      let order = waiting.indices.min { (waiting[$0].message.p, waiting[$0].message.id) < (waiting[$1].message.p, waiting[$1].message.id) }
      guard let first = order else { return nil }
      let one = waiting.remove(at: first)
      from = one
      speech = Speech(what: .message, text: text(of: one.message, at), message: one.message)
    }
    current = Current(speech: speech, waiting: from)
    return speech
  }

  /// It starts to sound. Its delay is counted here.
  func began(at: Int) {
    guard let now = current, !now.begun else { return }
    current?.begun = true
    guard let message = now.waiting?.message, let server = serverTime(at: at) else { return }
    current?.lag = max(0, server - message.made)
    last = Last(message: message, text: now.speech.text, at: server)
  }

  /// It sounded to the end.
  func ended(at: Int) {
    began(at: at)
    if let now = current, let one = now.waiting { report(one.message, Self.said, now.lag) }
    current = nil
  }

  /// The voice failed. It is tried again only while nothing of the message can have been heard.
  func failed() {
    guard let now = current else { return }
    current = nil
    guard var one = now.waiting else { return }
    one.tries += 1
    if now.begun || one.tries >= Self.mostTries { return report(one.message, Self.failed) }
    waiting.append(one)
  }

  // MARK: - What the runner asks for

  /// «Repetir el último». False when nothing has been said yet.
  func repeatLast() -> Bool {
    repeatAsked = last != nil
    return repeatAsked
  }

  /// «Silenciar»: what waits and what arrives meanwhile is never said afterwards.
  func mute(at: Int, ms: Int) {
    mutedUntil = at + ms
    muteMs = ms
    drop(Self.muted) { _ in true }
  }

  func unmute() {
    mutedUntil = 0
  }

  /// How much of the silence is left.
  func mutedFor(at: Int) -> Int {
    max(0, mutedUntil - at)
  }

  /// «Terminar»: what was left unsaid is his own silence.
  func finish() {
    if let one = current?.waiting { report(one.message, Self.muted) }
    current = nil
    repeatAsked = false
    drop(Self.muted) { _ in true }
  }

  // MARK: - What the server is told

  /// The reports for the next call. `settled` with how many went forgets them, once the server has them or
  /// will never take them.
  func batch() -> [Report] {
    Array(reports.prefix(Self.batchSize))
  }

  func settled(_ count: Int) {
    reports.removeFirst(min(count, reports.count))
  }

  private func report(_ message: Message, _ state: Int, _ lag: Int? = nil) {
    add(Report(id: message.id, state: state, lag: lag))
  }

  private func add(_ report: Report) {
    reports.append(report)
    onReport(report)
  }

  private func drop(_ state: Int, _ which: (Waiting) -> Bool) {
    let gone = waiting.filter(which)
    waiting.removeAll(where: which)
    for one in gone.sorted(by: { $0.message.id < $1.message.id }) { report(one.message, state) }
  }

  // MARK: - The clock and the words

  /// The error is at most half of what the call took.
  func setClock(sent: Int, received: Int, now: Int) {
    let took = received - sent
    if offset != nil && took > Self.slowAnswerMs { return }
    offset = now + took / 2 - received
  }

  /// The server's time at a time since boot, or nil before the first answer.
  func serverTime(at moment: Int) -> Int? {
    offset.map { $0 + moment }
  }

  /// Said once in each cut, and at most every ten minutes.
  private func isOutageDue(_ at: Int) -> Bool {
    guard !toldOffline, at - answeredAt >= Self.outageMs else { return false }
    guard let told = toldOfflineAt else { return true }
    return at < told || at - told >= Self.outageEveryMs
  }

  /// The copilot's own words, when they come late, say how old they are.
  private func text(of message: Message, _ at: Int) -> String {
    guard let server = serverTime(at: at) else { return message.say }
    let age = server - message.made
    if message.p != Self.copilot || age <= Self.lateMs { return message.say }
    let minutes = age / 60_000
    return (minutes == 1 ? late[0] : late[1].replacingOccurrences(of: "{n}", with: String(minutes))) + message.say
  }

  // MARK: - What outlives the process

  /// «Empezar»: what a new race starts from, given what was saved until then. It asks for what came after
  /// the last answer even if the race begins without coverage. What the server has not been told of an
  /// earlier race still goes, and nothing else of it stays.
  static func begin(_ saved: [String: Any]?, at: Int) -> [String: Any] {
    var new: [String: Any] = ["beganAt": at, "reports": saved?["reports"] ?? []]
    new["since"] = saved?["since"]
    return new
  }

  func saved() -> [String: Any] {
    var all: [String: Any] = [
      "every": every,
      "waiting": waiting.map { one in one.message.json.merging(["until": one.until, "tries": one.tries]) { own, _ in own } },
      "reports": reports.map(\.json),
      "toldOffline": toldOffline,
      "mutedUntil": mutedUntil,
      "muteMs": muteMs,
      "late": late,
      "net": net,
    ]
    all["since"] = since
    all["beganAt"] = beganAt
    all["current"] = current?.waiting?.message.id
    all["toldOfflineAt"] = toldOfflineAt
    if let last { all["last"] = last.message.json.merging(["text": last.text, "at": last.at]) { own, _ in own } }
    return all
  }

  private func restore(_ saved: [String: Any], _ at: Int) {
    since = saved.int("since")
    // As with the silence: after a restart of the phone it would be in the future.
    beganAt = saved.int("beganAt").map { min($0, at) }
    every = saved.int("every") ?? Self.everyS
    for one in saved["waiting"] as? [[String: Any]] ?? [] {
      guard let message = Message(one), let until = one.int("until") else { continue }
      waiting.append(Waiting(message: message, until: until, tries: one.int("tries") ?? 0))
    }
    for one in saved["reports"] as? [[Any]] ?? [] {
      guard one.count == 3, let id = (one[0] as? NSNumber)?.intValue, let state = (one[1] as? NSNumber)?.intValue else { continue }
      reports.append(Report(id: id, state: state, lag: (one[2] as? NSNumber)?.intValue))
    }
    // Nobody knows how much of it was heard before the app died.
    if let id = saved.int("current") { add(Report(id: id, state: Self.failed, lag: nil)) }
    if let one = saved["last"] as? [String: Any], let message = Message(one), let text = one["text"] as? String, let at = one.int("at") {
      last = Last(message: message, text: text, at: at)
    }
    toldOffline = (saved["toldOffline"] as? NSNumber)?.boolValue ?? false
    toldOfflineAt = saved.int("toldOfflineAt")
    muteMs = saved.int("muteMs") ?? 0
    // If the phone was switched off the time since boot began again, and the silence would never end.
    let until = saved.int("mutedUntil") ?? 0
    mutedUntil = until - at <= muteMs ? until : 0
    if let words = saved["late"] as? [String], words.count == 2 { late = words }
    if let words = saved["net"] as? [String], words.count == 2 { net = words }
  }

  private static let copilot = 0
  private static let auto = 2

  private static let said = 1
  private static let dropped = 2
  private static let failed = 3
  private static let muted = 4

  private static let everyS = 5
  private static let fastestS = 2
  private static let slowestS = 60
  private static let lateMs = 60_000
  private static let outageMs = 180_000
  private static let outageEveryMs = 600_000
  private static let slowAnswerMs = 2_000
  private static let mostTries = 3
  /// The server takes 200 at a time and forgets the rest.
  private static let batchSize = 100

  /// Until the first answer brings the server's.
  private static let lateWords = ["Hace 1 minuto, ", "Hace {n} minutos, "]
  private static let netWords = ["Sin conexión.", "Vuelve la conexión."]
}

/// Whether what is given to the voice is heard, from what the voice itself tells: for the screen.
struct VoiceHealth {
  private var isThere = true
  private var failures = 0

  /// One message that fails may be the phone's doing. Two in a row are the voice's.
  var isBroken: Bool { !isThere || failures >= 2 }

  /// One event of the voice, as it goes into the log. Only a message said to the end proves that it works.
  mutating func told(_ event: String, ok: Bool?, why: String?) {
    switch event {
    case "voice": isThere = ok == true
    case "said":
      isThere = true
      failures = 0
    // A call: the voice is not to blame.
    case "sayfail" where why != "interrupted": failures += 1
    default: break
    }
  }
}

extension Message {
  init?(_ json: [String: Any]) {
    guard
      let id = json.int("id"),
      let p = json.int("p"),
      let say = json["say"] as? String,
      let made = json.int("made"),
      let expires = json.int("expires")
    else { return nil }
    self.init(id: id, p: p, k: json["k"] as? String, say: say, made: made, expires: expires, valid: json.int("valid") ?? 0)
  }

  var json: [String: Any] {
    var all: [String: Any] = ["id": id, "p": p, "say": say, "made": made, "expires": expires, "valid": valid]
    all["k"] = k
    return all
  }
}

private extension [String: Any] {
  func int(_ name: String) -> Int? { (self[name] as? NSNumber)?.intValue }
}
