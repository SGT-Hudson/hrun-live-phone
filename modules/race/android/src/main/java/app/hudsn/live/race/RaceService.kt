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
import android.os.HandlerThread
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import androidx.core.content.ContextCompat
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import org.json.JSONObject

/**
 * The part that works during the race. It asks the server every five seconds, has each new message
 * said once, and writes down everything that happens, the phone's own doings included.
 */
class RaceService : Service() {
  private lateinit var store: RaceStore
  private lateinit var log: RaceLog
  private lateinit var rules: RaceRules
  private lateinit var speaker: Speaker
  private lateinit var worker: HandlerThread
  private lateinit var loop: Handler
  private var wakeLock: PowerManager.WakeLock? = null
  private var working = false

  // Only touched by the loop.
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
    val file = store.logFile
    if (!store.running || file == null) {
      stopSelf()
      return START_NOT_STICKY
    }
    log = RaceLog(file)
    try {
      startForeground(NOTIFICATION_ID, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
    } catch (error: RuntimeException) {
      // Android does not always let a service that it brings back be a foreground one.
      log.write("stop", "why" to "not allowed in the foreground", "error" to error.javaClass.simpleName)
      log.close()
      stopSelf()
      return START_NOT_STICKY
    }
    work(resumed = intent == null)
    return START_STICKY
  }

