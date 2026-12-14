import CryptoKit
import Foundation

/// The answer to OBS's password challenge, as obs-websocket v5 defines it: hash the password
/// with the salt, then hash that with the challenge. The password itself is never sent.
/// Alone in this file because it is the only part of the OBS client that needs CryptoKit.
public enum OBSAuth {
    public static func response(password: String, salt: String, challenge: String) -> String {
        let secret = Data(SHA256.hash(data: Data((password + salt).utf8))).base64EncodedString()
        return Data(SHA256.hash(data: Data((secret + challenge).utf8))).base64EncodedString()
    }
}
