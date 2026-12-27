import AVFoundation
import CoreLocation
import Network
import UIKit
import UserNotifications

/// The part that works during the race: the twin of `RaceService.kt`. Only used from the main thread.
///
/// iOS suspends an app soon after the screen is locked, unless it is receiving its location. So the
/// location is asked for, roughly and without looking at it, just to go on running: see
/// https://developer.apple.com/documentation/corelocation/handling-location-updates-in-the-background
/// Where the phone is is never kept nor sent.
final class RaceRunner: NSObject, CLLocationManagerDelegate, Script {
  static let shared = RaceRunner()

  private static let gapMs = 10_000
  private static let batteryMs = 60_000
  /// The session's own limit is ten seconds. This one is for a call that never comes back.
  private static let longestS = 12.0

  private let store = RaceStore()
  private let manager = CLLocationManager()
  private let network = NWPathMonitor()

  /// A `CLBackgroundActivitySession`, which only exists since iOS 17. Letting it go ends it.
  private var background: AnyObject?
  private var log: RaceLog?
  private var rules = RaceRules(at: 0)
  private var savedRules = Data()
  private var speaker: Speaker?
  /// What says that the race has ended by itself, once it has.
  private var goodbye: OneSentence?
  private var voice = VoiceHealth()
  /// Nil until the phone's safe has given the key.
  private var exchange: Exchange?
  private var waitingForPermission = false
  private var running = false

  /// The call under way and its number. A late answer to an earlier one is not its.
  private var call: URLSessionTask?
  private var number = 0
  /// What it carries.
  private var told = Told(reports: [], cheers: [])
  private lazy var fetch = CheerFetch(RaceStore.sounds) { [weak self] in self?.onSound($0, $1, $2) }
  /// The cheers that the log already has.
  private var listed = Set<Int>()
  private var nextTurn: DispatchWorkItem?

  private var turnedAt = 0
  private var loopEndedAt = 0
  private var asleepBefore = 0
  private var answeredAt = 0
  private var batteryAt = 0
  private var fixes = 0

  private override init() {
    super.init()
    manager.delegate = self
    listenToThePhone()
    readPhone()
  }

  // MARK: - From the screen

  func start() {
    guard !running, !waitingForPermission, store.session != nil else { return }
    store.begin()
    RaceStatus.shared.change { $0.racing = true }
    guard manager.authorizationStatus == .notDetermined else { return work(resumed: false) }
    waitingForPermission = true
    manager.requestWhenInUseAuthorization()
  }

  /// «Terminar».
  func stop() {
    if running {
      saving { rules.finish(at: BootClock.elapsed()) }
      store.end()
      log?.write("stop", ["why": "asked", "s": serverTime()])
      shut()
    } else if store.running {
      let rules = RaceRules(at: BootClock.elapsed(), saved: store.rules)
      rules.finish(at: BootClock.elapsed())
      store.rules = rules.saved()
      store.end()
      note("stop", ["why": "asked, but it was already dead"])
      waitingForPermission = false
      RaceStatus.shared.change { $0.racing = false }
    }
    // At once: the copilot sees that he has stopped, and not that nothing is heard from the phone.
    Linked.shared.ask()
  }

  func repeatLast() {
    guard running else { return }
    log?.write("tap", ["is": "repeat"])
    _ = rules.repeatLast()
    speaker?.wake()
  }

  /// Zero minutes brings the voice back.
  func mute(minutes: Int) {
    guard running else { return }
    log?.write("tap", ["is": minutes > 0 ? "mute" : "unmute", "minutes": minutes])
    saving { minutes > 0 ? rules.mute(at: BootClock.elapsed(), ms: minutes * 60_000) : rules.unmute() }
    if minutes > 0 { speaker?.hush() }
    speaker?.wake()
  }

  func askForLocation() {
    if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
  }

