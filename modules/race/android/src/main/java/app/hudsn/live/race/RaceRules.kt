package app.hudsn.live.race

/** A message as the server sends it. Times are the server's, in milliseconds. */
data class Message(val id: Long, val made: Long, val expires: Long, val text: String)

/**
 * Which messages are new and what time it is on the server. Pure, with no Android in it: the cases in
 * `race-rules.cases.json` hold for this file and for its twin in Swift.
 *
 * @param since the last id that was dealt with, from a service that was killed; null in a new test.
 */
class RaceRules(since: Long? = null) {
  var since: Long? = since
    private set

  /** Server time minus the phone's time since boot, or null before the first answer. */
  @Volatile
  private var offset: Long? = null

  /** The messages of an answer that nobody has taken yet, in order. They are never given again. */
  fun take(last: Long, messages: List<Message>): List<Message> {
    val from = since
    if (from == null) {
      since = last
      return emptyList()
    }
    val fresh = messages.filter { it.id > from }.distinctBy { it.id }.sortedBy { it.id }
    fresh.lastOrNull()?.let { since = it.id }
    return fresh
  }

  fun isExpired(message: Message, server: Long): Boolean = server >= message.expires

  /**
   * Sets the server's clock from an answer. `sent` and `received` are times since boot, so a wrong or
   * moving clock on the phone changes nothing. The error is at most half of what the request took.
   */
  fun setClock(sent: Long, received: Long, now: Long) {
    val took = received - sent
    if (offset != null && took > SLOW_ANSWER_MS) return
    offset = now + took / 2 - received
  }

  /** The server's time at a time since boot, or null before the first answer. */
  fun serverTime(at: Long): Long? = offset?.let { it + at }

  private companion object {
    const val SLOW_ANSWER_MS = 2_000L
  }
}
