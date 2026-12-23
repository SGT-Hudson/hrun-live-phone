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

/// A speaker, a script that gives it what the test says, and what the two are told.
final class Run: Script {
  var lines: [String] = []
  var fields: [[String: Any?]] = []
  /// What the voice tells the script.
  var told: [String] = []
  var waiting: [Speech] = []
  var speaker: Speaker!

  init(_ variant: VoiceVariant, reset: Bool = true) {
    if reset { Fake.reset() }
    speaker = Speaker(variant: variant, script: self) { [weak self] event, speech, fields in
      let why = (fields["why"] ?? nil).map { " \($0)" } ?? ""
      self?.lines.append("\(event)\(speech?.message.map { " \($0.id)" } ?? "")\(why)")
      self?.fields.append(fields)
    }
  }

  func say(_ ids: Int...) {
    waiting += ids.map(speech)
    speaker.wake()
  }

  func ready() -> Bool { !waiting.isEmpty }
  func next() -> Speech? { waiting.isEmpty ? nil : waiting.removeFirst() }
  func began() { told.append("began") }
  func ended() { told.append("ended") }
  func failed() { told.append("failed") }

  func voice(_ events: Set<String> = ["voice", "say", "said", "sayfail"]) -> [String] {
    lines.filter { events.contains(String($0.split(separator: " ")[0])) }
  }

  func calls(_ prefixes: [String] = ["category", "session", "engine", "write", "speak"]) -> [String] {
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
  expect("\(name): a call cuts the message short, and it is told as failed", run.told.last == "failed" && run.voice().last == "sayfail 1 interrupted", "\(run.lines) \(run.told)")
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
