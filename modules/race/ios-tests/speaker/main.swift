// What Speaker.swift does with each variant, run against the stand-ins in `../stand-ins/`. See
// `../check-speaker.sh`. It checks the bookkeeping of the three ways of speaking, not iOS.

import AVFoundation

var checked = 0
var failed = 0

func expect(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
  checked += 1
  if !ok {
    failed += 1
    print("FAILED: \(name) \(detail())")
  }
}

/// Lets the main queue work for a while, as the app's run loop would. Measured on the same clock as
/// `asyncAfter(deadline:)`: the wall clock of a virtual machine can jump by seconds.
func wait(_ seconds: Double) {
  let end = DispatchTime.now() + seconds
  while DispatchTime.now() < end {
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
  }
}

func speech(_ id: Int) -> Speech {
  let message = Message(id: id, p: 0, k: nil, say: "Mensaje \(id)", made: 0, expires: 0, valid: 0)
  return Speech(what: .message, text: message.say, message: message)
}

let sounds = CheerSounds(folder: FileManager.default.temporaryDirectory.appendingPathComponent("cheers-\(getpid())"))

func cheerSpeech(_ id: Int) -> Speech {
  let cheer = Cheer(id: id, who: "Pau", say: "Ánimo de Pau.", ms: 100, made: 0, test: false, heard: false)
  return Speech(what: .cheer, text: cheer.say, message: nil, cheer: cheer)
}

/// A speaker, a script that gives it what the test says, and what the two are told.
final class Run: Script {
  var lines: [String] = []
  var fields: [[String: Any?]] = []
  /// What the voice tells the script.
  var told: [String] = []
  var waiting: [Speech] = []
  /// Something has come that the cheer that sounds has to stop for.
  var urgent = false
  var speaker: Speaker!

  init(_ variant: VoiceVariant, reset: Bool = true) {
    if reset { Fake.reset() }
    speaker = Speaker(variant: variant, script: self, sounds: sounds) { [weak self] event, speech, fields in
      let why = (fields["why"] ?? nil).map { " \($0)" } ?? ""
      let id = speech?.message.map { " \($0.id)" } ?? speech?.cheer.map { " c\($0.id)" } ?? ""
      self?.lines.append("\(event)\(id)\(why)")
      self?.fields.append(fields)
    }
  }

  func say(_ ids: Int...) {
    waiting += ids.map(speech)
    speaker.wake()
  }

  func cheer(_ ids: Int...) {
    waiting += ids.map(cheerSpeech)
    speaker.wake()
  }

  func ready() -> Bool { !waiting.isEmpty }
  func isCheerNext() -> Bool { waiting.first?.cheer != nil }
  func next() -> Speech? { waiting.isEmpty ? nil : waiting.removeFirst() }
  func began() { told.append("began") }
  func ended() { told.append("ended") }
  func failed() { told.append("failed") }
  func stopped() { told.append("stopped") }
  func givesWay() -> Bool { urgent }
  func cut() {
    urgent = false
    told.append("cut")
  }

  func voice(_ events: Set<String> = ["voice", "say", "said", "sayfail", "play", "played", "playfail"]) -> [String] {
    lines.filter { events.contains(String($0.split(separator: " ")[0])) }
  }

  func calls(_ prefixes: [String] = ["category", "session", "engine", "write", "speak", "sound"]) -> [String] {
    Fake.calls.filter { call in prefixes.contains { call.hasPrefix($0) } }
  }
}

func interruption(_ type: AVAudioSession.InterruptionType) {
  NotificationCenter.default.post(
    name: AVAudioSession.interruptionNotification, object: nil, userInfo: [AVAudioSessionInterruptionTypeKey: type.rawValue]
  )
}

func everyLineSays(_ variant: String, _ run: Run, _ name: String) {
  expect("\(name): every line carries the variant", run.fields.allSatisfy { ($0["variant"] ?? nil) as? String == variant }, "\(run.fields)")
}

