package app.hudsn.live.race

import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** What came of a call: an answer with messages, any other status, or nothing. [Failed] carries the kind of error and no more: its text could carry the address. */
sealed interface Outcome {
  class Answered(val answer: Answer) : Outcome

  class Status(val code: Int) : Outcome

  class Failed(val why: String) : Outcome
}

/** The calls to the server, with this phone's key in `X-Live-Phone`. */
class Exchange(private val address: String, private val key: String) {
  /** The same key, and not just another phone of the same race. */
  fun isSame(other: Exchange?): Boolean = other != null && other.key == key

  /** Asks for the new messages and tells what was done with the earlier ones. [then] is called on another thread. */
  fun ask(body: JSONObject, then: (Outcome) -> Unit): Call = call("POST", "/api/phone/exchange", body, then)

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
    connection.readTimeout = TIMEOUT_MS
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
    if (code == 200 && body != null) {
      Outcome.Answered(Answer.of(JSONObject(connection.inputStream.bufferedReader().use { it.readText() })))
    } else {
      // Read to the end, a whole answer leaves the line open for the next call.
      (connection.errorStream ?: connection.inputStream)?.use { it.readBytes() }
      Outcome.Status(code)
    }
  } catch (_: JSONException) {
    Outcome.Failed("not an answer")
  } catch (error: IOException) {
    Outcome.Failed(error.javaClass.simpleName)
  } catch (error: RuntimeException) {
    Outcome.Failed(error.javaClass.simpleName)
  }

  class Call {
    @Volatile internal var connection: HttpURLConnection? = null

    /** On another thread: closing a line is a use of the network, which Android does not allow on the main one. */
    fun cancel() = threads.execute { connection?.disconnect() }
  }

  companion object {
    private const val TIMEOUT_MS = 5_000

    /** The timeouts are for each step: an answer that comes in drops could take for ever. */
    const val LONGEST_MS = 10_000L

    private val threads = Executors.newCachedThreadPool()

    /** What a call carries. [since] is null for a phone that is linked but not running: it wants no messages. */
    fun body(since: Long?, reports: List<Report>, status: JSONObject): JSONObject = JSONObject()
      .put("v", 1)
      .put("since", since ?: JSONObject.NULL)
      .put("r", JSONArray(reports.map { it.json() }))
      .put("st", status)
  }
}
