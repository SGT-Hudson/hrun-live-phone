import Foundation

/// The sounds of the voice cheers on the phone, where only the app reads them. /privacidad promises that none stays
/// when the race ends or the link is undone. The twin of `CheerSounds.kt`.
struct CheerSounds {
  let folder: URL

  func has(_ id: Int) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }

  func read(_ id: Int) -> Data? { try? Data(contentsOf: file(id)) }

  /// How much of it has come.
  func size(_ id: Int) -> Int { size(has(id) ? file(id) : half(id)) }

  /// Adds what came `from` that byte on, and says why if it cannot. It has its own name only when it is whole, as the app
  /// may die in the middle; and what is here already is not asked for again. `of`: what these bytes are a piece of, as the
  /// server names it; nil when they are all there is.
  func add(_ id: Int, from: Int, _ data: Data, of: String?) -> String? {
    let next = folder.appendingPathComponent("\(id).\(of ?? "whole")")
    if let before = half(id), before.lastPathComponent != next.lastPathComponent || of == nil { erase(before) }
    guard of == nil || size(next) == from else {
      // The server makes it in another way since the last piece: from the beginning.
      erase(next)
      return "other bytes"
    }
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      if !FileManager.default.fileExists(atPath: next.path) {
        // With the usual stricter protection it could not be written with the phone locked.
        try Data().write(to: next, options: .completeFileProtectionUntilFirstUserAuthentication)
      }
      let end = try FileHandle(forWritingTo: next)
      defer { try? end.close() }
      try end.seekToEnd()
      try end.write(contentsOf: data)
      let left = of.map(Self.size(of:)).map { $0 - size(next) } ?? 0
      if left == 0 {
        try? FileManager.default.removeItem(at: file(id))
        try FileManager.default.moveItem(at: next, to: file(id))
      } else if left < 0 || data.isEmpty {
        erase(next)
        return "not a piece"
      }
      return nil
    } catch {
      return "no room"
    }
  }

  /// The bytes in all of what a piece is `of`.
  static func size(of: String) -> Int { of.split(separator: "-").first.flatMap { Int($0) } ?? 0 }

  /// What there is of one that is not whole yet, in `<id>.<what it is of>`.
  private func half(_ id: Int) -> URL? {
    names.first { $0.hasPrefix("\(id).") }.map { folder.appendingPathComponent($0) }
  }

  private func size(_ file: URL?) -> Int {
    file.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? NSNumber }?.intValue ?? 0
  }

  private var names: [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }

  private func erase(_ file: URL) { try? FileManager.default.removeItem(at: file) }

  /// Erases the ones that are of no more use.
  func keepOnly(_ ids: Set<Int>) {
    for name in names where !(Int(name.prefix { $0 != "." }).map(ids.contains) ?? false) { erase(folder.appendingPathComponent(name)) }
  }

  func clear() { keepOnly([]) }

  private func file(_ id: Int) -> URL { folder.appendingPathComponent(String(id)) }
}