// MARK: - A

do {
  let run = Run(.a)
  run.say(1)
  wait(0.3)
  expect("A: says and finishes through the delegate", run.voice() == ["voice", "say 1", "said 1"], "\(run.lines)")
  expect("A: no engine", Fake.engines.isEmpty)
  expect("A: the script hears that it began and ended", run.told == ["began", "ended"], "\(run.told)")
  expect(
    "A: the session as before",
    run.calls() == ["category playback voicePrompt duck+spoken", "session active", "speak", "session inactive notify"],
    "\(run.calls())"
  )
  everyLineSays("A", run, "A")
}

// MARK: - B

do {
  let run = Run(.b)
  Fake.autoPlay = false
  run.say(1)
  wait(0.2)
  let player = Fake.players[0]
  expect("B: say when the first buffer plays", run.voice() == ["voice", "say 1"], "\(run.lines)")
  expect("B: the render has ended, and still no said", player.waiting == 3, "\(player.waiting)")
  expect(
    "B: plays the synthesiser's rate as 32-bit float, for the mixer to resample",
    Fake.calls.contains("connect pcmFormatFloat32 22050 Hz 1 ch"),
    "\(Fake.calls)"
  )
  player.playOne()
  player.playOne()
  wait(0.1)
  expect("B: two of three buffers played is not said", run.voice() == ["voice", "say 1"], "\(run.lines)")
  player.playOne()
  wait(0.1)
  expect("B: said after the last buffer", run.voice() == ["voice", "say 1", "said 1"], "\(run.lines)")
  expect(
    "B: active only while it sounds, and the engine stopped before letting it go",
    run.calls() == ["category playback voicePrompt duck+spoken", "session active", "write", "engine start", "engine stop", "session inactive notify"],
    "\(run.calls())"
  )
  expect("B: no audio line", !run.lines.contains { $0.hasPrefix("audio") }, "\(run.lines)")
  expect(
    "B: say tells what the synthesiser gave",
    run.fields[1]["format"].flatMap { $0 } as? String == "22050 Hz 1 ch int16 interleaved",
    "\(run.fields[1])"
  )
  everyLineSays("B", run, "B")
}

do {
  let run = Run(.b)
  Fake.autoPlay = false
  Fake.writeCallsDelegate = true
  run.say(1, 2)
  wait(0.2)
  expect("B: what the synthesiser's delegate says counts for nothing", run.voice() == ["voice", "say 1"], "\(run.lines)")
}

do {
  let run = Run(.b)
  run.say(1, 2, 3)
  wait(0.6)
  expect("B: one at a time", run.voice() == ["voice", "say 1", "said 1", "say 2", "said 2", "say 3", "said 3"], "\(run.lines)")
  expect("B: and the script hears of each", run.told == ["began", "ended", "began", "ended", "began", "ended"], "\(run.told)")
  expect("B: one activation for the whole run", run.calls().filter { $0.hasPrefix("session") } == ["session active", "session inactive notify"], "\(run.calls())")
}

do {
  let run = Run(.b)
  Fake.autoPlay = false
  run.say(1)
  wait(0.2)
  Fake.changeOutput(of: Fake.engines[0])
  wait(0.1)
  expect("B: a player stopped by the system is not said", run.voice() == ["voice", "say 1", "sayfail 1 audio stopped"], "\(run.lines)")
  expect("B: and the engine's stop is written down", run.lines.contains("audio 1 engine stopped"), "\(run.lines)")
  let failure = run.fields[run.lines.firstIndex(of: "sayfail 1 audio stopped") ?? 0]
  expect(
    "B: a failure says how far it got",
    failure["scheduled"].flatMap { $0 } as? Int == 3 && failure["played"].flatMap { $0 } as? Int == 3
      && failure["rendered"].flatMap { $0 } as? Bool == true && failure["ms"].flatMap { $0 } as? Int == 300,
    "\(failure)"
  )
  Fake.autoPlay = true
  run.say(2)
  wait(0.3)
  expect("B: the next message starts the engine again", run.voice().suffix(2) == ["say 2", "said 2"], "\(run.lines)")
}

