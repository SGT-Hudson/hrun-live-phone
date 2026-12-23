package app.hudsn.live.race

import org.json.JSONArray
import org.json.JSONObject

/**
 * A message as the server sends it, already a sentence. Times are the server's, in milliseconds.
 *
 * @param p whose turn it is: the copilot's (0), then who waits by the road (1), then the automatic ones (2).
 * @param k what an automatic one is about: km, point or pace; null when it is not known.
 * @param valid seconds it is worth saying after it arrives; 0: until it expires.
 */
data class Message(val id: Long, val p: Int, val k: String?, val say: String, val made: Long, val expires: Long, val valid: Long)

/** What the server answers. The words that only the phone can finish or say come in it, so that changing them needs no other app. */
class Answer(
  val now: Long,
  val last: Long,
  val every: Long?,
  val late: List<String>?,
  val net: List<String>?,
  val session: String?,
  val messages: List<Message>,
) {
  companion object {
    /** Throws when it is not an answer. A message that cannot be read is left out: the others matter more. */
    fun of(json: JSONObject): Answer {
      val all = json.getJSONArray("msgs")
      return Answer(
        now = json.getLong("now"),
        last = json.getLong("last"),
        every = json.optLong("every").takeIf { it > 0 },
        late = json.pair("late"),
        net = json.pair("net"),
        session = json.optJSONObject("session")?.toString(),
        messages = (0 until all.length()).mapNotNull { index -> all.optJSONObject(index)?.let(::messageOf) },
      )
    }

    private fun JSONObject.pair(name: String): List<String>? =
      optJSONArray(name)?.takeIf { it.length() == 2 }?.let { listOf(it.getString(0), it.getString(1)) }
  }
}

/** What has to sound now. [message] is null for the phone's own phrases about the connection. */
class Speech(val what: What, val text: String, val message: Message?) {
  enum class What { MESSAGE, REPEAT, OFFLINE, BACK }
}

/** What was done with a message: 1 said, 2 dropped before its turn, 3 the voice failed, 4 muted. */
data class Report(val id: Long, val state: Int, val lag: Long?) {
  /** As it goes in a call and in what is saved. */
  fun json(): JSONArray = JSONArray(listOf(id, state, lag ?: JSONObject.NULL))
}

/** The last message that sounded, for the screen and for «Repetir el último». [at] is the server's time. */
data class Last(val message: Message, val text: String, val at: Long)

/**
 * What is said, when and in which order, and what the server is told about it. Pure, with nothing of
 * Android in it: the cases in `race-rules.cases.json` hold for this file and for its twin in Swift.
 *
 * Every `at` is a time since boot, which nobody can change. Whoever uses it saves [saved] after each
 * call that may change it and before anything sounds: after a crash a message may be lost, but it is
 * never said twice, and the server is told.
 *
 * @param saved what an earlier process left, when the race goes on after the app was closed.
 * @param onReport what became of each message, as it is known: for the log.
 */
class RaceRules(at: Long, saved: JSONObject? = null, private val onReport: (Report) -> Unit = {}) {
  private class Waiting(val message: Message, val until: Long, val tries: Int = 0)

  private class Current(val speech: Speech, val waiting: Waiting?, var begun: Boolean = false, var lag: Long? = null)

  /** The last id that was dealt with, also while waiting for a race; null when no answer has said it yet. */
  var since: Long? = null
    private set
  var last: Last? = null
    private set

  /** Seconds between two calls, as the server says. */
  var every = EVERY_S
    private set

  /** When «Empezar» was, until the first answer of the race. */
  private var beganAt: Long? = null
  private val waiting = mutableListOf<Waiting>()
  private val reports = mutableListOf<Report>()
  private var current: Current? = null
  private var repeatAsked = false

  /** Server time minus the phone's time since boot, or null before the first answer. */
  private var offset: Long? = null
  private var answeredAt = at
  private var toldOffline = false
  private var toldOfflineAt: Long? = null
  private var tellBack = false
  private var mutedUntil = 0L
  private var muteMs = 0L
  private var late = LATE
  private var net = NET

