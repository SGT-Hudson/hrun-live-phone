package app.hudsn.live.race

import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import androidx.core.content.ContextCompat

/**
 * The part that works during the race. It asks the server every few seconds, has each message said once,
 * tells the server what became of it, and writes down everything that happens, the phone's own doings
 * included.
 *
 * Everything but the calls happens on the main thread. The rules are saved after each thing that changes
 * them, before the voice gets it: a process that dies goes on from there.
 */
class RaceService : Service(), Script {
  private lateinit var store: RaceStore
  private lateinit var phone: Phone
  private lateinit var log: RaceLog
  private lateinit var rules: RaceRules
  private lateinit var speaker: Speaker
  private lateinit var exchange: Exchange
  private val main = Handler(Looper.getMainLooper())
  private var wakeLock: PowerManager.WakeLock? = null
  private var working = false

  /** The call under way. A late answer to an earlier one is not its. */
  private var call: Exchange.Call? = null
  private var savedRules = ""
  private var shownState = ""

  private var turnedAt = 0L
  private var loopEndedAt = 0L
  private var asleepBefore = 0L
  private var answeredAt = 0L
  private var batteryAt = 0L
  private var network = ""

  override fun onBind(intent: Intent?): IBinder? = null

  /** A null intent means that Android killed the app and has brought the service back by itself. */
  override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
    if (working) return START_STICKY
    RaceStatus.starting = false
    store = RaceStore(this)
    phone = Phone(this)
    // First of all: Android closes an app that is asked for a foreground service and does not show it.
    val refusal = try {
      startForeground(NOTIFICATION_ID, notification(LISTENING), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
      null
    } catch (error: RuntimeException) {
      error.javaClass.simpleName
    }
    val file = store.logFile
    if (!store.running || file == null) return leave()
    log = RaceLog(file)
    if (refusal != null) {
      // Android does not always let a service that it brings back be a foreground one. The race goes on
      // when the app is opened, so the person is asked to.
      log.write("cut", "why" to "not allowed in the foreground", "error" to refusal)
      log.close()
      tell("Se ha parado", "Toca para que te siga leyendo los mensajes.")
      return leave()
    }
    val exchange = store.exchange()
    if (exchange == null) {
      log.write("stop", "why" to "no key")
      log.close()
      return over(UNLINKED)
    }
    this.exchange = exchange
    work(resumed = intent == null || intent.getBooleanExtra(RESUMED, false))
    return START_STICKY
  }

  private fun work(resumed: Boolean) {
    working = true
    RaceStatus.answeredAt = null
    RaceStatus.answers = null
    getSystemService(NotificationManager::class.java).cancel(NOTICE_ID)
    val now = SystemClock.elapsedRealtime()
    loopEndedAt = now
    asleepBefore = asleep()
    answeredAt = now
    batteryAt = 0
    savedRules = ""
    shownState = LISTENING

    if (resumed) log.write("restart", *lastExit(this), "variant" to VARIANT) else log.write("start", "variant" to VARIANT)
    log.write("phone", *phone())
    rules = RaceRules(now, store.rules) { log.write("done", "id" to it.id, "state" to it.state, "lag" to it.lag) }
    save()

    speaker = Speaker(this, this, ::onVoice)
    stayAwake(store.keepAwake)
    listenToThePhone()
    // The screen reads from another thread: only now is there everything to read.
    RaceStatus.service = this
    turn()
  }

  // --- the loop ---

  private val nextTurn = Runnable { turn() }
  private val giveUp = Runnable {
    call?.cancel()
    onOutcome(Outcome.Failed("too long"))
  }

  private fun turn() {
    turnedAt = SystemClock.elapsedRealtime()
    val idle = turnedAt - loopEndedAt
    if (idle > rules.every * 1000 + GAP_MS) log.write("asleep", "ms" to idle, "cpu" to asleep() - asleepBefore)
    if (turnedAt - batteryAt >= BATTERY_MS || batteryAt == 0L) {
      batteryAt = turnedAt
      log.write("bat", *battery())
      log.sync()
    }

    told = rules.batch().size
    val body = Exchange.body(rules.since, rules.batch(), phone.status(running = true, speaker.music))
    var mine: Exchange.Call? = null
    mine = exchange.ask(body) { outcome -> main.post { if (call === mine) onOutcome(outcome) } }
    call = mine
    main.postDelayed(giveUp, Exchange.LONGEST_MS)
  }