do {
  let run = Run(.b)
  Fake.render = { _, callback in Fake.renderBuffers([], callback) }
  run.say(1)
  wait(0.2)
  expect("B: only the empty buffer is a failure", run.voice() == ["voice", "sayfail 1 nothing rendered"], "\(run.lines)")
}

do {
  let run = Run(.b)
  let first = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 22_050, channels: 1, interleaved: true)!
  let other = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
  Fake.render = { _, callback in Fake.renderBuffers([first, other], callback) }
  run.say(1)
  wait(0.3)
  expect("B: another format in the middle of a message is not played", run.voice() == ["voice", "say 1", "sayfail 1 format changed"], "\(run.lines)")
  Fake.render = { _, callback in Fake.renderBuffers([other, other], callback) }
  run.say(2)
  wait(0.3)
  expect("B: another format in the next message connects again", run.voice().suffix(2) == ["say 2", "said 2"], "\(run.lines)")
  expect("B: connected at 24 000 Hz", Fake.calls.contains("connect pcmFormatFloat32 24000 Hz 1 ch"), "\(Fake.calls)")
}

do {
  let run = Run(.b)
  Fake.engineStartFails = true
  run.say(1)
  wait(0.2)
  expect("B: an engine that does not start is a failure", run.voice().last == "sayfail 1 engine not started", "\(run.lines)")
  expect("B: with its code", run.fields.last.flatMap { $0["code"] ?? nil } as? Int == -10_851, "\(run.fields)")
}

do {
  let run = Run(.b)
  Fake.autoPlay = false
  run.say(1, 2)
  wait(0.1)
  Fake.players[0].playOne()
  run.speaker.close()
  wait(0.3)
  expect("B: closing in the middle says nothing more", run.voice() == ["voice", "say 1"] && run.told == ["began"], "\(run.lines) \(run.told)")
  expect("B: and gives the music back", run.calls().last == "session inactive notify", "\(run.calls())")
}

// MARK: - C

do {
  let run = Run(.c)
  expect("C: the silence starts with the speaker", run.lines == ["voice", "audio silence playing"], "\(run.lines)")
  expect(
    "C: a mixing session and a silent loop",
    Fake.calls == ["connect pcmFormatFloat32 44100 Hz 1 ch", "category playback default mix", "session active", "engine start", "player1 schedule loop", "player1 play"],
    "\(Fake.calls)"
  )
  expect("C: the loop is silence", Fake.players[1].scheduled.first?.isSilent() == true)
  Fake.calls = []
  run.say(1)
  wait(0.3)
  expect("C: says the message as B", run.voice() == ["voice", "say 1", "said 1"], "\(run.lines)")
  expect(
    "C: lets the mixing session go, lowers the music, speaks, gives it back, and the silence again",
    run.calls() == [
      "engine stop", "session inactive", "category playback voicePrompt duck+spoken", "session active", "write", "engine start",
      "engine stop", "session inactive notify", "category playback default mix", "session active", "engine start",
    ],
    "\(run.calls())"
  )
  expect("C: and the loop plays again", Fake.calls.suffix(2) == ["player1 schedule loop", "player1 play"], "\(Fake.calls)")
  expect("C: the message lowered the music", run.fields.first { ($0["focus"] ?? nil) != nil }.flatMap { $0["focus"] ?? nil } as? Bool == true)

  Fake.calls = []
  interruption(.ended)
  wait(0.1)
  expect("C: after a call the silence comes back", Fake.calls.suffix(2) == ["player1 schedule loop", "player1 play"], "\(Fake.calls)")

  Fake.calls = []
  run.speaker.close()
  wait(0.1)
  expect("C: closing stops the silence and lets the session go", run.calls() == ["engine stop", "session inactive notify"], "\(run.calls())")
  everyLineSays("C", run, "C")
}

