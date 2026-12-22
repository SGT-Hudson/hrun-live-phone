// NOT COMPILED FOR IPHONE. There is no Mac here: written against Apple's documentation and only checked
// with the Swift compiler for Linux, with hand-made stand-ins for Apple's frameworks. It has never run.
//
// The voice variant (22-12-2026) was added here without compiling this file again, only parsing it
// (`swiftc -parse`): Speaker.swift and RaceStore.swift go through `ios-tests/check-speaker.sh`.

import ExpoModulesCore
import UIKit

/// What the screen can ask of the native half. The same functions exist in Kotlin.
public class RaceModule: Module {
  private var trial: Speaker?

  public func definition() -> ModuleDefinition {
    Name("Race")

    // `keepAwake` is only for Android: here it is the location that keeps the app running.
    Function("start") { (address: String, _: Bool, variant: String) in
      let variant = VoiceVariant(rawValue: variant) ?? .a
      DispatchQueue.main.async { RaceRunner.shared.start(address: address, variant: variant) }
    }

    Function("stop") {
      DispatchQueue.main.async { RaceRunner.shared.stop() }
    }

    Function("testVoice") { (variant: String) in
      let variant = VoiceVariant(rawValue: variant) ?? .a
      DispatchQueue.main.async { self.testVoice(variant) }
    }

    Function("status") { () -> [String: Any?] in
      let store = RaceStore()
      let fields = RaceStatus.shared.all()
      let running = fields["running"] as? Bool ?? false
      return [
        "running": running,
        "cut": store.running && !running,
        "hasLog": store.logFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false,
        "address": store.address,
        "keepAwake": false,
        "variant": store.variant.rawValue,
        "answer": fields["answer"],
        "answeredAgoMs": (fields["answeredAt"] as? Int).map { BootClock.elapsed() - $0 },
        "text": fields["text"],
        "textState": fields["textState"],
        "lateMs": fields["lateMs"],
        "voice": fields["voice"],
        "battery": fields["battery"] ?? 0,
        "exempt": nil,
      ]
    }

    AsyncFunction("readLog") { () -> String in
      guard let file = RaceStore().logFile else { return "" }
      return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    // Also when the app is opened from nothing, which is how it comes back after iOS has closed it.
    OnAppBecomesActive {
      DispatchQueue.main.async { RaceRunner.shared.noteIfDead() }
    }
  }

  private func testVoice(_ variant: VoiceVariant) {
    trial?.close()
    weak var made: Speaker?
    let speaker = Speaker(variant: variant, isExpired: { _ in false }) { [weak self] event, _, fields in
      if event == "voice" || event == "sayfail" { RaceStatus.shared.setVoice(fields) }
      guard event == "said" || event == "sayfail" else { return }
      // Closed when it is over, or C would go on with its silence. Only this one: an earlier trial
      // that is being closed says `sayfail` too.
      DispatchQueue.main.async {
        guard let self, let made, self.trial === made else { return }
        made.close()
        self.trial = nil
      }
    }
    made = speaker
    trial = speaker
    speaker.say(Message(id: 0, made: 0, expires: 0, text: "Esto es una prueba de voz. La música tiene que bajar y volver a subir."))
  }
}