  private fun work(resumed: Boolean) {
    working = true
    RaceStatus.clear()
    RaceStatus.service = this
    val now = SystemClock.elapsedRealtime()
    loopEndedAt = now
    asleepBefore = asleep()
    answeredAt = now
    rules = RaceRules(store.since)

    if (resumed) log.write("restart", *lastExit(this), "variant" to VARIANT) else log.write("start", "variant" to VARIANT)
    log.write("phone", *phone())

    speaker = Speaker(
      this,
      isExpired = { message -> serverTime()?.let { rules.isExpired(message, it) } ?: false },
      report = ::onVoice,
    )
    if (store.keepAwake) {
      wakeLock = getSystemService(PowerManager::class.java)
        .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "race:loop")
        .also { it.acquire(LONGEST_TEST_MS) }
    }
    worker = HandlerThread("race").also { it.start() }
    loop = Handler(worker.looper)
    listenToThePhone()
    loop.post(::turn)
  }

  // --- the loop, on its own thread ---

  private fun turn() {
    val startedAt = SystemClock.elapsedRealtime()
    val idle = startedAt - loopEndedAt
    if (idle > GAP_MS) log.write("asleep", "ms" to idle, "cpu" to asleep() - asleepBefore)
    if (startedAt - batteryAt >= BATTERY_MS || batteryAt == 0L) {
      batteryAt = startedAt
      log.write("bat", *battery())
      log.sync()
    }
    ask()
    loopEndedAt = SystemClock.elapsedRealtime()
    asleepBefore = asleep()
    loop.postDelayed(::turn, (EVERY_MS - (loopEndedAt - startedAt)).coerceAtLeast(0))
  }

  private fun ask() {
    val sent = SystemClock.elapsedRealtime()
    try {
      val since = rules.since
      val answer = JSONObject(get(store.address + if (since == null) "" else "?since=$since"))
      val received = SystemClock.elapsedRealtime()
      val last = answer.getLong("last")
      rules.setClock(sent, received, answer.getLong("now"))
      val fresh = rules.take(last, messagesOf(answer))
      if (rules.since != since) store.since = rules.since

      val server = rules.serverTime(received)
      if (since == null) {
        log.write("base", "last" to last, "next" to answer.getLong("next"), "every" to answer.getLong("every"), "s" to server)
      }
      log.write("req", "ok" to true, "ms" to received - sent, "last" to last, "s" to server)
      if (received - answeredAt > GAP_MS) log.write("gap", "ms" to received - answeredAt)
      answeredAt = received
      RaceStatus.answeredAt = received
      RaceStatus.answer = "ok"
      for (message in fresh) {
        log.write("msg", "id" to message.id, "made" to message.made, "s" to server)
        speaker.say(message)
      }
    } catch (error: Exception) {
      // The kind of error and no more: its text would carry the address.
      val why = if (error is BadAnswer) error.message else error.javaClass.simpleName
      log.write("req", "ok" to false, "ms" to SystemClock.elapsedRealtime() - sent, "why" to why)
      RaceStatus.answer = why
    }
  }

  private fun get(address: String): String {
    val connection = URL(address).openConnection() as HttpURLConnection
    try {
      connection.connectTimeout = TIMEOUT_MS
      connection.readTimeout = TIMEOUT_MS
      connection.useCaches = false
      if (connection.responseCode != 200) throw BadAnswer("HTTP ${connection.responseCode}")
      return connection.inputStream.bufferedReader().use { it.readText() }
    } finally {
      // Closed on purpose only when the body was not read: a whole answer leaves the line open.
      connection.errorStream?.close()
    }
  }

  private class BadAnswer(message: String) : IOException(message)

  private fun messagesOf(answer: JSONObject): List<Message> {
    val all = answer.getJSONArray("messages")
    return List(all.length()) {
      val one = all.getJSONObject(it)
      Message(one.getLong("id"), one.getLong("made"), one.getLong("expires"), one.getString("text"))
    }
  }

  // --- what the voice does, on the main thread ---

  private fun onVoice(event: String, message: Message?, fields: Array<out Pair<String, Any?>>) {
    val server = serverTime()
    log.write(event, "id" to message?.id, "s" to server, "variant" to VARIANT, *fields)
    if (message == null) {
      RaceStatus.voice = voiceOf(fields.toMap())
      return
    }
    RaceStatus.text = message.text
    RaceStatus.textState = event
    if (event == "say" && server != null) RaceStatus.lateMs = server - message.made
    if (event == "drop") RaceStatus.lateMs = null
  }

  private fun serverTime(): Long? = rules.serverTime(SystemClock.elapsedRealtime())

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
      if (now != network) log.write("net", "is" to now)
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
    getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(networkEvents, loop)
  }

  private fun dozeOf(power: PowerManager): String = when {
    power.isDeviceIdleMode -> "deep"
    Build.VERSION.SDK_INT >= 33 && power.isDeviceLightIdleMode -> "light"
    else -> "off"
  }

  private fun phone(): Array<Pair<String, Any?>> {
    val power = getSystemService(PowerManager::class.java)
    return arrayOf(
      "model" to "${Build.MANUFACTURER} ${Build.MODEL}",
      "system" to "Android ${Build.VERSION.RELEASE}",
      "build" to Build.DISPLAY,
      "awake" to store.keepAwake,
      "exempt" to power.isIgnoringBatteryOptimizations(packageName),
      "saver" to power.isPowerSaveMode,
      "notices" to getSystemService(NotificationManager::class.java).areNotificationsEnabled(),
    )
  }

  private fun battery(): Array<Pair<String, Any?>> {
    val state = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
    val charge = getSystemService(BatteryManager::class.java)
      .getIntProperty(BatteryManager.BATTERY_PROPERTY_CHARGE_COUNTER)
    return arrayOf(
      "pct" to state?.let { 100 * it.getIntExtra(BatteryManager.EXTRA_LEVEL, 0) / it.getIntExtra(BatteryManager.EXTRA_SCALE, 100) },
      "plugged" to (state?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0),
      "mah" to (charge / 1000).takeIf { it > 0 },
      "slept" to asleep(),
    )
  }

  fun onApp(front: Boolean) = log.write("app", "is" to if (front) "front" else "back")

  override fun onTaskRemoved(rootIntent: Intent?) {
    if (working) log.write("app", "is" to "swiped away")
  }

  // --- the end ---

  fun finish() {
    store.end()
    log.write("stop", "why" to "asked", "s" to serverTime())
    stopForeground(STOP_FOREGROUND_REMOVE)
    stopSelf()
  }

  override fun onDestroy() {
    if (!working) return
    working = false
    RaceStatus.service = null
    if (store.running) log.write("destroyed")
    unregisterReceiver(phoneEvents)
    getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(networkEvents)
    loop.removeCallbacksAndMessages(null)
    worker.quit()
    speaker.close()
    wakeLock?.takeIf { it.isHeld }?.release()
    log.sync()
  }

  private fun notification(): Notification {
    val channel = NotificationChannel(CHANNEL, "Prueba en marcha", NotificationManager.IMPORTANCE_LOW)
    getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    val open = PendingIntent.getActivity(
      this,
      0,
      packageManager.getLaunchIntentForPackage(packageName),
      PendingIntent.FLAG_IMMUTABLE,
    )
    return Notification.Builder(this, CHANNEL)
      .setSmallIcon(android.R.drawable.ic_lock_silent_mode_off)
      .setContentTitle("Prueba en marcha")
      .setContentText("Dice los mensajes en voz alta. Toca para abrir.")
      .setContentIntent(open)
      .setOngoing(true)
      .setForegroundServiceBehavior(this)
      .build()
  }

  private fun Notification.Builder.setForegroundServiceBehavior(service: RaceService): Notification.Builder =
    if (Build.VERSION.SDK_INT >= 31) setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE) else this

  companion object {
    private const val EVERY_MS = 5_000L
    private const val GAP_MS = 15_000L
    private const val BATTERY_MS = 60_000L
    private const val TIMEOUT_MS = 5_000
    private const val LONGEST_TEST_MS = 8 * 3_600_000L
    private const val CHANNEL = "race"
    private const val NOTIFICATION_ID = 1

    /** The iPhone tries three ways of speaking (A, B, C). Android has one, and the log says it is A. */
    const val VARIANT = "A"

    /** How long the processor has been suspended since the phone was switched on. */
    private fun asleep(): Long = SystemClock.elapsedRealtime() - SystemClock.uptimeMillis()

    /** Why Android says that the app's last process ended. */
    fun lastExit(context: Context): Array<Pair<String, Any?>> {
      val exit = context.getSystemService(ActivityManager::class.java)
        .getHistoricalProcessExitReasons(null, 0, 1).firstOrNull() ?: return emptyArray()
      return arrayOf("exit" to exit.reason, "detail" to exit.description)
    }

    fun voiceOf(fields: Map<String, Any?>): String =
      if (fields["ok"] == true) "${fields["name"]} (${fields["engine"]})" else "${fields["why"]}"
  }
}
