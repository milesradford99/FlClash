import Foundation
import Security

struct FixedIspProfile: Codable {
    var subscription: String
    var socksURL: String
    var expectedIP: String
    var configuration: Data
}

enum ProfileStore {
    private static func query() throws -> [String: Any] {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "ISPKeychainGroup") as? String,
              !group.isEmpty else {
            throw ProfileError.keychain(errSecMissingEntitlement)
        }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: group,
            kSecAttrService as String: "FlClash ISP",
            kSecAttrAccount as String: "fixed-profile",
        ]
    }

    static func load() throws -> FixedIspProfile? {
        var request = try query()
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw ProfileError.keychain(status)
        }
        return try JSONDecoder().decode(FixedIspProfile.self, from: data)
    }

    static func save(_ profile: FixedIspProfile) throws {
        let request = try query()
        let data = try JSONEncoder().encode(profile)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(request as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw ProfileError.keychain(status) }
        var item = request
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw ProfileError.keychain(added) }
    }
}

enum ProfileError: LocalizedError {
    case keychain(OSStatus)
    case missing
    case invalidSubscription
    case download
    case invalidConfiguration
    case unavailable

    var errorDescription: String? {
        switch self {
        case .keychain(let code): return "Unable to access the saved ISP configuration (\(code))."
        case .missing: return "Save a VPN subscription and SOCKS5 exit first."
        case .invalidSubscription: return "Enter a valid HTTPS subscription URL."
        case .download: return "The subscription could not be downloaded."
        case .invalidConfiguration: return "The fixed ISP configuration could not be prepared."
        case .unavailable: return "The VPN extension is unavailable."
        }
    }
}
