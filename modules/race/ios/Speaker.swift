import AVFoundation

/// What the voice asks for each time it is free, and what it tells back. Called on the main thread.
protocol Script: AnyObject {
  func ready() -> Bool
  /// Whether `next` would be a cheer, whose recording is opened before the music is lowered for it.
  func isCheerNext() -> Bool
  func next() -> Speech?
  /// It sounds from now on: of a cheer, the recording, and not who it is of.
  func began()
  func ended()
  func failed()
  /// The headphones, «Silenciar» or a call have stopped it.
  func stopped()
  /// Whether the cheer that sounds has to stop now, for something that cannot wait for its end. Then it is `cut`.
  func givesWay() -> Bool
  func cut()
}

extension Script {
  func givesWay() -> Bool { false }

  func cut() { stopped() }
}

/// One sentence and no more: «Probar la voz», a test cheer, and the goodbye of a race that ends by itself.
/// `then` gets `said` or `failed`, once.
final class OneSentence: Script {
  /// For a voice that never answers. In the middle of a call it would wait for its end.
  static let longestS = 20.0

  /// Whoever makes it keeps it here, and has to close it.
  var speaker: Speaker?
  private let text: String
  private let cheer: Cheer?
  private var given = false
  private var over = false
  private(set) var begun = false
  private let then: (String) -> Void

  init(_ text: String, cheer: Cheer? = nil, then: @escaping (String) -> Void) {
    self.text = text
    self.cheer = cheer
    self.then = then
  }

  func ready() -> Bool { !given }

  func isCheerNext() -> Bool { !given && cheer != nil }

  func next() -> Speech? {
    given = true
    return Speech(what: cheer == nil ? .message : .cheer, text: text, message: nil, cheer: cheer)
  }

  func began() { begun = true }

  func ended() { finish("said") }

  func failed() { finish("failed") }

  func stopped() { finish("failed") }

  private func finish(_ how: String) {
    guard !over else { return }
    over = true
    then(how)
  }
}

/// How the voice is made to sound. «Detalles» chooses one and every line the voice writes says which, so
/// that one build can try the three with the screen locked.
enum VoiceVariant: String {
  /// The synthesiser speaks by itself, through the app's own audio session.
  case a = "A"
  /// The synthesiser renders the words into buffers (`write(_:toBufferCallback:)`) and an
  /// `AVAudioEngine` plays them, as any other audio.
  case b = "B"
  /// B, and between messages a silent loop that mixes with the music and keeps the session active for
  /// the whole race.
  case c = "C"
}

