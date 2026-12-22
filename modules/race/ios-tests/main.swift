// The cases shared with Kotlin, run against RaceRules.swift. It needs no iPhone and no Xcode project:
//
//   swiftc ios/RaceRules.swift ios-tests/main.swift -o /tmp/race-rules && /tmp/race-rules race-rules.cases.json

import Foundation

let file = URL(fileURLWithPath: CommandLine.arguments[1])
let cases = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: [[String: Any]]]
var checked = 0
var failed = 0

func expect<T: Equatable>(_ name: Any?, _ got: T, _ wanted: T) {
  checked += 1
  if got != wanted {
    failed += 1
    print("FAILED: \(name ?? ""): \(got) instead of \(wanted)")
  }
}

func message(_ id: Int, expires: Int = 0) -> Message {
  Message(id: id, made: 0, expires: expires, text: "")
}

for one in cases["messages"]! {
  let rules = RaceRules(since: one["resume"] as? Int)
  for step in one["steps"] as! [[String: Any]] {
    let taken = rules.take(last: step["last"] as! Int, messages: (step["ids"] as! [Int]).map { message($0) })
    expect(one["name"], taken.map(\.id), step["take"] as! [Int])
    expect(one["name"], rules.since, step["since"] as? Int)
  }
}

for one in cases["expired"]! {
  let old = message(1, expires: one["expires"] as! Int)
  expect(one["name"], RaceRules().isExpired(old, server: one["server"] as! Int), one["expired"] as! Bool)
}

for one in cases["clock"]! {
  let rules = RaceRules()
  expect(one["name"], rules.serverTime(at: 0), nil)
  for answer in one["answers"] as! [[String: Int]] {
    rules.setClock(sent: answer["sent"]!, received: answer["received"]!, now: answer["now"]!)
  }
  expect(one["name"], rules.serverTime(at: one["at"] as! Int), one["server"] as? Int)
}

print("\(checked) checks, \(failed) failed")
exit(failed == 0 ? 0 : 1)
