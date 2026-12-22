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

func message(_ id: Int) -> Message {
  Message(id: id, made: 0, expires: 0, text: "Mensaje \(id)")
}

/// A speaker and what it reports, as `event id` strings and their fields.
final class Run {
  var lines: [String] = []
  var fields: [[String: Any?]] = []
  var expired: Set<Int> = []
  var speaker: Speaker!

  init(_ variant: VoiceVariant, reset: Bool = true) {
    if reset { Fake.reset() }
    // Weak: a speaker that retries after its case is over must not write into the next one.
    speaker = Speaker(variant: variant, isExpired: { [weak self] in self?.expired.contains($0.id) ?? false }) { [weak self] event, message, fields in
      let why = (fields["why"] ?? nil).map { " \($0)" } ?? ""
      self?.lines.append("\(event)\(message.map { " \($0.id)" } ?? "")\(why)")
      self?.fields.append(fields)
    }
  }

  func voice(_ events: Set<String> = ["voice", "say", "said", "sayfail", "drop"]) -> [String] {
    lines.filter { events.contains(String($0.split(separator: " ")[0])) }
  }

  func calls(_ prefixes: [String] = ["category", "session", "engine", "write", "speak"]) -> [String] {
    Fake.calls.filter { call in prefixes.contains { call.hasPrefix($0) } }
  }
}

func everyLineSays(_ variant: String, _ run: Run, _ name: String) {
  expect("\(name): every line carries the variant", run.fields.allSatisfy { ($0["variant"] ?? nil) as? String == variant }, "\(run.fields)")
}

// MARK: - A

do {
  let run = Run(.a)
  run.speaker.say(message(1))
  wait(0.3)
  expect("A: says and finishes through the delegate", run.voice() == ["voice", "say 1", "said 1"], "\(run.lines)")
  expect("A: no engine", Fake.engines.isEmpty)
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
  run.speaker.say(message(1))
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
  run.speaker.say(message(1))
  run.speaker.say(message(2))
  wait(0.2)
  expect("B: what the synthesiser's delegate says counts for nothing", run.voice() == ["voice", "say 1"], "\(run.lines)")
}

do {
  let run = Run(.b)
  run.speaker.say(message(1))
  run.speaker.say(message(2))
  run.speaker.say(message(3))
  run.expired = [2]
  wait(0.6)
  expect("B: one at a time, an expired one dropped at its turn", run.voice() == ["voice", "say 1", "said 1", "drop 2 expired", "say 3", "said 3"], "\(run.lines)")
  expect("B: one activation for the whole run", run.calls().filter { $0.hasPrefix("session") } == ["session active", "session inactive notify"], "\(run.calls())")
}

do {
  let run = Run(.b)
  Fake.autoPlay = false
  run.speaker.say(message(1))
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
  run.speaker.say(message(2))
  wait(0.3)
  expect("B: the next message starts the engine again", run.voice().suffix(2) == ["say 2", "said 2"], "\(run.lines)")
}

do {
  let run = Run(.b)
  Fake.render = { _, callback in Fake.renderBuffers([], callback) }
  run.speaker.say(message(1))
  wait(0.2)
  expect("B: only the empty buffer is a failure", run.voice() == ["voice", "sayfail 1 nothing rendered"], "\(run.lines)")
}

do {
  let run = Run(.b)
  let first = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 22_050, channels: 1, interleaved: true)!
  let other = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
  Fake.render = { _, callback in Fake.renderBuffers([first, other], callback) }
  run.speaker.say(message(1))
  wait(0.3)
  expect("B: another format in the middle of a message is not played", run.voice() == ["voice", "say 1", "sayfail 1 format changed"], "\(run.lines)")
  Fake.render = { _, callback in Fake.renderBuffers([other, other], callback) }
  run.speaker.say(message(2))
  wait(0.3)
  expect("B: another format in the next message connects again", run.voice().suffix(2) == ["say 2", "said 2"], "\(run.lines)")
  expect("B: connected at 24 000 Hz", Fake.calls.contains("connect pcmFormatFloat32 24000 Hz 1 ch"), "\(Fake.calls)")
}

do {
  let run = Run(.b)
  Fake.engineStartFails = true
  run.speaker.say(message(1))
  wait(0.2)
  expect("B: an engine that does not start is a failure", run.voice().last == "sayfail 1 engine not started", "\(run.lines)")
  expect("B: with its code", run.fields.last.flatMap { $0["code"] ?? nil } as? Int == -10_851, "\(run.fields)")
}

do {
  let run = Run(.b)
  Fake.autoPlay = false
  run.speaker.say(message(1))
  run.speaker.say(message(2))
  wait(0.1)
  Fake.players[0].playOne()
  run.speaker.close()
  wait(0.3)
  expect("B: closing in the middle cancels it and says nothing more", run.voice() == ["voice", "say 1", "sayfail 1 cancelled"], "\(run.lines)")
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
  run.speaker.say(message(1))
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
  NotificationCenter.default.post(
    name: AVAudioSession.interruptionNotification, object: nil,
    userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue]
  )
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
  NotificationCenter.default.post(
    name: AVAudioSession.interruptionNotification, object: nil,
    userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue]
  )
  wait(0.1)
  expect("C: and is tried again after a call", run.lines.last == "audio silence playing", "\(run.lines)")
  run.speaker.close()
}

do {
  let run = Run(.b)
  Fake.activationFails = true
  run.speaker.say(message(1))
  wait(0.3)
  expect("B: a session that does not activate is written down", run.lines.contains("audio 1 not activated"), "\(run.lines)")
  expect("B: and the engine is not left running on its own", Fake.engines[0].isRunning == false, "\(Fake.calls)")
}

do {
  let run = Run(.c)
  Fake.engineStartFails = true
  run.speaker.say(message(1))
  wait(0.2)
  Fake.engineStartFails = false
  run.speaker.say(message(2))
  wait(0.3)
  expect("C: a failed message still goes back to the silence", run.lines.filter { $0 == "audio silence playing" }.count == 2, "\(run.lines)")
  expect("C: and the next one is said", run.voice().suffix(2) == ["say 2", "said 2"], "\(run.lines)")
}

// MARK: - The longest: a message that never ends is given up

do {
  let run = Run(.b)
  let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 22_050, channels: 1, interleaved: true)!
  Fake.render = { _, callback in Fake.renderBuffers([format], end: false, callback) }
  run.speaker.say(message(1))
  run.speaker.say(message(2))
  // The margin is ten seconds after the tenth of a second of sound.
  wait(8)
  expect("B: not given up before its time", run.voice() == ["voice", "say 1"], "\(run.lines)")
  Fake.render = Fake.standardRender
  wait(4)
  expect("B: a message without an end is given up, and the next one said", run.voice() == ["voice", "say 1", "sayfail 1 no end", "say 2", "said 2"], "\(run.lines)")
}

print("\(checked) checks, \(failed) failed")
exit(failed == 0 ? 0 : 1)
