package app.hudsn.live.race

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock

/**
 * The calls of a phone with no race going on. All on the main thread, and only while the app is open.
 */
class Linked(context: Context) {
  private val context = context.applicationContext
  private val main = Handler(Looper.getMainLooper())
  private var asking = false
  private var leaving = false
  private val again = Runnable { leave() }
  private val sounds = CheerSounds(context)
  private val fetch = CheerFetch(sounds, ::onSound)

  /**
   * Linked and waiting: the copilot's page shows it, the screen learns whether the server answers, and what
   * the last race had not told yet goes with it.
   */
  fun ask() {
    val store = RaceStore(context)
    if (asking || isRacing(store) || store.session == null) return
    val exchange = store.exchange()
    if (exchange == null) {
      // If it is only for now, the screen asks again in a while.
      if (store.isKeyLost) store.forget(RaceService.UNLINKED)
      return
    }
    val rules = RaceRules(SystemClock.elapsedRealtime(), store.rules)
    val told = rules.batch()
    asking = true
    exchange.ask(Exchange.body(null, told, Phone(context).status(running = false))) { outcome ->
      main.post {
        asking = false
        // A race that began meanwhile has the reports now, and another link its own key.
        if (!isRacing(store) && store.isLinked(exchange)) onOutcome(store, told, outcome)
        if (outcome is Outcome.Answered) bring(fresh = true)
      }
    }
  }

  private fun onOutcome(store: RaceStore, told: Told, outcome: Outcome) {
    // Read again: a test cheer may have sounded meanwhile.
    val rules = RaceRules(SystemClock.elapsedRealtime(), store.rules)
    RaceStatus.answers = outcome is Outcome.Answered
    val code = (outcome as? Outcome.Status)?.code
    when {
      outcome is Outcome.Answered -> {
        RaceStatus.answeredAt = SystemClock.elapsedRealtime()
        outcome.answer.session?.let(store::describe)
        // A race that begins without coverage asks from here.
        rules.waited(outcome.answer.last)
        outcome.answer.cheers?.let { list ->
          RaceStatus.tests = list.filter { it.test }
          sounds.keepOnly(RaceStatus.tests.map { it.id }.toSet())
        }
      }
      code == 401 -> return forget(store, RaceService.UNLINKED)
      code == 410 -> return forget(store, RaceService.OVER)
    }
    if (outcome is Outcome.Answered || code == 400) {
      rules.settled(told, (outcome as? Outcome.Answered)?.answer)
      store.rules = rules.saved()
    }
  }

  private fun forget(store: RaceStore, why: String) {
    rest()
    store.forget(why)
  }

  /** The sounds of the test cheers, before he can play them. */
  private fun bring(fresh: Boolean) {
    val store = RaceStore(context)
    if (isRacing(store) || store.session == null) return
    store.exchange()?.let { exchange -> fetch.go(exchange, RaceStatus.tests.filter { !sounds.has(it.id) }, fresh) }
  }

  private fun onSound(cheer: Cheer, outcome: Outcome, @Suppress("UNUSED_PARAMETER") ms: Long) {
    if ((outcome as? Outcome.Status)?.code == 404) RaceStatus.tests = RaceStatus.tests.filter { it.id != cheer.id }
    if (outcome !is Outcome.Failed) bring(fresh = false)
  }

  /** A test cheer has sounded, and who sent it sees so. */
  fun tested(id: Long) {
    RaceStatus.tests = RaceStatus.tests.map { if (it.id == id) it.copy(heard = true) else it }
    val store = RaceStore(context)
    if (isRacing(store) || store.session == null) return
    store.rules = RaceRules(SystemClock.elapsedRealtime(), store.rules).apply { tested(id) }.saved()
    ask()
  }

  /** The tests are for before the race, and of this link. */
  fun rest() {
    fetch.stop()
    RaceStatus.tests = emptyList()
    RaceStatus.unheard = null
  }

  /** «Desenlazar este móvil»: it is not linked from now on, and the server hears of it as soon as it can. */
  fun unlink() {
    rest()
    RaceStore(context).unlink()
    leave()
  }

  /**
   * Tells the server of the links that were undone and that it may not know of, until it says that they are
   * out. Also when the app opens: he may have closed it without coverage. Nothing else waits for it.
   */
  fun leave() {
    main.removeCallbacks(again)
    if (leaving) return
    val store = RaceStore(context)
    val exchange = store.leaving().firstOrNull()
    if (exchange == null) {
      if (store.isLeaving) store.left(null)
      if (store.isLeaving) main.postDelayed(again, AGAIN_MS)
      return
    }
    leaving = true
    exchange.leave { outcome ->
      main.post {
        leaving = false
        if ((outcome as? Outcome.Status)?.code == 200) {
          RaceStore(context).left(exchange)
          leave()
        } else {
          main.postDelayed(again, AGAIN_MS)
        }
      }
    }
  }

  /** Also a race that the phone closed and that has not come back yet: its queue is not to be touched. */
  private fun isRacing(store: RaceStore) = RaceStatus.service != null || RaceStatus.starting || store.running

  private companion object {
    const val AGAIN_MS = 15_000L
  }
}