  /** How many reports the call under way carries. */
  private var told = 0

  private fun onOutcome(outcome: Outcome) {
    call = null
    main.removeCallbacks(giveUp)
    if (!working) return
    val at = SystemClock.elapsedRealtime()
    val took = at - turnedAt
    when (outcome) {
      is Outcome.Answered -> onAnswer(outcome.answer, at)
      is Outcome.Status -> {
        log.write("req", "ok" to false, "ms" to took, "why" to "HTTP ${outcome.code}")
        when (outcome.code) {
          401 -> { over(UNLINKED); return }
          410 -> { over(OVER); return }
          // The server will never take these.
          400 -> rules.settled(told)
        }
        RaceStatus.answers = false
      }
      is Outcome.Failed -> {
        log.write("req", "ok" to false, "ms" to took, "why" to outcome.why)
        RaceStatus.answers = false
      }
    }
    save()
    speaker.wake()
    show()
    loopEndedAt = SystemClock.elapsedRealtime()
    asleepBefore = asleep()
    main.postDelayed(nextTurn, (rules.every * 1000 - (loopEndedAt - turnedAt)).coerceAtLeast(0))
  }

  private fun onAnswer(answer: Answer, at: Long) {
    val since = rules.since
    rules.answered(turnedAt, at, answer)
    rules.settled(told)
    val server = rules.serverTime(at)
    if (since == null) log.write("base", "last" to answer.last, "every" to rules.every, "s" to server)
    log.write("req", "ok" to true, "ms" to at - turnedAt, "last" to answer.last, "s" to server)
    if (at - answeredAt > rules.every * 1000 + GAP_MS) log.write("gap", "ms" to at - answeredAt)
    if (since != null) {
      for (message in answer.messages) {
        if (message.id > since) log.write("msg", "id" to message.id, "p" to message.p, "k" to message.k, "made" to message.made, "s" to server)
      }
    }
    answeredAt = at
    RaceStatus.answeredAt = at
    RaceStatus.answers = true
    answer.session?.let(store::describe)
  }

  private fun save() {
    val all = rules.saved()
    val text = all.toString()
    if (text == savedRules) return
    store.rules = all
    savedRules = text
  }

  // --- what the voice asks and tells ---

  /** Only the phone's own speaker: it would talk aloud to everybody around, and in a pocket he would not hear it. */
  private fun isSpeaker(): Boolean = phone.output().kind == "speaker"

  override fun ready(): Boolean = saving { rules.ready(SystemClock.elapsedRealtime(), isSpeaker()) }

  override fun next(): Speech? = saving { rules.next(SystemClock.elapsedRealtime(), isSpeaker()) }

  override fun began() = saving { rules.began(SystemClock.elapsedRealtime()) }

  override fun ended() = saving { rules.ended(SystemClock.elapsedRealtime()) }

  override fun failed() = saving { rules.failed() }

  private fun <T> saving(what: () -> T): T = what().also { save() }

  private fun onVoice(event: String, speech: Speech?, fields: Array<out Pair<String, Any?>>) {
    log.write(
      event,
      "id" to speech?.message?.id,
      "what" to speech?.what?.name?.lowercase(),
      "s" to rules.serverTime(SystemClock.elapsedRealtime()),
      "variant" to VARIANT,
      *fields,
    )
  }

  // --- what the screen asks ---

  val last: Last? get() = rules.last

  val mutedMs: Long get() = rules.mutedFor(SystemClock.elapsedRealtime())

  /** How long without an answer, counted from «Empezar» if there has been none. */
  val silentMs: Long get() = SystemClock.elapsedRealtime() - answeredAt

  fun repeatLast() {
    if (!working) return
    log.write("tap", "is" to "repeat")
    rules.repeatLast()
    speaker.wake()
  }

