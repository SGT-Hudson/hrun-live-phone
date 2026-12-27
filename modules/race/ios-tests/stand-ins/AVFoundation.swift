// Stand-ins for the part of AVFoundation that `ios/Speaker.swift` uses, so that it compiles and runs
// on Linux, where there is no AVFoundation. Only for `check-speaker.sh`: the app never sees this file
// (the podspec takes `ios/` alone).
//
// Each declaration is copied from Apple's page for it (developer.apple.com/documentation/avfaudio/…),
// so that a call that does not match the real signature does not compile here either. Behaviour is
// what those pages say, marked [doc], or what the forums report, marked [forum]. Anything else is
// scripted by the tests through `Fake`. A passing run says that Speaker.swift agrees with this file,
// not that iOS behaves like it.

@_exported import Dispatch
@_exported import Foundation

// MARK: - The tests' handle

public enum Fake {
  /// Every call that matters, in order: what the tests read to check the sequence.
  public nonisolated(unsafe) static var calls: [String] = []
  /// What `write(_:toBufferCallback:)` does with an utterance. By default: three buffers of 16-bit
  /// integers at 22 050 Hz, then the empty one, from another thread.
  public nonisolated(unsafe) static var render: (String, @escaping (AVAudioBuffer) -> Void) -> Void = standardRender
  /// The players play what they are given by themselves, a moment later.
  public nonisolated(unsafe) static var autoPlay = true
  public nonisolated(unsafe) static var engineStartFails = false
  public nonisolated(unsafe) static var activationFails = false
  /// A phone call has the audio: nobody else gets it [doc: `insufficientPriority`].
  public nonisolated(unsafe) static var inCall = false
  /// The synthesiser takes what it is given and never speaks of it again.
  public nonisolated(unsafe) static var voiceHangs = false
  /// The next synthesiser that is made never answers, whatever it is asked: only another one will.
  public nonisolated(unsafe) static var nextIsDead = false
  /// How many times letting the session go still answers that it is busy [doc: `isBusy`].
  public nonisolated(unsafe) static var busy = 0
  public nonisolated(unsafe) static var ports: [AVAudioSession.Port] = [.headphones]
  /// Whether `write` also tells the delegate that it started and finished: Apple does not say
  /// (forum 678287 is about using the two together).
  public nonisolated(unsafe) static var writeCallsDelegate = false
  public nonisolated(unsafe) static var engines: [AVAudioEngine] = []
  public nonisolated(unsafe) static var players: [AVAudioPlayerNode] = []
  /// The recordings that were opened. Each lasts a tenth of a second, unless it hangs: then it goes on for ever.
  public nonisolated(unsafe) static var sounds: [AVAudioPlayer] = []
  public nonisolated(unsafe) static var soundHangs = false
  /// How long it takes to open a file away from the main thread, and whether each opening was on it.
  public nonisolated(unsafe) static var openingS = 0.0
  public nonisolated(unsafe) static var openings: [Bool] = []

  public static func reset() {
    calls = []
    render = standardRender
    autoPlay = true
    engineStartFails = false
    activationFails = false
    inCall = false
    voiceHangs = false
    nextIsDead = false
    busy = 0
    ports = [.headphones]
    writeCallsDelegate = false
    engines = []
    players = []
    sounds = []
    soundHangs = false
    openingS = 0
    openings = []
    AVAudioSession.shared.active = false
  }

