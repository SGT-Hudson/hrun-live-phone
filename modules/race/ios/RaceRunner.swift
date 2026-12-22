// NOT COMPILED FOR IPHONE. There is no Mac here: written against Apple's documentation and only checked
// with the Swift compiler for Linux, with hand-made stand-ins for Apple's frameworks. It has never run.
//
// The voice variant (22-12-2026) was added here without compiling this file again, only parsing it
// (`swiftc -parse`): Speaker.swift and RaceStore.swift go through `ios-tests/check-speaker.sh`.

import AVFoundation
import CoreLocation
import Network
import UIKit

/// The part that works during the race: the twin of `RaceService.kt`. Only used from the main thread.
///
/// iOS suspends an app soon after the screen is locked, unless it is receiving its location. So the
/// location is asked for, roughly and without looking at it, just to go on running: see
/// https://developer.apple.com/documentation/corelocation/handling-location-updates-in-the-background
final class RaceRunner: NSObject, CLLocationManagerDelegate {
  static let shared = RaceRunner()

  private static let everyMs = 5_000
  private static let gapMs = 15_000
  private static let batteryMs = 60_000

  private let store = RaceStore()
  private let manager = CLLocationManager()
  private let network = NWPathMonitor()
  private let web: URLSession = {
    let settings = URLSessionConfiguration.ephemeral
    settings.timeoutIntervalForRequest = 5
    settings.timeoutIntervalForResource = 10
    settings.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: settings)
  }()

  /// A `CLBackgroundActivitySession`, which only exists since iOS 17. Letting it go ends it.
  private var background: AnyObject?
  private var log: RaceLog?
  private var rules = RaceRules()
  private var speaker: Speaker?
  private var waitingForPermission = false
  private var running = false

  private var loopEndedAt = 0
  private var asleepBefore = 0
  private var answeredAt = 0
  private var batteryAt = 0
  private var fixes = 0

  private override init() {
    super.init()
    manager.delegate = self
    listenToThePhone()
  }

  // MARK: - From the screen

  func start(address: String, variant: VoiceVariant) {
    guard !running else { return }
    store.begin(address: address, variant: variant)
    log = store.logFile.flatMap(RaceLog.init)
    RaceStatus.shared.clear()
    switch manager.authorizationStatus {
    case .authorizedWhenInUse, .authorizedAlways: work()
    case .notDetermined:
      waitingForPermission = true
      manager.requestWhenInUseAuthorization()
    default: refuse()
    }
  }

  func stop() {
    guard running else {
      if store.running { note("stop", ["why": "asked, but it was already dead"]) }
      store.running = false
      return
    }
    running = false
    store.running = false
    log?.write("stop", ["why": "asked", "s": serverTime()])
    log?.sync()
    manager.stopUpdatingLocation()
    if #available(iOS 17.0, *) { (background as? CLBackgroundActivitySession)?.invalidate() }
    background = nil
    speaker?.close()
    speaker = nil
    RaceStatus.shared.set("running", false)
  }

  /// Opened again after iOS closed it in the middle of a test: there is no way to be started again.
  func noteIfDead() {
    if store.running && !running && !waitingForPermission { note("found dead") }
  }

  private func note(_ event: String, _ fields: [String: Any?] = [:]) {
    store.logFile.flatMap(RaceLog.init)?.write(event, fields)
  }

  private func refuse() {
    store.running = false
    log?.write("stop", ["why": "no permission for the location"])
    RaceStatus.shared.set("answer", "falta el permiso de ubicación")
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    guard waitingForPermission, manager.authorizationStatus != .notDetermined else { return }
    waitingForPermission = false
    switch manager.authorizationStatus {
    case .authorizedWhenInUse, .authorizedAlways: work()
    default: refuse()
    }
  }

  // MARK: - The test

  private func work() {
    running = true
    RaceStatus.shared.set("running", true)
    let now = BootClock.elapsed()
    loopEndedAt = now
    asleepBefore = BootClock.asleep()
    answeredAt = now
    batteryAt = 0
    rules = RaceRules()

    log?.write("start", ["variant": store.variant.rawValue])
    log?.write("phone", [
      "model": "Apple \(UIDevice.current.model)",
      "system": "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
      "saver": ProcessInfo.processInfo.isLowPowerModeEnabled,
    ])

    speaker = Speaker(
      variant: store.variant,
      isExpired: { [weak self] message in
        guard let self, let server = self.serverTime() else { return false }
        return self.rules.isExpired(message, server: server)
      },
      report: { [weak self] event, message, fields in self?.onVoice(event, message, fields) }
    )

    // A fix a hundred metres wide is enough to stay awake. It must not pause by itself: iOS does not
    // start it again on its own.
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    manager.distanceFilter = kCLDistanceFilterNone
    manager.activityType = .fitness
    manager.pausesLocationUpdatesAutomatically = false
    manager.allowsBackgroundLocationUpdates = true
    manager.showsBackgroundLocationIndicator = true
    // Both the session and the updates have to begin with the app in the foreground.
    if #available(iOS 17.0, *) { background = CLBackgroundActivitySession() }
    manager.startUpdatingLocation()
    turn()
  }

  func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    fixes += locations.count
  }

  func locationManager(_: CLLocationManager, didFailWithError error: Error) {
    if running { log?.write("location", ["code": (error as NSError).code]) }
  }

  private func turn() {
    guard running else { return }
    let startedAt = BootClock.elapsed()
    let idle = startedAt - loopEndedAt
    if idle > Self.gapMs { log?.write("asleep", ["ms": idle, "cpu": BootClock.asleep() - asleepBefore]) }
    if batteryAt == 0 || startedAt - batteryAt >= Self.batteryMs {
      batteryAt = startedAt
      writeBattery()
    }
    ask { [weak self] in
      guard let self else { return }
      self.loopEndedAt = BootClock.elapsed()
      self.asleepBefore = BootClock.asleep()
      let left = max(0, Self.everyMs - (self.loopEndedAt - startedAt))
      DispatchQueue.main.asyncAfter(wallDeadline: .now() + .milliseconds(left)) { [weak self] in self?.turn() }
    }
  }

  private func ask(then: @escaping () -> Void) {
    let query = rules.since.map { "?since=\($0)" } ?? ""
    guard let url = URL(string: store.address + query) else { return then() }
    let sent = BootClock.elapsed()
    web.dataTask(with: url) { [weak self] data, response, error in
      DispatchQueue.main.async { [weak self] in
        guard let self, self.running else { return }
        let code = (response as? HTTPURLResponse)?.statusCode
        if let data, code == 200, let answer = Answer(data) {
          self.onAnswer(answer, sent: sent)
        } else {
          // The kind of error and no more: its text would carry the address.
          let why = (error as NSError?).map { "\($0.domain) \($0.code)" } ?? "HTTP \(code ?? 0)"
          self.log?.write("req", ["ok": false, "ms": BootClock.elapsed() - sent, "why": why])
          RaceStatus.shared.set("answer", why)
        }
        then()
      }
    }.resume()
  }

  private func onAnswer(_ answer: Answer, sent: Int) {
    let received = BootClock.elapsed()
    let isFirst = rules.since == nil
    rules.setClock(sent: sent, received: received, now: answer.now)
    let fresh = rules.take(last: answer.last, messages: answer.messages)
    let server = rules.serverTime(at: received)
    if isFirst {
      log?.write("base", ["last": answer.last, "next": answer.next, "every": answer.every, "s": server])
    }
    log?.write("req", ["ok": true, "ms": received - sent, "last": answer.last, "s": server])
    if received - answeredAt > Self.gapMs { log?.write("gap", ["ms": received - answeredAt]) }
    answeredAt = received
    RaceStatus.shared.set("answer", "ok")
    RaceStatus.shared.set("answeredAt", received)
    for message in fresh {
      log?.write("msg", ["id": message.id, "made": message.made, "s": server])
      speaker?.say(message)
    }
  }

  private func onVoice(_ event: String, _ message: Message?, _ fields: [String: Any?]) {
    let server = serverTime()
    log?.write(event, fields.merging(["id": message?.id, "s": server]) { own, _ in own })
    if event == "voice" { RaceStatus.shared.setVoice(fields) }
    guard let message, event != "audio" else { return }
    RaceStatus.shared.set("text", message.text)
    RaceStatus.shared.set("textState", event)
    if event == "say", let server { RaceStatus.shared.set("lateMs", server - message.made) }
  }

  private func serverTime() -> Int? {
    rules.serverTime(at: BootClock.elapsed())
  }

  // MARK: - What the phone does

  private func writeBattery() {
    let device = UIDevice.current
    let level = Int((device.batteryLevel * 100).rounded())
    RaceStatus.shared.set("battery", level)
    log?.write("bat", [
      "pct": level,
      "plugged": device.batteryState == .charging || device.batteryState == .full,
      "slept": BootClock.asleep(),
      "fixes": fixes,
    ])
    fixes = 0
    log?.sync()
  }

  private func listenToThePhone() {
    UIDevice.current.isBatteryMonitoringEnabled = true
    on(UIApplication.willEnterForegroundNotification) { $0.log?.write("app", ["is": "front"]) }
    on(UIApplication.didEnterBackgroundNotification) { $0.log?.write("app", ["is": "back"]) }
    // The nearest thing to "the screen was locked" that iOS tells, and only on a phone with a code.
    on(UIApplication.protectedDataWillBecomeUnavailableNotification) { $0.log?.write("screen", ["is": "off"]) }
    on(UIApplication.protectedDataDidBecomeAvailableNotification) { $0.log?.write("screen", ["is": "unlocked"]) }
    on(.NSProcessInfoPowerStateDidChange) {
      $0.log?.write("saver", ["on": ProcessInfo.processInfo.isLowPowerModeEnabled])
    }
    NotificationCenter.default.addObserver(
      forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
    ) { [weak self] notice in
      let type = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      let began = type == AVAudioSession.InterruptionType.began.rawValue
      guard let self, self.running else { return }
      self.log?.write("audio", ["why": began ? "interrupted" : "interruption over"])
    }
    network.pathUpdateHandler = { [weak self] path in
      let kind = path.status != .satisfied ? "none" : path.usesInterfaceType(.wifi) ? "wifi" : "mobile"
      guard let self, self.running else { return }
      self.log?.write("net", ["is": kind])
    }
    network.start(queue: .main)
  }

  private func on(_ name: Notification.Name, _ then: @escaping (RaceRunner) -> Void) {
    NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
      guard let self, self.running else { return }
      then(self)
    }
  }
}

/// What the server answers. Nil when it is not what was expected.
private struct Answer {
  let now: Int
  let last: Int
  let next: Int
  let every: Int
  let messages: [Message]

  init?(_ data: Data) {
    guard
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let now = json["now"] as? Int,
      let last = json["last"] as? Int,
      let next = json["next"] as? Int,
      let every = json["every"] as? Int,
      let all = json["messages"] as? [[String: Any]]
    else { return nil }
    self.now = now
    self.last = last
    self.next = next
    self.every = every
    messages = all.compactMap { one in
      guard
        let id = one["id"] as? Int,
        let made = one["made"] as? Int,
        let expires = one["expires"] as? Int,
        let text = one["text"] as? String
      else { return nil }
      return Message(id: id, made: made, expires: expires, text: text)
    }
  }
}
