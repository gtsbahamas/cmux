import Foundation

/// A scope over which a Claude account can be "dry" (rate/usage limited).
///
/// Encodes to a stable string key (`key`) so that `[LimitScope: Date]`
/// dictionaries (see `ClaudeAccount.dryUntil`) serialize as a plain
/// `[String: Date]` JSON object rather than the default alternating
/// key/value array Swift uses for non-string dictionary keys.
enum LimitScope: Hashable, Codable, CodingKeyRepresentable {
    case session
    case week
    case model(String)

    /// Stable string key: `"session"`, `"week"`, or `"model:<name>"`.
    var key: String {
        switch self {
        case .session:
            return "session"
        case .week:
            return "week"
        case .model(let name):
            return "model:\(name)"
        }
    }

    init?(key: String) {
        switch key {
        case "session":
            self = .session
        case "week":
            self = .week
        default:
            guard key.hasPrefix("model:") else { return nil }
            self = .model(String(key.dropFirst("model:".count)))
        }
    }

    // MARK: Codable (standalone encode/decode uses the same string key)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let scope = LimitScope(key: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown LimitScope key: \(raw)"
            )
        }
        self = scope
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(key)
    }

    // MARK: CodingKeyRepresentable (lets `[LimitScope: Date]` encode/decode as a
    // JSON object keyed by `key`, instead of an alternating key/value array)

    private struct LimitScopeCodingKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    var codingKey: CodingKey {
        LimitScopeCodingKey(stringValue: key)
    }

    init?<T: CodingKey>(codingKey: T) {
        self.init(key: codingKey.stringValue)
    }
}

struct ClaudeAccountUsage: Codable, Equatable {
    var sessionPercent: Double?
    var weekPercent: Double?
    var perModelPercent: [String: Double]
    var fetchedAt: Date
}

struct ClaudeAccount: Codable, Equatable {
    var name: String
    var order: Int
    var addedAt: Date
    /// Encoded as `[String: Date]` via `LimitScope.key` (see `LimitScope`).
    var dryUntil: [LimitScope: Date]
    var invalid: Bool
    var lastUsage: ClaudeAccountUsage?

    func isDry(for scope: LimitScope, now: Date) -> Bool {
        guard let until = dryUntil[scope] else { return false }
        return now < until
    }
}

/// File-backed registry of Claude Code accounts: `registry.json` (no secrets),
/// one `<name>.token` file per account, and an `active` pointer file.
///
/// Mirrors the atomic-write idiom used by `SocketControlPasswordStore`
/// (`Sources/SocketControlSettings.swift`): create the directory with
/// `0o700`, write with `.atomic`, then tighten the file to `0o600`. Every
/// public method serializes through a private queue so registry/token/active
/// mutations never interleave.
final class ClaudeAccountStore {
    enum StoreError: LocalizedError, Equatable {
        case invalidName(String)
        case duplicateName(String)
        case unknownAccount(String)
        case invalidReorder

        var errorDescription: String? {
            switch self {
            case .invalidName(let name):
                return "Invalid Claude account name \"\(name)\". Names must match [a-z0-9-]{1,40}."
            case .duplicateName(let name):
                return "A Claude account named \"\(name)\" already exists."
            case .unknownAccount(let name):
                return "No Claude account named \"\(name)\" exists."
            case .invalidReorder:
                return "reorder(names:) must contain exactly the current set of account names, each exactly once."
            }
        }
    }

    static let shared = ClaudeAccountStore(directoryURL: ClaudeAccountStore.defaultDirectoryURL())

    private static let registryFileName = "registry.json"
    private static let activeFileName = "active"
    private static let validNameCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
    private static let maxNameLength = 40

    private let directoryURL: URL
    private let registryFileURL: URL
    private let activeFileURL: URL
    private let queue = DispatchQueue(label: "com.cmuxterm.app.claude-accounts")

    private var cachedAccounts: [ClaudeAccount]
    private var cachedActiveName: String?

