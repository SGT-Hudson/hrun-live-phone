package app.hudsn.live.race

import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Runs the cases shared with the Swift twin. Gradle runs it from `modules/race/android`. */
class RaceRulesTest {
  private val cases = JSONObject(File("../race-rules.cases.json").readText())

  private fun each(list: String, check: (String, JSONObject) -> Unit) {
    val all = cases.getJSONArray(list).objects()
    assertTrue("no cases in $list", all.isNotEmpty())
    for (case in all) check(case.getString("name"), case)
  }

  @Test
  fun `each message is taken once, in order, and only if it was made during the test`() = each("messages") { name, case ->
    val rules = RaceRules(if (case.has("resume")) case.getLong("resume") else null)
    for (step in case.getJSONArray("steps").objects()) {
      val taken = rules.take(step.getLong("last"), step.getJSONArray("ids").longs().map(::message))
      assertEquals(name, step.getJSONArray("take").longs(), taken.map { it.id })
      assertEquals(name, step.getLong("since"), rules.since)
    }
  }

  @Test
  fun `a message expires by the server's clock`() = each("expired") { name, case ->
    val message = message(1).copy(expires = case.getLong("expires"))
    assertEquals(name, case.getBoolean("expired"), RaceRules().isExpired(message, case.getLong("server")))
  }

  @Test
  fun `the server's clock comes from its answers and not from the phone's hour`() = each("clock") { name, case ->
    val rules = RaceRules()
    assertEquals(name, null, rules.serverTime(0))
    for (answer in case.getJSONArray("answers").objects()) {
      rules.setClock(answer.getLong("sent"), answer.getLong("received"), answer.getLong("now"))
    }
    assertEquals(name, case.getLong("server"), rules.serverTime(case.getLong("at")))
  }

  private fun message(id: Long) = Message(id, made = 0, expires = 0, text = "")

  private fun JSONArray.objects() = List(length()) { getJSONObject(it) }

  private fun JSONArray.longs() = List(length()) { getLong(it) }
}
