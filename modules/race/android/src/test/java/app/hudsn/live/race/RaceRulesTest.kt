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

  /** A step does what it names, in this order, and then what it expects is looked at. */
  @Test
  fun `what is said, when, and what the server is told`() = each("races") { name, case ->
    var rules = RaceRules(0)
    for (step in case.getJSONArray("steps").objects()) {
      val at = step.getLong("at")
      val where = "$name, at $at"
      if (step.has("relaunch")) rules = RaceRules(at, JSONObject(rules.saved().toString()))
      if (step.has("waited")) rules.waited(step.getLong("waited"))
      if (step.has("begin")) rules = RaceRules(at, RaceRules.begin(rules.saved(), at))
      step.optJSONObject("answer")?.let { rules.answered(at, at, Answer.of(it)) }
      if (step.has("mute")) rules.mute(at, step.getLong("mute") * 60_000)
      if (step.has("unmute")) rules.unmute()
      if (step.has("repeat")) assertEquals("$where, repeat", step.getBoolean("repeat"), rules.repeatLast())
      if (step.has("finish")) rules.finish()
      if (step.has("settled")) rules.settled(step.getInt("settled"))
      if (step.has("began")) rules.began(at)
      if (step.has("ended")) rules.ended(at)
      if (step.has("failed")) rules.failed()
      if (step.has("says")) {
        val expected = if (step.isNull("says")) null else step.getString("says")
        assertEquals("$where, says", expected, rules.next(at, step.optBoolean("speaker"))?.text)
      }
      if (step.has("since")) assertEquals("$where, since", step.getLong("since"), rules.since)
      if (step.has("mutedMs")) assertEquals("$where, mutedMs", step.getLong("mutedMs"), rules.mutedFor(at))
      if (step.has("reports")) {
        val told = JSONArray(rules.batch().map { it.json() })
        assertEquals("$where, reports", step.getJSONArray("reports").toString(), told.toString())
      }
    }
  }

  @Test
  fun `the server's clock comes from its answers and not from the phone's hour`() = each("clock") { name, case ->
    val rules = RaceRules(0)
    assertEquals(name, null, rules.serverTime(0))
    for (answer in case.getJSONArray("answers").objects()) {
      rules.setClock(answer.getLong("sent"), answer.getLong("received"), answer.getLong("now"))
    }
    assertEquals(name, case.getLong("server"), rules.serverTime(case.getLong("at")))
  }

  @Test
  fun `whether the voice is heard at all`() = each("voice") { name, case ->
    val voice = VoiceHealth()
    for (event in case.getJSONArray("told").objects()) {
      voice.told(event.getString("e"), event.opt("ok") as? Boolean, event.opt("why") as? String)
    }
    assertEquals(name, case.getBoolean("broken"), voice.isBroken)
  }

  @Test
  fun `a call carries at most a hundred reports`() {
    val rules = RaceRules(0)
    rules.answered(0, 0, Answer(0, 0, null, null, null, null, emptyList()))
    rules.mute(0, 300_000)
    rules.answered(0, 0, Answer(0, 250, null, null, null, null, List(250) { Message(it + 1L, 0, null, "", 0, 1, 0) }))
    assertEquals(100, rules.batch().size)
    rules.settled(100)
    assertEquals(101L, rules.batch().first().id)
  }

  private fun JSONArray.objects() = List(length()) { getJSONObject(it) }
}
