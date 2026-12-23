package app.hudsn.live.race

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.util.Locale

/** What the voice asks for each time it is free, and what it tells back. Called on the main thread. */
interface Script {
  fun ready(): Boolean

  fun next(): Speech?

  fun began()

  fun ended()

  fun failed()
}

/** One sentence and no more: «Probar la voz», and the goodbye of a race that ends by itself. [then] gets `said` or `failed`, once. */
class OneSentence(private val text: String, private val then: (String) -> Unit) : Script {
  private var given = false
  private var over = false

  override fun ready() = !given

  override fun next(): Speech {
    given = true
    return Speech(Speech.What.MESSAGE, text, null)
  }

  override fun began() = Unit

  override fun ended() = over("said")

  override fun failed() = over("failed")

  private fun over(how: String) {
    if (over) return
    over = true
    then(how)
  }

  companion object {
    /** For a voice that never answers. In the middle of a call it would wait for its end. */
    const val LONGEST_MS = 20_000L
  }
}

/**
 * Says what its [script] gives it, one thing at a time, with the phone's Spanish voice, and lowers the
 * music while it speaks. Which thing, and whether it is still worth saying, is the script's business.
 * Everything happens on the main thread, so a request that hangs never holds the music down.
 *
 * [report] gets what happens, to be logged: `voice`, `say`, `said`, `sayfail` and `audio`.
 */
class Speaker(
  context: Context,
  private val script: Script,
  private val report: (event: String, speech: Speech?, fields: Array<out Pair<String, Any?>>) -> Unit,
) {
  private enum class Engine { STARTING, READY, BROKEN }

  private val context = context.applicationContext
  private val phone = Phone(context)
  private val main = Handler(Looper.getMainLooper())
  private val audio = this.context.getSystemService(AudioManager::class.java)

  private var tts: TextToSpeech? = null
  private var engine = Engine.BROKEN
  private var current: Speech? = null

  /** Each time that something is said has its own number: a repeat carries the same message. */
  private var turn = 0
  private var started = false
  private var focus = false
  private var held = false
  private var closed = false

  /**
   * Whether other music sounds. While the voice itself does, and between two messages in a row, what was
   * true before them: the phone takes the end of the voice for music.
   */
  var music = false
    get() = if (current == null && !focus) phone.isMusicPlaying else field
    private set

  // Like a navigator: the system lowers the player by itself and puts it back afterwards.
  private val attributes = AudioAttributes.Builder()
    .setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
    .build()
  private val focusRequest = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
    .setAudioAttributes(attributes)
    .build()

  private val retry = Runnable { wake() }
  private val giveUp = Runnable { fail("no answer from the voice", reconnect = true) }
  private val giveUpEngine = Runnable { if (engine == Engine.STARTING) broken("the engine does not answer") }

  init {
    main.post(::connect)
  }

  /** There may be something to say. Called on the main thread, as often as wanted. */
  fun wake() {
    if (closed || current != null) return
    if (!script.ready()) return releaseFocus()
    // It would sound over the call. What waits goes on waiting, and expires in its time.
    if (phone.isInCall) {
      if (!held) report("audio", null, arrayOf("why" to "in a call"))
      held = true
      return later(CALL_MS)
    }
    held = false
    if (engine == Engine.BROKEN) connect()
    if (engine != Engine.READY) return

    val otherMusic = music
    val speech = script.next() ?: return releaseFocus()
    current = speech
    music = otherMusic
    started = false
    turn++
    if (!focus) focus = audio.requestAudioFocus(focusRequest) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    main.postDelayed(giveUp, SILENT_ENGINE_MS)
    if (tts?.speak(speech.text, TextToSpeech.QUEUE_FLUSH, null, turn.toString()) != TextToSpeech.SUCCESS) {
      fail("the engine is gone", reconnect = true)
    }
  }

  fun close() {
    closed = true
    main.removeCallbacks(retry)
    main.removeCallbacks(giveUp)
    main.removeCallbacks(giveUpEngine)
    tts?.shutdown()
    tts = null
    releaseFocus()
  }

  private fun later(ms: Long) {
    main.removeCallbacks(retry)
    main.postDelayed(retry, ms)
  }

  private fun connect() {
    if (closed) return
    engine = Engine.STARTING
    tts?.shutdown()
    main.removeCallbacks(giveUpEngine)
    main.postDelayed(giveUpEngine, SILENT_ENGINE_MS)
    // Posted, because a missing engine answers before the constructor has returned.
    var made: TextToSpeech? = null
    made = TextToSpeech(context) { status -> main.post { if (made === tts) onConnected(status) } }
    tts = made
  }

  private fun broken(why: String) {
    engine = Engine.BROKEN
    report("voice", null, arrayOf("ok" to false, "why" to why))
    later(RETRY_MS)
  }

  private fun onConnected(status: Int) {
    val tts = tts ?: return
    if (closed || engine != Engine.STARTING) return
    main.removeCallbacks(giveUpEngine)
    if (status != TextToSpeech.SUCCESS) return broken("the engine does not start")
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
    wake()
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

  private val listener = object : UtteranceProgressListener() {
    override fun onStart(id: String) = on(id) { speech ->
      started = true
      main.removeCallbacks(giveUp)
      main.postDelayed(giveUp, SILENT_ENGINE_MS)
      script.began()
      report("say", speech, arrayOf("music" to music, "focus" to focus, "vol" to phone.volume, "out" to phone.output().kind))
    }

    override fun onDone(id: String) = on(id) { speech ->
      script.ended()
      report("said", speech, emptyArray())
      finish()
      wake()
    }

    @Deprecated("Deprecated in Java")
    override fun onError(id: String) = onError(id, TextToSpeech.ERROR)

    override fun onError(id: String, code: Int) = on(id) { fail("engine error $code", reconnect = false) }

    override fun onStop(id: String, interrupted: Boolean) = on(id) { fail("stopped", reconnect = false) }

    /** The engine calls from its own threads, and may still speak of something that was given up. */
    private fun on(id: String, then: (Speech) -> Unit) {
      main.post { current?.takeIf { !closed && turn.toString() == id }?.let(then) }
    }
  }

  /** The script decides whether it is worth another try, which is not made at once: the engine may be coming back. */
  private fun fail(why: String, reconnect: Boolean) {
    val speech = current ?: return
    script.failed()
    report("sayfail", speech, arrayOf("why" to why, "started" to started))
    if (reconnect) engine = Engine.BROKEN
    finish()
    releaseFocus()
    later(AGAIN_MS)
  }

  private fun finish() {
    main.removeCallbacks(giveUp)
    current = null
  }

  private fun releaseFocus() {
    if (focus) audio.abandonAudioFocusRequest(focusRequest)
    focus = false
  }

  private companion object {
    const val SILENT_ENGINE_MS = 30_000L
    const val RETRY_MS = 5_000L
    const val AGAIN_MS = 1_000L
    const val CALL_MS = 3_000L
  }
}