do {
  Fake.reset()
  Fake.engineStartFails = true
  let run = Run(.c, reset: false)
  expect("C: a silence that cannot start says so", run.lines == ["voice", "audio silence not playing"], "\(run.lines)")
  Fake.engineStartFails = false
  interruption(.ended)
  wait(0.1)
  expect("C: and is tried again after a call", run.lines.last == "audio silence playing", "\(run.lines)")
  run.speaker.close()
}

do {
  let run = Run(.b)
  Fake.activationFails = true
  run.say(1)
  wait(0.3)
  expect("B: a session that does not activate is written down", run.lines.contains("audio not activated"), "\(run.lines)")
  expect("B: and the message is said all the same, over the music", run.voice() == ["voice", "say 1", "said 1"], "\(run.lines)")
  expect("B: and the engine is not left running on its own", Fake.engines[0].isRunning == false, "\(Fake.calls)")
}

do {
  let run = Run(.c)
  Fake.engineStartFails = true
  run.say(1)
  wait(0.2)
  Fake.engineStartFails = false
  run.say(2)
  wait(0.3)
  expect("C: a failed message still goes back to the silence", run.lines.filter { $0 == "audio silence playing" }.count == 2, "\(run.lines)")
  expect("C: and the next one is said", run.voice().suffix(2) == ["say 2", "said 2"], "\(run.lines)")
}

// MARK: - Where it comes out

do {
  Fake.reset()
  let session = AVAudioSession.sharedInstance()
  func output(_ ports: AVAudioSession.Port...) -> String {
    Fake.ports = ports
    return session.output
  }
  expect("only the phone's own is the speaker", output(.builtInSpeaker) == "speaker" && output(.builtInReceiver) == "speaker" && output() == "speaker")
  expect("headphones", output(.bluetoothA2DP) == "bluetooth" && output(.headphones) == "wire")
  expect("a car is neither", output(.carAudio) == "other")
}

// MARK: - A call

for variant in [VoiceVariant.a, .b, .c] {
  let name = variant.rawValue
  let run = Run(variant)
  Fake.autoPlay = false
  Fake.voiceHangs = true
  run.say(1, 2)
  wait(0.2)
  Fake.inCall = true
  interruption(.began)
  wait(0.1)
  expect("\(name): a call cuts the message short, and it is told as stopped", run.told.last == "stopped" && run.voice().last == "sayfail 1 interrupted", "\(run.lines) \(run.told)")
  Fake.calls = []
  run.speaker.wake()
  run.speaker.wake()
  wait(1.2)
  expect("\(name): nothing is tried during it, and what waits goes on waiting", run.calls(["session", "speak", "write"]).isEmpty && run.waiting.count == 1, "\(Fake.calls)")
  Fake.inCall = false
  Fake.autoPlay = true
  Fake.voiceHangs = false
  interruption(.ended)
  wait(0.4)
  expect("\(name): after it, the next one is said", run.voice().suffix(2) == ["say 2", "said 2"], "\(run.lines)")
  run.speaker.close()
}

do {
  let run = Run(.a)
  Fake.inCall = true
  run.say(1)
  wait(0.1)
  expect("A: with a call already going on, the message is not even taken", run.waiting.count == 1 && run.told.isEmpty && run.lines.last == "audio not activated", "\(run.lines)")
  Fake.inCall = false
  // iOS does not promise to say that a call is over.
  wait(15.2)
  expect("A: and it is tried again by itself", run.voice().suffix(2) == ["say 1", "said 1"], "\(run.lines)")
}

// MARK: - A cheer, in the three ways of speaking

func add(_ id: Int, _ piece: String, from: Int = 0, of: String? = nil) -> String? { sounds.add(id, from: from, Data(piece.utf8), of: of) }
func names() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: sounds.folder.path))?.sorted() ?? [] }

