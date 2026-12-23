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

func text(_ value: Any) -> String {
  String(data: try! JSONSerialization.data(withJSONObject: value), encoding: .utf8)!
}

/// What the app would find after being closed: it goes through text, as in the file it is saved in.
func relaunched(_ rules: RaceRules, at: Int) -> RaceRules {
  let data = try! JSONSerialization.data(withJSONObject: rules.saved())
  return RaceRules(at: at, saved: try! JSONSerialization.jsonObject(with: data) as? [String: Any])
}

// A step does what it names, in this order, and then what it expects is looked at.
for one in cases["races"]! {
  var rules = RaceRules(at: 0)
  for step in one["steps"] as! [[String: Any]] {
    let at = step["at"] as! Int
    let name = "\(one["name"]!), at \(at)"
    if step["relaunch"] != nil { rules = relaunched(rules, at: at) }
    if let last = step["waited"] as? Int { rules.waited(last) }
    if step["begin"] != nil { rules = RaceRules(at: at, saved: RaceRules.begin(rules.saved(), at: at)) }
    if let answer = step["answer"] as? [String: Any] { rules.answered(sent: at, at: at, Answer(answer)!) }
    if let minutes = step["mute"] as? Int { rules.mute(at: at, ms: minutes * 60_000) }
    if step["unmute"] != nil { rules.unmute() }
    if let said = step["repeat"] as? Bool { expect("\(name), repeat", rules.repeatLast(), said) }
    if step["finish"] != nil { rules.finish() }
    if let count = step["settled"] as? Int { rules.settled(count) }
    if step["began"] != nil { rules.began(at: at) }
    if step["ended"] != nil { rules.ended(at: at) }
    if step["failed"] != nil { rules.failed() }
    if let says = step["says"] {
      expect("\(name), says", rules.next(at: at, speaker: step["speaker"] as? Bool ?? false)?.text, says as? String)
    }
    if let since = step["since"] as? Int { expect("\(name), since", rules.since, since) }
    if let left = step["mutedMs"] as? Int { expect("\(name), mutedMs", rules.mutedFor(at: at), left) }
    if let reports = step["reports"] { expect("\(name), reports", text(rules.batch().map(\.json)), text(reports)) }
  }
}

for one in cases["clock"]! {
  let rules = RaceRules(at: 0)
  expect(one["name"], rules.serverTime(at: 0), nil)
  for answer in one["answers"] as! [[String: Int]] {
    rules.setClock(sent: answer["sent"]!, received: answer["received"]!, now: answer["now"]!)
  }
  expect(one["name"], rules.serverTime(at: one["at"] as! Int), one["server"] as? Int)
}

for one in cases["voice"]! {
  var voice = VoiceHealth()
  for event in one["told"] as! [[String: Any]] {
    voice.told(event["e"] as! String, ok: event["ok"] as? Bool, why: event["why"] as? String)
  }
  expect(one["name"], voice.isBroken, one["broken"] as! Bool)
}

print("\(checked) checks, \(failed) failed")
exit(failed == 0 ? 0 : 1)