  public static func standardRender(_ text: String, _ callback: @escaping (AVAudioBuffer) -> Void) {
    let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 22_050, channels: 1, interleaved: true)!
    renderBuffers([format, format, format], callback)
  }

  /// One buffer of a tenth of a second for each format, then the empty one that ends the utterance.
  public static func renderBuffers(_ formats: [AVAudioFormat], end: Bool = true, _ callback: @escaping (AVAudioBuffer) -> Void) {
    DispatchQueue.global().async {
      for format in formats {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate / 10))!
        buffer.frameLength = buffer.frameCapacity
        callback(buffer)
      }
      if end, let last = formats.last ?? AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1) {
        callback(AVAudioPCMBuffer(pcmFormat: last, frameCapacity: 0)!)
      }
    }
  }

  /// What the system does when the output changes [doc]: the engine stops and says so. Whether the
  /// players are stopped too is not said; here they are, which calls their handlers [doc].
  public static func changeOutput(of engine: AVAudioEngine) {
    engine.isRunning = false
    for player in engine.players { player.stop() }
    NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
  }

  /// The engine is stopped and nobody says so.
  public static func stopQuietly(_ engine: AVAudioEngine) {
    engine.isRunning = false
  }

  public static var isSessionActive: Bool { AVAudioSession.shared.active }

  static func call(_ what: String) {
    calls.append(what)
  }
}

// MARK: - Formats and buffers

/// `typealias AVAudioFrameCount = UInt32`
public typealias AVAudioFrameCount = UInt32
/// `typealias AVAudioChannelCount = UInt32`
public typealias AVAudioChannelCount = UInt32

public enum AVAudioCommonFormat: UInt {
  case otherFormat = 0
  case pcmFormatFloat32 = 1
  case pcmFormatFloat64 = 2
  case pcmFormatInt16 = 3
  case pcmFormatInt32 = 4
}

open class AVAudioFormat: NSObject {
  /// `var sampleRate: Double { get }`
  public let sampleRate: Double
  /// `var channelCount: AVAudioChannelCount { get }`
  public let channelCount: AVAudioChannelCount
  public let commonFormat: AVAudioCommonFormat
  public let isInterleaved: Bool

  /// `init?(standardFormatWithSampleRate sampleRate: Double, channels: AVAudioChannelCount)`: 32-bit
  /// float [doc], one buffer per channel.
  public convenience init?(standardFormatWithSampleRate sampleRate: Double, channels: AVAudioChannelCount) {
    self.init(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: channels, interleaved: false)
  }

  public init?(commonFormat format: AVAudioCommonFormat, sampleRate: Double, channels: AVAudioChannelCount, interleaved: Bool) {
    guard sampleRate > 0, channels > 0 else { return nil }
    self.sampleRate = sampleRate
    channelCount = channels
    commonFormat = format
    isInterleaved = interleaved
  }

  override open func isEqual(_ object: Any?) -> Bool {
    guard let other = object as? AVAudioFormat else { return false }
    return sampleRate == other.sampleRate && channelCount == other.channelCount
      && commonFormat == other.commonFormat && (channelCount == 1 || isInterleaved == other.isInterleaved)
  }

  override open var description: String {
    "\(commonFormat) \(Int(sampleRate)) Hz \(channelCount) ch\(isInterleaved ? " interleaved" : "")"
  }
}

open class AVAudioBuffer: NSObject {
  /// `var format: AVAudioFormat { get }`
  public let format: AVAudioFormat

  init(format: AVAudioFormat) {
    self.format = format
  }
}

open class AVAudioPCMBuffer: AVAudioBuffer {
  /// `var frameCapacity: AVAudioFrameCount { get }`
  public let frameCapacity: AVAudioFrameCount
  /// `var frameLength: AVAudioFrameCount { get set }`: must not pass `frameCapacity` [doc].
  public var frameLength: AVAudioFrameCount = 0 {
    didSet { precondition(frameLength <= frameCapacity, "frameLength over frameCapacity") }
  }
  private let channels: [UnsafeMutablePointer<Float>]
  private let pointers: UnsafeMutablePointer<UnsafeMutablePointer<Float>>?

  /// `var floatChannelData: UnsafePointer<UnsafeMutablePointer<Float>>? { get }`
  public var floatChannelData: UnsafePointer<UnsafeMutablePointer<Float>>? { pointers.map { UnsafePointer($0) } }

