import Foundation
import Testing
@testable import TalkieKit

@Suite("Talkie environment storage isolation")
struct TalkieEnvironmentTests {
    @Test("Bundle identifiers resolve away from production for dev and tests")
    func environmentResolution() {
        #expect(TalkieEnvironment.resolve(bundleIdentifier: "to.talkie.app.mac") == .production)
        #expect(TalkieEnvironment.resolve(bundleIdentifier: "to.talkie.app.agent") == .production)
        #expect(TalkieEnvironment.resolve(bundleIdentifier: "to.talkie.agent") == .production)
        #expect(TalkieEnvironment.resolve(bundleIdentifier: "to.talkie.app.mac.dev") == .dev)
        #expect(TalkieEnvironment.resolve(bundleIdentifier: "to.talkie.agent.dev") == .dev)
        #expect(TalkieEnvironment.resolve(bundleIdentifier: "to.talkie.recorder.dev") == .dev)
        #expect(TalkieEnvironment.resolve(bundleIdentifier: "to.talkie.agent.demo") == .dev)
        #expect(TalkieEnvironment.resolve(bundleIdentifier: "to.talkie.agent.tests") == .dev)
        #expect(TalkieEnvironment.resolve(bundleIdentifier: "to.talkie.agent.uitests") == .dev)
        #expect(TalkieEnvironment.resolve(bundleIdentifier: "to.talkie.app.headless") == .dev)
        #expect(TalkieEnvironment.resolve(bundleIdentifier: "com.example.unknown") == .dev)
        #expect(TalkieEnvironment.resolve(bundleIdentifier: "com.apple.dt.xctest.tool") == .dev)
        #expect(TalkieEnvironment.resolve(bundleIdentifier: nil) == .dev)
    }

    @Test("Release bundle identifiers as shipped by CI resolve to production")
    func releaseBundleIdentifiersResolveToProduction() {
        // These literals mirror what release CI actually stamps into Info.plist
        // via vars.TALKIE_MAC_*_BUNDLE_ID — not what Signing.defaults.xcconfig
        // says. v2.5.39/v2.5.40 shipped the agent as "to.talkie.app.agent"
        // while the resolver only knew "to.talkie.agent"; the released agent
        // resolved .dev, listened on to.talkie.agent.xpc.dev, and dictation
        // died (docs/talkie-2.5.40-agent-environment-mismatch.md).
        let shippedReleaseBundleIdentifiers = [
            "to.talkie.app.mac",
            "to.talkie.app.agent",  // shipped id since the agent rename
            "to.talkie.agent",      // pre-rename releases still in the field
            "to.talkie.app.engine",
            "to.talkie.app.sync",
            "to.talkie.recorder",
        ]

        for bundleIdentifier in shippedReleaseBundleIdentifiers {
            #expect(TalkieEnvironment.resolve(bundleIdentifier: bundleIdentifier) == .production)
        }

        // A future rename of any Talkie-owned id must stay cosmetic: an
        // unrecognized production id landing on .dev silently splits app and
        // agent across environments.
        #expect(TalkieEnvironment.resolve(bundleIdentifier: "to.talkie.app.renamed") == .production)
    }

    @Test("Agent app and service identities remain independent")
    func agentIdentityContinuity() {
        #expect(TalkieHelper.agent.bundleId(for: .production) == "to.talkie.app.agent")
        #expect(TalkieHelper.agent.bundleId(for: .dev) == "to.talkie.agent.dev")
        #expect(TalkieHelper.agent.launchdLabel(for: .production) == "to.talkie.agent")
        #expect(TalkieHelper.agent.launchdLabel(for: .dev) == "to.talkie.agent.dev")
        #expect(TalkieHelper.agent.xpcServiceName(for: .production) == "to.talkie.agent.xpc")
        #expect(TalkieHelper.agent.xpcServiceName(for: .dev) == "to.talkie.agent.xpc.dev")
    }