expect("a sound in pieces is not there until the last one is", add(7, "so", of: "5-ab") == nil && add(7, "un", from: 2, of: "5-ab") == nil && !sounds.has(7) && sounds.size(7) == 4)
expect("and then it is as it was", add(7, "d", from: 4, of: "5-ab") == nil && sounds.has(7) && sounds.read(7) == Data("sound".utf8) && names() == ["7"], "\(names())")
expect("a piece of other bytes is not joined to what there is", add(8, "so", of: "5-ab") == nil && add(8, "un", from: 2, of: "5-cd") == "other bytes" && sounds.size(8) == 0)
expect("nor one whose beginning was erased", add(8, "un", from: 2, of: "5-ab") == "other bytes" && names() == ["7"], "\(names())")
expect("what is not a piece leaves nothing", add(8, "sound", of: "3-ab") == "not a piece" && add(8, "so", of: "5-ab") == nil && add(8, "", from: 2, of: "5-ab") == "not a piece" && sounds.size(8) == 0)
expect("a server from before the pieces sends it whole", add(8, "so", of: "5-ab") == nil && add(8, "bad") == nil && sounds.read(8) == Data("bad".utf8) && names() == ["7", "8"], "\(names())")
_ = add(9, "sound")
_ = add(10, "so", of: "5-ab")
_ = add(11, "so", of: "5-ab")
sounds.keepOnly([7, 8, 10])
expect("and only the ones that are of use stay, whole or not", names() == ["10.5-ab", "7", "8"], "\(names())")
do {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent("full-\(getpid())")
  try! Data().write(to: file)
  expect("a phone with no room says so", CheerSounds(folder: file).add(7, from: 0, Data("so".utf8), of: "5-ab") == "no room")
  try! FileManager.default.removeItem(at: file)
}

