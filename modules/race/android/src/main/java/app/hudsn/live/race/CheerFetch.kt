package app.hudsn.live.race

import android.os.Handler
import android.os.Looper
import android.os.SystemClock

/**
 * Brings the sounds of the cheers, one at a time and in pieces, so that a slow line has room for the calls of the race. What has
 * come stays. One that fails lets the others go first, and is asked for again after another answer of the server; if it is not
 * the line that fails (the phone is full), after 1, 2, 4… minutes. On the main thread.
 *
 * @param then the cheer, what came of the call, and in how many milliseconds. What it brought is already on the disk, and it
 *   may be only a piece.
 */
class CheerFetch(private val sounds: CheerSounds, private val then: (Cheer, Outcome, Long) -> Unit) {
  private class Rest(val times: Int, val until: Long)

  private val main = Handler(Looper.getMainLooper())
  private val failed = mutableSetOf<Long>()
  private val resting = mutableMapOf<Long, Rest>()
  private var call: Exchange.Call? = null

  /** @param fresh the server has just answered: it is worth trying again. */
  fun go(exchange: Exchange, wanted: List<Cheer>, fresh: Boolean) {
    if (call != null) return
    val startedAt = SystemClock.elapsedRealtime()
    val ready = wanted.filter { startedAt >= (resting[it.id]?.until ?: 0) }
    if (fresh && ready.all { it.id in failed }) failed.clear()
    val cheer = ready.firstOrNull { it.id !in failed } ?: return
    val from = sounds.size(cheer.id)
    var mine: Exchange.Call? = null
    fun over(outcome: Outcome) {
      if (call !== mine) return
      main.removeCallbacksAndMessages(null)
      call = null
      val at = SystemClock.elapsedRealtime()
      val wrong = (outcome as? Outcome.Sound)?.let { sounds.add(cheer.id, from, it.bytes, it.of) }
      when {
        outcome is Outcome.Failed -> failed += cheer.id
        outcome is Outcome.Sound && wrong == null -> resting -= cheer.id
        else -> {
          val times = resting[cheer.id]?.times ?: 0
          resting[cheer.id] = Rest(times + 1, at + (REST_MS shl minOf(times, MOST_DOUBLED)))
        }
      }
      then(cheer, wrong?.let(Outcome::Failed) ?: outcome, at - startedAt)
    }
    mine = exchange.sound(cheer.id, from) { outcome -> main.post { over(outcome) } }
    call = mine
    main.postDelayed({
      mine?.cancel()
      over(Outcome.Failed("too long"))
    }, LONGEST_MS)
  }

  /** The call under way is of no use any more. */
  fun stop() {
    main.removeCallbacksAndMessages(null)
    call?.cancel()
    call = null
  }

  companion object {
    /** A piece that took less leaves room for the race's own calls: the next one goes at once. After a slower one, an answer goes first. */
    const val QUICK_MS = 2_000L

    /** An old server sends it whole: up to 256 KB, over whatever coverage there is. */
    private const val LONGEST_MS = 60_000L
    private const val REST_MS = 60_000L
    private const val MOST_DOUBLED = 5
  }
}
