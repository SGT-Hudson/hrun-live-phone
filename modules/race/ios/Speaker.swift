// NOT COMPILED FOR IPHONE. There is no Mac here: written against Apple's documentation and only checked
// with the Swift compiler for Linux, with hand-made stand-ins for Apple's frameworks. It has never run.
//
// Variants B and C (22-12-2026) were checked the same way: `ios-tests/check-speaker.sh` compiles this
// file against `ios-tests/stand-ins/AVFoundation.swift`, whose declarations are copied from Apple's
// pages and whose behaviour is only what those pages say, and runs it through `ios-tests/speaker/`.
// That proves the bookkeeping, not that iOS behaves like the stand-ins.

import AVFoundation

/// How the voice is made to sound. The screen chooses one for a whole test and every line the voice
/// writes says which, so that one build can try the three with the screen locked.
enum VoiceVariant: String {
  /// The synthesiser speaks by itself, through the app's own audio session.
  case a = "A"
  /// The synthesiser renders the words into buffers (`write(_:toBufferCallback:)`) and an
  /// `AVAudioEngine` plays them, as any other audio.
  case b = "B"
  /// B, and between messages a silent loop that mixes with the music and keeps the session active for
  /// the whole test.
  case c = "C"
}

/// Says messages aloud one at a time with the Spanish voice of the iPhone, and lowers the music while
/// it speaks. Only used from the main thread.
///
/// The session follows what Apple says for apps that speak now and then over other people's music
/// (`duckOthers` and `interruptSpokenAudioAndMixWithOthers`): active only while a message sounds,
/// because the music stays low for as long as it is active. In C it is active between messages too,
/// but mixing, without lowering anything.
///
/// The variant only changes how the sound is made. The queue (one at a time, an expired message
/// dropped at its turn) and the session's rules are the same for the three.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
  typealias Report = (_ event: String, _ message: Message?, _ fields: [String: Any?]) -> Void

  /// B and C: a message that has not ended this long after the end of the sound it has been given is
  /// abandoned, so that one stuck message does not silence the rest of the test.
  private static let marginS = 10.0

  let variant: VoiceVariant
  private let synthesizer = AVSpeechSynthesizer()
  private let voice = AVSpeechSynthesisVoice(language: "es-ES")
  private let session = AVAudioSession.sharedInstance()
  private let isExpired: (Message) -> Bool
  private let report: Report
  /// B and C.
  private let engine: Engine?

  private var queue: [Message] = []
  private var current: Message?
  private var music = false
  private var active = false
  private var closed = false
  /// B and C: the message whose sound is being made, which tells its callbacks from a former one's.
  private var rendering: Rendering?
  /// C: the silent loop is playing, on a session that mixes.
  private var warm = false
  private var observers: [NSObjectProtocol] = []

  init(variant: VoiceVariant, isExpired: @escaping (Message) -> Bool, report: @escaping Report) {
    self.variant = variant
    self.isExpired = isExpired
    self.report = { event, message, fields in
      report(event, message, fields.merging(["variant": variant.rawValue]) { own, _ in own })
    }
    engine = variant == .a ? nil : Engine(silence: variant == .c)
    super.init()
    // The app's own session, and not one of the system's, so that `audio` in UIBackgroundModes covers it.
    synthesizer.usesApplicationAudioSession = true
    // Only A listens to it. In B and C what counts is what the engine plays, and a `didFinish` there
    // would start the next message while this one still sounds.
    if variant == .a { synthesizer.delegate = self }
    self.report("voice", nil, ["ok": voice != nil, "name": voice?.identifier, "why": voice == nil ? "no Spanish voice" : nil])
    if engine != nil { listenToTheAudio() }
    // At «Empezar», with the app in front.
    warmUp()
  }

  func say(_ message: Message) {
    queue.append(message)
    next()
  }

  func close() {
    closed = true
    queue = []
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    synthesizer.stopSpeaking(at: .immediate)
    if let engine {
      // A says it in `didCancel`. Here nothing else would.
      if let message = current { report("sayfail", message, ["why": "cancelled"]) }
      rendering = nil
      current = nil
      engine.stop()
      // The mixing session of C is let go as well.
      if warm {
        warm = false
        active = true
      }
    }
    deactivate(triesLeft: 3)
  }

  private func next() {
    guard current == nil else { return }
    while let first = queue.first, isExpired(first) {
      report("drop", queue.removeFirst(), ["why": "expired"])
    }
    guard !queue.isEmpty else { return deactivate(triesLeft: 3) }
    let message = queue.removeFirst()
    current = message
    if !active {
      // Asked before activating: afterwards the music is already low.
      music = session.isOtherAudioPlaying
      active = activate(for: message)
    }
    let utterance = AVSpeechUtterance(string: message.text)
    utterance.voice = voice
    if engine == nil {
      synthesizer.speak(utterance)
    } else {
      render(utterance, of: message)
    }
  }

  private func activate(for message: Message) -> Bool {
    // C: the music is only lowered when the session is activated with `duckOthers`, so the mixing one
    // is let go first.
    if warm { leaveSilence(for: message) }
    do {
      try session.setCategory(
        .playback,
        mode: .voicePrompt,
        options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers]
      )
      try session.setActive(true)
      return true
    } catch {
      report("audio", message, ["why": "not activated", "code": (error as NSError).code])
      return false
    }
  }

  /// Gives the music back. Right after speaking the system may still say that the session is busy.
  private func deactivate(triesLeft: Int) {
    guard active, current == nil else {
      // When the session could not be activated the engine may still be running on its own. C goes
      // back to its silence all the same.
      if current == nil, !warm { engine?.stop() }
      return warmUp()
    }
    // With audio running, `setActive(false)` stops it and answers that the session is busy.
    engine?.stop()
    do {
      try session.setActive(false, options: .notifyOthersOnDeactivation)
      active = false
      warmUp()
    } catch {
      report("audio", nil, ["why": "not deactivated", "code": (error as NSError).code])
      guard triesLeft > 0 else {
        // Apple: a busy session is made inactive anyway. C has to go on with its silence.
        if variant == .c {
          active = false
          warmUp()
        }
        return
      }
      // Holds on to itself: whoever made it may have let it go, and the music would stay low.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.deactivate(triesLeft: triesLeft - 1) }
    }
  }

  private func sayFields() -> [String: Any?] {
    ["music": music, "focus": active, "vol": Int(session.outputVolume * 100), "out": output()]
  }

  // MARK: - C: the silence

  /// Between messages: a mixing session, which lowers nothing, and the loop.
  private func warmUp() {
    guard variant == .c, let engine, !closed, !warm, current == nil else { return }
    do {
      try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      try session.setActive(true)
      try engine.playSilence()
      warm = true
      report("audio", nil, ["why": "silence playing"])
    } catch {
      report("audio", nil, ["why": "silence not playing", "code": (error as NSError).code])
    }
  }

  /// From the silence to a message. The engine is stopped first, or the session could not be let go.
  private func leaveSilence(for message: Message) {
    warm = false
    engine?.stop()
    do {
      try session.setActive(false)
    } catch {
      report("audio", message, ["why": "silence not deactivated", "code": (error as NSError).code])
    }
  }

  /// After a call or a change of output the loop is put back, or tried again if it had failed, unless
  /// a message is under way: when it ends, the loop comes back anyway. A has nothing of the kind, and B
  /// nothing to put back.
  private func restoreSilence() {
    guard variant == .c, !closed, current == nil else { return }
    warm = false
    engine?.stop()
    warmUp()
  }

  private func listenToTheAudio() {
    let center = NotificationCenter.default
    // A change of output stops the engine by itself, and says so here.
    observers.append(center.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine?.engine, queue: .main
    ) { [weak self] _ in
      guard let self, !self.closed else { return }
      self.report("audio", self.current, ["why": "engine stopped"])
      self.restoreSilence()
    })
    guard variant == .c else { return }
    observers.append(center.addObserver(
      forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
    ) { [weak self] notice in
      let type = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      guard let self, !self.closed, type == AVAudioSession.InterruptionType.ended.rawValue else { return }
      self.restoreSilence()
    })
  }

  // MARK: - B and C: the words as ordinary audio

  /// The synthesiser writes the words into buffers, which the engine plays as they come.
  private func render(_ utterance: AVSpeechUtterance, of message: Message) {
    let job = Rendering(message)
    rendering = job
    let converter = Converter()
    synthesizer.write(utterance) { [weak self] buffer in
      // On the synthesiser's thread, which the documentation does not name. The samples are copied
      // here, before the synthesiser can use the buffer again.
      let piece = converter.piece(of: buffer)
      DispatchQueue.main.async { self?.onPiece(piece, of: job) }
    }
    watch(job)
  }

  private func onPiece(_ piece: Piece, of job: Rendering) {
    guard rendering === job, let engine else { return }
    switch piece {
    case let .wrong(why, code):
      fail(job, why, code: code)

    case .end:
      job.rendered = true
      guard job.scheduled > 0 else { return fail(job, "nothing rendered") }
      watch(job)
      finishIfPlayed(job)

    case let .sound(buffer, rendered):
      // A buffer of another format than the player's connection stops the app with an exception.
      if job.scheduled > 0, !engine.fits(buffer.format) { return fail(job, "format changed") }
      do {
        try engine.play(buffer.format)
      } catch {
        return fail(job, "engine not started", code: (error as NSError).code)
      }
      job.scheduled += 1
      job.seconds += Double(buffer.frameLength) / buffer.format.sampleRate
      engine.schedule(buffer) { [weak self] in
        DispatchQueue.main.async { [weak self] in self?.onPlayed(job) }
      }
      if job.startedAt == nil {
        // When it starts to sound, as A's `didStart`, so that the delays of the variants compare.
        job.startedAt = DispatchTime.now()
        report("say", job.message, sayFields().merging(["format": rendered]) { own, _ in own })
      }
      watch(job)
    }
  }

  private func onPlayed(_ job: Rendering) {
    guard rendering === job else { return }
    job.played += 1
    finishIfPlayed(job)
  }

  /// `said` when the last buffer has been played, which is later than the end of the rendering.
  private func finishIfPlayed(_ job: Rendering) {
    guard job.rendered, job.played == job.scheduled, let engine else { return }
    // The handler is also called when the player is stopped, and then not all of it sounded.
    guard engine.isPlaying else { return fail(job, "audio stopped") }
    report("said", job.message, [:])
    rendering = nil
    current = nil
    next()
  }

  private func fail(_ job: Rendering, _ why: String, code: Int? = nil) {
    // First: what the stopped player says from now on belongs to no message.
    rendering = nil
    synthesizer.stopSpeaking(at: .immediate)
    engine?.stopSpeech()
    // Enough to tell a voice that never ended from one that stopped halfway.
    report("sayfail", job.message, [
      "why": why, "code": code, "scheduled": job.scheduled, "played": job.played,
      "rendered": job.rendered, "ms": Int(job.seconds * 1000),
    ])
    current = nil
    next()
  }

  /// Gives the message up if it has not ended the margin after the sound it has so far would have.
  private func watch(_ job: Rendering) {
    job.alarm += 1
    let alarm = job.alarm
    let sounded = job.startedAt.map { Double(DispatchTime.now().uptimeNanoseconds - $0.uptimeNanoseconds) / 1e9 } ?? 0
    let left = max(0, job.seconds - sounded) + Self.marginS
    DispatchQueue.main.asyncAfter(deadline: .now() + left) { [weak self] in
      guard let self, self.rendering === job, job.alarm == alarm else { return }
      self.fail(job, job.startedAt == nil ? "nothing rendered in time" : "no end")
    }
  }

  // MARK: - A: AVSpeechSynthesizerDelegate

  func speechSynthesizer(_: AVSpeechSynthesizer, didStart _: AVSpeechUtterance) {
    onMain { speaker, message in speaker.report("say", message, speaker.sayFields()) }
  }

  func speechSynthesizer(_: AVSpeechSynthesizer, didFinish _: AVSpeechUtterance) {
    onMain { speaker, message in
      speaker.report("said", message, [:])
      speaker.current = nil
      speaker.next()
    }
  }

  func speechSynthesizer(_: AVSpeechSynthesizer, didCancel _: AVSpeechUtterance) {
    onMain { speaker, message in
      speaker.report("sayfail", message, ["why": "cancelled"])
      speaker.current = nil
      speaker.next()
    }
  }

  // A developer reports that the voice stops when the phone is locked and goes on when it is unlocked
  // (https://developer.apple.com/forums/thread/849627). These two would show it.
  func speechSynthesizer(_: AVSpeechSynthesizer, didPause _: AVSpeechUtterance) {
    onMain { speaker, message in speaker.report("audio", message, ["why": "voice paused"]) }
  }

  func speechSynthesizer(_: AVSpeechSynthesizer, didContinue _: AVSpeechUtterance) {
    onMain { speaker, message in speaker.report("audio", message, ["why": "voice resumed"]) }
  }

  /// The documentation does not say on which thread the delegate is called.
  private func onMain(_ then: @escaping (Speaker, Message) -> Void) {
    DispatchQueue.main.async { [weak self] in
      guard let self, let message = self.current else { return }
      then(self, message)
    }
  }

  private func output() -> String {
    switch session.currentRoute.outputs.first?.portType {
    case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: return "bluetooth"
    case .headphones, .usbAudio: return "wire"
    default: return "speaker"
    }
  }
}

