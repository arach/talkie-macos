import Foundation
import Testing
@testable import TalkieKit

struct VoxOperatorTestProfileTests {
    @Test func profileRequiresAnExplicitTalkieVoxDevBundleIdentity() {
        for id in ["to.talkie.app.mac.vox.dev", "to.talkie.agent.vox.dev", "to.talkie.recorder.vox.dev"] {
            #expect(VoxOperatorTestProfile.isEnabled(bundleIdentifier: id))
        }
        for id in [nil, "to.talkie.app.agent", "to.talkie.agent.dev", "to.talkie.app.mac.dev", "other.vox.dev", "to.talkie.app.mac.vox.dev.evil"] {
            #expect(!VoxOperatorTestProfile.isEnabled(bundleIdentifier: id))
        }
    }
    @Test func explicitProbeIdentityCannotSelectOrdinaryDevOrProductionServices() {
        #expect(TalkieHelper.agent.bundleId(for: .dev, voxTest: true) == "to.talkie.agent.vox.dev")
        #expect(TalkieHelper.agent.xpcServiceName(for: .dev, voxTest: true) == "to.talkie.agent.xpc.vox.dev")
        #expect(TalkieHelper.agent.launchdLabel(for: .dev, voxTest: true) == "to.talkie.agent.vox.dev")
        #expect(TalkieHelper.agent.bundleId(for: .dev, voxTest: false) == "to.talkie.agent.dev")
        #expect(TalkieHelper.agent.xpcServiceName(for: .production, voxTest: true) == "to.talkie.agent.xpc")
        #expect(TalkieHelper.agent.bundleId(for: .production, voxTest: true) == "to.talkie.app.agent")
    }
    @Test func isolatedDiscoveryCannotUseAmbientInstalledCapabilities() {
        let support = URL(fileURLWithPath: "/synthetic/private-support")
        let original = ["VOX_RUNTIME_PATH": "/installed/runtime.json", "VOX_SOCKET_PATH": "/installed/vox.sock", "VOX_AUTH_TOKEN": "synthetic-token", "KEEP": "value"]
        let isolated = VoxOperatorTestProfile.speechEnvironment(original, enabled: true, home: support)
        #expect(isolated["VOX_RUNTIME_PATH"] == "/synthetic/private-support/.vox-dev/talkie/runtime.json")
        #expect(isolated["VOX_SOCKET_PATH"] == nil && isolated["VOX_AUTH_TOKEN"] == nil)
        #expect(isolated["KEEP"] == "value")
        #expect(VoxOperatorTestProfile.speechEnvironment(original, enabled: false, home: support) == original)
    }
    @Test func defaultDiscoveryIsStillForcedToPrivateDevCapability() {
        let value = VoxOperatorTestProfile.speechEnvironment([:], enabled: true, home: URL(fileURLWithPath: "/synthetic"))
        #expect(value == ["VOX_RUNTIME_PATH": "/synthetic/.vox-dev/talkie/runtime.json"])
    }
    @Test func appsAndPortFamiliesHaveSeparateStableLocations() {
        #expect(VoxOperatorTestProfile.applicationsDirectory(in: URL(fileURLWithPath: "/synthetic/home")).path == "/synthetic/home/Applications/dev/TalkieVox")
        for port in 19_820...19_829 {
            #expect(VoxOperatorTestProfile.port(port, enabled: false) == port)
            #expect(VoxOperatorTestProfile.port(port, enabled: true) == port + 1_000)
        }
        #expect(VoxOperatorTestProfile.port(43_128, enabled: true) == 44_128)
    }
}