  init {
    if (saved != null) restore(saved, at)
  }

  // --- what happens ---

  /** An answer to a linked phone that waits: what comes after [last] is for the race that begins next. */
  fun waited(last: Long) {
    since = maxOf(since ?: 0, last)
  }

  /**
   * A 200 of the server. [sent] and [at] are times since boot, so a wrong or moving clock on the phone
   * changes nothing.
   */
  fun answered(sent: Long, at: Long, answer: Answer) {
    setClock(sent, at, answer.now)
    answeredAt = at
    if (toldOffline) {
      toldOffline = false
      tellBack = true
    }
    answer.every?.let { every = it.coerceIn(FASTEST_S, SLOWEST_S) }
    answer.late?.let { late = it }
    answer.net?.let { net = it }

    // Nothing from before «Empezar» is said. Only now is it known when that was for the server.
    val began = beganAt?.let(::serverTime)
    beganAt = null
    val from = since
    if (from != null) {
      for (message in answer.messages.filter { it.id > from }.distinctBy { it.id }.sortedBy { it.id }) {
        if (began != null && message.made < began) report(message, DROPPED) else arrived(message, at, answer.now)
      }
    }
    // Also past what is not for the voice, and past what could not be read.
    since = maxOf(from ?: 0, answer.last, answer.messages.maxOfOrNull { it.id }.takeIf { from != null } ?: 0)
  }

  private fun arrived(message: Message, at: Long, now: Long) {
    if (mutedFor(at) > 0) return report(message, MUTED)
    // After a stretch without coverage only the latest km is worth saying.
    if (message.p == AUTO && message.k != null) drop(DROPPED) { it.message.p == AUTO && it.message.k == message.k }
    waiting += Waiting(message, if (message.valid > 0) minOf(message.expires, now + message.valid * 1000) else message.expires)
  }

  /** Is there something to say now? What is not to be said any more is put aside here. */
  fun ready(at: Long, speaker: Boolean): Boolean {
    if (current != null) return false
    if (repeatAsked) return true
    val quiet = speaker || mutedFor(at) > 0
    if (quiet) tellBack = false
    if (tellBack || (!quiet && isOutageDue(at))) return true

    val server = serverTime(at) ?: return false
    drop(DROPPED) { server >= it.until }
    if (quiet) drop(MUTED) { true }
    return waiting.isNotEmpty()
  }

  /** The next thing to say, which is then the current one until [ended] or [failed]. */
  fun next(at: Long, speaker: Boolean): Speech? {
    if (!ready(at, speaker)) return null
    val again = last
    val (speech, from) = when {
      repeatAsked && again != null -> {
        repeatAsked = false
        Speech(Speech.What.REPEAT, textOf(again.message, at), again.message) to null
      }
      tellBack -> {
        tellBack = false
        Speech(Speech.What.BACK, net[1], null) to null
      }
      isOutageDue(at) && !speaker && mutedFor(at) == 0L -> {
        toldOffline = true
        toldOfflineAt = at
        Speech(Speech.What.OFFLINE, net[0], null) to null
      }
      else -> {
        val first = waiting.minWith(compareBy({ it.message.p }, { it.message.id }))
        waiting -= first
        Speech(Speech.What.MESSAGE, textOf(first.message, at), first.message) to first
      }
    }
    current = Current(speech, from)
    return speech
  }

  /** It starts to sound. Its delay is counted here. */
  fun began(at: Long) {
    val now = current ?: return
    if (now.begun) return
    now.begun = true
    val message = now.waiting?.message ?: return
    val server = serverTime(at) ?: return
    now.lag = maxOf(0, server - message.made)
    last = Last(message, now.speech.text, server)
  }

  /** It sounded to the end. */
  fun ended(at: Long) {
    began(at)
    current?.let { now -> now.waiting?.let { report(it.message, SAID, now.lag) } }
    current = null
  }