  /// `init?(pcmFormat format: AVAudioFormat, frameCapacity: AVAudioFrameCount)`
  public init?(pcmFormat format: AVAudioFormat, frameCapacity: AVAudioFrameCount) {
    self.frameCapacity = frameCapacity
    if format.commonFormat == .pcmFormatFloat32 {
      // Not empty: nothing in Apple's page says that a new buffer is silent.
      channels = (0 ..< Int(format.channelCount)).map { _ in
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: max(1, Int(frameCapacity)))
        samples.initialize(repeating: 0.5, count: max(1, Int(frameCapacity)))
        return samples
      }
      let list = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: channels.count)
      list.initialize(from: channels, count: channels.count)
      pointers = list
    } else {
      channels = []
      pointers = nil
    }
    super.init(format: format)
  }

  deinit {
    channels.forEach { $0.deallocate() }
    pointers?.deallocate()
  }

  public func isSilent() -> Bool {
    channels.allSatisfy { samples in (0 ..< Int(frameLength)).allSatisfy { samples[$0] == 0 } }
  }
}

open class AVAudioConverter: NSObject {
  /// `var inputFormat: AVAudioFormat { get }`
  public let inputFormat: AVAudioFormat
  public let outputFormat: AVAudioFormat

  /// `init?(from fromFormat: AVAudioFormat, to toFormat: AVAudioFormat)`
  public init?(from fromFormat: AVAudioFormat, to toFormat: AVAudioFormat) {
    inputFormat = fromFormat
    outputFormat = toFormat
  }

  /// `func convert(to outputBuffer: AVAudioPCMBuffer, from inputBuffer: AVAudioPCMBuffer) throws`: no
  /// codecs or sample rates [doc], and an output at least as large as the input [doc].
  public func convert(to outputBuffer: AVAudioPCMBuffer, from inputBuffer: AVAudioPCMBuffer) throws {
    guard
      inputBuffer.format == inputFormat, outputBuffer.format == outputFormat,
      inputFormat.sampleRate == outputFormat.sampleRate, inputFormat.channelCount == outputFormat.channelCount,
      outputBuffer.frameCapacity >= inputBuffer.frameLength
    else { throw NSError(domain: "AVAudioConverter", code: -50) }
    outputBuffer.frameLength = inputBuffer.frameLength
  }
}

// MARK: - The engine

open class AVAudioNode: NSObject {
  weak var engine: AVAudioEngine?
}

open class AVAudioMixerNode: AVAudioNode {}

public enum AVAudioPlayerNodeCompletionCallbackType: Int {
  case dataConsumed = 0
  case dataRendered = 1
  /// `case dataPlayedBack`
  case dataPlayedBack = 2
}

public struct AVAudioPlayerNodeBufferOptions: OptionSet, Sendable {
  public let rawValue: UInt
  public init(rawValue: UInt) { self.rawValue = rawValue }
  /// `static var loops: AVAudioPlayerNodeBufferOptions { get }`
  public static let loops = AVAudioPlayerNodeBufferOptions(rawValue: 1)
  public static let interrupts = AVAudioPlayerNodeBufferOptions(rawValue: 2)
  public static let interruptsAtLoop = AVAudioPlayerNodeBufferOptions(rawValue: 4)
}

open class AVAudioTime: NSObject {}

open class AVAudioPlayerNode: AVAudioNode {
  /// `var isPlaying: Bool { get }`
  public private(set) var isPlaying = false
  public private(set) var scheduled: [AVAudioPCMBuffer] = []
  private var pending: [@Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void] = []
  private let name: String

  /// `init()`
  override public init() {
    name = "player\(Fake.players.count)"
    super.init()
    Fake.players.append(self)
  }

  /// `func play()`. Playing on an engine that is not running is an exception in iOS [forum].
  public func play() {
    precondition(engine?.isRunning == true, "\(name) started when engine not running")
    isPlaying = true
    Fake.call("\(name) play")
    playLater()
  }

  /// `func stop()`: clears everything scheduled [doc] and calls the handlers [doc: «or the player stops»].
  public func stop() {
    isPlaying = false
    let handlers = pending
    pending = []
    handlers.forEach { $0(.dataPlayedBack) }
  }

