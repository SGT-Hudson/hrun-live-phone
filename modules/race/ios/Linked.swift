import Foundation

/// The calls of a phone with no race going on. All on the main thread, and only while the app is open. The
/// twin of `Linked.kt`.
final class Linked {
  static let shared = Linked()

  private static let againS = 15.0

  private var asking = false
  private var leaving = false
  private var again: DispatchWorkItem?
  private lazy var fetch = CheerFetch(RaceStore.sounds) { [weak self] in self?.onSound($0, $1, $2) }

  /// Linked and waiting: the copilot's page shows it, the screen learns whether the server answers, and what
  /// the last race had not told yet goes with it.
  func ask() {
    let store = RaceStore()
    guard !asking, !isRacing, store.session != nil else { return }
    guard let exchange = store.exchange() else {
      // If it is only for now, the screen asks again in a while.
      if store.isKeyLost { forget(store, .unlinked) }
      return
    }
    let told = RaceRules(at: BootClock.elapsed(), saved: store.rules).batch()
    asking = true
    exchange.ask(Exchange.body(since: nil, told: told, status: Phone.status(running: false))) { outcome in
      self.asking = false
      // A race that began meanwhile has the reports now, and another link its own key.
      guard !self.isRacing, store.isLinked(exchange) else { return }
      self.onOutcome(outcome, store, told)
    }
  }

  private func onOutcome(_ outcome: Outcome, _ store: RaceStore, _ told: Told) {
    // Read again: a test cheer may have sounded meanwhile.
    let rules = RaceRules(at: BootClock.elapsed(), saved: store.rules)
    var settled = false
    var answer: Answer?
    switch outcome {
    case let .answered(one):
      answer = one
      settled = true
      one.session.map(store.describe)
      // A race that begins without coverage asks from here.
      rules.waited(one.last)
    case .status(401): return forget(store, .unlinked)
    case .status(410): return forget(store, .over)
    case .status(400): settled = true
    default: break
    }
    RaceStatus.shared.change {
      $0.answers = answer != nil
      if answer != nil { $0.answeredAt = BootClock.elapsed() }
      if let list = answer?.cheers { $0.tests = list.filter(\.test) }
    }
    if settled {
      rules.settled(told, answer)
      store.rules = rules.saved()
    }
    if answer?.cheers != nil { RaceStore.sounds.keepOnly(Set(RaceStatus.shared.read().tests.map(\.id))) }
    if answer != nil { bring(fresh: true) }
  }

  private func forget(_ store: RaceStore, _ why: RaceStore.End) {
    rest()
    store.forget(why)
  }

  /// The sounds of the test cheers, before he can play them.
  private func bring(fresh: Bool) {
    guard !isRacing, let exchange = RaceStore().exchange() else { return }
    fetch.go(exchange, RaceStatus.shared.read().tests.filter { !RaceStore.sounds.has($0.id) }, fresh: fresh)
  }

  private func onSound(_ cheer: Cheer, _ outcome: Outcome, _: Int) {
    if case .status(404) = outcome { RaceStatus.shared.change { $0.tests.removeAll { $0.id == cheer.id } } }
    if case .failed = outcome { return }
    bring(fresh: false)
  }

  /// A test cheer has sounded, and who sent it sees so.
  func tested(_ id: Int) {
    RaceStatus.shared.change { fields in fields.tests = fields.tests.map { $0.id == id ? $0.asHeard : $0 } }
    let store = RaceStore()
    guard !isRacing, store.session != nil else { return }
    let rules = RaceRules(at: BootClock.elapsed(), saved: store.rules)
    rules.tested(id)
    store.rules = rules.saved()
    ask()
  }

  /// The tests are for before the race, and of this link.
  func rest() {
    fetch.stop()
    RaceStatus.shared.change {
      $0.tests = []
      $0.unheard = nil
    }
  }

  /// «Desenlazar este móvil»: it is not linked from now on, and the server hears of it as soon as it can.
  func unlink() {
    rest()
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
