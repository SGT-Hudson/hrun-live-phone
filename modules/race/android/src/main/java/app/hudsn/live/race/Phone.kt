package app.hudsn.live.race

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import org.json.JSONObject

/** What the phone is like right now: for the server, for the checklist and for the log. */
class Phone(context: Context) {
  private val context = context.applicationContext
  private val audio = this.context.getSystemService(AudioManager::class.java)
  private val power = this.context.getSystemService(PowerManager::class.java)

  /** Where the voice comes out: `bluetooth`, `wire` or `speaker`, and the name of the thing. */
  class Output(val kind: String, val name: String?)

  fun output(): Output {
    val devices = audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
    val worn = devices.firstOrNull { it.type in BLUETOOTH } ?: devices.firstOrNull { it.type in WIRED } ?: return Output("speaker", null)
    // Without a name of its own, Android gives the phone's.
    val name = worn.productName?.toString()?.trim()?.takeIf { it.isNotEmpty() && it != Build.MODEL }
    return Output(if (worn.type in BLUETOOTH) "bluetooth" else "wire", name)
  }

  val isMusicPlaying: Boolean get() = audio.isMusicActive

  /** In a call, or while one rings. */
  val isInCall: Boolean get() = audio.mode != AudioManager.MODE_NORMAL && audio.mode != AudioManager.MODE_INVALID

  val volume: Int
    get() = 100 * audio.getStreamVolume(AudioManager.STREAM_MUSIC) / audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)

  val isSaving: Boolean get() = power.isPowerSaveMode

  val isExempt: Boolean get() = power.isIgnoringBatteryOptimizations(context.packageName)

  class Battery(val percent: Int?, val isPlugged: Boolean)

  fun battery(): Battery {
    val state = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
    val scale = state?.getIntExtra(BatteryManager.EXTRA_SCALE, 100)?.takeIf { it > 0 } ?: 100
    return Battery(
      percent = state?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)?.takeIf { it >= 0 }?.let { 100 * it / scale },
      isPlugged = (state?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0,
    )
  }

  val version: String get() = context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: "?"

  /** What each call says of the phone, and nothing else: /privacidad lists it. */
  fun status(running: Boolean, music: Boolean = isMusicPlaying): JSONObject {
    val battery = battery()
    return JSONObject()
      .put("run", running)
      .put("bat", battery.percent)
      .put("plug", battery.isPlugged)
      .put("out", output().kind)
      .put("music", music)
      .put("app", version)
      .put("os", "Android ${Build.VERSION.RELEASE}")
  }

  private companion object {
    /** `TYPE_BLE_HEADSET`, which only has a name since Android 12, is 26. */
    val BLUETOOTH = setOf(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_HEARING_AID, 26)

    val WIRED = setOf(
      AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
      AudioDeviceInfo.TYPE_WIRED_HEADSET,
      AudioDeviceInfo.TYPE_USB_HEADSET,
      AudioDeviceInfo.TYPE_USB_DEVICE,
    )
  }
}