  /// `func scheduleBuffer(_ buffer: AVAudioPCMBuffer, completionCallbackType callbackType: AVAudioPlayerNodeCompletionCallbackType, completionHandler: (@Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void)? = nil)`
  public func scheduleBuffer(
    _ buffer: AVAudioPCMBuffer,
    completionCallbackType callbackType: AVAudioPlayerNodeCompletionCallbackType,
    completionHandler: (@Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void)? = nil
  ) {
    check(buffer)
    precondition(callbackType == .dataPlayedBack)
    scheduled.append(buffer)
    pending.append(completionHandler ?? { _ in })
    playLater()
  }

  /// `func scheduleBuffer(_ buffer: AVAudioPCMBuffer, at when: AVAudioTime?, options: AVAudioPlayerNodeBufferOptions = [], completionHandler: (@Sendable () -> Void)? = nil)`
  public func scheduleBuffer(
    _ buffer: AVAudioPCMBuffer,
    at when: AVAudioTime?,
    options: AVAudioPlayerNodeBufferOptions = [],
    completionHandler: (@Sendable () -> Void)? = nil
  ) {
    check(buffer)
    scheduled.append(buffer)
    Fake.call("\(name) schedule\(options.contains(.loops) ? " loop" : "")")
  }

  /// Plays the oldest buffer waiting: its handler is called as when it has been heard.
  public func playOne() {
    guard isPlaying, engine?.isRunning == true, !pending.isEmpty else { return }
    pending.removeFirst()(.dataPlayedBack)
  }

  public var waiting: Int { pending.count }

  /// A buffer of another format than the connection stops the app [forum 729218].
  private func check(_ buffer: AVAudioPCMBuffer) {
    let connected = engine?.connections[ObjectIdentifier(self)]
    precondition(connected == buffer.format, "\(name): \(buffer.format) on a connection of \(String(describing: connected))")
  }

  private func playLater() {
    guard Fake.autoPlay else { return }
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { [weak self] in
      DispatchQueue.main.async { [weak self] in self?.playOne() }
    }
  }
}

open class AVAudioEngine: NSObject {
  /// `var isRunning: Bool { get }`
  public internal(set) var isRunning = false
  var connections: [ObjectIdentifier: AVAudioFormat] = [:]
  var players: [AVAudioPlayerNode] = []
  private lazy var mixer: AVAudioMixerNode = {
    let mixer = AVAudioMixerNode()
    mixer.engine = self
    return mixer
  }()

  /// `init()`
  override public init() {
    super.init()
    Fake.engines.append(self)
  }

  /// `var mainMixerNode: AVAudioMixerNode { get }`
  public var mainMixerNode: AVAudioMixerNode { mixer }

  /// `func attach(_ node: AVAudioNode)`
  public func attach(_ node: AVAudioNode) {
    node.engine = self
    if let player = node as? AVAudioPlayerNode { players.append(player) }
  }

  /// `func connect(_ node1: AVAudioNode, to node2: AVAudioNode, format: AVAudioFormat?)`
  public func connect(_ node1: AVAudioNode, to node2: AVAudioNode, format: AVAudioFormat?) {
    precondition(node1.engine === self && node2.engine === self, "connected before being attached")
    connections[ObjectIdentifier(node1)] = format
    Fake.call("connect \(format.map { "\($0)" } ?? "nil")")
  }

  /// `func disconnectNodeOutput(_ node: AVAudioNode)`
  public func disconnectNodeOutput(_ node: AVAudioNode) {
    connections[ObjectIdentifier(node)] = nil
  }

  /// `func prepare()`
  public func prepare() {}

  /// `func start() throws`
  public func start() throws {
    if Fake.engineStartFails { throw NSError(domain: "AVAudioEngine", code: -10_851) }
    isRunning = true
    Fake.call("engine start\(AVAudioSession.shared.active ? "" : " WITHOUT SESSION")")
  }

