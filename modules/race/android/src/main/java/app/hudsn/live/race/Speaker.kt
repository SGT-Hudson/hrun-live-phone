package app.hudsn.live.race

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.util.Locale

/**
 * Says messages aloud one at a time with the phone's Spanish voice, and lowers the music while it
 * speaks. Everything happens on the main thread, so a request that hangs never holds the music down.
 *
 * [report] gets each thing that happens, to be logged: `voice`, `say`, `said`, `sayfail` and `drop`.
 */
class Speaker(
  context: Context,
  private val isExpired: (Message) -> Boolean,
  private val report: (event: String, message: Message?, fields: Array<out Pair<String, Any?>>) -> Unit,
) {
  private enum class Engine { STARTING, READY, BROKEN }

  private val context = context.applicationContext
  private val main = Handler(Looper.getMainLooper())
  private val audio = this.context.getSystemService(AudioManager::class.java)
  private val queue = ArrayDeque<Message>()

  private var tts: TextToSpeech? = null
  private var engine = Engine.BROKEN
  private var current: Message? = null
  private var attempts = 0
  private var started = false
  private var music = false
  private var focus = false
  private var closed = false

  // Like a navigator: the system lowers the player by itself and puts it back afterwards.
  private val attributes = AudioAttributes.Builder()
    .setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
    .build()
  private val focusRequest = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
    .setAudioAttributes(attributes)
    .build()

  private val retry = Runnable { next() }
  private val giveUp = Runnable { fail("no answer from the voice", reconnect = true) }

  init {
    main.post { connect() }
  }

  fun say(message: Message) {
    main.post {
      queue.add(message)
      next()
    }
  }

  fun close() {
    main.post {
      closed = true
      main.removeCallbacks(retry)
      main.removeCallbacks(giveUp)
      tts?.shutdown()
      releaseFocus()
    }
  }

  private fun connect() {
    if (closed) return
    engine = Engine.STARTING
    tts?.shutdown()
    // Posted, because a missing engine answers before the constructor has returned.
    tts = TextToSpeech(context) { status -> main.post { onConnected(status) } }
  }

  private fun onConnected(status: Int) {
    val tts = tts ?: return
    if (closed || engine != Engine.STARTING) return
    if (status != TextToSpeech.SUCCESS) {
      engine = Engine.BROKEN
      report("voice", null, arrayOf("ok" to false, "why" to "the engine does not start"))
      if (queue.isNotEmpty()) main.postDelayed(retry, RETRY_MS)
      return
    }
    tts.setAudioAttributes(attributes)
    tts.setOnUtteranceProgressListener(listener)
    val language = listOf("es-ES", "es").firstOrNull {
      tts.setLanguage(Locale.forLanguageTag(it)) >= TextToSpeech.LANG_AVAILABLE
    }
    preferOfflineVoice(tts)
    engine = Engine.READY
    report(
      "voice",
      null,
      arrayOf(
        "ok" to (language != null),
        "why" to if (language == null) "no Spanish voice" else null,
        "engine" to tts.defaultEngine,
        "name" to tts.voice?.name,
        "net" to tts.voice?.isNetworkConnectionRequired,
      ),
    )
    next()
  }

  /** A voice that needs the network would fail exactly where the coverage does. */
  private fun preferOfflineVoice(tts: TextToSpeech) {
    if (tts.voice?.isNetworkConnectionRequired == false) return
    val offline = tts.voices.orEmpty().filter {
      it.locale.language == "es" && !it.isNetworkConnectionRequired &&
        TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features
    }
    (offline.firstOrNull { it.locale.country == "ES" } ?: offline.firstOrNull())?.let { tts.voice = it }
  }

  private fun next() {
    if (closed || current != null) return
    while (queue.firstOrNull()?.let(isExpired) == true) {
      report("drop", queue.removeFirst(), arrayOf("why" to "expired"))
      attempts = 0
    }
    if (queue.isEmpty()) return releaseFocus()
    if (engine == Engine.BROKEN) connect()
    if (engine != Engine.READY) return

    val message = queue.removeFirst()
    current = message
    started = false
    attempts++
    // Asked before taking the focus: afterwards the answer would include our own voice.
    if (!focus) {
      music = audio.isMusicActive
      focus = audio.requestAudioFocus(focusRequest) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }
    main.postDelayed(giveUp, SILENT_ENGINE_MS)
    if (tts?.speak(message.text, TextToSpeech.QUEUE_FLUSH, null, message.id.toString()) != TextToSpeech.SUCCESS) {
      fail("the engine is gone", reconnect = true)
    }
  }

  private val listener = object : UtteranceProgressListener() {
    override fun onStart(id: String) = on(id) { message ->
      started = true
      main.removeCallbacks(giveUp)
      main.postDelayed(giveUp, SILENT_ENGINE_MS)
      report(
        "say",
        message,
        arrayOf("music" to music, "focus" to focus, "vol" to volume(), "out" to output()),
      )
    }

    override fun onDone(id: String) = on(id) { message ->
      report("said", message, emptyArray())
      attempts = 0
      finish()
    }

    @Deprecated("Deprecated in Java")
    override fun onError(id: String) = onError(id, TextToSpeech.ERROR)

    override fun onError(id: String, code: Int) = on(id) { fail("engine error $code", reconnect = false) }

    override fun onStop(id: String, interrupted: Boolean) = on(id) { fail("stopped", reconnect = false) }

    /** The engine calls from its own threads, and may still speak of a message that was given up. */
    private fun on(id: String, then: (Message) -> Unit) {
      main.post { current?.takeIf { !closed && it.id.toString() == id }?.let(then) }
    }
  }

  /** Tries again, unless something of the message may already have been heard. */
  private fun fail(why: String, reconnect: Boolean) {
    val message = current ?: return
    val again = !started && attempts < MOST_ATTEMPTS
    report("sayfail", message, arrayOf("why" to why, "again" to again))
    if (again) queue.addFirst(message) else attempts = 0
    if (reconnect) engine = Engine.BROKEN
    finish()
  }

  private fun finish() {
    main.removeCallbacks(giveUp)
    current = null
    next()
  }

  private fun releaseFocus() {
    if (focus) audio.abandonAudioFocusRequest(focusRequest)
    focus = false
  }

  private fun volume(): Int =
    100 * audio.getStreamVolume(AudioManager.STREAM_MUSIC) / audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)

  private fun output(): String {
    val types = audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).map { it.type }
    return when {
      types.any { it == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP || it == TYPE_BLE_HEADSET } -> "bluetooth"
      types.any { it in WIRED } -> "wire"
      else -> "speaker"
    }
  }

  private companion object {
    const val SILENT_ENGINE_MS = 30_000L
    const val RETRY_MS = 5_000L
    const val MOST_ATTEMPTS = 3

    /** `AudioDeviceInfo.TYPE_BLE_HEADSET`, which only has a name since Android 12. */
    const val TYPE_BLE_HEADSET = 26

    val WIRED = setOf(
      AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
      AudioDeviceInfo.TYPE_WIRED_HEADSET,
      AudioDeviceInfo.TYPE_USB_HEADSET,
    )
  }
}
