package app.hudsn.live.race

import android.content.Context
import java.io.File

/** What has to outlive the process: if the phone kills the app, the next one goes on from here. */
class RaceStore(private val context: Context) {
  private val prefs = context.getSharedPreferences("race", Context.MODE_PRIVATE)

  val running: Boolean get() = prefs.getBoolean("running", false)
  val address: String get() = prefs.getString("address", "") ?: ""
  val keepAwake: Boolean get() = prefs.getBoolean("keepAwake", false)
  val logFile: File? get() = prefs.getString("log", null)?.let { File(context.filesDir, it) }

  /** Saved before a message is spoken: after a crash it may be lost, but it is never said twice. */
  var since: Long?
    get() = prefs.getLong("since", -1).takeIf { it >= 0 }
    set(value) {
      prefs.edit().putLong("since", value ?: -1).commit()
    }

  /** A new test with its own log. The logs of earlier tests stay on the phone. */
  fun begin(address: String, keepAwake: Boolean) {
    prefs.edit()
      .putBoolean("running", true)
      .putString("address", address)
      .putBoolean("keepAwake", keepAwake)
      .putString("log", "race-${System.currentTimeMillis()}.jsonl")
      .remove("since")
      .commit()
  }

  fun end() {
    prefs.edit().putBoolean("running", false).commit()
  }
}