  /// `func stop()`
  public func stop() {
    if isRunning { Fake.call("engine stop") }
    isRunning = false
  }
}

extension NSNotification.Name {
  /// `static let AVAudioEngineConfigurationChange: NSNotification.Name`
  public static let AVAudioEngineConfigurationChange = NSNotification.Name("AVAudioEngineConfigurationChangeNotification")
}

// MARK: - The session

/// `let AVAudioSessionInterruptionTypeKey: String`
public let AVAudioSessionInterruptionTypeKey = "AVAudioSessionInterruptionTypeKey"

open class AVAudioSessionPortDescription: NSObject {
  /// `var portType: AVAudioSession.Port { get }`
  public let portType: AVAudioSession.Port

  init(_ port: AVAudioSession.Port) {
    portType = port
  }
}

open class AVAudioSessionRouteDescription: NSObject {
  /// `var outputs: [AVAudioSessionPortDescription] { get }`
  public let outputs = Fake.ports.map(AVAudioSessionPortDescription.init)
}

open class AVAudioSession: NSObject {
  static let shared = AVAudioSession()
  var active = false

  public struct Category: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let playback = Category(rawValue: "playback")
  }

  public struct Mode: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    /// `static let default: AVAudioSession.Mode`
    public static let `default` = Mode(rawValue: "default")
    /// `static let voicePrompt: AVAudioSession.Mode`
    public static let voicePrompt = Mode(rawValue: "voicePrompt")
  }

  public struct CategoryOptions: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    /// `static var mixWithOthers: AVAudioSession.CategoryOptions { get }`
    public static let mixWithOthers = CategoryOptions(rawValue: 0x1)
    /// `static var duckOthers: AVAudioSession.CategoryOptions { get }`
    public static let duckOthers = CategoryOptions(rawValue: 0x2)
    /// `static var interruptSpokenAudioAndMixWithOthers: AVAudioSession.CategoryOptions { get }`
    public static let interruptSpokenAudioAndMixWithOthers = CategoryOptions(rawValue: 0x11)
  }

  public struct SetActiveOptions: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    /// `static var notifyOthersOnDeactivation: AVAudioSession.SetActiveOptions { get }`
    public static let notifyOthersOnDeactivation = SetActiveOptions(rawValue: 1)
  }

  public struct Port: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let bluetoothA2DP = Port(rawValue: "BluetoothA2DPOutput")
    public static let bluetoothLE = Port(rawValue: "BluetoothLE")
    public static let bluetoothHFP = Port(rawValue: "BluetoothHFP")
    public static let headphones = Port(rawValue: "Headphones")
    public static let usbAudio = Port(rawValue: "USBAudio")
    /// `static let builtInSpeaker: AVAudioSession.Port`
    public static let builtInSpeaker = Port(rawValue: "Speaker")
    /// `static let builtInReceiver: AVAudioSession.Port`
    public static let builtInReceiver = Port(rawValue: "Receiver")
    public static let carAudio = Port(rawValue: "CarAudio")
  }

  /// `enum Code` of `struct AVAudioSession.ErrorCode`: the four letters `!pri` and `!int`.
  public enum ErrorCode: Int {
    case insufficientPriority = 561_017_449
    case cannotInterruptOthers = 560_557_684
    case unspecified = 2_003_329_396
  }

  public enum InterruptionType: UInt {
    case began = 1
    /// `case ended`
    case ended = 0
  }

  /// `class let interruptionNotification: NSNotification.Name`
  public static let interruptionNotification = NSNotification.Name("AVAudioSessionInterruptionNotification")

  /// `class let mediaServicesWereResetNotification: NSNotification.Name`
  public static let mediaServicesWereResetNotification = NSNotification.Name("AVAudioSessionMediaServicesWereResetNotification")

  /// `class func sharedInstance() -> AVAudioSession`
  public static func sharedInstance() -> AVAudioSession { shared }

  /// `var isOtherAudioPlaying: Bool { get }`
  public var isOtherAudioPlaying: Bool { true }
  /// `var outputVolume: Float { get }`
  public var outputVolume: Float { 0.6 }
  /// `var currentRoute: AVAudioSessionRouteDescription { get }`
  public var currentRoute: AVAudioSessionRouteDescription { AVAudioSessionRouteDescription() }

  /// `func setCategory(_ category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions = []) throws`
  public func setCategory(_ category: Category, mode: Mode, options: CategoryOptions = []) throws {
    var names: [String] = []
    if options.contains(.duckOthers) { names.append("duck") }
    if options.contains(.interruptSpokenAudioAndMixWithOthers) { names.append("spoken") }
    if options.contains(.mixWithOthers) && names.isEmpty { names.append("mix") }
    Fake.call("category \(category.rawValue) \(mode.rawValue) \(names.joined(separator: "+"))")
  }

  /// `func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions = []) throws`. Letting it
  /// go with audio running stops that audio, makes it inactive and answers busy [doc].
  public func setActive(_ active: Bool, options: SetActiveOptions = []) throws {
    if active {
      if Fake.inCall { throw NSError(domain: NSOSStatusErrorDomain, code: ErrorCode.insufficientPriority.rawValue) }
      if Fake.activationFails { throw NSError(domain: NSOSStatusErrorDomain, code: ErrorCode.unspecified.rawValue) }
      self.active = true
      Fake.call("session active")
      return
    }
    let running = Fake.engines.filter(\.isRunning)
    let sounding = Fake.sounds.filter(\.isPlaying)
    self.active = false
    Fake.call("session inactive\(options.contains(.notifyOthersOnDeactivation) ? " notify" : "")")
    if !running.isEmpty || !sounding.isEmpty || Fake.busy > 0 {
      Fake.busy = max(0, Fake.busy - 1)
      running.forEach { $0.isRunning = false }
      throw NSError(domain: NSOSStatusErrorDomain, code: 560_030_580)
    }
  }
}

