package app.hudsn.live.race

import android.content.Context
import android.content.Intent
import android.os.BatteryManager
import android.os.PowerManager
import android.os.SystemClock
import androidx.core.content.ContextCompat
import expo.modules.kotlin.exception.Exceptions
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition

/** What the screen can ask of the native half. The same functions exist in Swift. */
class RaceModule : Module() {
  private val context: Context
    get() = appContext.reactContext?.applicationContext ?: throw Exceptions.ReactContextLost()

  private var trial: Speaker? = null

  override fun definition() = ModuleDefinition {
    Name("Race")

    // The way of speaking is only for the iPhone: Android has one, and logs it as A.
    Function("start") { address: String, keepAwake: Boolean, _: String ->
      if (RaceStatus.service == null) {
        RaceStore(context).begin(address, keepAwake)
        RaceStatus.clear()
        RaceStatus.starting = true
        ContextCompat.startForegroundService(context, Intent(context, RaceService::class.java))
      }
    }

    Function("stop") {
      val service = RaceStatus.service
      val store = RaceStore(context)
      if (service != null) {
        service.finish()
      } else if (store.running) {
        store.end()
        note("stop", "why" to "asked, but it was already dead")
      }
    }

    Function("testVoice") { _: String ->
      trial?.close()
      trial = Speaker(context, isExpired = { false }, report = ::onTrial).also {
        it.say(Message(0, 0, 0, "Esto es una prueba de voz. La música tiene que bajar y volver a subir."))
      }
    }

    Function("status") {
      val store = RaceStore(context)
      mapOf(
        "running" to (RaceStatus.service != null),
        "cut" to (store.running && RaceStatus.service == null && !RaceStatus.starting),
        "hasLog" to (store.logFile?.exists() == true),
        "address" to store.address,
        "keepAwake" to store.keepAwake,
        "variant" to RaceService.VARIANT,
        "answer" to RaceStatus.answer,
        "answeredAgoMs" to RaceStatus.answeredAt?.let { SystemClock.elapsedRealtime() - it },
        "text" to RaceStatus.text,
        "textState" to RaceStatus.textState,
        "lateMs" to RaceStatus.lateMs,
        "voice" to RaceStatus.voice,
        "battery" to context.getSystemService(BatteryManager::class.java)
          .getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY),
        "exempt" to context.getSystemService(PowerManager::class.java)
          .isIgnoringBatteryOptimizations(context.packageName),
      )
    }

    AsyncFunction("readLog") {
      RaceStore(context).logFile?.takeIf { it.exists() }?.readText() ?: ""
    }

    OnActivityEntersForeground {
      val service = RaceStatus.service
      if (service != null) {
        service.onApp(front = true)
      } else if (RaceStore(context).running && !RaceStatus.starting) {
        note("found dead", *RaceService.lastExit(context))
      }
    }

    OnActivityEntersBackground {
      RaceStatus.service?.onApp(front = false)
    }
  }

  private fun onTrial(event: String, message: Message?, fields: Array<out Pair<String, Any?>>) {
    if (event == "voice") RaceStatus.voice = RaceService.voiceOf(fields.toMap())
    if (event == "sayfail") RaceStatus.voice = "${fields.toMap()["why"]}"
    if (event == "said") {
      trial?.close()
      trial = null
    }
  }

  /** Adds a line to the log of a test whose service is no longer there. */
  private fun note(event: String, vararg fields: Pair<String, Any?>) {
    val file = RaceStore(context).logFile ?: return
    RaceLog(file).apply {
      write(event, *fields)
      close()
    }
  }
}
