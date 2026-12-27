package app.hudsn.live.race

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.io.IOException
import java.util.Locale
import kotlin.concurrent.thread

/** What the voice asks for each time it is free, and what it tells back. Called on the main thread. */
interface Script {
  fun ready(): Boolean

  fun next(): Speech?

  /** It sounds from now on: of a cheer, the recording, and not who it is of. */
  fun began()

  fun ended()

  fun failed()

  /** The headphones, «Silenciar», a call or another app have stopped it. */
  fun stopped()

  /** Whether the cheer that sounds has to stop now, for something that cannot wait for its end. Then it is [cut]. */
  fun givesWay(): Boolean = false

  fun cut() = stopped()
}

/**
 * One sentence and no more: «Probar la voz», a test [cheer], and the goodbye of a race that ends by itself. [then] gets
 * `said` or `failed`, once.
 */
class OneSentence(private val text: String, private val cheer: Cheer? = null, private val then: (String) -> Unit) : Script {
  private var given = false
  private var over = false
  var begun = false
    private set

  override fun ready() = !given

  override fun next(): Speech {
    given = true
    return Speech(if (cheer == null) Speech.What.MESSAGE else Speech.What.CHEER, text, null, cheer)
  }

  override fun began() {
    begun = true
  }

  override fun ended() = over("said")

  override fun failed() = over("failed")

  override fun stopped() = over("failed")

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
 * A cheer is who it is of, said by the voice, and then its recording: one thing for the music, which comes back at the end.
 *
 * [report] gets what happens, to be logged: `voice`, `say`, `said`, `sayfail` and `audio`, and `play`, `played` and
 * `playfail` for the recording of a cheer.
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

  /** Another app has asked for the audio since then, for good or for a moment. */
  private var focusTaken = false
  private var held = false
  private var closed = false

  /** The recording of the cheer that is being announced, or that sounds since [playingSince]. */
  private val sounds = CheerSounds(this.context)
  private var player: MediaPlayer? = null
  private var opening = false
  private var playingSince: Long? = null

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
    .setOnAudioFocusChangeListener(::onFocus, main)
    .build()

  private val retry = Runnable { wake() }
  private val giveUp = Runnable { fail("no answer from the voice", reconnect = true) }
  private val giveUpOpening = Runnable { failSound("open: too long") }
  private val giveUpEngine = Runnable { if (engine == Engine.STARTING) broken("the engine does not answer") }

  init {
    main.post(::connect)
  }

  /** There may be something to say. Called on the main thread, as often as wanted. */
  fun wake() {
    if (closed) return
    if (current?.cheer != null && script.givesWay()) dropSound("somebody at 50 m", script::cut)
    if (current != null) return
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
    // Before anything is heard: one that cannot be played is not announced either.
    if (speech.cheer != null) open(speech.cheer) else say(speech)
  }

  private fun say(speech: Speech) {
    if (!focus || focusTaken) focus = audio.requestAudioFocus(focusRequest) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    focusTaken = false
    main.postDelayed(giveUp, SILENT_ENGINE_MS)
    if (tts?.speak(speech.text, TextToSpeech.QUEUE_FLUSH, null, turn.toString()) != TextToSpeech.SUCCESS) {
      fail("the engine is gone", reconnect = true)
    }
  }

  /** The headphones have gone: a cheer does not go on through the phone's own speaker. A message is over too soon to matter. */
  fun unplugged() {
    if (current?.cheer != null) stopSound("no headphones")
  }

  /** «Silenciar» with a cheer in the middle: it has been heard. One that was only being announced waits. */
  fun hush() {
    if (current?.cheer == null) return
    if (playingSince != null) played() else stopSound("muted")
  }

  /** As with a call, a recording does not go on over another app that wants to be heard alone. A message is over too soon to matter. */
  private fun onFocus(change: Int) {
    focusTaken = change == AudioManager.AUDIOFOCUS_LOSS || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT
    if (focusTaken && playingSince != null) stopSound("interrupted")
  }

  fun close() {
    closed = true
    finish()
    main.removeCallbacks(retry)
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
      if (speech.cheer == null) script.began()
      report("say", speech, arrayOf("music" to music, "focus" to focus, "vol" to phone.volume, "out" to phone.output().kind))
    }

