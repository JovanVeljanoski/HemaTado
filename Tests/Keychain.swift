import Foundation
import Security

// Run explicitly on a Mac with an unlocked test Keychain. No tado° data is used.
@main
struct KeychainTest {
    static func main() throws {
        let test = "test-" + UUID().uuidString
        try Vault.insert(test, ["value": "synthetic"])
        defer { try? Vault.save(test, nil) }
        let saved = try Vault.get(test)
        precondition(saved?["value"] as? String == "synthetic")
        let first = prefs.string(forKey: "keychain." + test)
        try Vault.insert(test, ["value": "reconnected"])
        precondition(first != nil && prefs.string(forKey: "keychain." + test) == first)
        let reconnected = try Vault.get(test)
        precondition(reconnected?["value"] as? String == "reconnected")
        try Vault.save(test, ["value": "updated"])
        let updated = try Vault.get(test)
        precondition(updated?["value"] as? String == "updated")
        try Vault.save(test, nil)
        let removed = try Vault.get(test)
        precondition(removed == nil)
        var allowed: DarwinBoolean = true
        precondition(SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess && !allowed.boolValue)
        print("Noninteractive Keychain round trip passed.")
    }
}
