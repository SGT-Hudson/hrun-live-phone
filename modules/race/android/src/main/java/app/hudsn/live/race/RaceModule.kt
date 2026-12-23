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

  override fun definition() = ModuleDefinition {
    Name("Race")

    // --- the link ---

    AsyncFunction("link") { address: String, key: String, session: String, code: String ->
      if (!isRacing()) {
        RaceStore(context).link(address, key, session, code)
        RaceStatus.answers = null
        RaceStatus.answeredAt = null
        RaceStatus.trial = null
      }
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("unlink") {
      if (!isRacing()) linked.unlink()
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("ask") { linked.ask() }.runOnQueue(Queues.MAIN)

    // --- the race ---

    AsyncFunction("start") {
      val store = RaceStore(context)
      if (!isRacing() && store.session != null) {
        endTrial()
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
        rules.finish()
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
        val script = Trial()
        trial = Speaker(context, script) { event, _, fields ->
          // An engine that does not start, or that has no Spanish: it is not going to get better by waiting.
          if (event == "voice" && fields.toMap()["ok"] == false) script.failed()
        }
        // In the middle of a call the voice would wait for its end.
        main.postDelayed(script::failed, TRIAL_MS)
      }
    }.runOnQueue(Queues.MAIN)

    // --- what is seen ---

    Function("status") {
      val store = RaceStore(context)
      val service = RaceStatus.service
      val last = service?.last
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
        "battery" to Phone(context).battery().percent,
        "hasLog" to (store.logFile?.exists() == true),
        "variant" to RaceService.VARIANT,
        "keepAwake" to store.keepAwake,
        "version" to Phone(context).version,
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

  /** «Probar la voz»: one sentence, over the music, and the engine is let go. */
  private inner class Trial : Script {
    private var given = false
    private var over = false

    override fun ready() = !given

    override fun next(): Speech {
      given = true
      return Speech(Speech.What.MESSAGE, TRIAL_TEXT, null)
    }

    override fun began() = Unit

    override fun ended() = over("said")

    override fun failed() = over("failed")

    private fun over(how: String) {
      if (over) return
      over = true
      RaceStatus.trial = how
      // Posted: the voice is still telling it.
      main.post(::endTrial)
    }
  }

  private fun endTrial() {
    trial?.close()
    trial = null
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
    const val TRIAL_MS = 20_000L
    const val TRIAL_TEXT = "Kilómetro 1. Vas según el plan."
  }
}
