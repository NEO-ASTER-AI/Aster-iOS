import Foundation
import Security

struct Pairing {
    let origin: String
    let id: String
    let code: String

    init(origin: String, id: String, code: String) throws {
        let address = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        let identifier = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let url = URLComponents(string: address), url.scheme == "https",
              let hostname = url.host, !hostname.isEmpty, url.user == nil, url.password == nil,
              url.fragment == nil, url.query == nil, ["", "/"].contains(url.path),
              url.port.map({ (1...65535).contains($0) }) ?? true,
              UUID(uuidString: identifier)?.uuidString.lowercased() == identifier,
              code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) })
        else { throw URLError(.badURL) }
        self.origin = address
        self.id = identifier
        self.code = code
    }

    init(link: String, fallback: String) throws {
        guard let url = URLComponents(string: link), url.scheme == "aster", url.host == "pair",
              url.path.isEmpty, url.user == nil, url.password == nil, url.fragment == nil, url.port == nil,
              let items = url.queryItems, items.allSatisfy({ ["host", "id", "code"].contains($0.name) }),
              Set(items.map(\.name)).count == items.count,
              let id = items.first(where: { $0.name == "id" })?.value,
              let code = items.first(where: { $0.name == "code" })?.value
        else { throw URLError(.badURL) }
        try self.init(origin: items.first(where: { $0.name == "host" })?.value ?? fallback, id: id, code: code)
    }
}

struct DeviceKey: Decodable {
    let token: String
    let fingerprint: String
}

enum Devices {
    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "io.github.neoasterai.aster.paired"
    ]
    private static func query(_ origin: String) -> [String: Any] {
        var q = base
        q[kSecAttrAccount as String] = origin
        return q
    }
    static func list() -> [String] {
        var q = base
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var raw: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &raw) == errSecSuccess,
              let items = raw as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }
    static func save(_ origin: String, token: String) throws {
        guard token.hasPrefix("aster_"), token.utf8.count == 70 else { throw URLError(.badServerResponse) }
        let q = query(origin)
        let values: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var result = SecItemAdd(q.merging(values) { _, new in new } as CFDictionary, nil)
        if result == errSecDuplicateItem {
            result = SecItemUpdate(q as CFDictionary, values as CFDictionary)
        }
        if result != errSecSuccess { throw URLError(.cannotCreateFile) }
    }
    static func read(_ origin: String) throws -> String {
        var q = query(origin)
        q[kSecReturnData as String] = true
        var raw: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &raw) == errSecSuccess,
              let data = raw as? Data else { throw URLError(.userAuthenticationRequired) }
        return String(decoding: data, as: UTF8.self)
    }
    static func remove(_ origin: String) {
        SecItemDelete(query(origin) as CFDictionary)
    }
}
