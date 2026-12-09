import Foundation

/// Public Talkie website and marketing-API URLs.
///
/// Loopback gateway URLs live in `TalkieNetworkEndpoints`. These are the
/// stable HTTPS surfaces the apps fetch without a local server.
public enum TalkiePublicURLs {
    public static let website = URL(string: "https://talkie.to")!

    /// Live cloud model catalog. talkie.to owns this list; the app fetches it.
    public static let llmCatalog = URL(string: "https://talkie.to/llms/supported.json")!

    public static let macOSUpdateFeed = URL(string: "https://api.usetalkie.com/api/updates/macos/latest")!
}
