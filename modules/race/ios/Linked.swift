import Foundation

/// The calls of a phone with no race going on. All on the main thread, and only while the app is open. The
/// twin of `Linked.kt`.
final class Linked {
  static let shared = Linked()

  private static let againS = 15.0

  private var asking = false
  private var leaving = false
  private var again: DispatchWorkItem?

  /// Linked and waiting: the copilot's page shows it, the screen learns whether the server answers, and what
  /// the last race had not told yet goes with it.
  func ask() {
    let store = RaceStore()
    guard !asking, !isRacing, store.session != nil else { return }
    guard let exchange = store.exchange() else {
      // If it is only for now, the screen asks again in a while.
      if store.isKeyLost { store.forget(.unlinked) }
      return
    }
    let rules = RaceRules(at: BootClock.elapsed(), saved: store.rules)
    let told = rules.batch()
    asking = true
    exchange.ask(Exchange.body(since: nil, reports: told, status: Phone.status(running: false))) { outcome in
      self.asking = false
      // A race that began meanwhile has the reports now, and another link its own key.
      guard !self.isRacing, store.isLinked(exchange) else { return }
      self.onOutcome(outcome, store, rules, told: told.count)
    }
  }

  private func onOutcome(_ outcome: Outcome, _ store: RaceStore, _ rules: RaceRules, told: Int) {
    var settled = false
    var answers = false
    switch outcome {
    case let .answered(answer):
      answers = true
      settled = true
      answer.session.map(store.describe)
      // A race that begins without coverage asks from here.
      rules.waited(answer.last)
    case .status(401): return store.forget(.unlinked)
    case .status(410): return store.forget(.over)
    case .status(400): settled = true
    default: break
    }
    RaceStatus.shared.change {
      $0.answers = answers
      if answers { $0.answeredAt = BootClock.elapsed() }
    }
    if settled {
      rules.settled(told)
      store.rules = rules.saved()
    }
  }

  /// «Desenlazar este móvil»: it is not linked from now on, and the server hears of it as soon as it can.
  func unlink() {
    RaceStore().leave()
    leave()
  }

  /// Tells the server of the links that were undone and that it may not know of, until it says that they are
  /// out. Also when the app opens: he may have closed it without coverage. Nothing else waits for it.
  func leave() {
    again?.cancel()
    guard !leaving else { return }
    // Not to be read now.
    guard let all = RaceStore().leaving else { return later() }
    guard let exchange = all.first else { return }
    leaving = true
    exchange.leave { outcome in
      self.leaving = false
      if case .status(200) = outcome {
        RaceStore().left(exchange)
        self.leave()
      } else {
        self.later()
      }
    }
  }

  private func later() {
    let work = DispatchWorkItem { self.leave() }
    again = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.againS, execute: work)
  }

  /// Also a race that iOS closed and that has not come back yet: its queue is not to be touched.
  private var isRacing: Bool { RaceStatus.shared.read().racing || RaceStore().running }
}