  /// Another way of speaking, chosen in the middle of a race, from the next message on.
  func changeVoice() {
    guard running, let speaker, speaker.isIdle, speaker.variant != store.variant else { return }
    speaker.close()
    self.speaker = makeSpeaker()
  }

  /// iOS closed the app in the middle of the race, and it can only be opened by hand: it goes on from here.
  func goOn() {
    guard store.running, !running, !waitingForPermission else { return }
    note("found dead")
    work(resumed: true)
  }

  private func note(_ event: String, _ fields: [String: Any?] = [:]) {
    store.logFile.flatMap(RaceLog.init)?.write(event, fields)
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    readPhone()
    if waitingForPermission, manager.authorizationStatus != .notDetermined {
      waitingForPermission = false
      work(resumed: false)
    } else if running {
      stayAwake()
    }
  }

  private var mayLocate: Bool {
    manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
  }

  // MARK: - The race

  private func work(resumed: Bool) {
    letGo()
    log = store.logFile.flatMap(RaceLog.init)
    exchange = nil
    voice = VoiceHealth()
    running = true
    let now = BootClock.elapsed()
    loopEndedAt = now
    asleepBefore = BootClock.asleep()
    answeredAt = now
    batteryAt = 0
    savedRules = Data()
    listed = []

    log?.write(resumed ? "restart" : "start", ["variant": store.variant.rawValue])
    log?.write("phone", [
      "model": "Apple \(UIDevice.current.model)", "system": Phone.system, "app": Phone.version, "saver": Phone.isSaving,
    ])
    rules = RaceRules(at: now, saved: store.rules) { [weak self] report, isCheer in
      self?.log?.write("done", [isCheer ? "cheer" : "id": report.id, "state": report.state, "lag": report.lag])
    }
    RaceStatus.shared.change {
      $0.racing = true
      $0.answers = nil
      $0.answeredAt = nil
      $0.silentFrom = now
      $0.voiceFails = false
    }
    save()
    speaker = makeSpeaker()
    stayAwake()
    turn()
  }

  private func makeSpeaker() -> Speaker {
    Speaker(variant: store.variant, script: self, sounds: RaceStore.sounds) { [weak self] event, speech, fields in self?.onVoice(event, speech, fields) }
  }

  private func stayAwake() {
    guard mayLocate else {
      log?.write("location", ["is": "denied"])
      return
    }
    // A fix a hundred metres wide is enough to stay awake. It must not pause by itself: iOS does not
    // start it again on its own.
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    manager.distanceFilter = kCLDistanceFilterNone
    manager.activityType = .fitness
    manager.pausesLocationUpdatesAutomatically = false
    manager.allowsBackgroundLocationUpdates = true
    manager.showsBackgroundLocationIndicator = true
    // Both the session and the updates have to begin with the app in the foreground.
    if #available(iOS 17.0, *), background == nil { background = CLBackgroundActivitySession() }
    manager.startUpdatingLocation()
  }