    override fun onDone(id: String) = on(id) { speech ->
      if (speech.cheer != null) {
        report("said", speech, emptyArray())
        return@on play()
      }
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

  // --- the recording of a cheer ---

  /**
   * Gets it ready, and then its sender is announced. It is a matter of milliseconds, but the file is somebody else's: it is read on
   * another thread, and not waited for for ever.
   */
  private fun open(cheer: Cheer) {
    val player = MediaPlayer()
    this.player = player
    opening = true
    main.postDelayed(giveUpOpening, LONGEST_OPENING_MS)
    try {
      player.setOnPreparedListener { if (it === this.player) opened() }
      player.setOnCompletionListener { if (it === this.player) played() }
      player.setOnErrorListener { one, what, extra ->
        if (one === this.player) failSound("player error $what $extra")
        true
      }
      player.setAudioAttributes(attributes)
      player.setWakeMode(context, PowerManager.PARTIAL_WAKE_LOCK)
      player.setDataSource(sounds.file(cheer.id).path)
      player.prepareAsync()
    } catch (error: IOException) {
      failSound("open: ${error.javaClass.simpleName}")
    } catch (error: RuntimeException) {
      failSound("open: ${error.javaClass.simpleName}")
    }
  }

  private fun opened() {
    val speech = current ?: return
    opening = false
    main.removeCallbacks(giveUpOpening)
    if (phone.isInCall) return stopSound("interrupted")
    say(speech)
  }

  private fun play() {
    main.removeCallbacks(giveUp)
    // Not lost: it is announced again after the call.
    if (phone.isInCall) return stopSound("interrupted")
    // Nor now, but it is a try: an app that took the audio each time would have it announced without end.
    if (focusTaken) return failSound("focus taken")
    // Written down before the first sound: if the app dies in the middle, it does not sound twice.
    script.began()
    playingSince = SystemClock.elapsedRealtime()
    try {
      player?.start()
    } catch (_: IllegalStateException) {
      return failSound("the player is gone")
    }
    main.postDelayed(watch, WATCH_MS)
    report("play", current, arrayOf("music" to music, "focus" to focus, "vol" to phone.volume, "out" to phone.output().kind))
  }

  /** What a message is too short for: a call that comes in, and a recording that does not end. */
  private val watch = object : Runnable {
    override fun run() {
      val since = playingSince ?: return
      when {
        phone.isInCall -> stopSound("interrupted")
        SystemClock.elapsedRealtime() - since < LONGEST_SOUND_MS -> main.postDelayed(this, WATCH_MS)
        hasMoved() -> played()
        else -> failSound("it does not sound")
      }
    }
  }

  private fun hasMoved(): Boolean = try {
    (player?.currentPosition ?: 0) > 0
  } catch (_: IllegalStateException) {
    false
  }

  private fun played() {
    val speech = current ?: return
    script.ended()
    report("played", speech, arrayOf("ms" to playingSince?.let { SystemClock.elapsedRealtime() - it }))
    finish()
    wake()
  }

  private fun failSound(why: String) = giveUpSound(why, script::failed)

  /** There is nothing wrong with the recording. */
  private fun stopSound(why: String) = giveUpSound(why, script::stopped)

  private fun giveUpSound(why: String, tell: () -> Unit) {
    if (current == null) return
    dropSound(why, tell)
    releaseFocus()
    later(AGAIN_MS)
  }

  /** Not `sayfail`: there is nothing wrong with the voice. */
  private fun dropSound(why: String, tell: () -> Unit) {
    val speech = current ?: return
    tell()
    report("playfail", speech, arrayOf("why" to why, "started" to (playingSince != null)))
    tts?.stop()
    finish()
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
    main.removeCallbacks(watch)
    main.removeCallbacks(giveUpOpening)
    // Whatever holds the opening would hold this thread too.
    player?.let { if (opening) thread { it.release() } else it.release() }
    player = null
    opening = false
    playingSince = null
    current = null
  }

  private fun releaseFocus() {
    if (focus) audio.abandonAudioFocusRequest(focusRequest)
    focus = false
  }

  companion object {
    private const val SILENT_ENGINE_MS = 30_000L
    private const val RETRY_MS = 5_000L
    private const val AGAIN_MS = 1_000L
    private const val CALL_MS = 3_000L

    /** The server takes none longer than 15.5 s. */
    const val LONGEST_SOUND_MS = 16_000L
    private const val WATCH_MS = 500L
    private const val LONGEST_OPENING_MS = 5_000L
  }
}
