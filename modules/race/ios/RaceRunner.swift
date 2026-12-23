import AVFoundation
import CoreLocation
import Network
import UIKit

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
  private var exchange: Exchange?
  private var waitingForPermission = false
  private var running = false

  /// The call under way and its number. A late answer to an earlier one is not its.
  private var call: URLSessionTask?
  private var number = 0
  /// How many reports it carries.
  private var told = 0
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
      saving { rules.finish() }
      store.end()
      log?.write("stop", ["why": "asked", "s": serverTime()])
      shut()
    } else if store.running {
      let rules = RaceRules(at: BootClock.elapsed(), saved: store.rules)
      rules.finish()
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
    log = store.logFile.flatMap(RaceLog.init)
    guard let exchange = store.exchange() else {
      log?.write("stop", ["why": "no key"])
      log = nil
      store.forget(.unlinked)
      return RaceStatus.shared.change { $0.racing = false }
    }
    self.exchange = exchange
    running = true
    let now = BootClock.elapsed()
    loopEndedAt = now
    asleepBefore = BootClock.asleep()
    answeredAt = now
    batteryAt = 0
    savedRules = Data()

    log?.write(resumed ? "restart" : "start", ["variant": store.variant.rawValue])
    log?.write("phone", [
      "model": "Apple \(UIDevice.current.model)", "system": Phone.system, "app": Phone.version, "saver": Phone.isSaving,
    ])
    rules = RaceRules(at: now, saved: store.rules) { [weak self] in
      self?.log?.write("done", ["id": $0.id, "state": $0.state, "lag": $0.lag])
    }
    RaceStatus.shared.change {
      $0.racing = true
      $0.answers = nil
      $0.answeredAt = nil
      $0.silentFrom = now
    }
    save()
    speaker = makeSpeaker()
    stayAwake()
    turn()
  }

  private func makeSpeaker() -> Speaker {
    Speaker(variant: store.variant, script: self) { [weak self] event, speech, fields in self?.onVoice(event, speech, fields) }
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
    guard running, let exchange else { return }
    turnedAt = BootClock.elapsed()
    let idle = turnedAt - loopEndedAt
    if idle > rules.every * 1000 + Self.gapMs { log?.write("asleep", ["ms": idle, "cpu": BootClock.asleep() - asleepBefore]) }
    if batteryAt == 0 || turnedAt - batteryAt >= Self.batteryMs {
      batteryAt = turnedAt
      writeBattery()
    }

    let reports = rules.batch()
    told = reports.count
    number += 1
    let mine = number
    let status = Phone.status(running: true, music: speaker?.music ?? false)
    call = exchange.ask(Exchange.body(since: rules.since, reports: reports, status: status)) { [weak self] outcome in
      self?.onOutcome(outcome, of: mine)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.longestS) { [weak self] in
      guard let self, self.running, self.number == mine, let call = self.call else { return }
      call.cancel()
      self.onOutcome(.failed("too long"), of: mine)
    }
  }

  private func onOutcome(_ outcome: Outcome, of one: Int) {
    guard running, one == number, call != nil else { return }
    call = nil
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
    }
    if case .answered = outcome {} else { RaceStatus.shared.change { $0.answers = false } }
    save()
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
    rules.settled(told)
    let server = rules.serverTime(at: at)
    if since == nil { log?.write("base", ["last": answer.last, "every": rules.every, "s": server]) }
    log?.write("req", ["ok": true, "ms": at - turnedAt, "last": answer.last, "s": server])
    if at - answeredAt > rules.every * 1000 + Self.gapMs { log?.write("gap", ["ms": at - answeredAt]) }
    if let since {
      for message in answer.messages where message.id > since {
        log?.write("msg", ["id": message.id, "p": message.p, "k": message.k, "made": message.made, "s": server])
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

  func failed() { saving { rules.failed() } }

  private func saving<T>(_ what: () -> T) -> T {
    defer { save() }
    return what()
  }

  private func onVoice(_ event: String, _ speech: Speech?, _ fields: [String: Any?]) {
    let own: [String: Any?] = ["id": speech?.message?.id, "what": speech?.what.rawValue, "s": serverTime()]
    log?.write(event, fields.merging(own) { _, new in new })
  }

  // MARK: - The end

  /// The server says that this phone has nothing more to do here.
  private func over(_ why: RaceStore.End) {
    log?.write("stop", ["why": why.rawValue])
    store.forget(why)
    shut()
  }

  /// From here on nothing more is said, whatever the call under way brings.
  private func shut() {
    running = false
    nextTurn?.cancel()
    call?.cancel()
    call = nil
    speaker?.close()
    speaker = nil
    exchange = nil
    manager.stopUpdatingLocation()
    if #available(iOS 17.0, *) { (background as? CLBackgroundActivitySession)?.invalidate() }
    background = nil
    log?.sync()
    log = nil
    RaceStatus.shared.change {
      $0.racing = false
      $0.silentFrom = nil
      $0.last = nil
      $0.mutedUntil = 0
    }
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
