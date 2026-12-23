import Foundation

/// What came of a call: an answer with messages, any other status, or nothing. `failed` carries the kind of
/// error and no more: its text would carry the address.
enum Outcome {
  case answered(Answer)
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

  /// This phone is not linked any more.
  func leave(then: @escaping (Outcome) -> Void) {
    call("DELETE", "/api/phone/pair", nil, then)
  }

  @discardableResult
  private func call(_ method: String, _ path: String, _ body: [String: Any]?, _ then: @escaping (Outcome) -> Void) -> URLSessionTask? {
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
    let task = Self.web.dataTask(with: request) { data, response, error in
      then(Self.outcome(data, response, error, wantsAnswer: body != nil))
    }
    task.resume()
    return task
  }

  private static func outcome(_ data: Data?, _ response: URLResponse?, _ error: Error?, wantsAnswer: Bool) -> Outcome {
    if let error = error as NSError? { return .failed("\(error.domain) \(error.code)") }
    guard let code = (response as? HTTPURLResponse)?.statusCode else { return .failed("no answer") }
    guard code == 200, wantsAnswer else { return .status(code) }
    return data.flatMap(Answer.init).map(Outcome.answered) ?? .failed("not an answer")
  }

  /// What a call carries. `since` is nil for a phone that is linked but not running: it wants no messages.
  static func body(since: Int?, reports: [Report], status: [String: Any]) -> [String: Any] {
    ["v": 1, "since": since ?? NSNull(), "r": reports.map(\.json), "st": status]
  }

  private static let web: URLSession = {
    let settings = URLSessionConfiguration.ephemeral
    settings.timeoutIntervalForRequest = 5
    settings.timeoutIntervalForResource = 10
    settings.requestCachePolicy = .reloadIgnoringLocalCacheData
    settings.urlCache = nil
    settings.httpShouldSetCookies = false
    return URLSession(configuration: settings, delegate: NoRedirects(), delegateQueue: .main)
  }()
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
