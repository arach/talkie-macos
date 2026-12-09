/// Network exposure for the Agent's internal HTTP bridge.
///
/// TalkieServer and CLI clients are local proxies and connect through
/// `127.0.0.1`; this service must never accept LAN connections directly.
enum BridgeServerConfiguration {
    static let bindHost = "127.0.0.1"
}