/// B and C: what is known of the message whose sound is being made. Main thread only.
private final class Rendering {
  let message: Message
  var scheduled = 0
  var played = 0
  /// The synthesiser has given its last, empty buffer.
  var rendered = false
  /// When the first buffer began to play.
  var startedAt: DispatchTime?
  /// How long the buffers given to the player last.
  var seconds = 0.0
  var alarm = 0

  init(_ message: Message) {
    self.message = message
  }
}

/// What a buffer of the synthesiser comes to.
private enum Piece {
  /// The buffer to play, and what the synthesiser gave, as `22050 Hz 1 ch int16 interleaved`.
  case sound(AVAudioPCMBuffer, rendered: String)
  /// The empty buffer with which the synthesiser ends an utterance.
  case end
  case wrong(String, code: Int?)
}

/// Copies what the synthesiser renders into the engine's own kind of samples (32-bit float, one buffer
/// per channel), at the synthesiser's rate and channels: `convert(to:from:)` does not change the rate,
/// and the player takes buffers at the rate of its connection. The mixer it feeds does the resampling.
/// Used on the synthesiser's thread only.
private final class Converter {
  private var converter: AVAudioConverter?

  func piece(of buffer: AVAudioBuffer) -> Piece {
    guard let input = buffer as? AVAudioPCMBuffer else { return .wrong("not PCM", code: nil) }
    guard input.frameLength > 0 else { return .end }
    let from = input.format
    guard let to = AVAudioFormat(standardFormatWithSampleRate: from.sampleRate, channels: from.channelCount) else {
      return .wrong("no format to play", code: nil)
    }
    if converter?.inputFormat != from { converter = AVAudioConverter(from: from, to: to) }
    guard let converter, let output = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: input.frameLength) else {
      return .wrong("not converted", code: nil)
    }
    do {
      try converter.convert(to: output, from: input)
    } catch {
      return .wrong("not converted", code: (error as NSError).code)
    }
    // At the same rate as many frames come out as go in. Set in case the call leaves it unset.
    output.frameLength = input.frameLength
    return .sound(output, rendered: Self.name(of: from))
  }

  private static func name(of format: AVAudioFormat) -> String {
    let samples: String
    switch format.commonFormat {
    case .pcmFormatFloat32: samples = "float32"
    case .pcmFormatFloat64: samples = "float64"
    case .pcmFormatInt16: samples = "int16"
    case .pcmFormatInt32: samples = "int32"
    default: samples = "other"
    }
    return "\(Int(format.sampleRate)) Hz \(format.channelCount) ch \(samples)\(format.isInterleaved ? " interleaved" : "")"
  }
}