  /** The voice failed. It is tried again only while nothing of the message can have been heard. */
  fun failed() {
    val now = current ?: return
    current = null
    val from = now.waiting ?: return
    if (now.begun || from.tries + 1 >= MOST_TRIES) return report(from.message, FAILED)
    waiting += Waiting(from.message, from.until, from.tries + 1)
  }

  // --- what the runner asks for ---

  /** «Repetir el último». False when nothing has been said yet. */
  fun repeatLast(): Boolean {
    repeatAsked = last != null
    return repeatAsked
  }

  /** «Silenciar»: what waits and what arrives meanwhile is never said afterwards. */
  fun mute(at: Long, ms: Long) {
    mutedUntil = at + ms
    muteMs = ms
    drop(MUTED) { true }
  }

  fun unmute() {
    mutedUntil = 0
  }

  /** How much of the silence is left. */
  fun mutedFor(at: Long): Long = maxOf(0, mutedUntil - at)

  /** «Terminar»: what was left unsaid is his own silence. */
  fun finish() {
    current?.waiting?.let { report(it.message, MUTED) }
    current = null
    repeatAsked = false
    drop(MUTED) { true }
  }

  // --- what the server is told ---

  /** The reports for the next call. [settled] with how many went forgets them, once the server has them or will never take them. */
  fun batch(): List<Report> = reports.take(BATCH)

  fun settled(count: Int) {
    reports.subList(0, minOf(count, reports.size)).clear()
  }

  private fun report(message: Message, state: Int, lag: Long? = null) = report(Report(message.id, state, lag))

  private fun report(report: Report) {
    reports += report
    onReport(report)
  }

  private fun drop(state: Int, which: (Waiting) -> Boolean) {
    val gone = waiting.filter(which)
    waiting -= gone.toSet()
    for (one in gone.sortedBy { it.message.id }) report(one.message, state)
  }

  // --- the clock and the words ---

  /** The error is at most half of what the call took. */
  fun setClock(sent: Long, received: Long, now: Long) {
    val took = received - sent
    if (offset != null && took > SLOW_ANSWER_MS) return
    offset = now + took / 2 - received
  }

  /** The server's time at a time since boot, or null before the first answer. */
  fun serverTime(at: Long): Long? = offset?.let { it + at }

  /** Said once in each cut, and at most every ten minutes, so that a signal that comes and goes does not nag. */
  private fun isOutageDue(at: Long): Boolean {
    val told = toldOfflineAt
    return !toldOffline && at - answeredAt >= OUTAGE_MS && (told == null || at < told || at - told >= OUTAGE_EVERY_MS)
  }

  /** The copilot's own words, when they come late, say how old they are. */
  private fun textOf(message: Message, at: Long): String {
    val age = (serverTime(at) ?: return message.say) - message.made
    if (message.p != COPILOT || age <= LATE_MS) return message.say
    val minutes = age / 60_000
    return (if (minutes == 1L) late[0] else late[1].replace("{n}", minutes.toString())) + message.say
  }

  // --- what outlives the process ---

  fun saved(): JSONObject = JSONObject()
    .put("since", since)
    .put("beganAt", beganAt)
    .put("every", every)
    .put("waiting", JSONArray(waiting.map { it.message.json().put("until", it.until).put("tries", it.tries) }))
    .put("current", current?.waiting?.message?.id)
    .put("reports", JSONArray(reports.map { it.json() }))
    .put("last", last?.let { it.message.json().put("text", it.text).put("at", it.at) })
    .put("toldOffline", toldOffline)
    .put("toldOfflineAt", toldOfflineAt)
    .put("mutedUntil", mutedUntil)
    .put("muteMs", muteMs)
    .put("late", JSONArray(late))
    .put("net", JSONArray(net))

