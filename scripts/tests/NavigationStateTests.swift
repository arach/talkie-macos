import Foundation
import Testing

@Suite(.serialized)
@MainActor
struct NavigationStateTests {
    @Test func sidebarAndDeepLinksShareHistory() {
        let navigation = NavigationState()
        let recordingID = UUID()
        navigation.navigateFromUI(to: .recordings)
        navigation.navigateToDictation(recordingID)
        #expect(navigation.selectedSection == .recordings)
        #expect(navigation.libraryRoute.recordingID == recordingID)
        #expect(navigation.selectedDictationID == recordingID)
        navigation.navigateToSettings(.context)
        #expect(navigation.settingsSection == .context)
        #expect(navigation.params.isEmpty)
        #expect(navigation.selectedDictationID == nil)
        #expect(navigation.goBack())
        #expect(navigation.selectedSection == .recordings)
        #expect(navigation.goBack())
        #expect(navigation.selectedSection == .home)
        #expect(!navigation.goBack())
        #expect(navigation.goForward())
        #expect(navigation.selectedSection == .recordings)
        #expect(navigation.goForward())
        #expect(navigation.selectedSection == .settings)
        #expect(!navigation.goForward())
    }

    @Test func freshRouteClearsForwardHistoryAndOldPayload() {
        let navigation = NavigationState()
        navigation.navigate(to: .recordings, params: ["recordingId": UUID()])
        navigation.navigate(to: .drafts, params: ["initialText": "Synthetic note"])
        #expect(navigation.goBack())
        #expect(navigation.params.isEmpty)
        navigation.navigate(to: .workflows)
        #expect(!navigation.canGoForward)
        #expect(navigation.previousSection == .recordings)
        #expect(navigation.goBack())
        #expect(navigation.selectedSection == .recordings)
    }

    @Test func historyIsBoundedAndDoesNotRepeatSameSection() {
        let navigation = NavigationState()
        for index in 0..<65 {
            let section: NavigationSection = index.isMultiple(of: 2) ? .recordings : .drafts
            navigation.navigate(to: section)
            navigation.navigate(to: section)
        }
        var backCount = 0
        while navigation.goBack() { backCount += 1 }
        #expect(backCount == 50)
    }

    @Test func markupBackKeepsSectionHistory() {
        let navigation = NavigationState()
        navigation.navigate(to: .recordings)
        CaptureMarkupCoordinator.shared.isSessionActive = true
        #expect(navigation.goBack())
        #expect(navigation.selectedSection == .recordings)
        CaptureMarkupCoordinator.shared.isSessionActive = false
        #expect(navigation.goBack())
        #expect(navigation.selectedSection == .home)
    }

    @Test func terminalCapabilityGuardsDirectAndTypedSelection() {
        let navigation = NavigationState()
        #expect(!EmbeddedTerminalCapability.isEnabled)
        navigation.navigate(to: .systemConsole)
        #expect(navigation.selectedSection == .home)
        navigation.selectedSection = .systemConsole
        #expect(navigation.selectedSection == .home)
        navigation.navigateToSettings(.terminal)
        #expect(navigation.settingsSection == .appearance)
    }

    @Test func legacyIDsAndFilterKeepTheirMeaning() {
        let recordingID = UUID()
        #expect(LibraryNavigationRoute(legacyParams: ["recordingId": recordingID]).recordingID == recordingID)
        #expect(LibraryNavigationRoute(legacyParams: ["recordingId": recordingID.uuidString]).recordingID == recordingID)
        #expect(LibraryNavigationRoute(legacyParams: ["selectedID": recordingID]).recordingID == recordingID)
        let fallback = LibraryNavigationRoute(legacyParams: ["recordingId": "invalid", "selectedID": recordingID])
        #expect(fallback.recordingID == recordingID)
        let route = LibraryNavigationRoute(legacyParams: ["typeFilter": "dictations", "dictationFilter": "pending"])
        #expect(route.typeFilter == .dictations)
        #expect(route.dictationFilter == .pending)
        #expect(route.legacyParams["typeFilter"] as? String == "dictations")
        #expect(route.legacyParams["dictationFilter"] as? String == "pending")
        #expect(DictationFilter.pending.rawValue == "Pending")
    }

    @Test func typedRouteCarriesTheFullSeedAndPreservesLegacyDate() {
        let navigation = NavigationState()
        let recording = TalkieObject(id: UUID(), text: "Synthetic note available before list loading")
        navigation.navigateToRecording(recording, in: .dictations)
        #expect(navigation.selectedSection == .dictations)
        #expect(navigation.libraryRoute.recording == recording)
        #expect(navigation.libraryRoute.recordingID == recording.id)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        navigation.navigateToDate(date)
        #expect(navigation.selectedDate == date)
        #expect(navigation.libraryRoute.date == date)
        #expect(navigation.params["dateFilter"] as? Date == date)
    }

