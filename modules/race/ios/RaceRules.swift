import Foundation

/// A message as the server sends it, already a sentence. Times are the server's, in milliseconds.
struct Message: Equatable {
  let id: Int
  /// Whose turn it is: the copilot's (0), then who waits by the road (1), then the automatic ones (2).
  let p: Int
  /// What an automatic one is about: km, point or pace. Of who waits, which of the two warnings it is: 200m or 50m.
  /// Nil when it is not known.
  let k: String?
  let say: String
  let made: Int
  let expires: Int
  /// Seconds it is worth saying after it arrives; 0: until it expires.
  let valid: Int
  /// Who waits and on which side: the same in the two warnings of one wait. Nil when the server does not say.
  var near: String?
}

/// A voice cheer as the server offers it: `say` goes before its sound, which lasts `ms`. The server's list is the
/// whole of what may sound now, and not only the new ones.
struct Cheer: Equatable {
  let id: Int
  let who: String
  let say: String
  let ms: Int
  let made: Int
  /// One from before the start, which only sounds by hand, in «Antes de salir».
  let test: Bool
  /// A test that has sounded already.
  var heard: Bool

  var asHeard: Cheer {
    var one = self
    one.heard = true
    return one
  }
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
  /// Nil when the server failed at them, or knows of none: nothing changes.
  let cheers: [Cheer]?

  init?(_ data: Data) {
    guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    self.init(json)
  }

  /// Nil when it is not an answer. A message or a cheer that cannot be read is left out: the others matter more.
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
    cheers = (json["cheers"] as? [Any])?.compactMap { ($0 as? [String: Any]).flatMap(Cheer.init) }.sorted { $0.id < $1.id }
  }
}

/// What has to sound now. `message` is nil for the phone's own phrases about the connection, and for a `cheer`, whose
/// sound goes after `text`.
struct Speech {
  enum What: String { case message, `repeat`, offline, back, cheer }

  let what: What
  let text: String
  let message: Message?
  var cheer: Cheer?
}

/// What was done with a message: 1 said, 2 dropped before its turn, 3 the voice failed, 4 muted. Or with a cheer: 1 it
/// sounded, 3 it could not be heard, 4 silenced until the race ended; the server knows by itself which ones were not in time.
struct Report: Equatable {
  let id: Int
  let state: Int
  let lag: Int?

  /// As it goes in a call and in what is saved.
  var json: [Any] { [id, state, lag ?? NSNull()] }
}

