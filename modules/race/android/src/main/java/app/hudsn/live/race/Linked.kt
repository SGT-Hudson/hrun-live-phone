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

  /**
   * Linked and waiting: the copilot's page shows it, the screen learns whether the server answers, and what
   * the last race had not told yet goes with it.
   */
  fun ask() {
    val store = RaceStore(context)
    if (asking || isRacing() || store.session == null) return
    val exchange = store.exchange() ?: return store.forget(RaceService.UNLINKED)
    val rules = RaceRules(SystemClock.elapsedRealtime(), store.rules)
    val told = rules.batch()
    asking = true
    exchange.ask(Exchange.body(null, told, Phone(context).status(running = false))) { outcome ->
      main.post {
        asking = false
        // A race that began meanwhile has the reports now, and another link its own key.
        if (!isRacing() && store.isLinked(exchange)) onOutcome(store, rules, told.size, outcome)
      }
    }
  }

  private fun onOutcome(store: RaceStore, rules: RaceRules, told: Int, outcome: Outcome) {
    RaceStatus.answers = outcome is Outcome.Answered
    val code = (outcome as? Outcome.Status)?.code
    when {
      outcome is Outcome.Answered -> {
        RaceStatus.answeredAt = SystemClock.elapsedRealtime()
        outcome.answer.session?.let(store::describe)
      }
      code == 401 -> store.forget(RaceService.UNLINKED)
      code == 410 -> store.forget(RaceService.OVER)
    }
    if (told > 0 && (outcome is Outcome.Answered || code == 400)) {
      rules.settled(told)
      store.rules = rules.saved()
    }
  }

  /** «Desenlazar este móvil»: it is not linked from now on, and the server hears of it as soon as it can. */
  fun unlink() {
    RaceStore(context).leave()
    leave()
  }

  /**
   * Tells the server of the links that were undone and that it may not know of, until it says that they are
   * out. Also when the app opens: he may have closed it without coverage. Nothing else waits for it.
   */
  fun leave() {
    main.removeCallbacks(again)
    val exchange = RaceStore(context).leaving().firstOrNull() ?: return
    if (leaving) return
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

  private fun isRacing() = RaceStatus.service != null || RaceStatus.starting

  private companion object {
    const val AGAIN_MS = 15_000L
  }
}
