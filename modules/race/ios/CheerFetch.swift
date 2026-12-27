import Foundation

/// Brings the sounds of the cheers, one at a time and in pieces, so that a slow line has room for the calls of the race.
/// What has come stays. One that fails lets the others go first, and is asked for again after another answer of the
/// server; if it is not the line that fails (the phone is full), after 1, 2, 4… minutes. On the main thread. The twin of
/// `CheerFetch.kt`.
final class CheerFetch {
  /// A piece that took less leaves room for the race's own calls: the next one goes at once. After a slower one, an
  /// answer goes first.
  static let quickMs = 2_000
  private static let restMs = 60_000
  private static let mostDoubled = 5

  private let sounds: CheerSounds
  private let then: (Cheer, Outcome, _ ms: Int) -> Void
  private var failed = Set<Int>()
  private var resting: [Int: (times: Int, until: Int)] = [:]
  private var call: URLSessionTask?
  /// Each one has its own: a late word about an earlier one is not about it.
  private var number = 0

  /// `then` gets the cheer, what came of the call and in how many milliseconds. What it brought is already on the disk,
  /// and it may be only a piece.
  init(_ sounds: CheerSounds, then: @escaping (Cheer, Outcome, _ ms: Int) -> Void) {
    self.sounds = sounds
    self.then = then
  }

  /// `fresh`: the server has just answered, and it is worth trying again.
  func go(_ exchange: Exchange, _ wanted: [Cheer], fresh: Bool) {
    guard call == nil else { return }
    let startedAt = BootClock.elapsed()
    let ready = wanted.filter { startedAt >= resting[$0.id]?.until ?? 0 }
    if fresh, ready.allSatisfy({ failed.contains($0.id) }) { failed = [] }
    guard let cheer = ready.first(where: { !failed.contains($0.id) }) else { return }
    let from = sounds.size(cheer.id)
    number += 1
    let mine = number
    call = exchange.sound(cheer.id, from: from) { [weak self] outcome in
      guard let self, self.number == mine else { return }
      self.call = nil
      let at = BootClock.elapsed()
      var kept = outcome
      var isLine = false
      switch outcome {
      case .failed: isLine = true
      case let .sound(data, of):
        if let why = self.sounds.add(cheer.id, from: from, data, of: of) { kept = .failed(why) }
      default: break
      }
      if isLine {
        self.failed.insert(cheer.id)
      } else if case .sound = kept {
        self.resting[cheer.id] = nil
      } else {
        let times = self.resting[cheer.id]?.times ?? 0
        self.resting[cheer.id] = (times + 1, at + Self.restMs << min(times, Self.mostDoubled))
      }
      self.then(cheer, kept, at - startedAt)
    }
  }

  /// The call under way is of no use any more.
  func stop() {
    number += 1
    call?.cancel()
    call = nil
  }
}
