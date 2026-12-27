package app.hudsn.live.race

import android.content.Context
import java.io.File
import java.io.FileOutputStream
import java.io.IOException

/**
 * The sounds of the voice cheers on the phone, where only the app reads them and no copy of the phone takes them.
 * /privacidad promises that none stays when the race ends or the link is undone.
 */
class CheerSounds(private val folder: File) {
  constructor(context: Context) : this(File(context.noBackupFilesDir, "cheers"))

  fun file(id: Long) = File(folder, id.toString())

  fun has(id: Long): Boolean = file(id).exists()

  /** How much of it has come. */
  fun size(id: Long): Long = (file(id).takeIf { it.exists() } ?: half(id))?.length() ?: 0

  /**
   * Adds what came [from] that byte on, and says why if it cannot. It has its own name only when it is whole, as the app may die in
   * the middle; and what is here already is not asked for again.
   *
   * @param of what these bytes are a piece of, as the server names it; null when they are all there is.
   */
  fun add(id: Long, from: Long, bytes: ByteArray, of: String?): String? {
    val next = File(folder, "$id.${of ?: "whole"}")
    half(id)?.takeIf { it != next || of == null }?.delete()
    if (of != null && next.length() != from) {
      // The server makes it in another way since the last piece: from the beginning.
      next.delete()
      return "other bytes"
    }
    return try {
      folder.mkdirs()
      FileOutputStream(next, true).use { it.write(bytes) }
      val left = if (of == null) 0 else sizeOf(of) - next.length()
      when {
        left == 0L -> if (next.renameTo(file(id))) null else "no room"
        left > 0 && bytes.isNotEmpty() -> null
        else -> "not a piece".also { next.delete() }
      }
    } catch (_: IOException) {
      "no room"
    }
  }

  /** What there is of one that is not whole yet, in `<id>.<what it is of>`. */
  private fun half(id: Long): File? = folder.listFiles { file -> file.name.startsWith("$id.") }?.firstOrNull()

  /** Erases the ones that are of no more use. */
  fun keepOnly(ids: Set<Long>) {
    folder.listFiles { file -> file.name.substringBefore('.').toLongOrNull() !in ids }?.forEach { it.delete() }
  }

  fun clear() = keepOnly(emptySet())

  companion object {
    /** The bytes in all of what a piece is [of]. */
    fun sizeOf(of: String): Long = of.substringBefore('-').toLong()
  }
}
