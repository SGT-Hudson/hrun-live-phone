// Whether Apple's audio opens the files that a voice cheer comes in, on a Mac: there is no way to know it on Linux.
// From modules/race:
//
//   swiftc ios-tests/sounds.swift -o /tmp/sounds && /tmp/sounds ios-tests/sounds
//
// Each file is a tone of 1.2 s. `plain`: AAC in an MP4 written at once, as Chrome does. `fragments`: in pieces, as
// Safari and Edge record; the server turns it into `joined` before it goes to the phone, so for this one it is only of
// interest. `mulaw`: the WAV of the browsers that do not record AAC.

import AVFoundation

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
var failed = false

for name in ["plain.mp4", "joined.mp4", "mulaw.wav", "fragments.mp4"] {
  let file = folder.appendingPathComponent(name)
  var ok = false
  var said: String
  do {
    // As the app opens it.
    let player = try AVAudioPlayer(data: Data(contentsOf: file))
    let ready = player.prepareToPlay()
    // And every sample of it, to know that it is decoded and not only opened.
    let sound = try AVAudioFile(forReading: file)
    let buffer = AVAudioPCMBuffer(pcmFormat: sound.processingFormat, frameCapacity: AVAudioFrameCount(sound.length))!
    try sound.read(into: buffer)
    let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
    let loudest = samples.map(abs).max() ?? 0
    let seconds = Double(buffer.frameLength) / sound.processingFormat.sampleRate
    ok = abs(player.duration - 1.2) < 0.1 && abs(seconds - 1.2) < 0.1 && loudest > 0.05
    said = "player \(player.duration) s, prepared \(ready), read \(seconds) s, loudest \(loudest)"
  } catch {
    said = "\(error)"
  }
  let counts = name != "fragments.mp4"
  print("\(ok ? "ok   " : counts ? "WRONG" : "no   ") \(name): \(said)")
  if !ok, counts { failed = true }
}
exit(failed ? 1 : 0)
