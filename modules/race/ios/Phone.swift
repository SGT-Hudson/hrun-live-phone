import AVFoundation
import UIKit

/// What the phone is like right now: for the server, for the checklist and for the log.
enum Phone {
  static var output: String { AVAudioSession.sharedInstance().output }

  /// The name of the headphones, only to be shown: people put their own in it.
  static var outputName: String? {
    let first = AVAudioSession.sharedInstance().currentRoute.outputs.first
    return output == "bluetooth" || output == "other" ? first?.portName : nil
  }

  static var isMusicPlaying: Bool { AVAudioSession.sharedInstance().isOtherAudioPlaying }

  static var isSaving: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }

  static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"

  /// Nil where iOS does not say it.
  static var battery: Int? {
    let level = UIDevice.current.batteryLevel
    return level < 0 ? nil : Int((level * 100).rounded())
  }

  static var isPlugged: Bool {
    let state = UIDevice.current.batteryState
    return state == .charging || state == .full
  }

  static var system: String { "iOS \(UIDevice.current.systemVersion)" }

  /// What each call says of the phone, and nothing else: /privacidad lists it.
  static func status(running: Bool, music: Bool = isMusicPlaying) -> [String: Any] {
    [
      "run": running, "bat": battery ?? NSNull(), "plug": isPlugged, "out": output, "music": music,
      "app": version, "os": system,
    ]
  }
}
