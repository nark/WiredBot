// WiredBot — OfflineMessageCrypto.swift
// Encrypts a private message for somebody who is not connected, as Wired Client does: the server
// only keeps messages it cannot read. The bot writes such messages, it never reads any.
//
// One copy for each device of the recipient. X25519 and ChaCha20-Poly1305 (version 1), with
// ML-KEM-768 besides when the device published such a key (version 2). The formats are described
// in OfflineMessageCrypto.swift of Wired Client; both must stay the same.

import Crypto
import Foundation
import WiredSwift

enum OfflineMessageCrypto {
    enum CryptoError: Error { case invalidKey }

    static func encrypt(_ text: String, for key: Data, kemKey: Data?) throws -> String {
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key)
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let ephemeralKey = ephemeral.publicKey.rawRepresentation
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)

        var blob: Data
        let symmetricKey: SymmetricKey
        if let kemKey {
            // A malformed key is not replaced by the X25519 one alone, which would quietly give less.
            guard let capsule = try? WiredMLKEM768.encapsulate(to: kemKey) else { throw CryptoError.invalidKey }
            var material = shared.withUnsafeBytes { Data($0) } + capsule.sharedSecret
            defer { material.resetBytes(in: 0..<material.count) }
            symmetricKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: material),
                                                  salt: ephemeralKey + capsule.ciphertext,
                                                  info: Data("wired-offline-v2".utf8) + key + kemKey,
                                                  outputByteCount: 32)
            blob = Data([0x02]) + ephemeralKey + capsule.ciphertext
        } else {
            symmetricKey = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeralKey,
                                                          sharedInfo: Data("wired-offline-v1".utf8), outputByteCount: 32)
            blob = Data([0x01]) + ephemeralKey
        }
        let sealed = try ChaChaPoly.seal(Data(text.utf8), using: symmetricKey)
        blob.append(contentsOf: sealed.nonce)
        blob.append(sealed.ciphertext)
        blob.append(sealed.tag)
        return blob.base64EncodedString()
    }
}
