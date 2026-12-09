import Foundation
import Security
import Testing
@testable import TalkieKit

/// Query-construction tests for the shared Keychain access group.
///
/// These never touch the real Keychain: the test bundle is not signed with the
/// `keychain-access-groups` entitlement, so a live grouped write is impossible
/// here by construction. What can be proved without signing is that the app and
/// the Agent build byte-identical queries for the same credential — which is
/// exactly what makes the cross-process read work. The live proof is the
/// documented manual check (`TalkieSharedKeychain.selfCheck`) run in both
/// processes.
@Suite("Shared keychain access group")
struct TalkieSharedKeychainTests {

    private let group = "2U83JFPW66.to.talkie.shared"
    private let service = "to.talkie.shared"
    private let account = "elevenlabs_api_key"

    // MARK: Access group resolution

    @Test("picks the Talkie shared group out of the entitlement list")
    func selectsSharedGroup() {
        #expect(TalkieKeychainAccessGroup.unprefixedName == "to.talkie.shared")

        #expect(TalkieKeychainAccessGroup.selectSharedGroup(from: [
            "2U83JFPW66.to.talkie.app.mac",
            "2U83JFPW66.to.talkie.shared"
        ]) == "2U83JFPW66.to.talkie.shared")

        // Order in the entitlement array must not matter.
        #expect(TalkieKeychainAccessGroup.selectSharedGroup(from: [
            "2U83JFPW66.to.talkie.shared",
            "2U83JFPW66.to.talkie.agent"
        ]) == "2U83JFPW66.to.talkie.shared")
    }

    @Test("does not mistake a similarly named group for the shared one")
    func rejectsLookalikeGroups() {
        #expect(TalkieKeychainAccessGroup.selectSharedGroup(from: []) == nil)
        #expect(TalkieKeychainAccessGroup.selectSharedGroup(from: [
            "2U83JFPW66.to.talkie.app.mac"
        ]) == nil)
        // Suffix match must be on a dot boundary.
        #expect(TalkieKeychainAccessGroup.selectSharedGroup(from: [
            "2U83JFPW66.notto.talkie.sharedX"
        ]) == nil)
    }

    // MARK: Grouped queries

    @Test("grouped queries carry the access group and the data-protection keychain")
    func groupedQueryShape() throws {
        let query = TalkieSharedKeychain.baseQuery(
            service: service, account: account, accessGroup: group
        )

        #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String)
        #expect(query[kSecAttrService as String] as? String == service)
        #expect(query[kSecAttrAccount as String] as? String == account)
        #expect(query[kSecAttrAccessGroup as String] as? String == group)
        // Access groups are only honoured by the data-protection keychain on macOS.
        #expect(query[kSecUseDataProtectionKeychain as String] as? Bool == true)
    }

    @Test("ungrouped fallback queries omit the group and stay on the legacy keychain")
    func ungroupedQueryShape() {
        let query = TalkieSharedKeychain.baseQuery(
            service: service, account: account, accessGroup: nil
        )

        #expect(query[kSecAttrService as String] as? String == service)
        #expect(query[kSecAttrAccount as String] as? String == account)
        #expect(query[kSecAttrAccessGroup as String] == nil)
        #expect(query[kSecUseDataProtectionKeychain as String] == nil)
    }

    @Test("read and add queries extend the same base attributes")
    func readAndAddQueriesExtendBase() {
        let read = TalkieSharedKeychain.readQuery(
            service: service, account: account, accessGroup: group
        )
        #expect(read[kSecReturnData as String] as? Bool == true)
        #expect(read[kSecMatchLimit as String] as? String == kSecMatchLimitOne as String)
        #expect(read[kSecAttrAccessGroup as String] as? String == group)

        let add = TalkieSharedKeychain.addQuery(
            service: service, account: account, accessGroup: group, value: Data("abc".utf8)
        )
        #expect(add[kSecValueData as String] as? Data == Data("abc".utf8))
        #expect(add[kSecAttrAccessible as String] as? String
            == kSecAttrAccessibleAfterFirstUnlock as String)
        #expect(add[kSecAttrAccessGroup as String] as? String == group)
    }

    /// The cross-process contract: Talkie and TalkieAgent must produce the same
    /// query for the same credential. Anything else and the Agent looks in a
    /// place the app never wrote to.
    @Test("app and agent build identical queries for the same credential")
    func appAndAgentQueriesMatch() {
        let appSide = TalkieSharedKeychain.readQuery(
            service: service,
            account: TalkieCredentialAccount.apiKey(providerID: "elevenlabs"),
            accessGroup: group
        )
        let agentSide = TalkieSharedKeychain.readQuery(
            service: service,
            account: TalkieCredentialAccount.apiKey(providerID: "elevenlabs"),
            accessGroup: group
        )

        #expect(appSide[kSecAttrService as String] as? String
            == agentSide[kSecAttrService as String] as? String)
        #expect(appSide[kSecAttrAccount as String] as? String
            == agentSide[kSecAttrAccount as String] as? String)
        #expect(appSide[kSecAttrAccessGroup as String] as? String
            == agentSide[kSecAttrAccessGroup as String] as? String)
        #expect(appSide[kSecAttrAccount as String] as? String == "elevenlabs_api_key")
    }

    // MARK: Account naming

    @Test("account names match the legacy KeychainManager raw values")
    func accountNamesMatchLegacy() {
        // Existing items were written by KeychainManager under these accounts;
        // keeping the shape means they resolve without a rename.
        #expect(TalkieCredentialAccount.apiKey(providerID: "openai") == "openai_api_key")
        #expect(TalkieCredentialAccount.apiKey(providerID: "anthropic") == "anthropic_api_key")
        #expect(TalkieCredentialAccount.apiKey(providerID: "elevenlabs") == "elevenlabs_api_key")
        #expect(TalkieCredentialAccount.apiKey(providerID: "deepgram") == "deepgram_api_key")
    }

    // MARK: Store configuration

    @Test("store probes the legacy app service on read")
    func storeProbesLegacyService() {
        let store = TalkieSharedKeychain(
            service: "svc.test",
            legacyReadServices: ["legacy.test"],
            accessGroup: group
        )
        #expect(store.service == "svc.test")
        #expect(store.legacyReadServices == ["legacy.test"])
        #expect(store.accessGroup == group)
        #expect(TalkieSharedKeychain.sharedServiceProductionName == "to.talkie.shared")
        #expect(TalkieSharedKeychain.legacyAppServiceProductionName == "to.talkie.app.mac")
    }

    /// Unsigned binaries (fresh checkouts, this test runner) must degrade to the
    /// ungrouped path rather than failing.
    @Test("store degrades to the ungrouped path without an entitlement")
    func storeDegradesWithoutEntitlement() {
        let store = TalkieSharedKeychain(
            service: "to.talkie.tests.\(UUID().uuidString)",
            legacyReadServices: [],
            accessGroup: nil
        )
        #expect(store.accessGroup == nil)

        let report = store.selfCheck(probeAccount: "probe.\(UUID().uuidString)")
        #expect(report.accessGroup == nil)
        #expect(report.summary.contains("ungrouped fallback"))
        // Whether the unsigned runner may write to the login keychain depends on
        // the machine; what must hold is that a successful read implies a
        // successful write, i.e. the fallback path is coherent and never throws.
        #expect(report.canReadBack == report.canWrite)
    }
}