for variant in [VoiceVariant.a, .b, .c] {
  let name = variant.rawValue
  let said = ["say c7", "said c7", "play c7", "played c7"]

  do {
    let run = Run(variant)
    Fake.calls = []
    run.cheer(7)
    wait(0.05)
    run.say(1)
    wait(0.8)
    expect("\(name): who it is of, its sound, and then the message that came meanwhile", run.voice() == ["voice"] + said + ["say 1", "said 1"], "\(run.lines)")
    expect("\(name): the script hears of the sound, and not of the sentence", run.told == ["began", "ended", "began", "ended"], "\(run.told)")
    let speak = variant == .a ? "speak" : "write"
    let own = run.calls(["session", "speak", "write", "sound"])
    expect("\(name): the music is lowered once for all of it", own == (variant == .c ? ["session inactive"] : []) + ["session active", speak, "sound play", speak, "session inactive notify"] + (variant == .c ? ["session active"] : []), "\(own)")
    everyLineSays(name, run, name)
    run.speaker.close()
  }

  do {
    let run = Run(variant)
    run.cheer(8)
    wait(0.3)
    expect("\(name): one that cannot be opened is not announced", run.voice() == ["voice", "playfail c8 open: 1954115647"] && run.told == ["failed"], "\(run.lines)")
    run.cheer(9)
    wait(1.2)
    expect("\(name): nor one whose file is not there", run.voice().last == "playfail c9 open: no file" && !Fake.calls.contains("sound play"), "\(run.lines)")
    expect("\(name): nor is the music lowered for them", Fake.openings == [false] && run.calls(["session"]) == (variant == .c ? ["session active"] : []), "\(Fake.openings) \(run.calls())")
    run.speaker.close()
  }

  do {
    let run = Run(variant)
    Fake.openingS = 0.4
    run.cheer(7)
    wait(0.2)
    expect("\(name): while it is opened, which is not done on the main thread, nothing is said", run.voice() == ["voice"] && Fake.openings == [false], "\(run.lines) \(Fake.openings)")
    run.speaker.unplugged()
    wait(0.5)
    expect("\(name): without headphones meanwhile, it does not go on", run.voice() == ["voice", "playfail c7 no headphones"] && run.told == ["stopped"], "\(run.lines) \(run.told)")
    run.waiting.append(cheerSpeech(7))
    wait(0.8)
    Fake.inCall = true
    wait(0.5)
    expect("\(name): nor in a call that came meanwhile", run.voice().last == "playfail c7 interrupted" && run.told == ["stopped", "stopped"] && !Fake.isSessionActive, "\(run.lines) \(run.told)")
    Fake.inCall = false
    Fake.openingS = 5.5
    interruption(.ended)
    run.cheer(7)
    wait(5.2)
    expect("\(name): one that takes too long to open is left", run.voice().last == "playfail c7 open: too long" && run.told.last == "failed", "\(run.lines)")
    run.say(1)
    wait(0.8)
    expect("\(name): and what comes next is said", run.voice().suffix(2) == ["say 1", "said 1"] && !Fake.calls.contains("sound play"), "\(run.lines)")
    run.speaker.close()
  }

  do {
    let run = Run(variant)
    Fake.soundHangs = true
    run.cheer(7)
    wait(0.4)
    expect("\(name): it sounds", run.voice() == ["voice", "say c7", "said c7", "play c7"] && run.told == ["began"], "\(run.lines)")
    run.speaker.unplugged()
    wait(0.1)
    expect("\(name): without headphones it stops, and is told as not heard", run.voice().last == "playfail c7 no headphones" && run.told == ["began", "stopped"] && !Fake.sounds[0].isPlaying, "\(run.lines)")
    expect("\(name): and the music comes back", run.calls(["session"]).contains("session inactive notify"), "\(run.calls())")
    run.cheer(7)
    wait(1.4)
    run.speaker.hush()
    wait(0.1)
    expect("\(name): «Silenciar» stops it, and it has been heard", run.voice().last == "played c7" && run.told.suffix(2) == ["began", "ended"] && !Fake.sounds[1].isPlaying, "\(run.lines)")
    run.cheer(7)
    wait(0.4)
    Fake.inCall = true
    interruption(.began)
    wait(0.1)
    expect("\(name): a call cuts it short, and the voice is not to blame", run.voice().last == "playfail c7 interrupted" && run.told.last == "stopped", "\(run.lines)")
    Fake.inCall = false
    interruption(.ended)
    run.cheer(7)
    wait(0.4)
    let lines = run.lines
    run.speaker.close()
    wait(0.2)
    expect("\(name): closing in the middle stops it and says nothing more", run.lines == lines && !Fake.sounds.contains(where: \.isPlaying) && !Fake.isSessionActive, "\(run.lines) \(Fake.calls)")
  }

  do {
    let run = Run(variant)
    Fake.voiceHangs = true
    Fake.autoPlay = false
    run.cheer(7)
    wait(0.2)
    run.speaker.hush()
    wait(0.1)
    expect("\(name): silenced while it is announced, none of it has been heard", run.told == ["stopped"] && run.voice().last == "playfail c7 muted" && !Fake.calls.contains("sound play"), "\(run.lines) \(run.told)")
    run.speaker.unplugged()
    run.speaker.hush()
    expect("\(name): with nothing under way there is nothing to stop", run.told == ["stopped"], "\(run.told)")
    run.speaker.close()
  }

  do {
    let run = Run(variant)
    Fake.voiceHangs = true
    Fake.autoPlay = false
    run.say(1)
    wait(0.2)
    let lines = run.lines
    run.speaker.unplugged()
    run.speaker.hush()
    run.urgent = true
    run.speaker.wake()
    expect("\(name): a message goes on", run.lines == lines, "\(run.lines)")
    run.speaker.close()
  }

  do {
    let run = Run(variant)
    Fake.soundHangs = true
    run.cheer(7)
    wait(0.4)
    run.say(1)
    expect("\(name): a message waits until it ends", run.voice().last == "play c7", "\(run.lines)")
    run.urgent = true
    run.speaker.wake()
    expect("\(name): but one that cannot wait stops it", run.voice().last == "playfail c7 somebody at 50 m" && run.told == ["began", "cut"] && !Fake.sounds[0].isPlaying, "\(run.lines) \(run.told)")
    wait(1.4)
    expect("\(name): and is said a second later", run.voice().suffix(2) == ["say 1", "said 1"], "\(run.lines)")
    expect("\(name): with the music low again", run.calls(["session active", "session inactive notify"]).suffix(3).contains("session active"), "\(run.calls())")
    run.speaker.close()
  }

  do {
    let run = Run(variant)
    Fake.voiceHangs = true
    Fake.autoPlay = false
    run.cheer(7)
    wait(0.2)
    run.urgent = true
    run.waiting.append(speech(1))
    run.speaker.wake()
    expect("\(name): also while it is only announced", run.told == ["cut"] && run.voice().last == "playfail c7 somebody at 50 m" && !Fake.calls.contains("sound play"), "\(run.lines) \(run.told)")
    Fake.voiceHangs = false
    Fake.autoPlay = true
    wait(1.4)
    expect("\(name): and what its voice still tells is not taken for the next one's", run.voice().suffix(2) == ["say 1", "said 1"], "\(run.lines)")
    run.speaker.close()
  }
}

