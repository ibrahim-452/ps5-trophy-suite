import Foundation
import Security

public protocol SessionTokenStore: Sendable {
    func loadRefreshToken() async throws -> String?
    func saveRefreshToken(_ token: String) async throws
    func clear() async throws
}

public actor KeychainSessionStore: SessionTokenStore {
    private struct StoredPayload: Codable {
        let version: Int
        let refreshToken: String
    }

    private let service: String
    private let account: String

    public init(
        service: String = "kiikeep.ps5-trophy-sync.psn",
        account: String = "refresh-token"
    ) {
        self.service = service
        self.account = account
    }

    public func loadRefreshToken() throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw TrophySyncError.psnNetwork(.keychainLoadFailed)
        }
        do {
            let payload = try JSONDecoder().decode(StoredPayload.self, from: data)
            guard payload.version == 1,
                  payload.refreshToken.count >= 8,
                  payload.refreshToken.count <= 8192 else {
                try? clear()
                throw TrophySyncError.psnNetwork(.keychainLoadFailed)
            }
            return payload.refreshToken
        } catch {
            try? clear()
            throw TrophySyncError.psnNetwork(.keychainLoadFailed)
        }
    }

    public func saveRefreshToken(_ token: String) throws {
        guard token.count >= 8, token.count <= 8192 else {
            throw TrophySyncError.psnNetwork(.keychainSaveFailed)
        }
        let data = try JSONEncoder().encode(StoredPayload(version: 1, refreshToken: token))
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(baseQuery as CFDictionary)

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            if status == errSecNotAvailable || status == errSecInteractionNotAllowed {
                throw TrophySyncError.psnNetwork(.keychainUnavailable)
            }
            throw TrophySyncError.psnNetwork(.keychainSaveFailed)
        }
    }

    public func clear() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw TrophySyncError.psnNetwork(.keychainSaveFailed)
        }
    }
}