    @Test func consumptionRemovesBothIDAliasesWithoutDroppingOtherParams() {
        let navigation = NavigationState()
        let requestedID = UUID()
        let staleID = UUID()
        navigation.navigate(to: .recordings, params: [
            "recordingId": requestedID.uuidString,
            "selectedID": staleID,
            "typeFilter": "memos",
            "unrelatedKey": "keep",
        ])
        let route = navigation.consumeLibrarySelection()
        #expect(route.recordingID == requestedID)
        #expect(route.typeFilter == .memos)
        #expect(navigation.params == ["unrelatedKey": "keep"])
        #expect(navigation.consumeLibrarySelection().recordingID == nil)
        navigation.params = ["recordingId": "invalid", "typeFilter": "future-filter"]
        _ = navigation.consumeLibrarySelection()
        #expect(navigation.params == ["recordingId": "invalid", "typeFilter": "future-filter"])
    }

    @Test func seedOnlyLegacyRouteSelectsItsOwnIdentity() {
        let navigation = NavigationState()
        let recording = TalkieObject(id: UUID(), text: "Synthetic seed")
        navigation.params = ["recording": recording]
        let route = navigation.consumeLibrarySelection()
        #expect(route.recordingID == recording.id)
        #expect(route.recording == recording)
        #expect(navigation.params.isEmpty)
    }

    @Test func activeWindowProxyRoutesNavigationAndPresentationTogether() {
        let first = NavigationState()
        let second = NavigationState()
        #expect(first.presentation !== second.presentation)
        NavigationState.activate(first, reason: "test first window")
        #expect(NavigationState.shared.presentation === first.presentation)
        NavigationState.shared.navigateToDictationsPending()
        NavigationState.shared.handleVoiceNavigation(intent: "openSearch", rawText: "search")
        #expect(first.selectedSection == .dictations)
        #expect(first.dictationFilter == .pending)
        #expect(first.presentation.isContentSearchPresented)
        #expect(!second.presentation.isContentSearchPresented)
        #expect(second.selectedSection == .home)
        NavigationState.activate(second, reason: "test second window")
        #expect(NavigationState.shared.presentation === second.presentation)
        NavigationState.shared.handleVoiceNavigation(intent: "openCommandPalette", rawText: "commands")
        #expect(second.presentation.isCommandPalettePresented)
        #expect(!first.presentation.isCommandPalettePresented)
        #expect(second.presentation.capturesKeyboardInput)
        NavigationState.shared.navigateToSettings(.context)
        #expect(second.selectedSection == .settings)
        #expect(first.selectedSection == .dictations)
    }
}

// Synthetic dependencies: no database, user content, shell, or app services run.
struct TalkieObject: Hashable {
    var id: UUID
    var text: String
}
enum SemanticFilter { case all, memos, meetings, dictations, captures, notes }
enum LogCategory { case ui }
struct FixtureLog: Sendable {
    func debug(_ message: String, detail: String) {}
    func info(_ message: String) {}
    func warning(_ message: String) {}
}
func Log(_ category: LogCategory) -> FixtureLog { FixtureLog() }
extension Notification.Name {
    static let dismissCaptureMarkupHost = Notification.Name("fixture.dismissCaptureMarkupHost")
}
@MainActor final class CaptureMarkupCoordinator {
    static let shared = CaptureMarkupCoordinator()
    var isSessionActive = false
}
struct ManagedAgentConsoleProfile {
    static func defaultProfile() -> Self { Self() }
}
@MainActor final class ManagedAgentConsoleStore {
    static let shared = ManagedAgentConsoleStore()
    func open(profile: ManagedAgentConsoleProfile, systemPrompt: String?, prompt: String?, notes: String?, examples: String?) {}
}
struct TabDefinition { var id: String }
@MainActor final class TabDefinitionRegistry {
    static let shared = TabDefinitionRegistry()
    var tabs: [TabDefinition] = []
    func bootstrap() {}
    func create(_ definition: TabDefinition) { tabs.append(definition) }
    func tab(for id: String) -> TabDefinition? { tabs.first { $0.id == id } }
}
@MainActor final class ManagedAgentConsoleSession {
    var isRunning = false
    func send(_ text: String) {}
}
@MainActor final class ConsoleSessionPool {
    static let shared = ConsoleSessionPool()
    func session(for id: String) -> ManagedAgentConsoleSession? { nil }
    func isStale(_ id: String) -> Bool { false }
    func launch(tab: TabDefinition, registry: TabDefinitionRegistry) {}
}
@MainActor final class ConsoleOpenTabs {
    static let shared = ConsoleOpenTabs()
    func reconcile(with tabs: [TabDefinition]) {}
    func open(_ id: String) {}
}
enum TabPresets { static let talkieShell = TabDefinition(id: "talkie-shell") }
@MainActor final class ServiceManager {
    static let shared = ServiceManager()
    let live = FixtureLiveService()
}
@MainActor final class FixtureLiveService {
    func toggleRecording() {}
}