do {
  let run = Run(.a)
  Fake.soundHangs = true
  run.cheer(7)
  run.waiting.append(speech(1))
  wait(15.5)
  expect("A: one that does not end is let go on", run.voice().last == "play c7", "\(run.lines)")
  wait(1.5)
  expect("A: until the longest there is, and the next one is said", run.voice() == ["voice", "say c7", "said c7", "play c7", "played c7", "say 1", "said 1"], "\(run.lines)")
}
expect("a player is never got ready without the session, which it would activate by itself", !Fake.calls.contains("sound prepared WITHOUT SESSION"))
sounds.clear()
expect("none stays", !sounds.has(7) && !sounds.has(8))

// MARK: - A failure is not tried again at once

do {
  let run = Run(.b)
  Fake.engineStartFails = true
  run.say(1, 2)
  wait(0.3)
  expect("B: the next one waits a second", run.told == ["failed"], "\(run.told)")
  Fake.engineStartFails = false
  wait(1.2)
  expect("B: and is then said by itself", run.voice().suffix(2) == ["say 2", "said 2"], "\(run.lines)")
}

// MARK: - One speaker after another

do {
  let old = Run(.a)
  Fake.busy = 2
  old.say(1)
  wait(0.3)
  old.speaker.close()
  let new = Run(.c, reset: false)
  wait(0.2)
  expect("the new one is playing its silence", Fake.isSessionActive && Fake.engines[0].isRunning, "\(Fake.calls)")
  Fake.calls = []
  wait(1.5)
  expect("what the old one still had to do does not take the session from it", Fake.isSessionActive && Fake.engines[0].isRunning, "\(Fake.calls)")
  expect("and nothing has had to be put back", new.calls().isEmpty, "\(Fake.calls)")
  new.speaker.close()
}

do {
  let old = Run(.a)
  Fake.busy = 2
  old.say(1)
  wait(0.3)
  old.speaker.close()
  let new = Run(.a, reset: false)
  Fake.calls = []
  wait(0.8)
  expect("one that comes after and is quiet leaves it to the old one to give the music back", !Fake.isSessionActive && new.calls() == ["session inactive notify"], "\(Fake.calls)")
}

// MARK: - C: a silence that was stopped without a word