    init(directoryURL: URL) {
        self.directoryURL = directoryURL
        self.registryFileURL = directoryURL.appendingPathComponent(Self.registryFileName, isDirectory: false)
        self.activeFileURL = directoryURL.appendingPathComponent(Self.activeFileName, isDirectory: false)
        self.cachedAccounts = Self.loadRegistry(from: registryFileURL)
        self.cachedActiveName = Self.loadActive(from: activeFileURL)
    }

    static func defaultDirectoryURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent("cmux", isDirectory: true)
            .appendingPathComponent("claude-accounts", isDirectory: true)
    }

    // MARK: - Public API

    func accounts() -> [ClaudeAccount] {
        queue.sync { cachedAccounts.sorted { $0.order < $1.order } }
    }

    func activeAccountName() -> String? {
        queue.sync { cachedActiveName }
    }

    func add(name: String, token: String) throws {
        try queue.sync {
            try validateName(name)
            guard !cachedAccounts.contains(where: { $0.name == name }) else {
                throw StoreError.duplicateName(name)
            }
            let nextOrder = (cachedAccounts.map(\.order).max() ?? -1) + 1
            let account = ClaudeAccount(
                name: name,
                order: nextOrder,
                addedAt: Date(),
                dryUntil: [:],
                invalid: false,
                lastUsage: nil
            )
            // Compute the intended new state locally and perform the fallible
            // disk writes BEFORE touching `cachedAccounts`, so a thrown error
            // (token write or registry persist) leaves the in-memory cache
            // exactly as it was — never ahead of what's actually on disk.
            let newAccounts = cachedAccounts + [account]
            try writeToken(token, for: name)
            try persistRegistry(newAccounts)
            cachedAccounts = newAccounts
            if cachedActiveName == nil {
                try setActiveLocked(name)
            }
        }
    }

    func remove(name: String) throws {
        try queue.sync {
            guard let index = cachedAccounts.firstIndex(where: { $0.name == name }) else {
                throw StoreError.unknownAccount(name)
            }
            // Same discipline as `add`: compute the new state locally, do the
            // fallible writes first, only mutate `cachedAccounts` on success.
            var newAccounts = cachedAccounts
            newAccounts.remove(at: index)
            try deleteToken(for: name)
            try persistRegistry(newAccounts)
            cachedAccounts = newAccounts
            if cachedActiveName == name {
                if let next = cachedAccounts.sorted(by: { $0.order < $1.order }).first?.name {
                    try setActiveLocked(next)
                } else {
                    try clearActiveLocked()
                }
            }
        }
    }

    func reorder(names: [String]) throws {
        try queue.sync {
            let currentNames = Set(cachedAccounts.map(\.name))
            guard Set(names) == currentNames, names.count == currentNames.count else {
                throw StoreError.invalidReorder
            }
            // Compute reordered state locally; persist before committing to
            // the cache so a failed write never leaves `cachedAccounts`
            // reporting an order that isn't on disk.
            var newAccounts = cachedAccounts
            for (index, name) in names.enumerated() {
                if let i = newAccounts.firstIndex(where: { $0.name == name }) {
                    newAccounts[i].order = index
                }
            }
            try persistRegistry(newAccounts)
            cachedAccounts = newAccounts
        }
    }

    func setActive(name: String) throws {
        try queue.sync {
            guard cachedAccounts.contains(where: { $0.name == name }) else {
                throw StoreError.unknownAccount(name)
            }
            try setActiveLocked(name)
        }
    }

    func token(for name: String) -> String? {
        queue.sync { try? readToken(for: name) }
    }

    func markDry(name: String, scope: LimitScope, until: Date) {
        queue.sync {
            guard let index = cachedAccounts.firstIndex(where: { $0.name == name }) else { return }
            cachedAccounts[index].dryUntil[scope] = until
            do {
                try persistRegistry()
            } catch {
                #if DEBUG
                NSLog("ClaudeAccountStore.markDry: persistRegistry failed for \"%@\": %@", name, String(describing: error))
                #endif
            }
        }
    }

    func clearDry(name: String, scope: LimitScope) {
        queue.sync {
            guard let index = cachedAccounts.firstIndex(where: { $0.name == name }) else { return }
            cachedAccounts[index].dryUntil.removeValue(forKey: scope)
            do {
                try persistRegistry()
            } catch {
                #if DEBUG
                NSLog("ClaudeAccountStore.clearDry: persistRegistry failed for \"%@\": %@", name, String(describing: error))
                #endif
            }
        }
    }

    func markInvalid(name: String) {
        queue.sync {
            guard let index = cachedAccounts.firstIndex(where: { $0.name == name }) else { return }
            cachedAccounts[index].invalid = true
            do {
                try persistRegistry()
            } catch {
                #if DEBUG
                NSLog("ClaudeAccountStore.markInvalid: persistRegistry failed for \"%@\": %@", name, String(describing: error))
                #endif
            }
        }
    }

    func updateUsage(name: String, usage: ClaudeAccountUsage) {
        queue.sync {
            guard let index = cachedAccounts.firstIndex(where: { $0.name == name }) else { return }
            cachedAccounts[index].lastUsage = usage
            do {
                try persistRegistry()
            } catch {
                #if DEBUG
                NSLog("ClaudeAccountStore.updateUsage: persistRegistry failed for \"%@\": %@", name, String(describing: error))
                #endif
            }
        }
    }

    // MARK: - Name validation

    private func validateName(_ name: String) throws {
        guard !name.isEmpty, name.count <= Self.maxNameLength else {
            throw StoreError.invalidName(name)
        }
        guard name.unicodeScalars.allSatisfy({ Self.validNameCharacters.contains($0) }) else {
            throw StoreError.invalidName(name)
        }
    }

    // MARK: - Active pointer (must be called from inside `queue.sync`)

    private func setActiveLocked(_ name: String) throws {
        let data = Data((name + "\n").utf8)
        try atomicWrite(data, to: activeFileURL)
        cachedActiveName = name
    }

    private func clearActiveLocked() throws {
        if FileManager.default.fileExists(atPath: activeFileURL.path) {
            try FileManager.default.removeItem(at: activeFileURL)
        }
        cachedActiveName = nil
    }

    private static func loadActive(from fileURL: URL) -> String? {
        guard let data = try? Data(contentsOf: fileURL),
              let raw = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Token files (must be called from inside `queue.sync`)

    private func tokenFileURL(for name: String) -> URL {
        directoryURL.appendingPathComponent("\(name).token", isDirectory: false)
    }

    private func writeToken(_ token: String, for name: String) throws {
        try atomicWrite(Data(token.utf8), to: tokenFileURL(for: name))
    }

    private func readToken(for name: String) throws -> String? {
        let url = tokenFileURL(for: name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return String(data: data, encoding: .utf8)
    }

    private func deleteToken(for name: String) throws {
        let url = tokenFileURL(for: name)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    // MARK: - Registry (must be called from inside `queue.sync`)

    /// Encodes and atomically writes `registry.json`.
    ///
    /// Pass an explicit `accounts` array to persist a *candidate* new state
    /// without first mutating `cachedAccounts` (see `add`/`remove`/`reorder`,
    /// which write-then-commit so a thrown error never leaves the in-memory
    /// cache ahead of what's actually on disk). Omit it to persist the
    /// current `cachedAccounts` (used by the non-throwing mutators, which
    /// mutate the cache first since they have no failure path to roll back).
    private func persistRegistry(_ accounts: [ClaudeAccount]? = nil) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .deferredToDate
        let sorted = (accounts ?? cachedAccounts).sorted { $0.order < $1.order }
        let data = try encoder.encode(sorted)
        try atomicWrite(data, to: registryFileURL)
    }

    private static func loadRegistry(from fileURL: URL) -> [ClaudeAccount] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        guard let accounts = try? decoder.decode([ClaudeAccount].self, from: data) else { return [] }
        return accounts.sorted { $0.order < $1.order }
    }

    // MARK: - Shared atomic-write idiom (mirrors SocketControlPasswordStore.savePassword)

    private func atomicWrite(_ data: Data, to fileURL: URL) throws {
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try data.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
