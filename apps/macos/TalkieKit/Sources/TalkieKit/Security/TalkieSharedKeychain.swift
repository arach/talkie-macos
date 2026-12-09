// TLK-039 Lane F: the Keychain access group shared by Talkie and TalkieAgent.
//
// Why this exists: provider credentials used to reach TalkieAgent only through
// the `TalkieSharedSettings` mirror, which is a plaintext UserDefaults suite.
// The mirror must not carry credentials (TLK-039 review history). A shared
// Keychain access group lets both signed binaries read the same item, so the
// Agent can hold credentials without a plaintext copy on disk.
//
// Storage rules:
//   - Grouped items live in the data-protection keychain, tagged with
//     `kSecAttrAccessGroup`. Only that keychain honours access groups on macOS.
//   - Ungrouped items are the legacy, file-keychain path. They are still read
//     (so existing keys keep working) and are migrated into the group on the
//     first successful ungrouped read.
//   - When the running binary has no access-group entitlement (unsigned fresh
//     checkouts, `swift test`), every call degrades to the ungrouped path
//     instead of failing.
//
// Current state: the `keychain-access-groups` entitlement is written into
// Talkie.entitlements / Talkie.Release.entitlements / TalkieAgent.entitlements
// but commented out, because it is profile-restricted and TalkieAgent has no
// provisioning profile at all (Talkie's dev profile already grants
// "2U83JFPW66.*"; see the enablement note in those files). So today both
// processes share the ungrouped item under service "to.talkie.shared" — off
// the plaintext mirror, cross-process readable, with a one-time keychain ACL
// prompt on the Agent side. Granting the entitlement needs no code change:
// `TalkieKeychainAccessGroup` reads the granted group out of the process
// entitlements at runtime and the first grouped read migrates the ungrouped
// item in.

import Foundation
import Security

private let log = Log(.system)

// MARK: - Access group

/// Resolution of the Talkie shared Keychain access group for the running process.
///
/// The team prefix is never hardcoded in source: entitlements declare
/// `$(TALKIE_DEVELOPMENT_TEAM).to.talkie.shared` (e.g.
/// `2U83JFPW66.to.talkie.shared`) and this type reads the value back out of the
/// process's own entitlements at runtime.
public enum TalkieKeychainAccessGroup {

    /// Group name without the team prefix.
    public static let unprefixedName = "to.talkie.shared"

    /// The shared access group granted to THIS process, or nil when the binary
    /// is unsigned or lacks the `keychain-access-groups` entitlement.
    public static var current: String? { resolved }

    /// True when this process can participate in the shared group.
    public static var isAvailable: Bool { resolved != nil }

    private static let resolved: String? = selectSharedGroup(from: entitlementGroups())

    /// Picks the Talkie shared group out of a `keychain-access-groups` list.
    /// Exposed for tests; no Keychain or entitlement access.
    public static func selectSharedGroup(from groups: [String]) -> String? {
        groups.first { $0 == unprefixedName || $0.hasSuffix(".\(unprefixedName)") }
    }

    /// The `keychain-access-groups` entitlement of the running process.
    static func entitlementGroups() -> [String] {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return [] }
        var error: Unmanaged<CFError>?
        let value = SecTaskCopyValueForEntitlement(
            task,
            "keychain-access-groups" as CFString,
            &error
        )
        if let error {
            error.release()
            return []
        }
        guard let groups = value as? [String] else { return [] }
        return groups
        #else
        return []
        #endif
    }
}

// MARK: - Store

/// Generic-password storage that prefers the shared access group and falls back
/// to the ungrouped item.
public final class TalkieSharedKeychain: @unchecked Sendable {

    public static let authSessionTokenAccount = "auth_session_token"

    /// Production service name for shared credentials. Environment-scoped at use
    /// so dev builds never read production items.
    public static let sharedServiceProductionName = "to.talkie.shared"

    /// Service used by the app-only `KeychainManager` before the shared group
    /// existed. Read-only fallback so pre-existing items keep resolving.
    public static let legacyAppServiceProductionName = "to.talkie.app.mac"

    public static let shared = TalkieSharedKeychain()