// MARK: - A recording

/// The methods are `optional` in Apple's protocol.
public protocol AVAudioPlayerDelegate: AnyObject {
  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool)
  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?)
}

open class AVAudioPlayer: NSObject {
  /// `unowned(unsafe) var delegate: (any AVAudioPlayerDelegate)? { get set }`
  public weak var delegate: (any AVAudioPlayerDelegate)?
  /// `var isPlaying: Bool { get }`
  public private(set) var isPlaying = false
  private var since: Date?

  /// `var currentTime: TimeInterval { get set }`
  public var currentTime: TimeInterval { since.map { Date().timeIntervalSince($0) } ?? 0 }

  /// `init(data: Data) throws`. Here the text `bad` is a file that cannot be opened.
  public init(data: Data) throws {
    super.init()
    Fake.openings.append(Thread.isMainThread)
    if !Thread.isMainThread { Thread.sleep(forTimeInterval: Fake.openingS) }
    if data == Data("bad".utf8) { throw NSError(domain: NSOSStatusErrorDomain, code: 1_954_115_647) }
    if Thread.isMainThread { Fake.sounds.append(self) }
  }

  /// `func prepareToPlay() -> Bool`: «this method activates the audio session» [doc].
  @discardableResult
  public func prepareToPlay() -> Bool {
    if !AVAudioSession.shared.active { Fake.call("sound prepared WITHOUT SESSION") }
    return true
  }

  /// `func play() -> Bool`
  @discardableResult
  public func play() -> Bool {
    Fake.call("sound play\(AVAudioSession.shared.active ? "" : " WITHOUT SESSION")")
    isPlaying = true
    since = Date()
    guard !Fake.soundHangs else { return true }
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { [weak self] in
      guard let self, self.isPlaying else { return }
      self.isPlaying = false
      self.delegate?.audioPlayerDidFinishPlaying(self, successfully: true)
    }
    return true
  }

