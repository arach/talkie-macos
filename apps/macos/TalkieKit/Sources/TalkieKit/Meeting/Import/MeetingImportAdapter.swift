/// Converts one already-received input representation into Talkie's normalized
/// meeting package. Adapters transform data only: they do not fetch providers,
/// copy media, write the database, or start transcription.
public protocol MeetingImportAdapter: Sendable {
    associatedtype Input: Sendable

    var identifier: String { get }

    func normalize(_ input: Input) throws -> MeetingImportPackage
}
