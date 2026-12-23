package app.hudsn.live.race

import android.content.Context
import android.content.SharedPreferences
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

  var keepAwake: Boolean
    get() = prefs.getBoolean("keepAwake", false)
    set(value) = prefs.edit { putBoolean("keepAwake", value) }

  /** The queue, the reports the server does not have yet, and where the last call left off. */
  var rules: JSONObject?
    get() = try {
      prefs.getString("rules", null)?.let(::JSONObject)
    } catch (_: JSONException) {
      null
    }
    set(value) = save { putString("rules", value?.toString()) }

  fun link(address: String, key: String, session: String, code: String) = save {
    putString("address", address)
    putString("key", Vault.lock(key))
    putString("session", session)
    putString("code", code)
    remove("ended")
    remove("rules")
    putBoolean("running", false)
  }

  /** Who to call, or null when the phone is not linked or its key cannot be read. */
  fun exchange(): Exchange? {
    val address = prefs.getString("address", null) ?: return null
    val key = prefs.getString("key", null)?.let(Vault::open) ?: return null
    return Exchange(address, key)
  }

  fun isLinked(exchange: Exchange): Boolean = exchange.isSame(exchange())

  /**
   * The links that he has undone and that the server still has: it may have been without coverage, and what
   * the server knows of the phone goes when it hears of it. Their keys are for nothing else.
   */
  fun leaving(): List<Exchange> = prefs.getStringSet("leaving", null).orEmpty().mapNotNull { one ->
    val (address, key) = one.split(' ', limit = 2).takeIf { it.size == 2 } ?: return@mapNotNull null
    Vault.open(key)?.let { Exchange(address, it) }
  }

  /** «Desenlazar»: the key stops being this phone's and waits to be taken out, in one write. */
  fun leave() {
    val address = prefs.getString("address", null)
    val key = prefs.getString("key", null)
    val all = prefs.getStringSet("leaving", null).orEmpty() + listOfNotNull(key?.let { "$address $it" })
    save {
      putStringSet("leaving", all)
      drop(null)
    }
  }

  /** The server has taken it out. One whose key cannot be read any more goes too: nobody can use it. */
  fun left(exchange: Exchange) = save {
    putStringSet("leaving", prefs.getStringSet("leaving", null).orEmpty().filterTo(mutableSetOf()) { one ->
      val key = Vault.open(one.substringAfter(' '))
      key != null && !exchange.isSame(Exchange(one.substringBefore(' '), key))
    })
  }

  /** The start may move and the names may change after it was linked. */
  fun describe(session: String) {
    if (session != prefs.getString("session", null)) prefs.edit { putString("session", session) }
  }

  /** The key is erased. The logs stay: they say what happened. */
  fun forget(why: String) = save { drop(why) }

  private fun SharedPreferences.Editor.drop(why: String?) {
    remove("key")
    remove("session")
    remove("rules")
    putBoolean("running", false)
    putString("ended", why)
  }

  /** A new race with its own log. What the server has not been told of an earlier one still goes. */
  fun begin() {
    val name = "race-${System.currentTimeMillis()}.jsonl"
    val untold = JSONObject().put("reports", rules?.optJSONArray("reports"))
    save {
      putBoolean("running", true)
      putString("log", name)
      putString("rules", untold.toString())
    }
    context.filesDir.listFiles { file -> file.name.startsWith("race-") && file.name != name }
      ?.sortedByDescending { it.name }?.drop(LOGS - 1)?.forEach { it.delete() }
  }

  fun end() = save { putBoolean("running", false) }

  /** On the disk before going on: what comes next may be the voice. */
  private fun save(change: SharedPreferences.Editor.() -> Unit) = prefs.edit(commit = true, action = change)

  private companion object {
    const val LOGS = 3
  }
}
