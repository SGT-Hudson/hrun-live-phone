package app.hudsn.live.race

import android.annotation.SuppressLint
import android.app.NotificationManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import expo.modules.kotlin.exception.Exceptions
import expo.modules.kotlin.functions.Queues
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition

/** What the screens can ask of the native half. The same functions exist in Swift. Its work is done on the main thread. */
class RaceModule : Module() {
  private val context: Context
    get() = appContext.reactContext?.applicationContext ?: throw Exceptions.ReactContextLost()

  private val main = Handler(Looper.getMainLooper())
  private val linked by lazy { Linked(context) }
  private var trial: Speaker? = null

  /** What [trial] says. One that was stopped has nothing more to tell. */
  private var script: OneSentence? = null

  override fun definition() = ModuleDefinition {
    Name("Race")

    // --- the link ---

    AsyncFunction("link") { address: String, key: String, session: String, code: String ->
      if (!isRacing()) {
        endTrial()
        linked.rest()
        RaceStore(context).link(address, key, session, code)
        // The one it had, if any.
        linked.leave()
        RaceStatus.answers = null
        RaceStatus.answeredAt = null
        RaceStatus.trial = null
      }
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("unlink") {
      if (!isRacing()) {
        endTrial()
        linked.unlink()
      }
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("ask") { linked.ask() }.runOnQueue(Queues.MAIN)

    // --- the race ---

    AsyncFunction("start") {
      val store = RaceStore(context)
      if (!isRacing() && store.session != null) {
        endTrial()
        linked.rest()
        store.begin()
        RaceService.start(context, resumed = false)
      }
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("stop") {
      val service = RaceStatus.service
      val store = RaceStore(context)
      if (service != null) {
        service.finish()
      } else if (store.running) {
        val rules = RaceRules(SystemClock.elapsedRealtime(), store.rules)
        rules.finish(SystemClock.elapsedRealtime())
        store.rules = rules.saved()
        store.end()
        note("stop", "why" to "asked, but it was already dead")
      }
      // At once: the copilot sees that he has stopped, and not that nothing is heard from the phone.
      linked.ask()
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("repeatLast") { RaceStatus.service?.repeatLast() }.runOnQueue(Queues.MAIN)

    // Zero minutes brings the voice back.
    AsyncFunction("mute") { minutes: Int -> RaceStatus.service?.mute(minutes) }.runOnQueue(Queues.MAIN)

    AsyncFunction("testVoice") {
      if (!isRacing()) {
        endTrial()
        RaceStatus.trial = "speaking"
        say(TRIAL_TEXT, null, OneSentence.LONGEST_MS) { how -> RaceStatus.trial = how }
      }
    }.runOnQueue(Queues.MAIN)

    // ▶ of a test cheer, and ■ while it sounds. He asks for it, so it also comes out of the phone's own speaker.
    AsyncFunction("playTest") { id: Double -> playTest(id.toLong()) }.runOnQueue(Queues.MAIN)

    // --- what is seen ---

    Function("status") {
      val store = RaceStore(context)
      val service = RaceStatus.service
      val last = service?.last
      val phone = Phone(context)
      mapOf(
        "session" to store.session,
        "code" to store.code,
        "ended" to store.ended,
        "running" to store.running,
        "silentMs" to service?.silentMs,
        "answeredAgoMs" to RaceStatus.answeredAt?.let { SystemClock.elapsedRealtime() - it },
        "answers" to RaceStatus.answers,
        "last" to last?.let { mapOf("text" to it.text, "at" to it.at) },
        "mutedMs" to (service?.mutedMs ?: 0),
        "output" to phone.output().kind,
        "voiceFails" to (service?.voiceFails == true),
        "battery" to phone.battery().percent,
        "hasLog" to (store.logFile?.exists() == true),
        "variant" to RaceService.VARIANT,
        "keepAwake" to store.keepAwake,
        "version" to phone.version,
      )
    }

    Function("checks") {
      val phone = Phone(context)
      val output = phone.output()
      mapOf(
        "output" to output.kind,
        "outputName" to output.name,
        "music" to phone.isMusicPlaying,
        "volume" to phone.volume,
        "saver" to phone.isSaving,
        "plugged" to phone.battery().isPlugged,
        "trial" to RaceStatus.trial,
        "cheers" to cheers(),
        "location" to null,
        "notices" to context.getSystemService(NotificationManager::class.java).areNotificationsEnabled(),
        "exempt" to phone.isExempt,
      )
    }

    AsyncFunction("readLog") {
      RaceStore(context).logFile?.takeIf { it.exists() }?.readText() ?: ""
    }

    // --- the settings ---

    // The way of speaking is only for the iPhone: Android has one.
    AsyncFunction("setVariant") { _: String -> }

    AsyncFunction("setKeepAwake") { on: Boolean ->
      RaceStore(context).keepAwake = on
      RaceStatus.service?.stayAwake(on)
    }.runOnQueue(Queues.MAIN)

    // Only for the iPhone, where it is what keeps the app awake.
    AsyncFunction("askForLocation") { }

    AsyncFunction("askForExemption") { askForExemption() }.runOnQueue(Queues.MAIN)

    // --- the app itself ---

    // The first time the activity may already be in front when this is made.
    OnCreate {
      main.post {
        goOn()
        linked.leave()
      }
    }

    OnActivityEntersForeground {
      main.post {
        RaceStatus.service?.onApp(front = true)
        goOn()
      }
    }

    OnActivityEntersBackground {
      main.post { RaceStatus.service?.onApp(front = false) }
    }
  }

  /** The phone closed the app in the middle of the race and did not bring it back: it goes on from here. */
  private fun goOn() {
    if (isRacing() || !RaceStore(context).running) return
    note("found dead", *RaceService.lastExit(context))
    RaceService.start(context, resumed = true)
  }

  private fun isRacing() = RaceStatus.service != null || RaceStatus.starting

  private fun say(text: String, cheer: Cheer?, longestMs: Long, then: (String) -> Unit) {
    var mine: OneSentence? = null
    val one = OneSentence(text, cheer) { how ->
      if (script === mine) {
        then(how)
        // Posted: the voice is still telling it.
        main.post { if (script === mine) endTrial() }
      }
    }
    mine = one
    script = one
    trial = Speaker(context, one) { event, _, fields ->
      // An engine that does not start, or that has no Spanish: it is not going to get better by waiting.
      if (event == "voice" && fields.toMap()["ok"] == false) one.failed()
    }
    main.postDelayed(one::failed, longestMs)
  }

  private fun playTest(id: Long) {
    if (isRacing()) return
    val isStop = RaceStatus.playing == id
    endTrial()
    val cheer = RaceStatus.tests.firstOrNull { it.id == id }
    if (isStop || cheer == null || !CheerSounds(context).has(id)) return
    RaceStatus.playing = id
    RaceStatus.unheard = null
    say(cheer.say, cheer, OneSentence.LONGEST_MS + Speaker.LONGEST_SOUND_MS) { how -> if (how == "failed") RaceStatus.unheard = id }
  }

  /** The test cheers of «Antes de salir», as they are now. */
  private fun cheers(): List<Map<String, Any>> {
    val sounds = CheerSounds(context)
    return RaceStatus.tests.map { cheer ->
      mapOf(
        "id" to cheer.id,
        "who" to cheer.who,
        "ms" to cheer.ms,
        "made" to cheer.made,
        "heard" to cheer.heard,
        "is" to when {
          RaceStatus.playing == cheer.id -> "playing"
          !sounds.has(cheer.id) -> "coming"
          RaceStatus.unheard == cheer.id -> "failed"
          else -> "ready"
        },
      )
    }
  }

  private fun endTrial() {
    trial?.close()
    trial = null
    // One that he stops in the middle has been heard too.
    val id = RaceStatus.playing
    val wasHeard = script?.begun == true && RaceStatus.unheard != id
    script = null
    RaceStatus.playing = null
    if (id != null && wasHeard) linked.tested(id)
    if (RaceStatus.trial == "speaking") RaceStatus.trial = null
  }

  /** The question itself where the phone has it, and otherwise the list of apps in its settings. */
  @SuppressLint("BatteryLife")
  private fun askForExemption() {
    val question = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:${context.packageName}"))
    for (intent in listOf(question, Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))) {
      try {
        return context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
      } catch (_: ActivityNotFoundException) {
        continue
      }
    }
  }

  /** Adds a line to the log of a race whose service is no longer there. */
  private fun note(event: String, vararg fields: Pair<String, Any?>) {
    val file = RaceStore(context).logFile ?: return
    RaceLog(file).apply {
      write(event, *fields)
      close()
    }
  }

  private companion object {
    const val TRIAL_TEXT = "Kilómetro 1. Vas según el plan."
  }
}
