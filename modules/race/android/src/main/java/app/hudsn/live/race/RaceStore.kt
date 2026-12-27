package app.hudsn.live.race

import android.content.Context
import android.content.SharedPreferences
import android.os.SystemClock
import androidx.core.content.edit
import java.io.File
import org.json.JSONException
import org.json.JSONObject

/** What has to outlive the process: if the phone kills the app, the next one goes on from here. */
class RaceStore(private val context: Context) {
  private val prefs = context.getSharedPreferences("race", Context.MODE_PRIVATE)

  /** The race this phone is linked to, as the server describes it; null when it is not linked. */
  val session: String? get() = prefs.getString("session", null).takeIf { prefs.contains("key") }

  /** The code it was linked with: the phone gives the same link again when the app is opened from its recent ones. */
  val code: String? get() = prefs.getString("code", null)

  /** Why it is not linked any more, when the server said so: `unlinked` or `over`. */
  val ended: String? get() = prefs.getString("ended", null)

  val running: Boolean get() = prefs.getBoolean("running", false)
  val logFile: File? get() = prefs.getString("log", null)?.let { File(context.filesDir, it) }

  /** Without it the pause between two calls stops with the processor: with no music and the screen off, that is for minutes. */
  var keepAwake: Boolean
    get() = prefs.getBoolean("keepAwake", true)
    set(value) = prefs.edit { putBoolean("keepAwake", value) }

  /** The queue, the reports the server does not have yet, and where the last call left off. */
  var rules: JSONObject?
    get() = try {
      prefs.getString("rules", null)?.let(::JSONObject)
    } catch (_: JSONException) {
      null
    }
    set(value) = save { putString("rules", value?.toString()) }

  /** The link it had, if any, waits to be taken out as with «Desenlazar». Throws, and changes nothing, when the key cannot be kept. */
  fun link(address: String, key: String, session: String, code: String) {
    val locked = Vault.lock(key)
    save {
      leave()
      putString("address", address)
      putString("key", locked)
      putString("session", session)
      putString("code", code)
    }
  }

  /** Who to call, or null when the phone is not linked or its key cannot be read, now or ever: see [isKeyLost]. */
  fun exchange(): Exchange? {
    val address = prefs.getString("address", null) ?: return null
    val key = prefs.getString("key", null)?.let(Vault::open) as? Vault.Opened.Text ?: return null
    return Exchange(address, key.text)
  }

  /** Whether the key is gone for good. A Keystore that fails once must not cost him the link in the middle of a race. */
  val isKeyLost: Boolean get() = prefs.getString("key", null)?.let(Vault::open).let { it == null || it == Vault.Opened.Lost }

  fun isLinked(exchange: Exchange): Boolean = exchange.isSame(exchange())

  /**
   * The links that he has undone and that the server still has: it may have been without coverage, and what
   * the server knows of the phone goes when it hears of it. Their keys are for nothing else.
   */
  fun leaving(): List<Exchange> = lockedLeaving.mapNotNull { one ->
    (Vault.open(one.substringAfter(' ')) as? Vault.Opened.Text)?.let { Exchange(one.substringBefore(' '), it.text) }
  }

  /** Also the ones whose key cannot be read now. */
  val isLeaving: Boolean get() = lockedLeaving.isNotEmpty()

  /** Each one is its address and its locked key. */
  private val lockedLeaving: Set<String> get() = prefs.getStringSet("leaving", null).orEmpty()

  /** «Desenlazar»: the key stops being this phone's and waits to be taken out, in one write. */
  fun unlink() = save { leave() }

  private fun SharedPreferences.Editor.leave() {
    prefs.getString("key", null)?.let { putStringSet("leaving", lockedLeaving + "${prefs.getString("address", null)} $it") }
    drop(null)
  }

  /** The server has taken [exchange] out. One whose key is lost goes too: nobody can use it. */
  fun left(exchange: Exchange?) {
    val still = lockedLeaving.filterTo(mutableSetOf()) { one ->
      when (val key = Vault.open(one.substringAfter(' '))) {
        is Vault.Opened.Text -> !Exchange(one.substringBefore(' '), key.text).isSame(exchange)
        Vault.Opened.Lost -> false
        Vault.Opened.NotNow -> true
      }
    }
    save { putStringSet("leaving", still) }
  }

  /** The start may move and the names may change after it was linked. */
  fun describe(session: String) {
    if (session != prefs.getString("session", null)) prefs.edit { putString("session", session) }
  }

  /** The key is erased. The logs stay: they say what happened. */
  fun forget(why: String) = save { drop(why) }

  private fun SharedPreferences.Editor.drop(why: String?) {
    CheerSounds(context).clear()
    remove("key")
    remove("session")
    putString("rules", RaceRules.unlinked(rules)?.toString())
    putBoolean("running", false)
    putString("ended", why)
  }

  /** A new race with its own log. What the server has not been told of an earlier one still goes. */
  fun begin() {
    val name = "race-${System.currentTimeMillis()}.jsonl"
    val start = RaceRules.begin(rules, SystemClock.elapsedRealtime())
    save {
      putBoolean("running", true)
      putString("log", name)
      putString("rules", start.toString())
    }
    context.filesDir.listFiles { file -> file.name.startsWith("race-") && file.name != name }
      ?.sortedByDescending { it.name }?.drop(LOGS - 1)?.forEach { it.delete() }
  }

  fun end() {
    save { putBoolean("running", false) }
    CheerSounds(context).clear()
  }

  /** On the disk before going on: what comes next may be the voice. */
  private fun save(change: SharedPreferences.Editor.() -> Unit) = prefs.edit(commit = true, action = change)

  private companion object {
    const val LOGS = 3
  }
}
