import Foundation
import Security

/// The phone's key and the ones still to be taken out, in the Keychain: only for this phone, never in a
/// backup, and readable with the screen locked once it has been unlocked since it was switched on.
enum Vault {
  enum Item: String {
    case key
    case leaving
  }

  static func read(_ item: Item) -> String? {
    var query = place(item)
    query[kSecReturnData] = true
    var found: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
    return String(data: data, encoding: .utf8)
  }

  static func write(_ text: String?, _ item: Item) {
    SecItemDelete(place(item) as CFDictionary)
    guard let text else { return }
    var new = place(item)
    new[kSecValueData] = Data(text.utf8)
    new[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    SecItemAdd(new as CFDictionary, nil)
  }

  private static func place(_ item: Item) -> [CFString: Any] {
    [kSecClass: kSecClassGenericPassword, kSecAttrService: "race", kSecAttrAccount: item.rawValue]
  }
}