do {
  let run = Run(.c)
  Fake.stopQuietly(Fake.engines[0])
  Fake.calls = []
  run.speaker.wake()
  expect("C: the next look finds it and puts it back", Fake.engines[0].isRunning && Fake.calls.suffix(2) == ["player1 schedule loop", "player1 play"], "\(Fake.calls)")
  Fake.calls = []
  run.speaker.wake()
  expect("C: and one that plays is let be", Fake.calls.isEmpty, "\(Fake.calls)")
  run.speaker.close()
}

// MARK: - What makes the sound is made again

func resetMediaServices() {
  NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
}

do {
  Fake.reset()
  Fake.nextIsDead = true
  let run = Run(.a, reset: false)
  resetMediaServices()
  wait(0.1)
  expect("A: after the system's audio starts again there is another voice", run.lines == ["voice", "audio media services reset", "voice"], "\(run.lines)")
  run.say(1)
  wait(0.3)
  expect("A: and it speaks", run.voice().suffix(2) == ["say 1", "said 1"], "\(run.lines)")
}

do {
  let run = Run(.b)
  Fake.autoPlay = false
  run.say(1, 2)
  wait(0.2)
  resetMediaServices()
  wait(0.1)
  expect("B: in the middle of a message, that one has failed", run.told == ["began", "failed"] && run.voice() == ["voice", "say 1", "sayfail 1 media services reset", "voice"], "\(run.lines)")
  expect("B: another engine", Fake.engines.count == 2 && !Fake.engines[0].isRunning)
  Fake.autoPlay = true
  wait(1.5)
  expect("B: and the next one is said with it", run.voice().suffix(2) == ["say 2", "said 2"], "\(run.lines)")
  Fake.changeOutput(of: Fake.engines[1])
  wait(0.1)
  expect("B: whose stops are heard", run.lines.last == "audio engine stopped", "\(run.lines)")
}

do {
  let run = Run(.c)
  Fake.calls = []
  resetMediaServices()
  wait(0.1)
  expect("C: the silence goes on in the new engine", Fake.engines.count == 2 && Fake.engines[1].isRunning && run.lines.last == "audio silence playing", "\(run.lines)")
  expect("C: on a session with its settings again", run.calls().contains("category playback default mix"), "\(Fake.calls)")
  run.speaker.close()
  resetMediaServices()
  wait(0.1)
  expect("C: a closed one does nothing", Fake.engines.count == 2 && run.lines.last == "audio silence playing", "\(run.lines)")
}

do {
  Fake.reset()
  Fake.nextIsDead = true
  let run = Run(.b, reset: false)
  run.say(1, 2)
  wait(12.5)
  expect("B: a synthesiser that renders nothing is changed for another", run.voice() == ["voice", "sayfail 1 nothing rendered in time", "voice", "say 2", "said 2"], "\(run.lines)")
}

// MARK: - The longest: a message that never ends is given up

do {
  let run = Run(.b)
  let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 22_050, channels: 1, interleaved: true)!
  Fake.render = { _, callback in Fake.renderBuffers([format], end: false, callback) }
  run.say(1, 2)
  // The margin is ten seconds after the tenth of a second of sound.
  wait(8)
  expect("B: not given up before its time", run.voice() == ["voice", "say 1"], "\(run.lines)")
  Fake.render = Fake.standardRender
  wait(4)
  expect("B: a message without an end is given up, and the next one said", run.voice() == ["voice", "say 1", "sayfail 1 no end", "voice", "say 2", "said 2"], "\(run.lines)")
}

do {
  Fake.reset()
  Fake.nextIsDead = true
  let run = Run(.a, reset: false)
  run.say(1, 2)
  wait(28)
  expect("A: a voice that says nothing is waited for", run.told.isEmpty, "\(run.lines)")
  wait(4)
  expect("A: and then changed for another, which says the next one", run.voice() == ["voice", "sayfail 1 no answer from the voice", "voice", "say 2", "said 2"], "\(run.lines)")
}

print("\(checked) checks, \(failed) failed")
exit(failed == 0 ? 0 : 1)
