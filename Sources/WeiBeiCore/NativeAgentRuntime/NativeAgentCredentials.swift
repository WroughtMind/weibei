import Foundation

/// WeiBei-owned credential file (not the system keychain).
/// Permissions 0600, atomic replace, corrupt file rotated to `.bak`.
public struct NativeAgentCredentialRecord: Codable, Equatable, Sendable {
    public var provider: String
    public var apiKey, accessToken, refreshToken, accountID, boundEndpoint: String?
    public var expiresAt: Date?

    public init(provider: String, apiKey: String? = nil, accessToken: String? = nil, refreshToken: String? = nil, expiresAt: Date? = nil, accountID: String? = nil, boundEndpoint: String? = nil) {
        (self.provider, self.apiKey, self.accessToken, self.refreshToken, self.expiresAt, self.accountID, self.boundEndpoint) = (provider, apiKey, accessToken, refreshToken, expiresAt, accountID, boundEndpoint)
    }

    public func apiKey(for provider: AgentProviderID, endpoint: AgentProviderEndpoint) throws -> String? {
        guard endpoint.matchesCredentialBinding(for: provider, boundEndpoint: boundEndpoint) else { throw AgentProviderEndpointError.azureCredentialRequiresReentry }
        return apiKey?.isEmpty == false ? apiKey : nil
    }
}

public struct NativeAgentCredentialStore: Sendable {
    public var fileURL: URL
    public init(fileURL: URL) { self.fileURL = fileURL }
    private var backupURL: URL { fileURL.appendingPathExtension("bak") }

    public static func defaultStore() throws -> NativeAgentCredentialStore { .init(fileURL: try WeiBeiAgentDataPaths.ensureNativeAgentDirectory().appendingPathComponent("credentials.json")) }
    private static func decode(_ url: URL) throws -> [String: NativeAgentCredentialRecord] { try JSONDecoder().decode([String: NativeAgentCredentialRecord].self, from: Data(contentsOf: url)) }

    public func load() throws -> [String: NativeAgentCredentialRecord] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return [:] }
        do { return try Self.decode(fileURL) } catch {
            guard fm.fileExists(atPath: backupURL.path) else { throw error }
            return try Self.decode(backupURL)
        }
    }

    public func save(_ records: [String: NativeAgentCredentialRecord]) throws {
        let fm = FileManager.default, temp = fileURL.appendingPathExtension("tmp")
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: fileURL.path) {
            try? fm.removeItem(at: backupURL)
            try fm.copyItem(at: fileURL, to: backupURL)
        }
        try JSONEncoder().encode(records).write(to: temp, options: .atomic)
        if fm.fileExists(atPath: fileURL.path) { try fm.removeItem(at: fileURL) }
        try fm.moveItem(at: temp, to: fileURL)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func mutate(_ update: (inout [String: NativeAgentCredentialRecord]) -> Void) throws {
        var records = try load()
        update(&records)
        try save(records)
    }

    public func upsert(_ record: NativeAgentCredentialRecord) throws { try mutate { $0[record.provider] = record } }

    public func remove(provider: String) throws {
        try mutate { $0[provider] = nil }
        try scrubBackup(provider: provider)
    }

    public func scrubBackup(provider: String) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: backupURL.path) else { return }
        guard let records = try? Self.decode(backupURL) else {
            try fm.removeItem(at: backupURL)
            return
        }
        var next = records
        next[provider] = nil
        if next.isEmpty { try fm.removeItem(at: backupURL) } else if next != records {
            try JSONEncoder().encode(next).write(to: backupURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
        }
    }

    public static func apiKey(forProviderID id: String) throws -> String? { (try defaultStore().load()[id]?.apiKey).flatMap { $0.isEmpty ? nil : $0 } }
    public func posixPermissions() throws -> Int { (try FileManager.default.attributesOfItem(atPath: fileURL.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0 }
}
