// NOT COMPILED FOR IPHONE. There is no Mac here: written against Apple's documentation and only checked
// with the Swift compiler for Linux, where its cases pass.

import Foundation

/// A message as the server sends it. Times are the server's, in milliseconds.
struct Message {
  let id: Int
  let made: Int
  let expires: Int
  let text: String
}

/// Which messages are new and what time it is on the server. The twin of `RaceRules.kt`: the cases in
/// `race-rules.cases.json` hold for both.
final class RaceRules {
  /// The last id that was dealt with; nil in a new test.
  private(set) var since: Int?

  /// Server time minus the phone's time since boot, or nil before the first answer.
  private var offset: Int?

  private static let slowAnswerMs = 2_000

  init(since: Int? = nil) {
    self.since = since
  }

  /// The messages of an answer that nobody has taken yet, in order. They are never given again.
  func take(last: Int, messages: [Message]) -> [Message] {
    guard let from = since else {
      since = last
      return []
    }
    var seen = Set<Int>()
    let fresh = messages.filter { $0.id > from && seen.insert($0.id).inserted }.sorted { $0.id < $1.id }
    if let newest = fresh.last { since = newest.id }
    return fresh
  }

  func isExpired(_ message: Message, server: Int) -> Bool {
    server >= message.expires
  }

  /// Sets the server's clock from an answer. `sent` and `received` are times since boot, so a wrong
  /// or moving clock on the phone changes nothing.
  func setClock(sent: Int, received: Int, now: Int) {
    let took = received - sent
    if offset != nil && took > Self.slowAnswerMs { return }
    offset = now + took / 2 - received
  }

  /// The server's time at a time since boot, or nil before the first answer.
  func serverTime(at moment: Int) -> Int? {
    offset.map { $0 + moment }
  }
}
