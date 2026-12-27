package app.hudsn.live.race

import org.json.JSONArray
import org.json.JSONObject

/**
 * A message as the server sends it, already a sentence. Times are the server's, in milliseconds.
 *
 * @param p whose turn it is: the copilot's (0), then who waits by the road (1), then the automatic ones (2).
 * @param k what an automatic one is about: km, point or pace. Of who waits, which of the two warnings it is: 200m or 50m. Null when it is not known.
 * @param valid seconds it is worth saying after it arrives; 0: until it expires.
 * @param near who waits and on which side: the same in the two warnings of one wait. Null when the server does not say.
 */
data class Message(val id: Long, val p: Int, val k: String?, val say: String, val made: Long, val expires: Long, val valid: Long, val near: String? = null)

/**
 * A voice cheer as the server offers it: [say] goes before its sound, which lasts [ms]. The server's list is the whole
 * of what may sound now, and not only the new ones.
 *
 * @param test one from before the start, which only sounds by hand, in «Antes de salir».
 * @param heard a test that has sounded already.
 */
data class Cheer(val id: Long, val who: String, val say: String, val ms: Long, val made: Long, val test: Boolean, val heard: Boolean)

/** What the server answers. The words that only the phone can finish or say come in it, so that changing them needs no other app. */
class Answer(
  val now: Long,
  val last: Long,
  val every: Long?,
  val late: List<String>?,
  val net: List<String>?,
  val session: String?,
  val messages: List<Message>,
  /** Null when the server failed at them, or knows of none: nothing changes. */
  val cheers: List<Cheer>? = null,
) {
  companion object {
    /** Throws when it is not an answer. A message or a cheer that cannot be read is left out: the others matter more. */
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
        cheers = json.optJSONArray("cheers")?.let { json.objects("cheers").mapNotNull(::cheerOf).sortedBy(Cheer::id) },
      )
    }

    private fun JSONObject.pair(name: String): List<String>? =
      optJSONArray(name)?.takeIf { it.length() == 2 }?.let { listOf(it.getString(0), it.getString(1)) }
  }
}

/** What has to sound now. [message] is null for the phone's own phrases about the connection, and for a [cheer], whose sound goes after [text]. */
class Speech(val what: What, val text: String, val message: Message?, val cheer: Cheer? = null) {
  enum class What { MESSAGE, REPEAT, OFFLINE, BACK, CHEER }
}

/**
 * What was done with a message: 1 said, 2 dropped before its turn, 3 the voice failed, 4 muted. Or with a cheer: 1 it sounded,
 * 3 it could not be heard, 4 silenced until the race ended; the server knows by itself which ones were not in time.
 */
data class Report(val id: Long, val state: Int, val lag: Long?) {
  /** As it goes in a call and in what is saved. */
  fun json(): JSONArray = JSONArray(listOf(id, state, lag ?: JSONObject.NULL))
}

/** What a call carries of what was done. */
class Told(val reports: List<Report>, val cheers: List<Report>)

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
 * The voice cheers follow the web's `src/lib/phone-cheers.ts`. They come after everything else, and there what counts is the
 * recording: one that was only announced has not been heard.
 *
 * @param saved what an earlier process left, when the race goes on after the app was closed.
 * @param onReport what became of each message, or of each cheer, as it is known: for the log.
 */
class RaceRules(at: Long, saved: JSONObject? = null, private val onReport: (Report, isCheer: Boolean) -> Unit = { _, _ -> }) {
  private class Waiting(val message: Message, val until: Long, val tries: Int = 0)

  private class Current(val speech: Speech, val waiting: Waiting?, var begunAt: Long? = null, var lag: Long? = null) {
    val begun: Boolean get() = begunAt != null
  }

  private class Hold(val until: Long, val near: String?)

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

  /**
   * The server's last list, in order; the ones whose sound is on the phone; and how many times each has been tried and has not
   * sounded, counted before the try: its file may take the app down with it.
   */
  private var cheers = listOf<Cheer>()
  private val here = mutableSetOf<Long>()
  private val cheerTries = mutableMapOf<Long, Int>()

  /** They never sound again, whatever an answer that comes late says. */
  private val cheersDone = mutableSetOf<Long>()
  private val cheerReports = mutableListOf<Report>()
  private var cheerEndedAt: Long? = null

