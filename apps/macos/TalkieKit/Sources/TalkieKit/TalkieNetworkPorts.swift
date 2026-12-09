/// Stable ports owned by Talkie's local processes.
///
/// Callers should prefer runtime discovery (Bonjour, pairing payloads, or the
/// gateway's service manifest) and use these values only when starting a
/// service or recovering from missing discovery state.
public enum TalkieNetworkPorts {
    public static let sync = VoxOperatorTestProfile.port(19_820)
    public static let engine = VoxOperatorTestProfile.port(19_821)
    public static let inference = VoxOperatorTestProfile.port(19_822)
    public static let agent = VoxOperatorTestProfile.port(19_823)
    public static let microphone = VoxOperatorTestProfile.port(19_824)
    public static let gateway = VoxOperatorTestProfile.port(19_825)
    public static let appHTTP = VoxOperatorTestProfile.port(19_826)
    public static let agentHTTP = VoxOperatorTestProfile.port(19_827)
    public static let headless = VoxOperatorTestProfile.port(19_828)
    public static let localDevelopmentGateway = VoxOperatorTestProfile.port(19_829)

    /// Pre-family values. Migration targets only — new processes must not
    /// claim them.
    public static let legacyGateway = 8_765
    public static let legacyAppHTTP = 8_766
    public static let legacyAgentHTTP = 8_767
}