  fun mute(minutes: Int) {
    if (!working) return
    log.write("tap", "is" to if (minutes > 0) "mute" else "unmute", "minutes" to minutes)
    saving { if (minutes > 0) rules.mute(SystemClock.elapsedRealtime(), minutes * 60_000L) else rules.unmute() }
    speaker.wake()
    show()
  }

  fun stayAwake(on: Boolean) {
    if (!working || on == (wakeLock != null)) return
    log.write("awake", "on" to on)
    if (on) {
      wakeLock = getSystemService(PowerManager::class.java)
        .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "race:loop")
        .also { it.acquire(LONGEST_RACE_MS) }
    } else {
      wakeLock?.takeIf { it.isHeld }?.release()
      wakeLock = null
    }
  }

  // --- what the phone does ---

  private val phoneEvents = object : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
      val power = getSystemService(PowerManager::class.java)
      when (intent.action) {
        Intent.ACTION_SCREEN_ON -> log.write("screen", "is" to "on")
        Intent.ACTION_SCREEN_OFF -> log.write("screen", "is" to "off")
        Intent.ACTION_USER_PRESENT -> log.write("screen", "is" to "unlocked")
        PowerManager.ACTION_POWER_SAVE_MODE_CHANGED -> log.write("saver", "on" to power.isPowerSaveMode)
        else -> log.write("doze", "is" to dozeOf(power))
      }
    }
  }

  private val networkEvents = object : ConnectivityManager.NetworkCallback() {
    override fun onCapabilitiesChanged(changed: Network, capabilities: NetworkCapabilities) = onNetwork(
      when {
        capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
        capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile"
        else -> "other"
      },
    )

    override fun onLost(lost: Network) = onNetwork("none")

    private fun onNetwork(now: String) {
      if (working && now != network) log.write("net", "is" to now)
      network = now
    }
  }

  private fun listenToThePhone() {
    val events = IntentFilter().apply {
      addAction(Intent.ACTION_SCREEN_ON)
      addAction(Intent.ACTION_SCREEN_OFF)
      addAction(Intent.ACTION_USER_PRESENT)
      addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
      addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
      if (Build.VERSION.SDK_INT >= 33) addAction(PowerManager.ACTION_DEVICE_LIGHT_IDLE_MODE_CHANGED)
    }
    ContextCompat.registerReceiver(this, phoneEvents, events, ContextCompat.RECEIVER_NOT_EXPORTED)
    getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(networkEvents, main)
  }

  private fun dozeOf(power: PowerManager): String = when {
    power.isDeviceIdleMode -> "deep"
    Build.VERSION.SDK_INT >= 33 && power.isDeviceLightIdleMode -> "light"
    else -> "off"
  }

  private fun phone(): Array<Pair<String, Any?>> = arrayOf(
    "model" to "${Build.MANUFACTURER} ${Build.MODEL}",
    "system" to "Android ${Build.VERSION.RELEASE}",
    "build" to Build.DISPLAY,
    "app" to phone.version,
    "awake" to store.keepAwake,
    "exempt" to phone.isExempt,
    "saver" to phone.isSaving,
    "notices" to getSystemService(NotificationManager::class.java).areNotificationsEnabled(),
  )

  private fun battery(): Array<Pair<String, Any?>> {
    val battery = phone.battery()
    val charge = getSystemService(BatteryManager::class.java)
      .getIntProperty(BatteryManager.BATTERY_PROPERTY_CHARGE_COUNTER)
    return arrayOf(
      "pct" to battery.percent,
      "plugged" to battery.isPlugged,
      "mah" to (charge / 1000).takeIf { it > 0 },
      "slept" to asleep(),
    )
  }

  fun onApp(front: Boolean) {
    if (working) log.write("app", "is" to if (front) "front" else "back")
  }

  override fun onTaskRemoved(rootIntent: Intent?) {
    if (working) log.write("app", "is" to "swiped away")
  }

  // --- the end ---

  /** «Terminar». The server hears of it from the next call of the linked phone that waits. */
  fun finish() {
    if (!working) return
    saving { rules.finish() }
    store.end()
    log.write("stop", "why" to "asked", "s" to rules.serverTime(SystemClock.elapsedRealtime()))
    leave()
  }

  /** The server says that this phone has nothing more to do here. */
  private fun over(why: String): Int {
    if (working) log.write("stop", "why" to why)
    store.forget(why)
    if (why == UNLINKED) tell("HRun Live", "Este móvil ya no está enlazado")
    return leave()
  }

  private fun leave(): Int {
    shut()
    stopForeground(STOP_FOREGROUND_REMOVE)
    stopSelf()
    return START_NOT_STICKY
  }

  override fun onDestroy() {
    if (working && store.running) log.write("destroyed")
    shut()
  }

  /** From here on nothing more is said, whatever the call under way brings. */
  private fun shut() {
    if (!working) return
    working = false
    RaceStatus.service = null
    unregisterReceiver(phoneEvents)
    getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(networkEvents)
    main.removeCallbacks(nextTurn)
    main.removeCallbacks(giveUp)
    call?.cancel()
    call = null
    speaker.close()
    wakeLock?.takeIf { it.isHeld }?.release()
    wakeLock = null
    log.close()
  }

  // --- the notification ---

  /** The same as the screen says. */
  private fun show() {
    val state = when {
      mutedMs > 0 -> MUTED
      silentMs > OFFLINE_MS -> OFFLINE
      else -> LISTENING
    }
    if (state == shownState) return
    shownState = state
    getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification(state))
  }

  private fun notification(state: String): Notification = builder("HRun Live · $state")
    .setContentText(if (state == OFFLINE) "Te leo lo que llegue a tiempo." else null)
    .setOngoing(true)
    .setOnlyAlertOnce(true)
    .apply { if (Build.VERSION.SDK_INT >= 31) setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE) }
    .build()

  /** Something that stays after the race's own notification has gone. */
  private fun tell(title: String, text: String) = getSystemService(NotificationManager::class.java)
    .notify(NOTICE_ID, builder(title).setContentText(text).setAutoCancel(true).build())

  private fun builder(title: String): Notification.Builder {
    val channel = NotificationChannel(CHANNEL, "En carrera", NotificationManager.IMPORTANCE_LOW)
    getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    val open = PendingIntent.getActivity(this, 0, packageManager.getLaunchIntentForPackage(packageName), PendingIntent.FLAG_IMMUTABLE)
    return Notification.Builder(this, CHANNEL).setSmallIcon(R.drawable.race_mark).setContentTitle(title).setContentIntent(open)
  }

  companion object {
    private const val GAP_MS = 10_000L
    private const val BATTERY_MS = 60_000L
    private const val OFFLINE_MS = 30_000L
    private const val LONGEST_RACE_MS = 9 * 3_600_000L
    private const val CHANNEL = "race"
    private const val NOTIFICATION_ID = 1
    private const val NOTICE_ID = 2
    private const val RESUMED = "resumed"

    private const val LISTENING = "Escuchando"
    private const val OFFLINE = "Sin conexión"
    private const val MUTED = "En silencio"

    const val UNLINKED = "unlinked"
    const val OVER = "over"

    /** The iPhone has three ways of speaking (A, B, C). Android has one, and the log says it is A. */
    const val VARIANT = "A"

    /** Called with the app in front. [resumed]: the race was going on and the phone had closed the app. */
    fun start(context: Context, resumed: Boolean) {
      RaceStatus.starting = true
      try {
        ContextCompat.startForegroundService(context, Intent(context, RaceService::class.java).putExtra(RESUMED, resumed))
      } catch (_: IllegalStateException) {
        // Android says that the app is not in front after all. It is tried again when it is.
        RaceStatus.starting = false
      }
    }

    /** How long the processor has been suspended since the phone was switched on. */
    private fun asleep(): Long = SystemClock.elapsedRealtime() - SystemClock.uptimeMillis()

    /** Why Android says that the app's last process ended. */
    fun lastExit(context: Context): Array<Pair<String, Any?>> {
      val exit = context.getSystemService(ActivityManager::class.java)
        .getHistoricalProcessExitReasons(null, 0, 1).firstOrNull() ?: return emptyArray()
      return arrayOf("exit" to exit.reason, "detail" to exit.description)
    }
  }
}
