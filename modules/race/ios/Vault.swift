import Foundation
import Security

/// The phone's key and the ones still to be taken out, in the Keychain: only for this phone, never in a
/// backup, and readable with the screen locked once it has been unlocked since it was switched on.
enum Vault {
  enum Item: String {
    case key
    case leaving
  }

  enum Opened: Equatable {
    case text(String)
    /// It is not here and will not be: a backup put on another phone.
    case lost
    /// The Keychain did not answer as it should, or the phone has not been unlocked yet. It may the next time.
    case notNow
  }

  struct Failure: Error {
    let code: OSStatus
  }

  static func read(_ item: Item) -> Opened {
    var query = place(item)
    query[kSecReturnData] = true
    var found: CFTypeRef?
    switch SecItemCopyMatching(query as CFDictionary, &found) {
    case errSecSuccess: return (found as? Data).flatMap { String(data: $0, encoding: .utf8) }.map(Opened.text) ?? .lost
    case errSecItemNotFound: return .lost
    default: return .notNow
    }
  }

  /// Throws when it could not be kept, and what there was is still there.
  static func write(_ text: String, _ item: Item) throws {
    let value: [CFString: Any] = [
      kSecValueData: Data(text.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    var code = SecItemUpdate(place(item) as CFDictionary, value as CFDictionary)
    if code == errSecItemNotFound { code = SecItemAdd(place(item).merging(value) { _, new in new } as CFDictionary, nil) }
    guard code == errSecSuccess else { throw Failure(code: code) }
  }

  static func erase(_ item: Item) {
    SecItemDelete(place(item) as CFDictionary)
  }

  private static func place(_ item: Item) -> [CFString: Any] {
    [kSecClass: kSecClassGenericPassword, kSecAttrService: "race", kSecAttrAccount: item.rawValue]
  }
}