  /**
   * Until when no cheer begins, one for each person who waits at 200 m: the warning at 50 m is worth ten seconds, and a long
   * cheer would take them.
   */
  private val holds = mutableListOf<Hold>()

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

    answer.cheers?.let { list ->
      cheers = list
      here.retainAll(list.map { it.id }.toSet())
    }
  }

  /** The cheers whose sound is still to be asked for. */
  fun toFetch(): List<Cheer> = cheers.filter { !it.test && it.id !in here && it.id !in cheersDone }

  /** The sound of a cheer is on the phone. */
  fun fetched(id: Long) {
    if (cheers.any { it.id == id }) here += id
  }

  /** The server has the sound no more: somebody took it away. */
  fun gone(id: Long) {
    cheers = cheers.filter { it.id != id }
  }

  /** Its sound can never be on the phone: it is longer than any that the server lets through. */
  fun unusable(id: Long) = giveUp(id)

  /** The cheers whose sound is of some use on the phone. */
  fun kept(): Set<Long> = (cheers.filter { !it.test && it.id !in cheersDone }.map { it.id } + listOfNotNull(current?.speech?.cheer?.id)).toSet()

  /** He has played a test before the start. Without a delay, for the server it is now. */
  fun tested(id: Long) = reportCheer(id, SAID)

  private fun arrived(message: Message, at: Long, now: Long) {
    // The warning at 50 m ends the wait of whoever it is about; if that is not known, the oldest one's, also when he is slow and
    // it is over. It goes before any cheer by itself.
    holds.removeAll { at - it.until >= HOLD_MS }
    when (message.k) {
      NEAR_200 -> holds += Hold(at + HOLD_MS, message.near)
      NEAR_50 -> holds.firstOrNull { message.near == null || it.near == message.near }?.let(holds::remove)
    }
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
    return waiting.isNotEmpty() || (!quiet && nextCheer(at) != null)
  }

  /** The cheer whose turn it is, if enough has passed since the last one and nobody is about to be near. */
  private fun nextCheer(at: Long): Cheer? {
    if (holds.any { at < it.until }) return null
    val ended = cheerEndedAt
    if (ended != null && at - ended < CHEER_GAP_MS) return null
    return cheers.firstOrNull { !it.test && it.id in here && it.id !in cheersDone }
  }

  /** The next thing to say, which is then the current one until [ended] or [failed]. A cheer, only when there is nothing else. */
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
      waiting.isNotEmpty() -> {
        val first = waiting.minWith(compareBy({ it.message.p }, { it.message.id }))
        waiting -= first
        Speech(Speech.What.MESSAGE, textOf(first.message, at), first.message) to first
      }
      else -> {
        val cheer = nextCheer(at) ?: return null
        cheerTries[cheer.id] = triesOf(cheer) + 1
        Speech(Speech.What.CHEER, cheer.say, null, cheer) to null
      }
    }
    current = Current(speech, from)
    return speech
  }

  /** It starts to sound: of a cheer, the recording, and not who it is of. Its delay is counted here. */
  fun began(at: Long) {
    val now = current ?: return
    if (now.begun) return
    now.begunAt = at
    now.speech.cheer?.let { cheer ->
      cheersDone += cheer.id
      cheerTries -= cheer.id
      now.lag = serverTime(at)?.let { maxOf(0, it - cheer.made) }
      return
    }
    val message = now.waiting?.message ?: return
    val server = serverTime(at) ?: return
    now.lag = maxOf(0, server - message.made)
    last = Last(message, now.speech.text, server)
  }

  /** It sounded to the end. */
  fun ended(at: Long) {
    began(at)
    current?.let { now ->
      now.waiting?.let { report(it.message, SAID, now.lag) }
      now.speech.cheer?.let {
        reportCheer(it.id, SAID, now.lag)
        cheerEndedAt = at
      }
    }
    current = null
  }

  /** The voice failed, or the recording. It is tried again only while nothing of the message, or of the recording, can have been heard. */
  fun failed(at: Long) {
    val now = current ?: return
    current = null
    now.speech.cheer?.let { cheer ->
      if (!now.begun && triesOf(cheer) < MOST_TRIES) return
      cheerEndedAt = at
      return giveUp(cheer.id)
    }
    val from = now.waiting ?: return
    if (now.begun || from.tries + 1 >= MOST_TRIES) return report(from.message, FAILED)
    waiting += Waiting(from.message, from.until, from.tries + 1)
  }

  /** The headphones, «Silenciar» or a call have stopped it. A cheer that was only being announced is as if it had not been tried. */
  fun stopped(at: Long) {
    val cheer = current?.takeIf { !it.begun }?.speech?.cheer ?: return failed(at)
    cheerTries[cheer.id] = triesOf(cheer) - 1
    current = null
  }

  /**
   * Whether the cheer that sounds has to stop now: somebody waits at 50 m, and at its end it would be too late to say so. It gives way
   * to nothing else. One that is only being announced loses nothing, and stops always.
   */
  fun givesWay(at: Long): Boolean {
    val now = current ?: return false
    val cheer = now.speech.cheer ?: return false
    val server = serverTime(at) ?: return false
    val end = now.begunAt?.let(::serverTime)?.let { it + cheer.ms + CHEER_END_MS }
    return waiting.any { it.message.k == NEAR_50 && server < it.until && (end == null || end >= it.until) }
  }

  /** It has given way. Most of it was still to sound, so it waits for its turn again, and sounds whole. */
  fun cut(at: Long) {
    val cheer = current?.takeIf { it.begun }?.speech?.cheer ?: return stopped(at)
    cheersDone -= cheer.id
    cheerEndedAt = at
    current = null
  }

  private fun triesOf(cheer: Cheer): Int = cheerTries[cheer.id] ?: 0

  private fun giveUp(cheer: Long) {
    cheersDone += cheer
    cheerTries -= cheer
    reportCheer(cheer, FAILED)
  }

  // --- what the runner asks for ---

  /** «Repetir el último». False when nothing has been said yet. */
  fun repeatLast(): Boolean {
    repeatAsked = last != null
    return repeatAsked
  }

  /** «Silenciar»: what waits and what arrives meanwhile is never said afterwards. The cheers do wait. */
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

  /**
   * «Terminar»: what was left unsaid is his own silence. Of the cheers, only if the voice was silenced: the server gives the
   * others again if he begins once more, and counts them as not in time at the finish.
   */
  fun finish(at: Long) {
    current?.let { now ->
      now.waiting?.let { report(it.message, MUTED) }
      now.speech.cheer?.takeIf { now.begun }?.let { reportCheer(it.id, SAID, now.lag) }
    }
    current = null
    if (mutedFor(at) > 0) {
      for (one in cheers.filter { !it.test && it.id !in cheersDone }) {
        cheersDone += one.id
        reportCheer(one.id, MUTED)
      }
    }
    cheers = emptyList()
    repeatAsked = false
    drop(MUTED) { true }
  }

  // --- what the server is told ---

  /** The reports for the next call. */
  fun batch(): Told = Told(reports.take(BATCH), cheerReports.take(BATCH))

  /** Forgets the reports that went in a call: the server has them, by its [answer], or will never take them. */
  fun settled(told: Told, answer: Answer? = null) {
    reports.subList(0, minOf(told.reports.size, reports.size)).clear()
    // It failed at the cheers and holds nothing of them.
    if (answer != null && answer.cheers == null) return
    cheerReports.subList(0, minOf(told.cheers.size, cheerReports.size)).clear()
  }

  private fun report(message: Message, state: Int, lag: Long? = null) = report(Report(message.id, state, lag))

  private fun report(report: Report) {
    reports += report
    onReport(report, false)
  }

  private fun reportCheer(id: Long, state: Int, lag: Long? = null) {
    val report = Report(id, state, lag)
    cheerReports += report
    onReport(report, true)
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
    // Not the list: the first answer brings it, and before it the server's hour is not known either.
    .put("cheersDone", JSONArray(cheersDone))
    .put("cheerReports", JSONArray(cheerReports.map { it.json() }))
    .put("cheer", current?.takeIf { it.begun }?.speech?.cheer?.id)
    .put("cheerEndedAt", cheerEndedAt)
    .put("cheerTries", JSONArray(cheerTries.map { (id, tries) -> JSONArray(listOf(id, tries)) }))
    .put("holds", JSONArray(holds.map { JSONObject().put("until", it.until).put("near", it.near) }))

  private fun restore(saved: JSONObject, at: Long) {
    since = saved.long("since")
    // As with the silence: after a restart of the phone it would be in the future.
    beganAt = saved.long("beganAt")?.let { minOf(it, at) }
    every = saved.long("every") ?: EVERY_S
    for (one in saved.objects("waiting")) {
      val message = messageOf(one) ?: continue
      waiting += Waiting(message, one.getLong("until"), one.getInt("tries"))
    }
    reports += saved.reports("reports")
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

    saved.optJSONArray("cheersDone")?.let { done -> cheersDone += (0 until done.length()).map(done::getLong) }
    cheerReports += saved.reports("cheerReports")
    // After a restart of the phone it would be in the future.
    cheerEndedAt = saved.long("cheerEndedAt")?.takeIf { it <= at }
    saved.long("cheer")?.let {
      reportCheer(it, FAILED)
      cheerEndedAt = at
    }
    saved.optJSONArray("cheerTries")?.let { all ->
      for (one in (0 until all.length()).map(all::getJSONArray)) cheerTries[one.getLong(0)] = one.getInt(1)
    }
    // The app has died in the last of them: it may be what kills it.
    cheerTries.filterValues { it >= MOST_TRIES }.keys.sorted().forEach(::giveUp)
    holds += saved.objects("holds").map { Hold(it.getLong("until"), it.opt("near") as? String) }.filter { it.until - at <= HOLD_MS }
  }

  private fun JSONObject.reports(name: String): List<Report> {
    val all = optJSONArray(name) ?: return emptyList()
    return (0 until all.length()).map(all::getJSONArray).map { Report(it.getLong(0), it.getInt(1), if (it.isNull(2)) null else it.getLong(2)) }
  }

  companion object {
    /**
     * «Empezar»: what a new race starts from, given what was [saved] until then. It asks for what came after
     * the last answer even if the race begins without coverage. What the server has not been told of an
     * earlier race still goes, a cheer that sounded in it does not sound again nor is one tried for ever, and nothing else of it stays.
     */
    fun begin(saved: JSONObject?, at: Long): JSONObject = JSONObject()
      .put("since", saved?.long("since"))
      .put("beganAt", at)
      .put("reports", saved?.optJSONArray("reports"))
      .put("cheerReports", saved?.optJSONArray("cheerReports"))
      .put("cheersDone", saved?.optJSONArray("cheersDone"))
      .put("cheerTries", saved?.optJSONArray("cheerTries"))

    /**
     * What stays of [saved] when the link ends. If the same phone is linked again to the race, the server offers it the cheers
     * it was never told about: it is told then, and they do not sound twice. Of another race it takes no notice.
     */
    fun unlinked(saved: JSONObject?): JSONObject? {
      val untold = RaceRules(0, saved ?: return null).cheerReports
      if (untold.isEmpty()) return null
      return JSONObject().put("cheerReports", JSONArray(untold.map { it.json() })).put("cheersDone", JSONArray(untold.map { it.id }))
    }

    private const val COPILOT = 0
    private const val AUTO = 2

    private const val NEAR_200 = "200m"
    private const val NEAR_50 = "50m"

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

    /** From the end of a cheer to the next one. */
    private const val CHEER_GAP_MS = 20_000L

    /** From the warning at 200 m to the one at 50, at 10:00 the kilometre. */
    private const val HOLD_MS = 90_000L

    /** What a player may take over the length of a recording, and the voice to begin after it. */
    private const val CHEER_END_MS = 1_000L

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
    near = json.opt("near") as? String,
  )
}

private fun cheerOf(json: JSONObject): Cheer? {
  return Cheer(
    id = json.long("id") ?: return null,
    who = json.opt("who") as? String ?: return null,
    say = json.opt("say") as? String ?: return null,
    ms = json.long("ms") ?: return null,
    made = json.long("made") ?: return null,
    test = json.optBoolean("test"),
    heard = json.optBoolean("heard"),
  )
}

private fun Message.json(): JSONObject = JSONObject()
  .put("id", id).put("p", p).put("k", k).put("say", say).put("made", made).put("expires", expires).put("valid", valid).put("near", near)

private fun JSONObject.long(name: String): Long? = (opt(name) as? Number)?.toLong()

private fun JSONObject.objects(name: String): List<JSONObject> =
  optJSONArray(name)?.let { all -> (0 until all.length()).mapNotNull(all::optJSONObject) } ?: emptyList()
