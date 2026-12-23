import Foundation
#if canImport(Security)
import Security
#endif

/// La clave de una pantalla de Lounge (`screenIdSecret`). Desde diciembre de 2026 YouTube la exige para vincular y para
/// abrir el canal: sin ella responde 403 «Invalid or missing screen id secret». Va junto al `screenId` con el que nació.
public struct LoungeSecret: Codable, Sendable, Equatable {
    public var screenId: String
    public var secret: String

    public init(screenId: String, secret: String) {
        self.screenId = screenId
        self.secret = secret
    }
}

/// Dónde se guarda la clave entre aperturas de la app. Aparte de `LoungeIdentityStore`, porque quien la tenga puede
/// hacerse pasar por esta pantalla: va al Llavero y no a `UserDefaults`, y no se escribe en el registro.
public protocol LoungeSecretStore: Sendable {
    /// nil = no hay clave guardada. Lanza si la hay y no se puede leer (p. ej. la persona negó el permiso).
    func load() throws -> LoungeSecret?
    func save(_ secret: LoungeSecret) throws
    func delete() throws
}

/// En memoria (pruebas y la CLI).
public final class MemoryLoungeSecretStore: LoungeSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secret: LoungeSecret?

    public init(_ secret: LoungeSecret? = nil) { self.secret = secret }

    public func load() throws -> LoungeSecret? { lock.withLock { secret } }
    public func save(_ secret: LoungeSecret) throws { lock.withLock { self.secret = secret } }
    public func delete() throws { lock.withLock { secret = nil } }
}

#if canImport(Security)
/// En el Llavero de inicio de sesión, en un elemento propio: no toca el de las cuentas (`KeychainStore`).
public struct KeychainLoungeSecretStore: LoungeSecretStore {
    public static let defaultService = "mx.glasstube.remoto"
    private let service: String

    public init(service: String = KeychainLoungeSecretStore.defaultService) { self.service = service }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "pantalla"]
    }

    public func load() throws -> LoungeSecret? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return try? JSONDecoder().decode(LoungeSecret.self, from: data)
    }

    public func save(_ secret: LoungeSecret) throws {
        let data = try JSONEncoder().encode(secret)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Glasstube: control desde el teléfono"
            add[kSecAttrDescription as String] = "Clave de esta pantalla en YouTube"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}
#endif
