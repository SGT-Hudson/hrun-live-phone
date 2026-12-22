package app.hudsn.live.race

/** What the screen shows. Written by the service and the voice, read by the module once a second. */
object RaceStatus {
  @Volatile var service: RaceService? = null

  /** Between the button and the service there is a moment in which a new test looks like a dead one. */
  @Volatile var starting = false
  @Volatile var answeredAt: Long? = null
  @Volatile var answer: String? = null
  @Volatile var text: String? = null
  @Volatile var textState: String? = null
  @Volatile var lateMs: Long? = null
  @Volatile var voice: String? = null

  fun clear() {
    answeredAt = null
    answer = null
    text = null
    textState = null
    lateMs = null
  }
}
