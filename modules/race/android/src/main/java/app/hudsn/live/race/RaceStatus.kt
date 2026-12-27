package app.hudsn.live.race

/** What the screen shows and is not in the store. Written on the main thread, read by the module from JavaScript's. */
object RaceStatus {
  @Volatile var service: RaceService? = null

  /** Between the button and the service there is a moment in which a new race looks like a dead one. */
  @Volatile var starting = false

  /** Time since boot of the last 200, of the race or of a linked phone that waits. */
  @Volatile var answeredAt: Long? = null

  /** Whether the last call was answered; null before the first. */
  @Volatile var answers: Boolean? = null

  /** «Probar la voz»: `speaking`, `said` or `failed`; null before the first try. */
  @Volatile var trial: String? = null

  /** The test cheers that wait in «Antes de salir», as the server gives them. */
  @Volatile var tests: List<Cheer> = emptyList()

  /** The one that sounds now, and the last one that could not. */
  @Volatile var playing: Long? = null
  @Volatile var unheard: Long? = null
}