/// What a call carries of what was done.
struct Told {
  let reports: [Report]
  let cheers: [Report]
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
    var begunAt: Int?
    var lag: Int?
    var begun: Bool { begunAt != nil }
  }

  private struct Hold {
    let until: Int
    let near: String?

    var json: [String: Any] {
      var all: [String: Any] = ["until": until]
      all["near"] = near
      return all
    }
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
  /// The server's last list, in order; the ones whose sound is on the phone; and how many times each has been tried and
  /// has not sounded, counted before the try.
  private var cheers: [Cheer] = []
  private var here = Set<Int>()
  private var cheerTries: [Int: Int] = [:]
  /// They never sound again, whatever an answer that comes late says.
  private var cheersDone = Set<Int>()
  private var cheerReports: [Report] = []
  private var cheerEndedAt: Int?
  /// Until when no cheer begins, one for each person who waits at 200 m.
  private var holds: [Hold] = []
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

  /// Called for each report of a message, or of a cheer, as it is made, to be logged.
  private let onReport: (Report, _ isCheer: Bool) -> Void

  init(at: Int, saved: [String: Any]? = nil, onReport: @escaping (Report, _ isCheer: Bool) -> Void = { _, _ in }) {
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

    if let list = answer.cheers {
      cheers = list
      here.formIntersection(list.map(\.id))
    }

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

  /// The cheers whose sound is still to be asked for.
  func toFetch() -> [Cheer] {
    cheers.filter { !$0.test && !here.contains($0.id) && !cheersDone.contains($0.id) }
  }

  /// The sound of a cheer is on the phone.
  func fetched(_ id: Int) {
    if cheers.contains(where: { $0.id == id }) { here.insert(id) }
  }

  /// The server has the sound no more: somebody took it away.
  func gone(_ id: Int) {
    cheers.removeAll { $0.id == id }
  }

  /// Its sound can never be on the phone: it is longer than any that the server lets through.
  func unusable(_ id: Int) { giveUp(id) }

  /// The cheers whose sound is of some use on the phone.
  func kept() -> Set<Int> {
    var ids = Set(cheers.filter { !$0.test && !cheersDone.contains($0.id) }.map(\.id))
    if let sounding = current?.speech.cheer { ids.insert(sounding.id) }
    return ids
  }

  /// He has played a test before the start. Without a delay, for the server it is now.
  func tested(_ id: Int) {
    addCheer(id, Self.said)
  }

  private func arrived(_ message: Message, at: Int, now: Int) {
    // The warning at 50 m ends the wait of whoever it is about; if that is not known, the oldest one's, also when he is
    // slow and it is over. It goes before any cheer by itself.
    holds.removeAll { at - $0.until >= Self.holdMs }
    if message.k == Self.near200 { holds.append(Hold(until: at + Self.holdMs, near: message.near)) }
    if message.k == Self.near50, let own = holds.firstIndex(where: { message.near == nil || $0.near == message.near }) {
      holds.remove(at: own)
    }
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
    return !waiting.isEmpty || (!quiet && nextCheer(at) != nil)
  }

  /// Whether `next` would be a cheer.
  func isCheerNext(at: Int, speaker: Bool) -> Bool {
    ready(at: at, speaker: speaker) && !repeatAsked && !tellBack && !isOutageDue(at) && waiting.isEmpty
  }

  /// The cheer whose turn it is, if enough has passed since the last one and nobody is about to be near.
  private func nextCheer(_ at: Int) -> Cheer? {
    if holds.contains(where: { at < $0.until }) { return nil }
    if let ended = cheerEndedAt, at - ended < Self.cheerGapMs { return nil }
    return cheers.first { !$0.test && here.contains($0.id) && !cheersDone.contains($0.id) }
  }

  /// The next thing to say, which is then the current one until `ended` or `failed`. A cheer, only when there is nothing else.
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
    } else if let first = waiting.indices.min(by: { (waiting[$0].message.p, waiting[$0].message.id) < (waiting[$1].message.p, waiting[$1].message.id) }) {
      let one = waiting.remove(at: first)
      from = one
      speech = Speech(what: .message, text: text(of: one.message, at), message: one.message)
    } else {
      guard let cheer = nextCheer(at) else { return nil }
      cheerTries[cheer.id, default: 0] += 1
      speech = Speech(what: .cheer, text: cheer.say, message: nil, cheer: cheer)
    }
    current = Current(speech: speech, waiting: from)
    return speech
  }

  /// It starts to sound: of a cheer, the recording, and not who it is of. Its delay is counted here.
  func began(at: Int) {
    guard let now = current, !now.begun else { return }
    current?.begunAt = at
    if let cheer = now.speech.cheer {
      cheersDone.insert(cheer.id)
      cheerTries[cheer.id] = nil
      current?.lag = serverTime(at: at).map { max(0, $0 - cheer.made) }
      return
    }
    guard let message = now.waiting?.message, let server = serverTime(at: at) else { return }
    current?.lag = max(0, server - message.made)
    last = Last(message: message, text: now.speech.text, at: server)
  }

  /// It sounded to the end.
  func ended(at: Int) {
    began(at: at)
    if let now = current, let one = now.waiting { report(one.message, Self.said, now.lag) }
    if let now = current, let cheer = now.speech.cheer {
      addCheer(cheer.id, Self.said, now.lag)
      cheerEndedAt = at
    }
    current = nil
  }

  /// The voice failed, or the recording. It is tried again only while nothing of the message, or of the recording, can
  /// have been heard.
  func failed(at: Int) {
    guard let now = current else { return }
    current = nil
    if let cheer = now.speech.cheer {
      if !now.begun && cheerTries[cheer.id, default: 0] < Self.mostTries { return }
      cheerEndedAt = at
      return giveUp(cheer.id)
    }
    guard var one = now.waiting else { return }
    one.tries += 1
    if now.begun || one.tries >= Self.mostTries { return report(one.message, Self.failed) }
    waiting.append(one)
  }

  /// The headphones, «Silenciar» or a call have stopped it. A cheer that was only being announced is as if it had not
  /// been tried.
  func stopped(at: Int) {
    guard let now = current, !now.begun, let cheer = now.speech.cheer else { return failed(at: at) }
    cheerTries[cheer.id, default: 0] -= 1
    current = nil
  }

  /// Whether the cheer that sounds has to stop now: somebody waits at 50 m, and at its end it would be too late to say so.
  /// It gives way to nothing else. One that is only being announced loses nothing, and stops always.
  func givesWay(at: Int) -> Bool {
    guard let now = current, let cheer = now.speech.cheer, let server = serverTime(at: at) else { return false }
    let end = now.begunAt.flatMap { serverTime(at: $0) }.map { $0 + cheer.ms + Self.cheerEndMs }
    return waiting.contains { $0.message.k == Self.near50 && server < $0.until && (end ?? $0.until) >= $0.until }
  }

  /// It has given way. Most of it was still to sound, so it waits for its turn again, and sounds whole.
  func cut(at: Int) {
    guard let now = current, now.begun, let cheer = now.speech.cheer else { return stopped(at: at) }
    cheersDone.remove(cheer.id)
    cheerEndedAt = at
    current = nil
  }

  private func giveUp(_ cheer: Int) {
    cheersDone.insert(cheer)
    cheerTries[cheer] = nil
    addCheer(cheer, Self.failed)
  }

  // MARK: - What the runner asks for

  /// «Repetir el último». False when nothing has been said yet.
  func repeatLast() -> Bool {
    repeatAsked = last != nil
    return repeatAsked
  }

  /// «Silenciar»: what waits and what arrives meanwhile is never said afterwards. The cheers do wait.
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

  /// «Terminar»: what was left unsaid is his own silence. Of the cheers, only if the voice was silenced: the server gives
  /// the others again if he begins once more, and counts them as not in time at the finish.
  func finish(at: Int) {
    if let one = current?.waiting { report(one.message, Self.muted) }
    if let now = current, now.begun, let cheer = now.speech.cheer { addCheer(cheer.id, Self.said, now.lag) }
    current = nil
    if mutedFor(at: at) > 0 {
      for one in cheers where !one.test && !cheersDone.contains(one.id) {
        cheersDone.insert(one.id)
        addCheer(one.id, Self.muted)
      }
    }
    cheers = []
    repeatAsked = false
    drop(Self.muted) { _ in true }
  }

  // MARK: - What the server is told

  /// The reports for the next call.
  func batch() -> Told {
    Told(reports: Array(reports.prefix(Self.batchSize)), cheers: Array(cheerReports.prefix(Self.batchSize)))
  }

  /// Forgets the reports that went in a call: the server has them, by its `answer`, or will never take them.
  func settled(_ told: Told, _ answer: Answer? = nil) {
    reports.removeFirst(min(told.reports.count, reports.count))
    // It failed at the cheers and holds nothing of them.
    if let answer, answer.cheers == nil { return }
    cheerReports.removeFirst(min(told.cheers.count, cheerReports.count))
  }

  private func report(_ message: Message, _ state: Int, _ lag: Int? = nil) {
    add(Report(id: message.id, state: state, lag: lag))
  }

  private func add(_ report: Report) {
    reports.append(report)
    onReport(report, false)
  }

  private func addCheer(_ id: Int, _ state: Int, _ lag: Int? = nil) {
    let report = Report(id: id, state: state, lag: lag)
    cheerReports.append(report)
    onReport(report, true)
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
  /// earlier race still goes, a cheer that sounded in it does not sound again nor is one tried for ever, and nothing
  /// else of it stays.
  static func begin(_ saved: [String: Any]?, at: Int) -> [String: Any] {
    var new: [String: Any] = ["beganAt": at, "reports": saved?["reports"] ?? []]
    new["since"] = saved?["since"]
    new["cheerReports"] = saved?["cheerReports"]
    new["cheersDone"] = saved?["cheersDone"]
    new["cheerTries"] = saved?["cheerTries"]
    return new
  }

  /// What stays of what was saved when the link ends. If the same phone is linked again to the race, the server offers
  /// it the cheers it was never told about: it is told then, and they do not sound twice. Of another race it takes no notice.
  static func unlinked(_ saved: [String: Any]?) -> [String: Any]? {
    guard let saved else { return nil }
    let untold = RaceRules(at: 0, saved: saved).cheerReports
    return untold.isEmpty ? nil : ["cheerReports": untold.map(\.json), "cheersDone": untold.map(\.id)]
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
      // Not the list: the first answer brings it, and before it the server's hour is not known either.
      "cheersDone": Array(cheersDone),
      "cheerReports": cheerReports.map(\.json),
      "cheerTries": cheerTries.sorted { $0.key < $1.key }.map { [$0.key, $0.value] },
      "holds": holds.map(\.json),
    ]
    if let now = current, now.begun { all["cheer"] = now.speech.cheer?.id }
    all["cheerEndedAt"] = cheerEndedAt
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
    reports = saved.reports("reports")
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

    cheersDone = Set((saved["cheersDone"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue })
    cheerReports = saved.reports("cheerReports")
    // After a restart of the phone it would be in the future.
    cheerEndedAt = saved.int("cheerEndedAt").flatMap { $0 <= at ? $0 : nil }
    if let id = saved.int("cheer") {
      addCheer(id, Self.failed)
      cheerEndedAt = at
    }
    for one in saved["cheerTries"] as? [[NSNumber]] ?? [] where one.count == 2 { cheerTries[one[0].intValue] = one[1].intValue }
    // The app has died in the last of them: it may be what kills it.
    for id in cheerTries.filter({ $0.value >= Self.mostTries }).keys.sorted() { giveUp(id) }
    holds = (saved["holds"] as? [[String: Any]] ?? [])
      .compactMap { one in one.int("until").map { Hold(until: $0, near: one["near"] as? String) } }
      .filter { $0.until - at <= Self.holdMs }
  }

  private static let copilot = 0
  private static let auto = 2

  private static let near200 = "200m"
  private static let near50 = "50m"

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
  /// From the end of a cheer to the next one.
  private static let cheerGapMs = 20_000
  /// From the warning at 200 m to the one at 50, at 10:00 the kilometre.
  private static let holdMs = 90_000
  /// What a player may take over the length of a recording, and the voice to begin after it.
  private static let cheerEndMs = 1_000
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
    self.init(id: id, p: p, k: json["k"] as? String, say: say, made: made, expires: expires, valid: json.int("valid") ?? 0, near: json["near"] as? String)
  }

  var json: [String: Any] {
    var all: [String: Any] = ["id": id, "p": p, "say": say, "made": made, "expires": expires, "valid": valid]
    all["k"] = k
    all["near"] = near
    return all
  }
}

extension Cheer {
  init?(_ json: [String: Any]) {
    guard
      let id = json.int("id"),
      let who = json["who"] as? String,
      let say = json["say"] as? String,
      let ms = json.int("ms"),
      let made = json.int("made")
    else { return nil }
    self.init(id: id, who: who, say: say, ms: ms, made: made, test: json["test"] as? Bool ?? false, heard: json["heard"] as? Bool ?? false)
  }
}

private extension [String: Any] {
  func int(_ name: String) -> Int? { (self[name] as? NSNumber)?.intValue }

  func reports(_ name: String) -> [Report] {
    (self[name] as? [[Any]] ?? []).compactMap { one in
      guard one.count == 3, let id = (one[0] as? NSNumber)?.intValue, let state = (one[1] as? NSNumber)?.intValue else { return nil }
      return Report(id: id, state: state, lag: (one[2] as? NSNumber)?.intValue)
    }
  }
}
