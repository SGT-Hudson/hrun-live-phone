import Foundation

/// What came of a call: an answer with messages, some of a sound, any other status, or nothing. `failed` carries the
/// kind of error and no more: its text would carry the address.
enum Outcome {
  case answered(Answer)
  /// The next bytes of the sound that `of` names, or all of it when it is nil: a server that knows nothing of pieces.
  case sound(Data, of: String?)
  /// A sound longer than any that the server lets through. It is not read to the end: it might not fit in the app.
  case tooBig
  case status(Int)
  case failed(String)
}

/// The calls to the server, with this phone's key in `X-Live-Phone`. The twin of `Exchange.kt`.
struct Exchange: Codable, Equatable {
  let address: String
  let key: String

  /// Asks for the new messages and tells what was done with the earlier ones. `then` is called on the main thread.
  @discardableResult
  func ask(_ body: [String: Any], then: @escaping (Outcome) -> Void) -> URLSessionTask? {
    call("POST", "/api/phone/exchange", body, then)
  }

  /// The next piece of the sound of a voice cheer, `from` the bytes of it that are here. Asked for on the side: nothing
  /// waits for it.
  func sound(_ id: Int, from: Int, then: @escaping (Outcome) -> Void) -> URLSessionTask? {
    guard let request = request("GET", "/api/phone/cheer/\(id)?from=\(from)", nil, then) else { return nil }
    let task = Self.slow.dataTask(with: request)
    Self.sounds.expect(task, then)
    task.resume()
    return task
  }

  /// This phone is not linked any more.
  func leave(then: @escaping (Outcome) -> Void) {
    call("DELETE", "/api/phone/pair", nil, then)
  }

  @discardableResult
  private func call(_ method: String, _ path: String, _ body: [String: Any]?, _ then: @escaping (Outcome) -> Void) -> URLSessionTask? {
    guard let request = request(method, path, body, then) else { return nil }
    let task = Self.web.dataTask(with: request) { data, response, error in
      then(Self.outcome(data, response, error, method))
    }
    task.resume()
    return task
  }

  private func request(_ method: String, _ path: String, _ body: [String: Any]?, _ then: @escaping (Outcome) -> Void) -> URLRequest? {
    guard let url = URL(string: address + path) else {
      DispatchQueue.main.async { then(.failed("no address")) }
      return nil
    }
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue(key, forHTTPHeaderField: "X-Live-Phone")
    if let body {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    }
    return request
  }

  private static func outcome(_ data: Data?, _ response: URLResponse?, _ error: Error?, _ method: String) -> Outcome {
    if let error = error as NSError? { return .failed("\(error.domain) \(error.code)") }
    guard let code = (response as? HTTPURLResponse)?.statusCode else { return .failed("no answer") }
    guard code == 200, method != "DELETE" else { return .status(code) }
    return data.flatMap(Answer.init).map(Outcome.answered) ?? .failed("not an answer")
  }

  /// What a call carries. `since` is nil for a phone that is linked but not running: it wants no messages. `c` goes
  /// always, also empty: it says that this app plays the voice cheers, and without it nobody is offered to send one.
  static func body(since: Int?, told: Told, status: [String: Any]) -> [String: Any] {
    ["v": 1, "since": since ?? NSNull(), "r": told.reports.map(\.json), "c": told.cheers.map(\.json), "st": status]
  }

  private static let web = session(NoRedirects(), silence: 5, whole: 10)
  private static let sounds = Sounds()
  /// An old server sends it whole: up to 256 KB, over whatever coverage there is.
  private static let slow = session(sounds, silence: 20, whole: 60)

  private static func session(_ delegate: URLSessionTaskDelegate, silence: Double, whole: Double) -> URLSession {
    let settings = URLSessionConfiguration.ephemeral
    settings.timeoutIntervalForRequest = silence
    settings.timeoutIntervalForResource = whole
    settings.requestCachePolicy = .reloadIgnoringLocalCacheData
    settings.urlCache = nil
    settings.httpShouldSetCookies = false
    return URLSession(configuration: settings, delegate: delegate, delegateQueue: .main)
  }
}

/// The key would go along to wherever it is sent.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

/// The sounds, as they come: what is longer than there can be is let go before it fills the memory. On the main thread.
/// Not a subclass of `NoRedirects`: a method that the parent leaves out may never be called in the child.
private final class Sounds: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  /// The server takes 256 KB, and an MP4 may grow a little on its way here.
  private static let mostBytes = 300_000

  private struct Coming {
    var data = Data()
    let then: (Outcome) -> Void
  }

  private var coming: [Int: Coming] = [:]

  func urlSession(
    _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }

  func expect(_ task: URLSessionTask, _ then: @escaping (Outcome) -> Void) { coming[task.taskIdentifier] = Coming(then: then) }

  func urlSession(_: URLSession, dataTask task: URLSessionDataTask, didReceive data: Data) {
    coming[task.taskIdentifier]?.data.append(data)
    let isPieceOfMore = Self.of(task.response).map { CheerSounds.size(of: $0) > Self.mostBytes } ?? false
    guard let one = coming[task.taskIdentifier], one.data.count > Self.mostBytes || isPieceOfMore else { return }
    coming[task.taskIdentifier] = nil
    task.cancel()
    one.then(.tooBig)
  }

  func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let one = coming.removeValue(forKey: task.taskIdentifier) else { return }
    let of = Self.of(task.response)
    let code = (task.response as? HTTPURLResponse)?.statusCode
    // What came before the line was cut is not lost: the next piece goes on from there.
    if let error = error as NSError?, code != 200 || of == nil || one.data.isEmpty {
      return one.then(.failed("\(error.domain) \(error.code)"))
    }
    guard let code else { return one.then(.failed("no answer")) }
    one.then(code == 200 ? .sound(one.data, of: of) : .status(code))
  }

  /// What the bytes are a piece of: `<bytes in all>-<their hash>`.
  private static func of(_ response: URLResponse?) -> String? {
    guard let of = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Cheer-Of") else { return nil }
    return of.range(of: "^[0-9]{1,18}-[0-9a-f]{1,64}$", options: .regularExpression) == nil ? nil : of
  }
}
