package app.hudsn.live.race

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * What came of a call: an answer with messages, some of a sound, any other status, or nothing. [Failed] carries the kind of error and
 * no more: its text could carry the address.
 */
sealed interface Outcome {
  class Answered(val answer: Answer) : Outcome

  /** The next bytes of the sound that [of] names, or all of it when it is null: a server that knows nothing of pieces. */
  class Sound(val bytes: ByteArray, val of: String?) : Outcome

  /** A sound longer than any that the server lets through. It is not read to the end: it might not fit in the app. */
  data object TooBig : Outcome

  class Status(val code: Int) : Outcome

  class Failed(val why: String) : Outcome
}

/** The calls to the server, with this phone's key in `X-Live-Phone`. */
class Exchange(private val address: String, private val key: String) {
  /** The same key, and not just another phone of the same race. */
  fun isSame(other: Exchange?): Boolean = other != null && other.key == key

  /** Asks for the new messages and tells what was done with the earlier ones. [then] is called on another thread. */
  fun ask(body: JSONObject, then: (Outcome) -> Unit): Call = call("POST", "/api/phone/exchange", body, then)

  /** The next piece of the sound of a voice cheer, [from] the bytes of it that are here. */
  fun sound(id: Long, from: Long, then: (Outcome) -> Unit): Call = call("GET", "/api/phone/cheer/$id?from=$from", null, then)

  /** This phone is not linked any more. */
  fun leave(then: (Outcome) -> Unit): Call = call("DELETE", "/api/phone/pair", null, then)

  private fun call(method: String, path: String, body: JSONObject?, then: (Outcome) -> Unit): Call {
    val call = Call()
    // One thread for each: a name that takes half a minute to be found must not hold the next call.
    threads.execute { then(send(call, method, path, body)) }
    return call
  }

  private fun send(call: Call, method: String, path: String, body: JSONObject?): Outcome = try {
    val connection = URL(address + path).openConnection() as HttpURLConnection
    call.connection = connection
    connection.requestMethod = method
    connection.connectTimeout = TIMEOUT_MS
    // A sound is asked for on the side: nothing waits for it.
    connection.readTimeout = if (method == "GET") SLOW_MS else TIMEOUT_MS
    connection.useCaches = false
    // The key would go along to wherever it is sent.
    connection.instanceFollowRedirects = false
    connection.setRequestProperty("X-Live-Phone", key)
    if (body != null) {
      connection.doOutput = true
      connection.setRequestProperty("Content-Type", "application/json")
      connection.outputStream.use { it.write(body.toString().toByteArray()) }
    }
    val code = connection.responseCode
    when {
      code == 200 && method == "GET" -> soundOf(connection)
      code == 200 && body != null -> Outcome.Answered(Answer.of(JSONObject(connection.inputStream.bufferedReader().use { it.readText() })))
      else -> {
        // Read to the end, a whole answer leaves the line open for the next call.
        (connection.errorStream ?: connection.inputStream)?.use { it.readBytes() }
        Outcome.Status(code)
      }
    }
  } catch (_: JSONException) {
    Outcome.Failed("not an answer")
  } catch (error: IOException) {
    Outcome.Failed(error.javaClass.simpleName)
  } catch (error: RuntimeException) {
    Outcome.Failed(error.javaClass.simpleName)
  }

  private fun soundOf(connection: HttpURLConnection): Outcome {
    val of = connection.getHeaderField("X-Cheer-Of")?.takeIf(PIECE_OF::matches)
    val bytes = if (of != null && CheerSounds.sizeOf(of) > MOST_BYTES) null else connection.inputStream.use { read(it, keepsHalf = of != null) }
    if (bytes != null) return Outcome.Sound(bytes, of)
    connection.disconnect()
    return Outcome.TooBig
  }

  /** Null when there is more than there can be. With [keepsHalf], what came before the line was cut is not lost: the next piece goes on from there. */
  private fun read(from: InputStream, keepsHalf: Boolean): ByteArray? {
    val all = ByteArrayOutputStream()
    val some = ByteArray(8192)
    while (all.size() <= MOST_BYTES) {
      val read = try {
        from.read(some)
      } catch (error: IOException) {
        if (keepsHalf && all.size() > 0) -1 else throw error
      }
      if (read < 0) return all.toByteArray()
      all.write(some, 0, read)
    }
    return null
  }

  class Call {
    @Volatile internal var connection: HttpURLConnection? = null

    /** On another thread: closing a line is a use of the network, which Android does not allow on the main one. */
    fun cancel() = threads.execute { connection?.disconnect() }
  }

  companion object {
    private const val TIMEOUT_MS = 5_000
    private const val SLOW_MS = 20_000

    /** The server takes 256 KB, and an MP4 may grow a little on its way here. */
    private const val MOST_BYTES = 300_000

    /** `<bytes in all>-<their hash>` */
    private val PIECE_OF = Regex("[0-9]{1,18}-[0-9a-f]{1,64}")

    /** The timeouts are for each step: an answer that comes in drops could take for ever. */
    const val LONGEST_MS = 10_000L

    private val threads = Executors.newCachedThreadPool()

    /**
     * What a call carries. [since] is null for a phone that is linked but not running: it wants no messages. `c` goes
     * always, also empty: it says that this app plays the voice cheers, and without it nobody is offered to send one.
     */
    fun body(since: Long?, told: Told, status: JSONObject): JSONObject = JSONObject()
      .put("v", 1)
      .put("since", since ?: JSONObject.NULL)
      .put("r", JSONArray(told.reports.map { it.json() }))
      .put("c", JSONArray(told.cheers.map { it.json() }))
      .put("st", status)
  }
}