/// Says what its script gives it, one thing at a time, with the Spanish voice of the iPhone, and lowers the
/// music while it speaks. Which thing, and whether it is still worth saying, is the script's business.
/// Only used from the main thread.
///
/// The session follows what Apple says for apps that speak now and then over other people's music
/// (`duckOthers` and `interruptSpokenAudioAndMixWithOthers`): active only while a message sounds,
/// because the music stays low for as long as it is active. In C it is active between messages too,
/// but mixing, without lowering anything.
///
/// The variant only changes how the sound is made. The rest is the same for the three.
///
/// A cheer is who it is of, said by the voice, and then its recording: one thing for the music, which comes back
/// at the end. The recording sounds in the same way in the three, through an `AVAudioPlayer` on the same session.
///
/// `ios-tests/check-speaker.sh` runs this file on Linux against stand-ins for Apple's frameworks: that
/// proves the bookkeeping, not that iOS behaves like them.
///
/// `report` gets what happens, to be logged: `voice`, `say`, `said`, `sayfail` and `audio`, and `play`, `played`
/// and `playfail` for the recording of a cheer.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
  typealias Report = (_ event: String, _ speech: Speech?, _ fields: [String: Any?]) -> Void

  /// B and C: a message that has not ended this long after the end of the sound it has been given is
  /// abandoned, so that one stuck message does not silence the rest of the race.
  private static let marginS = 10.0
  /// A: one that does not start, or does not end once started, in this long.
  private static let silentVoiceS = 30.0
  /// The server takes no recording longer than 15.5 s.
  static let longestSoundS = 16.0
  private static let longestOpeningS = 5.0
  /// Not at once: the audio may be coming back.
  private static let againS = 1.0
  /// In a call, or something like it. When it ends iOS says so, but not always.
  private static let callS = 15.0

  /// Who has the session active. There is only one session: what a closed speaker still had to do with it
  /// must not take it from the one that came after.
  private weak static var owner: Speaker?

  let variant: VoiceVariant
  private var synthesizer = AVSpeechSynthesizer()
  private var voice = Speaker.spanish()
  private let session = AVAudioSession.sharedInstance()
  private weak var script: Script?
  private let report: Report
  private let sounds: CheerSounds
  /// B and C.
  private var engine: Engine?

  private var current: Speech?
  /// A: what is being said. A late word about an earlier one is not about it.
  private var utterance: AVSpeechUtterance?
  private var begun = false
  /// The recording of the cheer that is being announced, or that sounds since `soundSince`.
  private var sound: AVAudioPlayer?
  private var soundSince: DispatchTime?
  private var alarm = 0
  private var musicBefore = false
  private var active = false
  private var closed = false
  /// Something with more right to the audio, a call, has it. What waits goes on waiting, and expires in its time.
  private var held = false
  private var retry: DispatchWorkItem?
  /// B and C: the message whose sound is being made, which tells its callbacks from a former one's.
  private var rendering: Rendering?
  /// C: the silent loop is playing, on a session that mixes.
  private var warm = false
  /// C: that the loop does not play is written once, and not each time that it is tried.
  private var toldCold = false
  private var observers: [NSObjectProtocol] = []
  private var engineObserver: NSObjectProtocol?

  init(variant: VoiceVariant, script: Script, sounds: CheerSounds, report: @escaping Report) {
    self.variant = variant
    self.script = script
    self.sounds = sounds
    self.report = { event, speech, fields in
      report(event, speech, fields.merging(["variant": variant.rawValue]) { own, _ in own })
    }
    engine = Self.engine(for: variant)
    super.init()
    setUp()
    listenToTheAudio()
    // At «Empezar», with the app in front.
    warmUp()
  }

  private static func engine(for variant: VoiceVariant) -> Engine? {
    variant == .a ? nil : Engine(silence: variant == .c)
  }

  private func setUp() {
    // The app's own session, and not one of the system's, so that `audio` in UIBackgroundModes covers it.
    synthesizer.usesApplicationAudioSession = true
    // Only A listens to it. In B and C what counts is what the engine plays, and a `didFinish` there
    // would start the next message while this one still sounds.
    if variant == .a { synthesizer.delegate = self }
    engine.map(listen)
    report("voice", nil, ["ok": voice != nil, "name": voice?.identifier, "why": voice == nil ? "no Spanish voice" : nil])
  }

  /// A voice that does not answer is not going to: what makes the sound is thrown away and made again, as
  /// Kotlin connects again. Nothing of a message is under way.
  private func rebuild() {
    synthesizer.delegate = nil
    engine?.stop()
    warm = false
    synthesizer = AVSpeechSynthesizer()
    voice = Self.spanish()
    engine = Self.engine(for: variant)
    setUp()
  }

  /// The voices that iOS gives to an app are the ones it has on the phone: none needs the network.
  private static func spanish() -> AVSpeechSynthesisVoice? {
    AVSpeechSynthesisVoice(language: "es-ES") ?? AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix("es") }
  }

  var isIdle: Bool { current == nil }

  /// Whether other music sounds. While the voice itself does, what was true before it.
  var music: Bool { current == nil ? session.isOtherAudioPlaying : musicBefore }

  /// There may be something to say. Called as often as wanted.
  func wake() {
    guard !closed else { return }
    if let speech = current, speech.cheer != nil, script?.givesWay() == true {
      return onFailed(speech, "somebody at 50 m", ofSound: true, tell: { $0.cut() })
    }
    guard current == nil else { return }
    guard let script, script.ready() else { return deactivate(triesLeft: 3) }
    guard !held else { return }
    // Asked before activating: afterwards the music is already low.
    if !active { musicBefore = session.isOtherAudioPlaying }
    guard script.isCheerNext() || lower() else { return }
    guard let speech = script.next() else { return deactivate(triesLeft: 3) }
    current = speech
    begun = false
    // Before anything is heard: one that cannot be played is not announced either.
    if let cheer = speech.cheer { open(cheer, of: speech) } else { say(speech) }
  }

  /// The music goes down. False when a call has the audio, and nothing is to be said.
  private func lower() -> Bool {
    if !active { active = activate() }
    return !held
  }

  private func say(_ speech: Speech) {
    let utterance = AVSpeechUtterance(string: speech.text)
    utterance.voice = voice
    if engine == nil {
      self.utterance = utterance
      watchVoice()
      synthesizer.speak(utterance)
    } else {
      render(utterance, of: speech)
    }
  }

  /// The headphones have gone: a cheer does not go on through the phone's own speaker. A message is over too soon
  /// to matter.
  func unplugged() {
    if let speech = current, speech.cheer != nil { onFailed(speech, "no headphones", ofSound: true, tell: { $0.stopped() }) }
  }

  /// «Silenciar» with a cheer in the middle: it has been heard. One that was only being announced waits.
  func hush() {
    guard let speech = current, speech.cheer != nil else { return }
    soundSince == nil ? onFailed(speech, "muted", ofSound: true, tell: { $0.stopped() }) : onPlayed(speech)
  }

  func close() {
    closed = true
    retry?.cancel()
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    engineObserver.map(NotificationCenter.default.removeObserver)
    engineObserver = nil
    // First: what they say from now on belongs to no message.
    rendering = nil
    utterance = nil
    current = nil
    stopSound()
    synthesizer.stopSpeaking(at: .immediate)
    engine?.stop()
    // The mixing session of C is let go as well.
    if warm {
      warm = false
      active = true
    }
    deactivate(triesLeft: 3)
  }

  private func later(_ seconds: Double) {
    retry?.cancel()
    let work = DispatchWorkItem { [weak self] in
      self?.held = false
      self?.wake()
    }
    retry = work
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
  }

  // MARK: - How a message goes

  private func onBegan(_ speech: Speech, _ fields: [String: Any?] = [:]) {
    begun = true
    if speech.cheer == nil { script?.began() }
    report("say", speech, sayFields().merging(fields) { _, new in new })
  }

  private func onEnded(_ speech: Speech) {
    if speech.cheer != nil {
      report("said", speech, [:])
      return play(speech)
    }
    script?.ended()
    report("said", speech, [:])
    forget()
    wake()
  }

  /// The script decides whether it is worth another try. `broken`: it would fail in the same way. `ofSound`: there
  /// is nothing wrong with the voice, and the log does not say `sayfail`. `tell`: what the script hears of it.
  private func onFailed(
    _ speech: Speech, _ why: String, _ fields: [String: Any?] = [:], broken: Bool = false, ofSound: Bool = false, tell: (Script) -> Void = { $0.failed() }
  ) {
    let ofSound = ofSound || soundSince != nil
    let started = ofSound ? soundSince != nil : begun
    forget()
    synthesizer.stopSpeaking(at: .immediate)
    engine?.stopSpeech()
    script.map(tell)
    report(ofSound ? "playfail" : "sayfail", speech, fields.merging(["why": why, "started": started]) { own, _ in own })
    if broken { rebuild() }
    // The music comes back meanwhile.
    deactivate(triesLeft: 3)
    if !held { later(Self.againS) }
  }

  private func forget() {
    rendering = nil
    utterance = nil
    current = nil
    stopSound()
    alarm += 1
  }

  // MARK: - The recording of a cheer

  /// Gets it ready, and then its sender is announced. It is a matter of milliseconds, but the file is somebody else's: the
  /// first time it is opened on another thread, and not waited for for ever. Then again on this one: no document says on
  /// which thread a player tells its delegate that it has finished.
  private func open(_ cheer: Cheer, of speech: Speech) {
    alarm += 1
    let mine = alarm
    let sounds = sounds
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let data = sounds.read(cheer.id)
      let why = data.map(Self.trouble) ?? "open: no file"
      DispatchQueue.main.async { [weak self] in
        guard let self, self.alarm == mine, self.current != nil else { return }
        self.alarm += 1
        if let why { return self.onFailed(speech, why, ofSound: true) }
        guard self.lower() else { return self.onFailed(speech, "interrupted", ofSound: true, tell: { $0.stopped() }) }
        guard let sound = data.flatMap({ try? AVAudioPlayer(data: $0) }), sound.prepareToPlay() else {
          return self.onFailed(speech, "open: not prepared", ofSound: true)
        }
        sound.delegate = self
        self.sound = sound
        self.say(speech)
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.longestOpeningS) { [weak self] in
      guard let self, self.alarm == mine, self.current != nil else { return }
      self.onFailed(speech, "open: too long", ofSound: true)
    }
  }

  /// Why it cannot be played, or nil. Not `prepareToPlay`, which activates the session and lowers the music.
  private static func trouble(_ data: Data) -> String? {
    do {
      _ = try AVAudioPlayer(data: data)
      return nil
    } catch {
      return "open: \((error as NSError).code)"
    }
  }

  private func play(_ speech: Speech) {
    // Whatever the voice still says of the sentence is of no interest.
    utterance = nil
    rendering = nil
    alarm += 1
    let mine = alarm
    // Written down before the first sound: if the app dies in the middle, it does not sound twice.
    script?.began()
    soundSince = .now()
    guard let sound, sound.play() else { return onFailed(speech, "it does not play") }
    report("play", speech, sayFields())
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.longestSoundS) { [weak self] in
      guard let self, self.alarm == mine, let sound = self.sound else { return }
      sound.currentTime > 0 ? self.onPlayed(speech) : self.onFailed(speech, "it does not sound")
    }
  }

  private func onPlayed(_ speech: Speech) {
    script?.ended()
    let ms = soundSince.map { Int((DispatchTime.now().uptimeNanoseconds - $0.uptimeNanoseconds) / 1_000_000) }
    report("played", speech, ["ms": ms])
    forget()
    wake()
  }

  private func stopSound() {
    sound?.delegate = nil
    sound?.stop()
    sound = nil
    soundSince = nil
  }

  /// `false`: what is in the file could not be played to its end.
  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully ok: Bool) {
    onMain(player) { speaker, speech in ok ? speaker.onPlayed(speech) : speaker.onFailed(speech, "not played to the end") }
  }

  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    onMain(player) { speaker, speech in speaker.onFailed(speech, "decode \((error as NSError?)?.code ?? 0)") }
  }

  private func onMain(_ player: AVAudioPlayer, _ then: @escaping (Speaker, Speech) -> Void) {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.sound === player, let speech = self.current else { return }
      then(self, speech)
    }
  }

  // MARK: - The session

  /// Whether the music is low. When it is not, the message is said all the same: better over the music
  /// than not at all. Only a call makes it wait.
  private func activate() -> Bool {
    // C: the music is only lowered when the session is activated with `duckOthers`, so the mixing one
    // is let go first.
    if warm { leaveSilence() }
    do {
      try session.setCategory(
        .playback,
        mode: .voicePrompt,
        options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers]
      )
      try session.setActive(true)
      Self.owner = self
      return true
    } catch {
      let code = (error as NSError).code
      report("audio", nil, ["why": "not activated", "code": code])
      if code == Self.insufficientPriority || code == Self.cannotInterruptOthers { hold() }
      return false
    }
  }

  private static let insufficientPriority = AVAudioSession.ErrorCode.insufficientPriority.rawValue
  private static let cannotInterruptOthers = AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue

  private func hold() {
    held = true
    later(Self.callS)
  }

  /// Gives the music back. Right after speaking the system may still say that the session is busy.
  private func deactivate(triesLeft: Int) {
    // Another speaker has the session now, and lets it go when it is done.
    if let owner = Self.owner, owner !== self { active = false }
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
      Self.owner = nil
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
    ["music": music, "focus": active, "vol": Int(session.outputVolume * 100), "out": session.output]
  }

  // MARK: - C: the silence

  /// Between messages: a mixing session, which lowers nothing, and the loop.
  private func warmUp() {
    // The engine is asked too: something may have stopped it without telling.
    guard variant == .c, let engine, !closed, !held, !(warm && engine.isSilencePlaying), current == nil else { return }
    warm = false
    do {
      try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      try session.setActive(true)
      Self.owner = self
      try engine.playSilence()
      warm = true
      toldCold = false
      report("audio", nil, ["why": "silence playing"])
    } catch {
      guard !toldCold else { return }
      toldCold = true
      report("audio", nil, ["why": "silence not playing", "code": (error as NSError).code])
    }
  }

  /// From the silence to a message. The engine is stopped first, or the session could not be let go.
  private func leaveSilence() {
    warm = false
    engine?.stop()
    do {
      try session.setActive(false)
    } catch {
      report("audio", nil, ["why": "silence not deactivated", "code": (error as NSError).code])
    }
  }

  /// After a call or a change of output the loop is put back, unless a message is under way: when it
  /// ends, the loop comes back anyway. A has nothing of the kind, and B nothing to put back.
  private func restoreSilence() {
    guard variant == .c, !closed, current == nil else { return }
    warm = false
    engine?.stop()
    warmUp()
  }

  /// A change of output stops the engine by itself, and says so here.
  private func listen(to engine: Engine) {
    let center = NotificationCenter.default
    engineObserver.map(center.removeObserver)
    engineObserver = center.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine.engine, queue: .main
    ) { [weak self] _ in
      guard let self, !self.closed else { return }
      self.report("audio", self.current, ["why": "engine stopped"])
      self.restoreSilence()
    }
  }

  private func listenToTheAudio() {
    let center = NotificationCenter.default
    // Apple: every audio object made before it is dead, and the session has lost its settings.
    observers.append(center.addObserver(
      forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
    ) { [weak self] _ in
      guard let self, !self.closed else { return }
      self.onReset()
    })
    observers.append(center.addObserver(
      forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
    ) { [weak self] notice in
      let type = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      guard let self, !self.closed else { return }
      if type == AVAudioSession.InterruptionType.ended.rawValue { self.onCallOver() } else { self.onCall() }
    })
  }

  /// iOS has already stopped the sound and taken the session.
  private func onCall() {
    report("audio", current, ["why": "interrupted"])
    active = false
    warm = false
    hold()
    if let speech = current { onFailed(speech, "interrupted", tell: { $0.stopped() }) }
  }

  private func onReset() {
    report("audio", current, ["why": "media services reset"])
    active = false
    if let speech = current { return onFailed(speech, "media services reset", broken: true) }
    rebuild()
    warmUp()
    wake()
  }

  private func onCallOver() {
    report("audio", nil, ["why": "interruption over"])
    held = false
    retry?.cancel()
    restoreSilence()
    wake()
  }

  // MARK: - B and C: the words as ordinary audio

  /// The synthesiser writes the words into buffers, which the engine plays as they come.
  private func render(_ utterance: AVSpeechUtterance, of speech: Speech) {
    let job = Rendering(speech)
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
        onBegan(job.speech, ["format": rendered])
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
    onEnded(job.speech)
  }

  private func fail(_ job: Rendering, _ why: String, code: Int? = nil, broken: Bool = false) {
    // Enough to tell a voice that never ended from one that stopped halfway.
    onFailed(job.speech, why, [
      "code": code, "scheduled": job.scheduled, "played": job.played, "rendered": job.rendered, "ms": Int(job.seconds * 1000),
    ], broken: broken)
  }

  /// Gives the message up if it has not ended the margin after the sound it has so far would have.
  private func watch(_ job: Rendering) {
    job.alarm += 1
    let alarm = job.alarm
    let sounded = job.startedAt.map { Double(DispatchTime.now().uptimeNanoseconds - $0.uptimeNanoseconds) / 1e9 } ?? 0
    let left = max(0, job.seconds - sounded) + Self.marginS
    DispatchQueue.main.asyncAfter(deadline: .now() + left) { [weak self] in
      guard let self, self.rendering === job, job.alarm == alarm else { return }
      self.fail(job, job.startedAt == nil ? "nothing rendered in time" : "no end", broken: true)
    }
  }

  // MARK: - A: AVSpeechSynthesizerDelegate

  func speechSynthesizer(_: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
    onMain(utterance) { speaker, speech in
      speaker.watchVoice()
      speaker.onBegan(speech)
    }
  }

  func speechSynthesizer(_: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    onMain(utterance) { speaker, speech in speaker.onEnded(speech) }
  }

  func speechSynthesizer(_: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    onMain(utterance) { speaker, speech in speaker.onFailed(speech, "cancelled") }
  }

  // A developer reports that the voice stops when the phone is locked and goes on when it is unlocked
  // (https://developer.apple.com/forums/thread/849627). These two would show it.
  func speechSynthesizer(_: AVSpeechSynthesizer, didPause utterance: AVSpeechUtterance) {
    onMain(utterance) { speaker, speech in speaker.report("audio", speech, ["why": "voice paused"]) }
  }

  func speechSynthesizer(_: AVSpeechSynthesizer, didContinue utterance: AVSpeechUtterance) {
    onMain(utterance) { speaker, speech in speaker.report("audio", speech, ["why": "voice resumed"]) }
  }

  /// The documentation does not say on which thread the delegate is called.
  private func onMain(_ utterance: AVSpeechUtterance, _ then: @escaping (Speaker, Speech) -> Void) {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.utterance === utterance, let speech = self.current else { return }
      then(self, speech)
    }
  }

  /// A voice that does not answer must not hold the music down, nor the messages that come after.
  private func watchVoice() {
    alarm += 1
    let mine = alarm
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.silentVoiceS) { [weak self] in
      guard let self, self.alarm == mine, let speech = self.current else { return }
      self.onFailed(speech, "no answer from the voice", broken: true)
    }
  }
}

extension AVAudioSession {
  /// Where the voice comes out: `bluetooth`, `wire`, `other` (a car, a television) or `speaker`, the phone's own.
  var output: String {
    switch currentRoute.outputs.first?.portType {
    case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: return "bluetooth"
    case .headphones, .usbAudio: return "wire"
    case .builtInSpeaker, .builtInReceiver, nil: return "speaker"
    default: return "other"
    }
  }
}

/// B and C: what is known of the message whose sound is being made. Main thread only.
private final class Rendering {
  let speech: Speech
  var scheduled = 0
  var played = 0
  /// The synthesiser has given its last, empty buffer.
  var rendered = false
  /// When the first buffer began to play.
  var startedAt: DispatchTime?
  /// How long the buffers given to the player last.
  var seconds = 0.0
  var alarm = 0

  init(_ speech: Speech) {
    self.speech = speech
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

  var isSilencePlaying: Bool { engine.isRunning && silence?.isPlaying == true }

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
