import Foundation
import Security

/// Where the OBS WebSocket password comes from. It lives in the Keychain or the environment,
/// never in a file, a log line, or the command's output.
public enum OBSPassword {
    public static let environmentVariable = "OBS_WEBSOCKET_PASSWORD"
    public static let service = "com.greenroomformac.GreenRoom.obs"
    static let account = "websocket"

    /// The environment first, so a script or an agent can supply it without the Keychain asking
    /// anyone anything. Then what the app saved. Nil is fine when OBS has authentication off.
    public static func current() -> String? {
        if let given = ProcessInfo.processInfo.environment[environmentVariable], !given.isEmpty { return given }
        return saved()
    }

    /// The password saved in Settings. The first time the `greenroom` command reads it, macOS
    /// asks whether to allow that, because the app saved it and the command is a different program.
    public static func saved() -> String? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else {
            return nil
        }
        return String(bytes: data, encoding: .utf8)
    }

    /// Saves the password, or forgets it when given an empty one. False if the Keychain refused.
    @discardableResult
    public static func save(_ password: String) -> Bool {
        let removed = SecItemDelete(item as CFDictionary)
        guard !password.isEmpty else { return removed == errSecSuccess || removed == errSecItemNotFound }
        var added = item
        added[kSecValueData as String] = Data(password.utf8)
        return SecItemAdd(added as CFDictionary, nil) == errSecSuccess
    }

    private static var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}
