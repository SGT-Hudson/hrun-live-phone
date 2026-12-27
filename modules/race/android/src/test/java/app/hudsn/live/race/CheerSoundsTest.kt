package app.hudsn.live.race

import java.io.File
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** The same as `ios-tests/speaker/main.swift` looks at in Swift. */
class CheerSoundsTest {
  @get:Rule val temporary = TemporaryFolder()
  private val folder get() = File(temporary.root, "cheers")
  private val sound = ByteArray(10) { it.toByte() }

  private fun CheerSounds.add(id: Long, from: Int, to: Int, of: String?) = add(id, from.toLong(), sound.copyOfRange(from, to), of)

  @Test
  fun `a sound in pieces is there when the last one is, also if the app dies in the middle`() {
    assertEquals(null, CheerSounds(folder).add(7, 0, 4, "10-ab"))
    assertEquals(listOf(false, 4L), CheerSounds(folder).run { listOf(has(7), size(7)) })
    assertEquals(null, CheerSounds(folder).add(7, 4, 8, "10-ab"))
    assertEquals(null, CheerSounds(folder).add(7, 8, 10, "10-ab"))
    val sounds = CheerSounds(folder)
    assertEquals(listOf(true, 10L), listOf(sounds.has(7), sounds.size(7)))
    assertArrayEquals(sound, sounds.file(7).readBytes())
    assertEquals(listOf("7"), folder.list()?.toList())
  }

  @Test
  fun `a piece of other bytes is not joined to what there is`() {
    val sounds = CheerSounds(folder)
    sounds.add(7, 0, 4, "10-ab")
    assertEquals("other bytes", sounds.add(7, 4, 8, "10-cd"))
    assertEquals(listOf(false, 0L), listOf(sounds.has(7), sounds.size(7)))
    sounds.add(7, 0, 4, "10-cd")
    // Erased while it was on its way.
    sounds.clear()
    assertEquals("other bytes", sounds.add(7, 4, 8, "10-cd"))
    assertEquals(0L, sounds.size(7))
  }

  @Test
  fun `what is not a piece leaves nothing`() {
    val sounds = CheerSounds(folder)
    assertEquals("not a piece", sounds.add(7, 0, 10, "8-ab"))
    sounds.add(7, 0, 4, "10-ab")
    assertEquals("not a piece", sounds.add(7, 4, 4, "10-ab"))
    assertEquals(0L, sounds.size(7))
  }

  @Test
  fun `a server from before the pieces sends it whole`() {
    val sounds = CheerSounds(folder)
    sounds.add(7, 0, 4, "10-ab")
    assertEquals(null, sounds.add(7, 0, 10, null))
    assertArrayEquals(sound, sounds.file(7).readBytes())
    assertEquals(listOf("7"), folder.list()?.toList())
  }

  @Test
  fun `only what is of use stays, whole or not`() {
    val sounds = CheerSounds(folder)
    for (id in 7L..9L) sounds.add(id, 0, 4, "10-ab")
    sounds.add(9, 4, 10, "10-ab")
    sounds.keepOnly(setOf(8, 9))
    assertEquals(listOf(0L, 4L, 10L), (7L..9L).map(sounds::size))
    sounds.clear()
    assertEquals(0, folder.list()?.size)
  }

  @Test
  fun `a phone with no room says so`() {
    folder.writeText("not a folder")
    assertEquals("no room", CheerSounds(folder).add(7, 0, 4, "10-ab"))
  }
}