    @Test("Demo bundle identity isolates shared shortcuts from main dev")
    func demoSettingsIsolation() {
        #expect(TalkieEnvironment.isDemoBundleIdentifier("to.talkie.agent.demo"))
        #expect(TalkieEnvironment.isDemoBundleIdentifier("to.talkie.app.mac.demo"))
        #expect(!TalkieEnvironment.isDemoBundleIdentifier("to.talkie.agent.dev"))

        #expect(
            TalkieEnvironment.dev.sharedSettingsSuite(bundleIdentifier: "to.talkie.agent.demo")
                == "to.talkie.app.shared.demo"
        )
        #expect(
            TalkieEnvironment.dev.sharedSettingsSuite(bundleIdentifier: "to.talkie.app.mac.dev")
                == "to.talkie.app.shared.dev"
        )
    }

    @Test("Production and dev resolve to distinct local roots")
    func applicationSupportRoots() {
        let base = URL(fileURLWithPath: "/Users/example/Library/Application Support")

        #expect(
            TalkieEnvironment.production.appSupportDirectory(in: base).path
                == "/Users/example/Library/Application Support/Talkie"
        )
        #expect(
            TalkieEnvironment.dev.appSupportDirectory(in: base).path
                == "/Users/example/Library/Application Support/Talkie.dev"
        )
        #expect(
            TalkieEnvironment.production.componentAppSupportDirectory(named: "TalkieAgent", in: base).path
                == "/Users/example/Library/Application Support/TalkieAgent"
        )
        #expect(
            TalkieEnvironment.dev.componentAppSupportDirectory(named: "TalkieAgent", in: base).path
                == "/Users/example/Library/Application Support/Talkie.dev/TalkieAgent"
        )
    }

    @Test("Production and dev resolve to distinct user-visible roots")
    func userVisibleRoots() {
        let documents = URL(fileURLWithPath: "/Users/example/Documents")
        let pictures = URL(fileURLWithPath: "/Users/example/Pictures")

        #expect(
            TalkieEnvironment.production.documentsDirectory(in: documents).path
                == "/Users/example/Documents/Talkie"
        )
        #expect(
            TalkieEnvironment.dev.documentsDirectory(in: documents).path
                == "/Users/example/Documents/Talkie.dev"
        )
        #expect(
            TalkieEnvironment.production.picturesDirectory(in: pictures).path
                == "/Users/example/Pictures/Talkie"
        )
        #expect(
            TalkieEnvironment.dev.picturesDirectory(in: pictures).path
                == "/Users/example/Pictures/Talkie.dev"
        )
    }

    @Test("Console configuration stays distinct while production paths remain stable")
    func consoleConfigurationRoots() {
        let home = URL(fileURLWithPath: "/Users/example")

        #expect(
            TalkieEnvironment.production.consoleConfigurationDirectory(in: home).path
                == "/Users/example/.talkie"
        )
        #expect(
            TalkieEnvironment.dev.consoleConfigurationDirectory(in: home).path
                == "/Users/example/.talkie.dev"
        )
        #expect(
            TalkieEnvironment.production.consoleGlobalConfigurationURL(in: home).path
                == "/Users/example/.talkierc"
        )
        #expect(
            TalkieEnvironment.dev.consoleGlobalConfigurationURL(in: home).path
                == "/Users/example/.talkierc.dev"
        )
    }

    @Test("Keychain services preserve production names and isolate dev")
    func keychainServices() {
        let productionServices = [
            "to.talkie.app.mac",
            "to.talkie.app.credentials",
            "to.talkie.app.credentials.metadata",
            "to.talkie.app.workflows",
        ]

        for service in productionServices {
            #expect(TalkieEnvironment.production.keychainServiceName(service) == service)
            #expect(TalkieEnvironment.dev.keychainServiceName(service) == "\(service).dev")
        }

        #expect(
            TalkieEnvironment.dev.keychainServiceName("to.talkie.app.mac.dev")
                == "to.talkie.app.mac.dev"
        )
    }
}
