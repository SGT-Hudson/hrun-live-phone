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
    var told = rules.batch()
    for (step in case.getJSONArray("steps").objects()) {
      val at = step.getLong("at")
      val where = "$name, at $at"
      if (step.has("relaunch")) rules = RaceRules(at, JSONObject(rules.saved().toString()))
      if (step.has("waited")) rules.waited(step.getLong("waited"))
      if (step.has("unlinked")) rules = RaceRules(at, RaceRules.unlinked(rules.saved()))
      if (step.has("begin")) rules = RaceRules(at, RaceRules.begin(rules.saved(), at))
      if (step.has("tested")) rules.tested(step.getLong("tested"))
      step.optJSONObject("answer")?.let(Answer::of)?.let {
        rules.answered(at, at, it)
        if (step.has("held")) rules.settled(told, it)
      }
      if (step.has("refused")) rules.settled(told)
      if (step.has("sent")) told = rules.batch()
      step.optJSONArray("got")?.let { ids -> ids.longs().forEach(rules::fetched) }
      step.optJSONArray("gone")?.let { ids -> ids.longs().forEach(rules::gone) }
      step.optJSONArray("unusable")?.let { ids -> ids.longs().forEach(rules::unusable) }
      if (step.has("mute")) rules.mute(at, step.getLong("mute") * 60_000)
      if (step.has("unmute")) rules.unmute()
      if (step.has("repeat")) assertEquals("$where, repeat", step.getBoolean("repeat"), rules.repeatLast())
      if (step.has("finish")) rules.finish(at)
      if (step.has("settled")) rules.settled(Told(rules.batch().reports.take(step.getInt("settled")), emptyList()))
      if (step.has("began")) rules.began(at)
      if (step.has("ended")) rules.ended(at)
      if (step.has("failed")) rules.failed(at)
      if (step.has("stopped")) rules.stopped(at)
      if (step.has("cut")) {
        val cut = rules.givesWay(at)
        assertEquals("$where, cut", step.getBoolean("cut"), cut)
        if (cut) rules.cut(at)
      }
      if (step.has("says")) {
        val expected = if (step.isNull("says")) null else step.getString("says")
        assertEquals("$where, says", expected, rules.next(at, step.optBoolean("speaker"))?.text)
      }
      if (step.has("since")) assertEquals("$where, since", step.getLong("since"), rules.since)
      if (step.has("mutedMs")) assertEquals("$where, mutedMs", step.getLong("mutedMs"), rules.mutedFor(at))
      if (step.has("reports")) {
        val reports = JSONArray(rules.batch().reports.map { it.json() })
        assertEquals("$where, reports", step.getJSONArray("reports").toString(), reports.toString())
      }
      if (step.has("cheers")) {
        val cheers = JSONArray(rules.batch().cheers.map { it.json() })
        assertEquals("$where, cheers", step.getJSONArray("cheers").toString(), cheers.toString())
      }
      if (step.has("fetch")) assertEquals("$where, fetch", step.getJSONArray("fetch").longs(), rules.toFetch().map { it.id })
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
    repeat(120) { rules.tested(it + 1L) }
    assertEquals(listOf(100, 100), rules.batch().run { listOf(reports.size, cheers.size) })
    rules.settled(rules.batch())
    assertEquals(listOf(101L, 101L), rules.batch().run { listOf(reports.first().id, cheers.first().id) })
  }

  @Test
  fun `the sounds that are of some use on the phone`() {
    fun list(vararg ids: Long) = Answer(0, 0, null, null, null, null, emptyList(), ids.map { Cheer(it, "Pau", "Ánimo de Pau.", 6000, 0, test = it == 9L, heard = false) })
    val rules = RaceRules(0)
    rules.answered(0, 0, list(7, 8, 9))
    assertEquals(setOf(7L, 8L), rules.kept())
    rules.fetched(7)
    assertEquals(7L, rules.next(0, false)?.cheer?.id)
    // Not taken away from under the one that sounds.
    rules.answered(0, 0, list(8))
    rules.began(0)
    assertEquals(setOf(7L, 8L), rules.kept())
    rules.ended(0)
    assertEquals(setOf(8L), rules.kept())
  }

  private fun JSONArray.longs() = List(length()) { getLong(it) }

  private fun JSONArray.objects() = List(length()) { getJSONObject(it) }
}
