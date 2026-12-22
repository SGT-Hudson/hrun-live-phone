package app.hudsn.live.race

import android.os.SystemClock
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import org.json.JSONObject

/**
 * The log of a test: one JSON object per line. Every line goes to the system in a single write, so it
 * stays even if the app dies right after; `sync` also saves it from a phone that switches off.
 *
 * `t` is the phone's clock, only to be read by people. `m` is the time since boot, which goes on
 * while the phone sleeps and nobody can change: everything is measured with it.
 */
class RaceLog(file: File) {
  private val out: FileOutputStream

  init {
    val cutShort = file.length() > 0 && RandomAccessFile(file, "r").use {
      it.seek(it.length() - 1)
      it.read() != '\n'.code
    }
    out = FileOutputStream(file, true)
    if (cutShort) out.write('\n'.code)
  }

  @Synchronized
  fun write(event: String, vararg fields: Pair<String, Any?>) {
    val line = JSONObject()
    line.put("t", System.currentTimeMillis())
    line.put("m", SystemClock.elapsedRealtime())
    line.put("e", event)
    for ((name, value) in fields) if (value != null) line.put(name, value)
    try {
      out.write((line.toString() + "\n").toByteArray())
    } catch (_: java.io.IOException) {
      // A full disk must not stop the voice.
    }
  }

  @Synchronized
  fun sync() {
    try {
      out.fd.sync()
    } catch (_: java.io.IOException) {
    }
  }

  @Synchronized
  fun close() {
    sync()
    out.close()
  }
}