    /// Service the grouped items are written under.
    public let service: String
    /// Additional services probed on read only (oldest last).
    public let legacyReadServices: [String]
    /// Access group for grouped reads/writes, nil when unavailable.
    public let accessGroup: String?

    public init(
        service: String = TalkieEnvironment.current
            .keychainServiceName(TalkieSharedKeychain.sharedServiceProductionName),
        legacyReadServices: [String] = [
            TalkieEnvironment.current
                .keychainServiceName(TalkieSharedKeychain.legacyAppServiceProductionName)
        ],
        accessGroup: String? = TalkieKeychainAccessGroup.current
    ) {
        self.service = service
        self.legacyReadServices = legacyReadServices
        self.accessGroup = accessGroup
    }

    // MARK: Query construction (pure, unit-tested)

    /// Base attributes shared by every operation.
    ///
    /// - Parameter accessGroup: nil builds the ungrouped (legacy file keychain)
    ///   query. Non-nil adds `kSecAttrAccessGroup` and opts into the
    ///   data-protection keychain, which is the only macOS keychain that
    ///   honours access groups.
    public static func baseQuery(
        service: String,
        account: String,
        accessGroup: String?
    ) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
            #if os(macOS)
            query[kSecUseDataProtectionKeychain as String] = true
            #endif
        }
        return query
    }

    /// Read query: base attributes plus the return/limit flags.
    public static func readQuery(
        service: String,
        account: String,
        accessGroup: String?
    ) -> [String: Any] {
        var query = baseQuery(service: service, account: account, accessGroup: accessGroup)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return query
    }

    /// Add query: base attributes plus value and accessibility.
    public static func addQuery(
        service: String,
        account: String,
        accessGroup: String?,
        value: Data
    ) -> [String: Any] {
        var query = baseQuery(service: service, account: account, accessGroup: accessGroup)
        query[kSecValueData as String] = value
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return query
    }

    // MARK: Read

    /// Grouped item first, then the ungrouped item under the same service, then
    /// the legacy app service. A hit on any ungrouped path is migrated into the
    /// group (copy, not move: older builds keep working).
    public func read(account: String) -> String? {
        if let accessGroup, let value = Self.copyString(
            Self.readQuery(service: service, account: account, accessGroup: accessGroup)
        ) {
            return value
        }

        if let value = Self.copyString(
            Self.readQuery(service: service, account: account, accessGroup: nil)
        ) {
            migrateIntoGroup(value, account: account, from: service)
            return value
        }

        for legacyService in legacyReadServices {
            guard let value = Self.copyString(
                Self.readQuery(service: legacyService, account: account, accessGroup: nil)
            ) else { continue }
            migrateIntoGroup(value, account: account, from: legacyService)
            return value
        }

        return nil
    }

    public func exists(account: String) -> Bool {
        read(account: account) != nil
    }

    // MARK: Write

    /// Writes the grouped item. Falls back to the ungrouped item when the group
    /// is unavailable or the grouped write is rejected (unsigned dev binaries
    /// return `errSecMissingEntitlement`).
    @discardableResult
    public func write(_ value: String, account: String) -> Bool {
        guard !value.isEmpty else { return delete(account: account) }
        let data = Data(value.utf8)

        if let accessGroup {
            let status = Self.upsert(
                service: service, account: account, accessGroup: accessGroup, data: data
            )
            if status == errSecSuccess { return true }
            log.warning(
                "Grouped keychain write failed, falling back to ungrouped",
                detail: "account=\(account) status=\(status)"
            )
        }

        let status = Self.upsert(
            service: service, account: account, accessGroup: nil, data: data
        )
        if status != errSecSuccess {
            log.error("Keychain write failed", detail: "account=\(account) status=\(status)")
            return false
        }
        return true
    }

    /// Removes grouped and ungrouped copies, including the legacy services.
    @discardableResult
    public func delete(account: String) -> Bool {
        var ok = true
        if let accessGroup {
            ok = Self.deleteItem(
                service: service, account: account, accessGroup: accessGroup
            ) && ok
        }
        ok = Self.deleteItem(service: service, account: account, accessGroup: nil) && ok
        for legacyService in legacyReadServices {
            ok = Self.deleteItem(
                service: legacyService, account: account, accessGroup: nil
            ) && ok
        }
        return ok
    }

    // MARK: Migration

    private func migrateIntoGroup(_ value: String, account: String, from sourceService: String) {
        guard let accessGroup else { return }
        let status = Self.upsert(
            service: service, account: account, accessGroup: accessGroup, data: Data(value.utf8)
        )
        if status == errSecSuccess {
            log.info(
                "Migrated keychain item into shared access group",
                detail: "account=\(account) from=\(sourceService)"
            )
        } else {
            log.warning(
                "Keychain group migration failed",
                detail: "account=\(account) status=\(status)"
            )
        }
    }

    // MARK: Self check

    /// Result of `selfCheck()`. Both processes log this at startup so the
    /// cross-process read can be confirmed from the log without a debugger.
    public struct SelfCheckReport: Sendable, Equatable {
        public var accessGroup: String?
        public var service: String
        public var canWrite: Bool
        public var canReadBack: Bool
        public var summary: String
    }

    /// Round-trips a throwaway item to prove the running process can use the
    /// shared group. Deletes what it wrote. Never touches real credentials.
    ///
    /// Manual cross-process proof: run it in Talkie, then in TalkieAgent with
    /// `probeAccount` fixed to the same value and `cleanUp: false` in the first
    /// process — the second process reading the first process's value is the
    /// access group working end to end.
    @discardableResult
    public func selfCheck(
        probeAccount: String = "talkie.keychain.selfcheck",
        cleanUp: Bool = true
    ) -> SelfCheckReport {
        let probeValue = "probe-\(UUID().uuidString)"
        let wrote = write(probeValue, account: probeAccount)
        let readBack = read(account: probeAccount) == probeValue
        if cleanUp { delete(account: probeAccount) }

        let group = accessGroup ?? "<none: ungrouped fallback>"
        let summary = "group=\(group) service=\(service) write=\(wrote) read=\(readBack)"
        log.info("Shared keychain self check", detail: summary)

        return SelfCheckReport(
            accessGroup: accessGroup,
            service: service,
            canWrite: wrote,
            canReadBack: readBack,
            summary: summary
        )
    }

    // MARK: SecItem plumbing

    private static func copyString(_ query: [String: Any]) -> String? {
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else {
            if status != errSecItemNotFound {
                log.debug("Keychain read status \(status)")
            }
            return nil
        }
        guard let data = result as? Data, let string = String(data: data, encoding: .utf8),
              !string.isEmpty else {
            return nil
        }
        return string
    }

    private static func upsert(
        service: String,
        account: String,
        accessGroup: String?,
        data: Data
    ) -> OSStatus {
        let query = baseQuery(service: service, account: account, accessGroup: accessGroup)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        let add = addQuery(
            service: service, account: account, accessGroup: accessGroup, value: data
        )
        return SecItemAdd(add as CFDictionary, nil)
    }

    private static func deleteItem(
        service: String,
        account: String,
        accessGroup: String?
    ) -> Bool {
        let query = baseQuery(service: service, account: account, accessGroup: accessGroup)
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

// MARK: - Credential accounts

/// Account names for provider credentials in the shared keychain. Keeping the
/// `<provider>_api_key` shape means the account matches the legacy
/// `KeychainManager.Key` raw values, so old items resolve without a rename.
public enum TalkieCredentialAccount {
    public static func apiKey(providerID: String) -> String {
        "\(providerID)_api_key"
    }
}

/// Read side of provider credentials for any Talkie process.
///
/// Talkie writes through `APIKeyStore`; TalkieAgent (and anything else in the
/// suite) reads here. Nothing in this path touches `TalkieSharedSettings`.
public enum TalkieCredentials {
    /// Shared-keychain lookup for a provider id (`"elevenlabs"`, `"deepgram"`, …).
    public static func apiKey(providerID: String) -> String? {
        let account = TalkieCredentialAccount.apiKey(providerID: providerID)
        guard let value = TalkieSharedKeychain.shared.read(account: account),
              !value.isEmpty else { return nil }
        return value
    }

    public static func hasAPIKey(providerID: String) -> Bool {
        apiKey(providerID: providerID) != nil
    }
}
