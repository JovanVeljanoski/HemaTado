import CryptoKit
import Foundation
import Security

// Store the HomeKit controller identity independently of ad hoc code signatures.
// The encrypted file belongs to this user and the wrapping key is bound to this Mac.
// Never persist the setup PIN or fall back to plaintext.
struct PairingStore {
    private struct Envelope: Codable {
        let deviceKey: Data
        let encapsulated: Data
        let ciphertext: Data
    }
    private typealias Key = SecureEnclave.P256.KeyAgreement.PrivateKey
    private let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256
    private let context = Data("org.hematado.mac/bridge/v1".utf8)
    private let folder: URL
    private var file: URL { folder.appendingPathComponent("bridge-v1.enc") }
    static let current = PairingStore(
        folder: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("org.hematado.mac/Pairing", isDirectory: true))
    init(folder: URL) { self.folder = folder }
    var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    private func decrypt(_ data: Data) throws -> Data {
        let box = try PropertyListDecoder().decode(Envelope.self, from: data)
        let key = try Key(dataRepresentation: box.deviceKey)
        var recipient = try HPKE.Recipient(
            privateKey: key, ciphersuite: suite, info: context, encapsulatedKey: box.encapsulated)
        return try recipient.open(box.ciphertext)
    }
    func load() throws -> JSON? {
        guard exists else { return nil }
        do { return try object(decrypt(Data(contentsOf: file))) } catch {
            throw Problem("This Mac cannot open its saved bridge pairing.")
        }
    }
    // Check device support, folder permissions and key recovery before taking a pairing slot.
    func prepare() throws -> (JSON) throws -> Void {
        guard SecureEnclave.isAvailable,
            let policy = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage], nil)
        else {
            throw Problem("Secure Enclave unavailable. Pairing has not started.")
        }
        let manager = FileManager.default
        try manager.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attrs = try manager.attributesOfItem(atPath: folder.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
            attrs[.ownerAccountID] as? UInt32 == getuid(),
            attrs[.posixPermissions] as? Int == 0o700,
            manager.isWritableFile(atPath: folder.path)
        else {
            throw Problem("The bridge folder must be private and writable.")
        }
        let key = try Key(accessControl: policy)
        func encrypt(_ plaintext: Data) throws -> Data {
            var sender = try HPKE.Sender(recipientKey: key.publicKey, ciphersuite: suite, info: context)
            return try PropertyListEncoder().encode(
                Envelope(
                    deviceKey: key.dataRepresentation, encapsulated: sender.encapsulatedKey,
                    ciphertext: sender.seal(plaintext)))
        }
        guard try decrypt(encrypt(context)) == context else { throw Problem("Could not verify local storage.") }
        return { record in
            let plaintext = try bytes(record)
            let data = try encrypt(plaintext)
            guard try decrypt(data) == plaintext else { throw Problem("Could not verify the pairing file.") }
            let tmp = folder.appendingPathComponent(UUID().uuidString)
            defer { try? manager.removeItem(at: tmp) }
            try data.write(to: tmp, options: .withoutOverwriting)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
            guard rename(tmp.path, file.path) == 0 else { throw Problem("Could not save local pairing.") }
        }
    }
    func remove() throws { if exists { try FileManager.default.removeItem(at: file) } }
}