/// B and C: an `AVAudioEngine` that plays the synthesiser's buffers, and C's silence. Main thread only.
private final class Engine {
  let engine = AVAudioEngine()
  private let speech = AVAudioPlayerNode()
  private let silence: AVAudioPlayerNode?
  /// One second of nothing, played over and over.
  private let quiet: AVAudioPCMBuffer?
  /// The format with which `speech` is connected to the mixer.
  private var connected: AVAudioFormat?

  init(silence wanted: Bool) {
    engine.attach(speech)
    guard
      wanted,
      let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100),
      let samples = buffer.floatChannelData
    else {
      silence = nil
      quiet = nil
      return
    }
    buffer.frameLength = buffer.frameCapacity
    // Nothing says that a new buffer is empty.
    samples[0].update(repeating: 0, count: Int(buffer.frameLength))
    let node = AVAudioPlayerNode()
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: format)
    silence = node
    quiet = buffer
  }

  /// The speech is playing on a running engine.
  var isPlaying: Bool { engine.isRunning && speech.isPlaying }

  func fits(_ format: AVAudioFormat) -> Bool { connected == format }

  /// Gets the speech player playing, connected with the format of the buffers it is going to get.
  func play(_ format: AVAudioFormat) throws {
    if connected != format {
      stop()
      engine.disconnectNodeOutput(speech)
      engine.connect(speech, to: engine.mainMixerNode, format: format)
      connected = format
    }
    try start()
    if !speech.isPlaying { speech.play() }
  }

  func schedule(_ buffer: AVAudioPCMBuffer, then: @escaping @Sendable () -> Void) {
    speech.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in then() }
  }

  func playSilence() throws {
    guard let silence, let quiet else { return }
    silence.stop()
    try start()
    silence.scheduleBuffer(quiet, at: nil, options: .loops)
    silence.play()
  }

  /// Unschedules what is left of the speech. Its handlers are called.
  func stopSpeech() {
    speech.stop()
  }

  func stop() {
    speech.stop()
    silence?.stop()
    engine.stop()
  }

  private func start() throws {
    guard !engine.isRunning else { return }
    engine.prepare()
    try engine.start()
  }
}