  private fun restore(saved: JSONObject, at: Long) {
    since = saved.long("since")
    // As with the silence: after a restart of the phone it would be in the future.
    beganAt = saved.long("beganAt")?.let { minOf(it, at) }
    every = saved.long("every") ?: EVERY_S
    for (one in saved.objects("waiting")) {
      val message = messageOf(one) ?: continue
      waiting += Waiting(message, one.getLong("until"), one.getInt("tries"))
    }
    val told = saved.optJSONArray("reports") ?: JSONArray()
    for (index in 0 until told.length()) {
      val one = told.getJSONArray(index)
      reports += Report(one.getLong(0), one.getInt(1), if (one.isNull(2)) null else one.getLong(2))
    }
    // Nobody knows how much of it was heard before the app died.
    saved.long("current")?.let { report(Report(it, FAILED, null)) }
    saved.optJSONObject("last")?.let { one ->
      messageOf(one)?.let { last = Last(it, one.getString("text"), one.getLong("at")) }
    }
    toldOffline = saved.optBoolean("toldOffline")
    toldOfflineAt = saved.long("toldOfflineAt")
    muteMs = saved.optLong("muteMs")
    // If the phone was switched off the time since boot began again, and the silence would never end.
    mutedUntil = saved.optLong("mutedUntil").takeIf { it - at <= muteMs } ?: 0
    saved.optJSONArray("late")?.let { late = listOf(it.getString(0), it.getString(1)) }
    saved.optJSONArray("net")?.let { net = listOf(it.getString(0), it.getString(1)) }
  }

  companion object {
    /**
     * «Empezar»: what a new race starts from, given what was [saved] until then. It asks for what came after
     * the last answer even if the race begins without coverage. What the server has not been told of an
     * earlier race still goes, and nothing else of it stays.
     */
    fun begin(saved: JSONObject?, at: Long): JSONObject = JSONObject()
      .put("since", saved?.long("since"))
      .put("beganAt", at)
      .put("reports", saved?.optJSONArray("reports"))

    private const val COPILOT = 0
    private const val AUTO = 2

    private const val SAID = 1
    private const val DROPPED = 2
    private const val FAILED = 3
    private const val MUTED = 4

    private const val EVERY_S = 5L
    private const val FASTEST_S = 2L
    private const val SLOWEST_S = 60L
    private const val LATE_MS = 60_000L
    private const val OUTAGE_MS = 180_000L
    private const val OUTAGE_EVERY_MS = 600_000L
    private const val SLOW_ANSWER_MS = 2_000L
    private const val MOST_TRIES = 3

    /** The server takes 200 at a time and forgets the rest. */
    private const val BATCH = 100

    /** Until the first answer brings the server's. */
    private val LATE = listOf("Hace 1 minuto, ", "Hace {n} minutos, ")
    private val NET = listOf("Sin conexión.", "Vuelve la conexión.")
  }
}

/** Whether what is given to the voice is heard, from what the voice itself tells: for the screen and the notification. */
class VoiceHealth {
  private var isThere = true
  private var failures = 0

  /** One message that fails may be the phone's doing. Two in a row are the voice's. */
  val isBroken: Boolean get() = !isThere || failures >= 2

  /** One event of the voice, as it goes into the log. Only a message said to the end proves that it works. */
  fun told(event: String, ok: Boolean?, why: String?) {
    when (event) {
      "voice" -> isThere = ok == true
      "said" -> {
        isThere = true
        failures = 0
      }
      // A call: the voice is not to blame.
      "sayfail" -> if (why != "interrupted") failures++
    }
  }
}

private fun messageOf(json: JSONObject): Message? {
  val say = json.opt("say") as? String ?: return null
  return Message(
    id = json.long("id") ?: return null,
    p = json.long("p")?.toInt() ?: return null,
    k = json.opt("k") as? String,
    say = say,
    made = json.long("made") ?: return null,
    expires = json.long("expires") ?: return null,
    valid = json.long("valid") ?: 0,
  )
}

private fun Message.json(): JSONObject = JSONObject()
  .put("id", id).put("p", p).put("k", k).put("say", say).put("made", made).put("expires", expires).put("valid", valid)

private fun JSONObject.long(name: String): Long? = (opt(name) as? Number)?.toLong()

private fun JSONObject.objects(name: String): List<JSONObject> =
  optJSONArray(name)?.let { all -> (0 until all.length()).mapNotNull(all::optJSONObject) } ?: emptyList()
