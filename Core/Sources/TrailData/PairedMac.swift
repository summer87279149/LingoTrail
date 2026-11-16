import Foundation
import Security
import TrailDomain

struct PairedMac: Codable, Sendable {
    let serviceId: String
    var address: URL
    let certificateSha256: String
    let accessToken: String

    var display: MacConnection {
        MacConnection(address: address.absoluteString)
    }
}

struct PairingCode: Decodable {
    let protocolVersion: Int
    let serviceId: String
    let address: String
    let certificateSha256: String
    let pairingToken: String

    static func parse(_ text: String) throws -> Self {
        guard text.utf8.count <= 4096,
              let code = try? APIJSON.decode(Self.self, from: Data(text.trimmed.utf8)),
              code.protocolVersion == 1, UUID(uuidString: code.serviceId) != nil,
              code.fingerprint.count == 64,
              code.fingerprint.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              code.pairingToken.utf8.count <= 512,
              let decoded = decodeToken(code.pairingToken), decoded.count >= 32 else {
            throw TrailError.message("配对码无效，请在 Mac 上生成新码。")
        }
        return code
    }

    var fingerprint: String { certificateSha256.lowercased().replacingOccurrences(of: ":", with: "") }

    static func httpsAddress(_ text: String) throws -> URL {
        let text = text.trimmed
        let withScheme = text.contains("://") ? text : "https://" + text
        guard var components = URLComponents(string: withScheme),
              components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, ["", "/"].contains(components.path),
              components.port.map({ (1...65535).contains($0) }) ?? true else {
            throw TrailError.message("请输入 Mac 的 HTTPS 地址，例如 mac.local:8443。")
        }
        components.path = ""
        guard let url = components.url else { throw TrailError.message("Mac 地址无效。") }
        return url
    }

    private static func decodeToken(_ token: String) -> Data? {
        let alphabet = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard token.unicodeScalars.allSatisfy(alphabet.contains) else { return nil }
        let padded = token.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: padded + String(repeating: "=", count: (4 - padded.count % 4) % 4))
    }
}

enum MacKeychain {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "LingoTrail.PairedMac.v1",
            kSecAttrAccount as String: "lan",
        ]
    }

    static func load() throws -> PairedMac? {
        var result: CFTypeRef?
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw readError }
        return try APIJSON.decode(PairedMac.self, from: data)
    }

    static func save(_ mac: PairedMac) throws {
        let data = try APIJSON.encode(mac)
        let change = [kSecValueData as String: data]
        let updated = SecItemUpdate(query as CFDictionary, change as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw readError }
        var new = query
        new[kSecValueData as String] = data
        new[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(new as CFDictionary, nil) == errSecSuccess else { throw readError }
    }

    private static let readError = TrailError.message("手机未能读写配对凭据。请解锁手机后重试。")
}