  /// `func stop()`: the delegate is not told [doc: only «when a sound finishes playing»].
  public func stop() {
    if isPlaying { Fake.call("sound stop") }
    isPlaying = false
  }
}

// MARK: - The synthesiser

public enum AVSpeechBoundary: Int {
  case immediate = 0
  case word = 1
}

open class AVSpeechSynthesisVoice: NSObject {
  /// `var identifier: String { get }`
  public let identifier: String
  /// `var language: String { get }`
  public let language: String

  /// `class func speechVoices() -> [AVSpeechSynthesisVoice]`
  public static func speechVoices() -> [AVSpeechSynthesisVoice] { [] }

  /// `init?(language languageCode: String?)`
  public init?(language languageCode: String?) {
    language = languageCode ?? ""
    identifier = "com.apple.voice.compact.\(languageCode ?? "").Monica"
  }
}

open class AVSpeechUtterance: NSObject {
  public let speechString: String
  /// `var voice: AVSpeechSynthesisVoice? { get set }`
  public var voice: AVSpeechSynthesisVoice?

  /// `init(string: String)`
  public init(string: String) {
    speechString = string
  }
}

/// The methods are `optional` in Apple's protocol; here they have empty defaults.
public protocol AVSpeechSynthesizerDelegate: AnyObject {
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance)
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance)
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance)
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didPause utterance: AVSpeechUtterance)
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didContinue utterance: AVSpeechUtterance)
}

extension AVSpeechSynthesizerDelegate {
  public func speechSynthesizer(_: AVSpeechSynthesizer, didStart _: AVSpeechUtterance) {}
  public func speechSynthesizer(_: AVSpeechSynthesizer, didFinish _: AVSpeechUtterance) {}
  public func speechSynthesizer(_: AVSpeechSynthesizer, didCancel _: AVSpeechUtterance) {}
  public func speechSynthesizer(_: AVSpeechSynthesizer, didPause _: AVSpeechUtterance) {}
  public func speechSynthesizer(_: AVSpeechSynthesizer, didContinue _: AVSpeechUtterance) {}
}

open class AVSpeechSynthesizer: NSObject {
  /// `typealias BufferCallback = (AVAudioBuffer) -> Void`
  public typealias BufferCallback = (AVAudioBuffer) -> Void

  /// `weak var delegate: (any AVSpeechSynthesizerDelegate)? { get set }`
  public weak var delegate: (any AVSpeechSynthesizerDelegate)?
  /// `var usesApplicationAudioSession: Bool { get set }`
  public var usesApplicationAudioSession = true

  private let isDead: Bool

  override public init() {
    isDead = Fake.nextIsDead
    Fake.nextIsDead = false
  }

  /// `func speak(_ utterance: AVSpeechUtterance)`: here it starts and ends a moment later.
  public func speak(_ utterance: AVSpeechUtterance) {
    Fake.call("speak")
    guard !Fake.voiceHangs, !isDead else { return }
    DispatchQueue.global().async { [weak self] in
      guard let self else { return }
      self.delegate?.speechSynthesizer(self, didStart: utterance)
      Thread.sleep(forTimeInterval: 0.05)
      self.delegate?.speechSynthesizer(self, didFinish: utterance)
    }
  }

  /// `func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool`
  @discardableResult
  public func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool { true }

  /// `func write(_ utterance: AVSpeechUtterance, toBufferCallback bufferCallback: @escaping AVSpeechSynthesizer.BufferCallback)`
  public func write(_ utterance: AVSpeechUtterance, toBufferCallback bufferCallback: @escaping AVSpeechSynthesizer.BufferCallback) {
    Fake.call("write")
    guard !isDead else { return }
    Fake.render(utterance.speechString, bufferCallback)
    guard Fake.writeCallsDelegate else { return }
    DispatchQueue.global().async { [weak self] in
      guard let self else { return }
      self.delegate?.speechSynthesizer(self, didStart: utterance)
      self.delegate?.speechSynthesizer(self, didFinish: utterance)
    }
  }
}
