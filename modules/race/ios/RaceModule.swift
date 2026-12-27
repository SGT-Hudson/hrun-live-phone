import ExpoModulesCore
import UIKit

/// What the screens can ask of the native half. The same functions exist in Kotlin. Its work is done on the main thread.
public class RaceModule: Module {
  private static let trialText = "Kilómetro 1. Vas según el plan."

  private var trial: OneSentence?

  public func definition() -> ModuleDefinition {
    Name("Race")

    // MARK: The link

    AsyncFunction("link") { (address: String, key: String, session: String, code: String) in
      guard !self.isRacing else { return }
      self.endTrial()
      Linked.shared.rest()
      try RaceStore().link(address: address, key: key, session: session, code: code)
      // The one it had, if any.
      Linked.shared.leave()
      RaceStatus.shared.change {
        $0.answers = nil
        $0.answeredAt = nil
        $0.trial = nil
      }
    }.runOnQueue(.main)

    AsyncFunction("unlink") {
      guard !self.isRacing else { return }
      self.endTrial()
      Linked.shared.unlink()
    }.runOnQueue(.main)

    AsyncFunction("ask") { Linked.shared.ask() }.runOnQueue(.main)

    // MARK: The race

    AsyncFunction("start") {
      self.endTrial()
      Linked.shared.rest()
      RaceRunner.shared.start()
    }.runOnQueue(.main)

    AsyncFunction("stop") { RaceRunner.shared.stop() }.runOnQueue(.main)

    AsyncFunction("repeatLast") { RaceRunner.shared.repeatLast() }.runOnQueue(.main)

    AsyncFunction("mute") { (minutes: Int) in RaceRunner.shared.mute(minutes: minutes) }.runOnQueue(.main)

    AsyncFunction("testVoice") {
      if !self.isRacing { self.testVoice() }
    }.runOnQueue(.main)

    // ▶ of a test cheer, and ■ while it sounds. He asks for it, so it also comes out of the phone's own speaker.
    AsyncFunction("playTest") { (id: Int) in self.playTest(id) }.runOnQueue(.main)

    // MARK: What is seen

    Function("status") { () -> [String: Any?] in
      let store = RaceStore()
      let now = BootClock.elapsed()
      let fields = RaceStatus.shared.read()
      let last: [String: Any]? = fields.last.map { ["text": $0.text, "at": $0.at] }
      return [
        "session": store.session,
        "code": store.code,
        "ended": store.ended,
        "running": store.running,
        "silentMs": fields.silentFrom.map { now - $0 },
        "answeredAgoMs": fields.answeredAt.map { now - $0 },
        "answers": fields.answers,
        "last": last,
        "mutedMs": max(0, fields.mutedUntil - now),
        "output": Phone.output,
        "voiceFails": fields.voiceFails,
        "battery": fields.battery,
        "hasLog": store.logFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false,
        "variant": store.variant.rawValue,
        "keepAwake": false,
        "version": Phone.version,
      ]
    }

    Function("checks") { () -> [String: Any?] in
      let fields = RaceStatus.shared.read()
      return [
        "output": Phone.output,
        "outputName": Phone.outputName,
        "music": Phone.isMusicPlaying,
        "volume": fields.volume,
        "saver": Phone.isSaving,
        "plugged": fields.plugged,
        "trial": fields.trial,
        "cheers": Self.cheers(fields),
        "location": fields.location,
        "notices": nil,
        "exempt": nil,
      ]
    }

    AsyncFunction("readLog") { () -> String in
      guard let file = RaceStore().logFile else { return "" }
      return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    // MARK: The settings

    AsyncFunction("setVariant") { (variant: String) in
      guard let variant = VoiceVariant(rawValue: variant) else { return }
      RaceStore().variant = variant
      RaceRunner.shared.changeVoice()
    }.runOnQueue(.main)

    // These two are only for Android: here it is the location that keeps the app running.
    AsyncFunction("setKeepAwake") { (_: Bool) in }

    AsyncFunction("askForExemption") {}

    AsyncFunction("askForLocation") { RaceRunner.shared.askForLocation() }.runOnQueue(.main)

    // MARK: The app itself

    OnCreate {
      DispatchQueue.main.async {
        RaceRunner.shared.goOn()
        Linked.shared.leave()
      }
    }

    OnAppBecomesActive {
      DispatchQueue.main.async { RaceRunner.shared.goOn() }
    }
  }

  private var isRacing: Bool { RaceStatus.shared.read().racing }

  /// «Probar la voz»: one sentence, over the music, and the audio is let go.
  private func testVoice() {
    endTrial()
    RaceStatus.shared.change { $0.trial = "speaking" }
    say(Self.trialText, nil, longestS: OneSentence.longestS) { how in RaceStatus.shared.change { $0.trial = how } }
  }

  private func say(_ text: String, _ cheer: Cheer?, longestS: Double, then: @escaping (String) -> Void) {
    let trial = OneSentence(text, cheer: cheer) { [weak self] how in
      then(how)
      // Later: the voice is still telling it. By then another one may have begun.
      let mine = self?.trial
      DispatchQueue.main.async { if let self, self.trial === mine { self.endTrial() } }
    }
    self.trial = trial
    trial.speaker = Speaker(variant: RaceStore().variant, script: trial, sounds: RaceStore.sounds) { event, _, fields in
      if event == "say" { RaceStatus.shared.change { $0.volume = fields["vol"] as? Int } }
    }
    trial.speaker?.wake()
    DispatchQueue.main.asyncAfter(deadline: .now() + longestS) { [weak trial] in trial?.failed() }
  }

  private func playTest(_ id: Int) {
    guard !isRacing else { return }
    let isStop = RaceStatus.shared.read().playing == id
    endTrial()
    guard !isStop, RaceStore.sounds.has(id), let cheer = RaceStatus.shared.read().tests.first(where: { $0.id == id }) else { return }
    RaceStatus.shared.change {
      $0.playing = id
      $0.unheard = nil
    }
    say(cheer.say, cheer, longestS: OneSentence.longestS + Speaker.longestSoundS) { how in
      if how == "failed" { RaceStatus.shared.change { $0.unheard = id } }
    }
  }

  /// The test cheers of «Antes de salir», as they are now.
  private static func cheers(_ fields: RaceStatus.Fields) -> [[String: Any]] {
    fields.tests.map { cheer in
      let state = fields.playing == cheer.id ? "playing"
        : !RaceStore.sounds.has(cheer.id) ? "coming"
        : fields.unheard == cheer.id ? "failed" : "ready"
      return ["id": cheer.id, "who": cheer.who, "ms": cheer.ms, "made": cheer.made, "heard": cheer.heard, "is": state]
    }
  }

  private func endTrial() {
    let fields = RaceStatus.shared.read()
    // One that he stops in the middle has been heard too.
    let wasHeard = trial?.begun == true && fields.unheard != fields.playing
    trial?.speaker?.close()
    trial = nil
    RaceStatus.shared.change {
      $0.playing = nil
      if $0.trial == "speaking" { $0.trial = nil }
    }
    if wasHeard, let id = fields.playing { Linked.shared.tested(id) }
  }
}