  /// Only counted: that they come is what says that the app is awake.
  func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    fixes += locations.count
  }

  func locationManager(_: CLLocationManager, didFailWithError error: Error) {
    log?.write("location", ["code": (error as NSError).code])
  }

  // MARK: - The loop

  private func turn() {
    guard running else { return }
    turnedAt = BootClock.elapsed()
    let idle = turnedAt - loopEndedAt
    if idle > rules.every * 1000 + Self.gapMs { log?.write("asleep", ["ms": idle, "cpu": BootClock.asleep() - asleepBefore]) }
    if batteryAt == 0 || turnedAt - batteryAt >= Self.batteryMs {
      batteryAt = turnedAt
      writeBattery()
    }

    number += 1
    let mine = number
    exchange = exchange ?? store.exchange()
    guard let exchange else {
      if store.isKeyLost { return over(.unlinked, "no key") }
      return onOutcome(.failed("no key yet"))
    }
    told = rules.batch()
    let status = Phone.status(running: true, music: speaker?.music ?? false)
    call = exchange.ask(Exchange.body(since: rules.since, told: told, status: status)) { [weak self] outcome in
      self?.onAnswered(outcome, mine)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.longestS) { [weak self] in
      guard let self, self.number == mine else { return }
      self.call?.cancel()
      self.onAnswered(.failed("too long"), mine)
    }
  }

  private func onAnswered(_ outcome: Outcome, _ one: Int) {
    guard running, one == number, call != nil else { return }
    call = nil
    onOutcome(outcome)
  }

  private func onOutcome(_ outcome: Outcome) {
    let at = BootClock.elapsed()
    switch outcome {
    case let .answered(answer): onAnswer(answer, at)
    case let .status(code):
      log?.write("req", ["ok": false, "ms": at - turnedAt, "why": "HTTP \(code)"])
      if code == 401 { return over(.unlinked) }
      if code == 410 { return over(.over) }
      // The server will never take these.
      if code == 400 { rules.settled(told) }
    case let .failed(why):
      log?.write("req", ["ok": false, "ms": at - turnedAt, "why": why])
    case .sound, .tooBig: break
    }
    if case .answered = outcome {} else { RaceStatus.shared.change { $0.answers = false } }
    save()
    if case .answered = outcome { bring(fresh: true) }
    changeVoice()
    speaker?.wake()
    loopEndedAt = BootClock.elapsed()
    asleepBefore = BootClock.asleep()
    let left = max(0, rules.every * 1000 - (loopEndedAt - turnedAt))
    let next = DispatchWorkItem { [weak self] in self?.turn() }
    nextTurn = next
    DispatchQueue.main.asyncAfter(wallDeadline: .now() + .milliseconds(left), execute: next)
  }

  private func onAnswer(_ answer: Answer, _ at: Int) {
    let since = rules.since
    rules.answered(sent: turnedAt, at: at, answer)
    rules.settled(told, answer)
    let server = rules.serverTime(at: at)
    if RaceStatus.shared.read().answeredAt == nil { log?.write("base", ["last": since ?? answer.last, "every": rules.every, "s": server]) }
    log?.write("req", ["ok": true, "ms": at - turnedAt, "last": answer.last, "s": server])
    if at - answeredAt > rules.every * 1000 + Self.gapMs { log?.write("gap", ["ms": at - answeredAt]) }
    if let since {
      for message in answer.messages where message.id > since {
        log?.write("msg", ["id": message.id, "p": message.p, "k": message.k, "made": message.made, "s": server])
      }
    }
    if let list = answer.cheers {
      RaceStore.sounds.keepOnly(rules.kept())
      for cheer in list where !cheer.test && listed.insert(cheer.id).inserted {
        log?.write("cheer", ["cheer": cheer.id, "made": cheer.made, "ms": cheer.ms, "s": server])
      }
    }
    answeredAt = at
    RaceStatus.shared.change {
      $0.answeredAt = at
      $0.silentFrom = at
      $0.answers = true
    }
    answer.session.map(store.describe)
  }

  // MARK: - The sounds of the cheers

  /// Asks for the next one that is missing. None is announced before its sound is on the phone.
  private func bring(fresh: Bool) {
    for cheer in rules.toFetch() where RaceStore.sounds.has(cheer.id) { rules.fetched(cheer.id) }
    if let exchange { fetch.go(exchange, rules.toFetch(), fresh: fresh) }
  }

  private func onSound(_ cheer: Cheer, _ outcome: Outcome, _ ms: Int) {
    guard running else { return }
    let isWhole = RaceStore.sounds.has(cheer.id)
    if isWhole { rules.fetched(cheer.id) }
    var why: String?
    var isLost = false
    switch outcome {
    case let .status(code): why = "HTTP \(code)"
    case let .failed(kind):
      why = kind
      isLost = true
    case .tooBig:
      why = "too big"
      rules.unusable(cheer.id)
    case .sound, .answered: break
    }
    if isWhole || why != nil {
      log?.write("sound", ["cheer": cheer.id, "ok": why == nil, "ms": ms, "bytes": RaceStore.sounds.size(cheer.id), "why": why])
    }
    if case .status(401) = outcome { return over(.unlinked) }
    if case .status(410) = outcome { return over(.over) }
    if case .status(404) = outcome { rules.gone(cheer.id) }
    save()
    // Without coverage the others would not come either, and on a slow line the race's own calls go first.
    if !isLost, ms < CheerFetch.quickMs { bring(fresh: false) }
    speaker?.wake()
  }

  /// Before anything sounds: an app that dies goes on from there.
  private func save() {
    let all = rules.saved()
    RaceStatus.shared.change {
      $0.last = rules.last
      $0.mutedUntil = BootClock.elapsed() + rules.mutedFor(at: BootClock.elapsed())
    }
    guard let data = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys]), data != savedRules else { return }
    store.rules = all
    savedRules = data
  }

  private func serverTime() -> Int? { rules.serverTime(at: BootClock.elapsed()) }

  // MARK: - What the voice asks and tells

  /// Only the phone's own speaker: it would talk aloud to everybody around, and in a pocket he would not hear it.
  private var isSpeaker: Bool { Phone.output == "speaker" }

  func ready() -> Bool { saving { rules.ready(at: BootClock.elapsed(), speaker: isSpeaker) } }

  func next() -> Speech? { saving { rules.next(at: BootClock.elapsed(), speaker: isSpeaker) } }

  func began() { saving { rules.began(at: BootClock.elapsed()) } }

  func ended() { saving { rules.ended(at: BootClock.elapsed()) } }

  func failed() { saving { rules.failed(at: BootClock.elapsed()) } }

  func stopped() { saving { rules.stopped(at: BootClock.elapsed()) } }

  func givesWay() -> Bool { rules.givesWay(at: BootClock.elapsed()) }

  func cut() { saving { rules.cut(at: BootClock.elapsed()) } }

  func isCheerNext() -> Bool { rules.isCheerNext(at: BootClock.elapsed(), speaker: isSpeaker) }

  private func saving<T>(_ what: () -> T) -> T {
    defer { save() }
    return what()
  }

  private func onVoice(_ event: String, _ speech: Speech?, _ fields: [String: Any?]) {
    voice.told(event, ok: fields["ok"] as? Bool, why: fields["why"] as? String)
    RaceStatus.shared.change { $0.voiceFails = voice.isBroken }
    let own: [String: Any?] = ["id": speech?.message?.id, "cheer": speech?.cheer?.id, "what": speech?.what.rawValue, "s": serverTime()]
    log?.write(event, fields.merging(own) { _, new in new })
  }

  // MARK: - The end

  private static let noMore = "No te leo más mensajes."

  /// The race ends and nobody has asked for it: the server says that this phone has nothing more to do
  /// here, or its key is lost. He is running and will hear nothing more, so it is told aloud too, if he has
  /// headphones.
  private func over(_ why: RaceStore.End, _ logged: String? = nil) {
    log?.write("stop", ["why": logged ?? why.rawValue])
    store.forget(why)
    let what = why == .unlinked ? "Este móvil ya no está enlazado." : "Esta carrera ya está cerrada."
    tell(what)
    let aloud = !isSpeaker
    stopLoop()
    guard aloud else { return letGo() }
    // The link is already gone: the screen shows it, and another race does not wait for this one's end.
    // Meanwhile the location goes on, or iOS would stop the app before it has spoken.
    let goodbye = OneSentence("\(what) \(Self.noMore)") { [weak self] _ in
      // Later: the voice is still telling it.
      DispatchQueue.main.async { self?.letGo() }
    }
    self.goodbye = goodbye
    goodbye.speaker = Speaker(variant: store.variant, script: goodbye, sounds: RaceStore.sounds) { [weak self] event, _, fields in
      self?.log?.write(event, fields.merging(["what": "goodbye"]) { _, new in new })
    }
    goodbye.speaker?.wake()
    DispatchQueue.main.asyncAfter(deadline: .now() + OneSentence.longestS) { [weak goodbye] in goodbye?.failed() }
  }

  /// Only if the notifications are allowed. They are never asked for: it would be one question more, for this alone.
  private func tell(_ what: String) {
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { settings in
      guard settings.authorizationStatus == .authorized else { return }
      let notice = UNMutableNotificationContent()
      notice.title = what
      notice.body = Self.noMore
      notice.sound = .default
      center.add(UNNotificationRequest(identifier: "stopped", content: notice, trigger: nil))
    }
  }

  private func shut() {
    stopLoop()
    letGo()
  }

  /// From here on nothing more of the race is said, whatever the call under way brings.
  private func stopLoop() {
    running = false
    nextTurn?.cancel()
    call?.cancel()
    call = nil
    fetch.stop()
    speaker?.close()
    speaker = nil
    exchange = nil
    RaceStatus.shared.change {
      $0.racing = false
      $0.silentFrom = nil
      $0.last = nil
      $0.mutedUntil = 0
      $0.voiceFails = false
    }
  }

  /// What the goodbye still needs once the race is over.
  private func letGo() {
    goodbye?.speaker?.close()
    goodbye = nil
    guard !running else { return }
    manager.stopUpdatingLocation()
    if #available(iOS 17.0, *) { (background as? CLBackgroundActivitySession)?.invalidate() }
    background = nil
    log?.sync()
    log = nil
  }

  // MARK: - What the phone does

  private func writeBattery() {
    log?.write("bat", ["pct": Phone.battery, "plugged": Phone.isPlugged, "slept": BootClock.asleep(), "fixes": fixes])
    fixes = 0
    log?.sync()
  }

  /// What the screen shows of the phone and can only be asked for here.
  private func readPhone() {
    let location = mayLocate ? "granted" : manager.authorizationStatus == .notDetermined ? "ask" : "denied"
    RaceStatus.shared.change {
      $0.battery = Phone.battery
      $0.plugged = Phone.isPlugged
      $0.location = location
    }
  }

  private func listenToThePhone() {
    UIDevice.current.isBatteryMonitoringEnabled = true
    on(UIDevice.batteryLevelDidChangeNotification) { $0.readPhone() }
    on(UIDevice.batteryStateDidChangeNotification) { $0.readPhone() }
    on(UIApplication.didBecomeActiveNotification) { $0.readPhone() }
    on(UIApplication.willEnterForegroundNotification) { $0.log?.write("app", ["is": "front"]) }
    on(UIApplication.didEnterBackgroundNotification) { $0.log?.write("app", ["is": "back"]) }
    // The nearest thing to "the screen was locked" that iOS tells, and only on a phone with a code.
    on(UIApplication.protectedDataWillBecomeUnavailableNotification) { $0.log?.write("screen", ["is": "off"]) }
    on(UIApplication.protectedDataDidBecomeAvailableNotification) { $0.log?.write("screen", ["is": "unlocked"]) }
    on(AVAudioSession.routeChangeNotification) { if $0.running, $0.isSpeaker { $0.speaker?.unplugged() } }
    on(.NSProcessInfoPowerStateDidChange) { $0.log?.write("saver", ["on": Phone.isSaving]) }
    network.pathUpdateHandler = { [weak self] path in
      let kind = path.status != .satisfied ? "none" : path.usesInterfaceType(.wifi) ? "wifi" : "mobile"
      self?.log?.write("net", ["is": kind])
    }
    network.start(queue: .main)
  }

  private func on(_ name: Notification.Name, _ then: @escaping (RaceRunner) -> Void) {
    NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
      guard let self else { return }
      then(self)
    }
  }
}
